defmodule ApiaryWeb.TargetLive.EnvironmentTest do
  @moduledoc """
  The Environment card of a target's Overview (`ApiaryWeb.TargetLive.Show`), for a reader
  of the workspace's work items: for each CPU architecture of the instance's machine
  types, under its heading, the image a run of the target starts in
  (`Apiary.Environments.image_for/3`), in mono, its digest shortened and the whole
  reference its title, when it was built and its commit, or that runs use the pool's
  default image and why, or that runs wait until the target's environment image is
  built, whatever image the workspace's policy sets; whether a run builds it; the last
  build's failure by its cause, never a starter's reason; after those, a line with no
  heading for the records and builds a run with no architecture left; one line where no
  pool serves the workspace, neither one of its pools nor the instance's pool, or the
  target names no environment. Rebuild, for whoever may ask for a build, where the target
  names an environment and a pool serves the workspace, the instance's pool too: the
  image of each architecture marked stale, so the next run of the target on each
  builds it again, with its toast and its Activity line; no card where the reader is
  not shown the feature.
  """
  use ApiaryWeb.ConnCase, async: true

  import Ecto.Query
  import Phoenix.LiveViewTest
  import Apiary.AccessKeysFixtures

  import Apiary.DispatchedRunsFixtures,
    only: [give_build!: 3, gateway_for!: 2, registry_image: 2, target_work_item!: 2]

  import Apiary.MachineTypesFixtures, only: [machine_type_fixture: 1, spec: 1]
  import Apiary.NodesFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.RunListFixtures

  alias Apiary.{Dispatches, Environments, Policy, Repo, Targets}
  alias Apiary.Environments.Record
  alias Apiary.Policy.{Render, RunConfiguration}

  @moduletag needs: :factory

  @system "code.example.com"
  @path "acme/shop"
  @digest "3a1b9c2d4e5f" <> String.duplicate("0", 52)
  @image "registry.example.com:5000/acme/shop-env@sha256:" <> @digest
  @other_image "registry.example.com:5000/acme/shop-env@sha256:" <> String.duplicate("7e0a", 16)
  @naming ~s({"version":1,"security_policy":{"version":1,"egress":{"mode":"observe","allow":["api.example"]},"image":"with-docker"}})

  setup :register_and_log_in_user

  setup %{scope: scope} do
    started_run(scope, %{"forge" => @system, "repository" => @path})
    shop = Targets.get(scope, @system, @path)
    %{shop: shop, path: workspace_path(scope, "/targets/#{shop.public_id}")}
  end

  defp open(conn, path) do
    {:ok, view, _html} = live(conn, path)
    render_async(view, 2_000)
    view
  end

  # A collection assigned to the workspace with the target.
  defp collection(scope, attrs \\ []) do
    collection_fixture(
      scope,
      Keyword.merge(
        [
          external_ref: "SHOP",
          target_system: @system,
          target_path: @path,
          environment_ref: "env-1"
        ],
        attrs
      )
    )
  end

  # A record of the collection for the CPU architecture `attrs` gives, amd64 unless it
  # gives one: the seeded machine types are amd64. `@image` stands for the organisation's
  # image at its place in the registry (`own/1`), the only image a run is given.
  defp record!(scope, collection, attrs) do
    attrs =
      Map.update(Map.new(attrs), :image, nil, fn
        @image -> own(scope)
        image -> image
      end)

    Repo.insert!(
      struct(
        Record,
        Map.merge(
          %{
            organisation_id: scope.organisation.id,
            workspace_id: scope.workspace.id,
            arch: "amd64",
            source_collection_id: collection.id
          },
          Map.new(attrs)
        )
      )
    )
  end

  # The organisation's image of the target with `@digest`, under its place in the registry.
  defp own(scope), do: registry_image(scope.organisation.id, @digest)

  defp built(at, attrs \\ []) do
    Map.merge(
      %{
        image: @image,
        size: 734_003_200,
        commit: "9c1e4a7b2d5f8e0a3c6b9d2f5a8c1e4b7d0a3f6c",
        built_at: at,
        reported_ref: "env-1",
        built_ref: "env-1",
        built_target_system: @system,
        built_target_path: @path
      },
      Map.new(attrs)
    )
  end

  # A version of the workspace's baseline whose policy sets an image, after the newest one.
  # The workspace must have a baseline already.
  defp set_policy_image!(scope) do
    {:ok, baseline} = Policy.current_configuration(scope, nil)

    Repo.insert!(%RunConfiguration{
      organisation_id: scope.organisation.id,
      workspace_id: scope.workspace.id,
      version: baseline.version + 1,
      document: @naming,
      digest: Render.digest(@naming),
      rendered_at: DateTime.utc_now()
    })
  end

  # The line of the CPU architecture `arch` on the Environment card.
  defp line(arch), do: "#target-environment-arch-#{arch}"

  # An arm64 machine type, so the card has a line for arm64 too.
  defp arm64!, do: machine_type_fixture(arch: "arm64")

  # The words of the element `selector` shows, without its attributes.
  defp text(view, selector),
    do: view |> element(selector) |> render() |> LazyHTML.from_fragment() |> LazyHTML.text()

  describe "the card" do
    # The seeded machine types, Standard and Browser tests, are both amd64.
    @tag needs: [:factory, :registry]
    test "in the main column, its heading; machine types of one architecture: one line with its heading, whatever the pools",
         %{conn: conn, scope: scope, path: path} do
      pool_fixture(scope, name: "mac-pool")
      pool_fixture(scope, name: "linux-pool")
      collection(scope)
      view = open(conn, path)

      assert has_element?(view, "#target-overview .q-tgt-ov-main > section#target-environment")
      assert has_element?(view, "#target-environment-h", "Environment")
      assert has_element?(view, "#{line("amd64")} h3", "amd64 machines")
      refute has_element?(view, line("arm64"))

      items =
        view
        |> element("#target-environment-arches")
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("li")

      assert Enum.count(items) == 1
    end

    @tag needs: [:factory, :registry]
    test "an amd64 and an arm64 machine type: two lines, each with its heading and its image, held or default",
         %{conn: conn, scope: scope, path: path} do
      arm64!()
      pool_fixture(scope)
      shop = collection(scope)
      record!(scope, shop, built(DateTime.utc_now()))
      view = open(conn, path)

      assert has_element?(view, "#{line("amd64")} h3", "amd64 machines")
      assert has_element?(view, "#{line("arm64")} h3", "arm64 machines")
      assert has_element?(view, "#{line("amd64")}-image")
      refute has_element?(view, "#{line("amd64")}-held")

      assert has_element?(
               view,
               "#{line("arm64")}-held",
               "Runs wait until this repository's environment image is built."
             )

      refute has_element?(view, "#{line("arm64")}-image")

      foreign = "registry.other.example/acme/shop-env@sha256:" <> @digest
      record!(scope, shop, built(DateTime.utc_now(), arch: "arm64", image: foreign))
      view = open(conn, path)

      assert has_element?(view, "#{line("amd64")}-image")
      assert has_element?(view, "#{line("arm64")}-default", "The pool's default image.")
      refute has_element?(view, "#{line("arm64")}-held")
    end

    @tag needs: [:factory, :registry]
    test "a record of an architecture no machine type has: no line for it",
         %{conn: conn, scope: scope, path: path} do
      pool_fixture(scope)
      shop = collection(scope)
      record!(scope, shop, built(DateTime.utc_now(), arch: "arm64"))
      view = open(conn, path)

      refute has_element?(view, line("arm64"))
      refute render(view) =~ "arm64 machines"

      assert has_element?(
               view,
               "#{line("amd64")}-held",
               "Runs wait until this repository's environment image is built."
             )
    end

    # Workspaces never share an environment image: a record of the collection kept for
    # another workspace, newer and with another image, and a build running there, are
    # not this workspace's.
    @tag needs: [:factory, :registry]
    test "only the records and builds of the target's workspace: another workspace's newer image and running build are not shown",
         %{conn: conn, scope: scope, path: path} do
      pool_fixture(scope)
      shop = collection(scope)
      at = DateTime.add(DateTime.utc_now(), -600, :second)
      record!(scope, shop, built(at))
      other = workspace_fixture(scope.organisation)
      # An image a run of the organisation could be given, so only its workspace hides it.
      newer = registry_image(scope.organisation.id, String.duplicate("7e0a", 16))
      record!(scope, shop, built(DateTime.utc_now(), workspace_id: other.id, image: newer))

      in_other = %{scope | workspace: other}
      %{id: work_item_id} = target_work_item!(in_other, shop)

      {1, [id]} =
        Repo.update_all(
          from(r in Apiary.Dispatches.DispatchRun,
            where: r.work_item_id == ^work_item_id,
            select: r.id
          ),
          set: [state: :handed_over]
        )

      :ok = give_build!(id, shop, pool_fixture(in_other))
      view = open(conn, path)

      assert has_element?(view, ~s(#{line("amd64")}-image[title="#{own(scope)}"]))

      assert has_element?(
               view,
               "#{line("amd64")}-built time[datetime='#{DateTime.to_iso8601(at)}']"
             )

      refute render(view) =~ newer
      refute has_element?(view, "#{line("amd64")}-held")
      refute has_element?(view, "#{line("amd64")}-running")
    end

    test "no pool at all: one line, also with a deleted pool of the instance",
         %{conn: conn, scope: scope, path: path} do
      collection(scope)

      instance_pool_fixture()
      |> Ecto.Changeset.change(deleted_at: DateTime.utc_now())
      |> Repo.update!()

      view = open(conn, path)

      assert has_element?(
               view,
               "#target-environment-no-pool",
               "No pool serves the workspace of this repository."
             )

      refute has_element?(view, "#target-environment-arches")
      refute has_element?(view, "#target-environment-rebuild")
    end

    # The instance's pool takes the runs of a workspace that has no pool.
    @tag needs: [:factory, :registry]
    test "no pool in the workspace, the instance's pool serves it: the lines and Rebuild",
         %{conn: conn, scope: scope, path: path} do
      _instance_pool = instance_pool_fixture()
      shop = collection(scope)
      record!(scope, shop, built(DateTime.utc_now()))
      view = open(conn, path)

      assert has_element?(view, "#{line("amd64")} h3", "amd64 machines")
      assert has_element?(view, ~s(#{line("amd64")}-image[title="#{own(scope)}"]))
      assert has_element?(view, "#target-environment-rebuild", "Rebuild")
      refute has_element?(view, "#target-environment-no-pool")
    end

    # A run queued before the instance had a machine type has no architecture, and so do
    # the record its build left and a build it runs.
    @tag needs: [:factory, :registry]
    test "a record with no architecture: a last line with no heading, after the architectures' lines, with its image",
         %{conn: conn, scope: scope, path: path} do
      pool_fixture(scope)
      shop = collection(scope)
      record!(scope, shop, built(DateTime.utc_now()))
      view = open(conn, path)

      assert has_element?(view, ~s(#{line("amd64")}-image[title="#{own(scope)}"]))
      refute has_element?(view, line("none"))

      none_image = registry_image(scope.organisation.id, String.duplicate("5d2c", 16))
      record!(scope, shop, built(DateTime.utc_now(), arch: nil, image: none_image))
      view = open(conn, path)

      assert has_element?(view, ~s(#{line("amd64")}-image[title="#{own(scope)}"]))
      assert has_element?(view, ~s(#{line("none")}-image[title="#{none_image}"]))
      refute has_element?(view, "#{line("none")} h3")
      assert has_element?(view, "#target-environment-arches > li:last-child#{line("none")}")

      items =
        view
        |> element("#target-environment-arches")
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("li")

      assert Enum.count(items) == 2
    end

    test "no environment: one line, also for a target no collection of the workspace has",
         %{conn: conn, scope: scope, path: path} do
      pool_fixture(scope)
      view = open(conn, path)

      assert has_element?(
               view,
               "#target-environment-none",
               "This repository has no environment set, so runs use each pool's default image."
             )

      collection(scope, environment_ref: nil)
      view = open(conn, path)
      assert has_element?(view, "#target-environment-none")
      refute has_element?(view, "#target-environment-arches")
      refute has_element?(view, "#target-environment-rebuild")
    end

    @tag needs: [:factory, :registry]
    test "no image yet: runs wait for the build", %{conn: conn, scope: scope, path: path} do
      pool_fixture(scope, name: "linux-pool")
      collection(scope)
      view = open(conn, path)

      assert has_element?(
               view,
               "#{line("amd64")}-held",
               "Runs wait until this repository's environment image is built."
             )

      refute has_element?(view, "#{line("amd64")}-running")
    end

    # A claim gives a run the build only on an instance with a registry.
    @tag needs: [:factory, :registry]
    test "a build running: a run of the target the claim gave the build",
         %{conn: conn, scope: scope, path: path} do
      pool = pool_fixture(scope)
      shop = collection(scope)
      _work_item = target_work_item!(scope, shop)
      _gateway = gateway_for!(scope, pool)
      %{access_key: key} = enrolled_key_fixture(scope, pool)

      {:ok, %{run: claimed}} =
        Apiary.DispatchedRunsFixtures.walked_claim(key, Dispatches.now())

      assert Apiary.Dispatches.DispatchRun.builds?(
               Repo.get!(Apiary.Dispatches.DispatchRun, claimed.id)
             )

      view = open(conn, path)

      assert has_element?(view, "#{line("amd64")}-running", "A build is running.")
    end

    @tag needs: [:factory, :registry]
    test "a build running on arm64: the arm64 line says so, the amd64 line does not",
         %{conn: conn, scope: scope, path: path} do
      arm64!()
      pool = pool_fixture(scope)
      shop = collection(scope)
      %{id: work_item_id} = target_work_item!(scope, shop)

      # A run on an arm64 machine, handed over, given the build as its claim gives it.
      {1, [id]} =
        Repo.update_all(
          from(r in Apiary.Dispatches.DispatchRun,
            where: r.work_item_id == ^work_item_id,
            select: r.id
          ),
          set: [state: :handed_over, machine_spec: spec(arch: "arm64")]
        )

      :ok = give_build!(id, shop, pool)
      view = open(conn, path)

      assert has_element?(view, "#{line("arm64")}-running", "A build is running.")
      refute has_element?(view, "#{line("amd64")}-running")
    end

    @tag needs: [:factory, :registry]
    test "an image stored outside the organisation's place in the registry: the pool's default image, no image or built time",
         %{conn: conn, scope: scope, path: path} do
      pool_fixture(scope, name: "mac-pool")
      shop = collection(scope)
      foreign = "registry.other.example/acme/shop-env@sha256:" <> @digest
      record!(scope, shop, built(DateTime.utc_now(), image: foreign))
      view = open(conn, path)

      assert has_element?(view, "#{line("amd64")}-default", "The pool's default image.")
      refute has_element?(view, "#{line("amd64")}-image")
      refute has_element?(view, "#{line("amd64")}-built")
      refute has_element?(view, "#{line("amd64")}-held")
      refute render(view) =~ "registry.other.example"
    end

    @tag needs: [:factory, :registry]
    test "the image: in mono, its digest shortened, the whole reference its title, when built, from its commit",
         %{conn: conn, scope: scope, path: path} do
      pool_fixture(scope, name: "mac-pool")
      shop = collection(scope)
      at = DateTime.utc_now()
      record!(scope, shop, built(at))
      view = open(conn, path)
      [name, _digest] = String.split(own(scope), "@sha256:")

      assert has_element?(
               view,
               ~s(#{line("amd64")}-image.q-tgt-env-image[title="#{own(scope)}"]),
               name <> "@sha256:3a1b9c2d4e5f…"
             )

      refute text(view, "#{line("amd64")}-image") =~ @digest

      assert has_element?(
               view,
               "#{line("amd64")}-built",
               "built #{ApiaryWeb.Format.datetime(at, year: false)}"
             )

      assert has_element?(
               view,
               "#{line("amd64")}-built time[datetime='#{DateTime.to_iso8601(at)}']"
             )

      assert has_element?(view, "#{line("amd64")}-commit", "from 9c1e4a7")
      refute text(view, "#{line("amd64")}-commit") =~ "9c1e4a7b"
      refute has_element?(view, "#{line("amd64")}-default")
      refute has_element?(view, "#{line("amd64")}-failure")
    end

    # The image is pinned by its digest, which the table's rule holds to the contract's
    # pattern; the commit is any text of 1 to 200 characters.
    @tag needs: [:factory, :registry]
    test "the commit a build reported is written as text", %{conn: conn, scope: scope, path: path} do
      pool_fixture(scope)
      shop = collection(scope)
      record!(scope, shop, built(DateTime.utc_now(), commit: "<i>9c1e4a7</i>"))
      view = open(conn, path)

      assert has_element?(view, "#{line("amd64")}-commit", "from <i>9c1e")
      refute has_element?(view, "#{line("amd64")}-commit i")
    end

    @tag needs: [:factory, :registry]
    test "the commit a build reported is cleaned: a bidirectional override dropped, a control character marked, inside <bdi>",
         %{conn: conn, scope: scope, path: path} do
      pool_fixture(scope)
      shop = collection(scope)
      record!(scope, shop, built(DateTime.utc_now(), commit: "\u202E\a9c1e4a7b2d5f"))
      view = open(conn, path)
      html = view |> element("#{line("amd64")}-commit") |> render()

      refute html =~ "\u202E"
      refute html =~ "\a"
      # The mark is one of the seven characters the line shows.
      assert has_element?(view, "#{line("amd64")}-commit .font-mono > bdi", "\uFFFD9c1e4a")
      assert text(view, "#{line("amd64")}-commit") =~ "from \uFFFD9c1e4a"
      refute text(view, "#{line("amd64")}-commit") =~ "\uFFFD9c1e4a7"
    end

    @tag needs: [:factory, :registry]
    test "the last build's failure, by its cause, and never the reason a starter gave",
         %{conn: conn, scope: scope, path: path} do
      pool_fixture(scope)
      shop = collection(scope)

      record =
        record!(scope, shop, %{
          failure_cause: :released,
          failure_reason: "The job could not pull its base image.",
          failed_at: DateTime.utc_now()
        })

      view = open(conn, path)
      assert has_element?(view, "#{line("amd64")}-failure", "The last build was given back.")
      refute render(view) =~ "could not pull"

      for {cause, words} <- [
            lost: "The last build was lost before it finished.",
            failed: "The last build failed.",
            timed_out: "The last build failed: the run that built it ran out of time."
          ] do
        record
        |> Ecto.Changeset.change(failure_cause: cause, failure_reason: nil)
        |> Repo.update!()

        assert has_element?(open(conn, path), "#{line("amd64")}-failure", words)
      end
    end

    @tag needs: [:factory, :registry]
    test "a failure after the last good image shows beside it",
         %{conn: conn, scope: scope, path: path} do
      pool_fixture(scope)
      shop = collection(scope)
      at = DateTime.add(DateTime.utc_now(), -600, :second)

      record!(
        scope,
        shop,
        built(at, failure_cause: :timed_out, failed_at: DateTime.add(at, 60, :second))
      )

      view = open(conn, path)
      assert has_element?(view, "#{line("amd64")}-image")

      assert has_element?(
               view,
               "#{line("amd64")}-failure",
               "The last build failed: the run that built it ran out of time."
             )
    end

    @tag needs: [:factory, :registry]
    test "two collections of the target: a build of one after the other's failure leaves no failure line; a failure after the build shows",
         %{conn: conn, scope: scope, path: path} do
      pool_fixture(scope)
      first = collection(scope)
      second = collection(scope, external_ref: "SHOP2", environment_ref: "env-2")
      earlier = DateTime.add(DateTime.utc_now(), -600, :second)
      later = DateTime.add(earlier, 300, :second)

      failed =
        record!(scope, first, %{failure_cause: :timed_out, failed_at: earlier})

      image =
        record!(scope, second, built(later, reported_ref: "env-2", built_ref: "env-2"))

      view = open(conn, path)
      assert has_element?(view, "#{line("amd64")}-image")
      refute has_element?(view, "#{line("amd64")}-failure")

      failed |> Ecto.Changeset.change(failed_at: later) |> Repo.update!()
      image |> Ecto.Changeset.change(built_at: earlier) |> Repo.update!()
      view = open(conn, path)
      assert has_element?(view, "#{line("amd64")}-image")

      assert has_element?(
               view,
               "#{line("amd64")}-failure",
               "The last build failed: the run that built it ran out of time."
             )
    end

    @tag needs: [:factory, :registry]
    test "an image of a ref the collection no longer has: runs wait for the new build, and the page shows no image",
         %{conn: conn, scope: scope, path: path} do
      pool_fixture(scope)
      shop = collection(scope, environment_ref: "env-2")
      record!(scope, shop, built(DateTime.utc_now()))
      view = open(conn, path)

      assert text(view, "#{line("amd64")}-held") =~
               "Runs wait until this repository's environment image is built."

      refute has_element?(view, "#{line("amd64")}-image")
      refute has_element?(view, "#{line("amd64")}-built")
      refute has_element?(view, "#{line("amd64")}-commit")
      refute has_element?(view, "#{line("amd64")}-default")
    end

    test "retired: the target names no environment any more",
         %{conn: conn, scope: scope, path: path} do
      pool_fixture(scope)
      shop = collection(scope, environment_ref: nil)

      record!(
        scope,
        shop,
        built(DateTime.utc_now())
      )

      view = open(conn, path)

      assert has_element?(
               view,
               "#{line("amd64")}-retired",
               "Runs use the pool's default image: this repository no longer has an environment set."
             )

      refute has_element?(view, "#{line("amd64")}-image")
      refute has_element?(view, "#target-environment-none")
      refute has_element?(view, "#target-environment-rebuild")
    end

    @tag needs: [:factory, :registry]
    test "built for another target: runs wait until the target is built",
         %{conn: conn, scope: scope, path: path} do
      pool_fixture(scope)
      shop = collection(scope)

      record!(
        scope,
        shop,
        built(DateTime.utc_now(), built_target_system: @system, built_target_path: "acme/old")
      )

      view = open(conn, path)

      assert has_element?(
               view,
               "#{line("amd64")}-held",
               "Runs wait until this repository's environment image is built."
             )

      refute has_element?(view, "#{line("amd64")}-image")
      refute has_element?(view, "#{line("amd64")}-commit")
    end

    # A run is given only an image under its organisation's place in the registry.
    @tag needs: [:factory, :registry]
    test "two collections whose records differ in built target: the image a run of the target starts in, never the newer build for another target",
         %{conn: conn, scope: scope, shop: shop, path: path} do
      pool_fixture(scope)
      first = collection(scope)
      second = collection(scope, external_ref: "SHOP2", environment_ref: "env-2")
      earlier = DateTime.add(DateTime.utc_now(), -600, :second)
      later = DateTime.add(earlier, 300, :second)
      image = registry_image(scope.organisation.id, @digest)

      for_shop = record!(scope, first, built(earlier, image: image))

      record!(
        scope,
        second,
        built(later, image: @other_image, built_target_path: "acme/old")
      )

      assert Environments.image_for("amd64", scope.workspace.id, shop) == image
      view = open(conn, path)
      assert has_element?(view, "#{line("amd64")}-image[title='#{image}']")
      refute has_element?(view, "#{line("amd64")}-held")

      for_shop |> Ecto.Changeset.change(built_target_path: "acme/old") |> Repo.update!()
      assert Environments.image_for("amd64", scope.workspace.id, shop) == nil
      view = open(conn, path)
      refute has_element?(view, "#{line("amd64")}-image")

      assert has_element?(
               view,
               "#{line("amd64")}-held",
               "Runs wait until this repository's environment image is built."
             )
    end

    @tag needs: [:factory, :registry]
    test "a build of an environment_ref its collection no longer has serves no run, even when it is the newest build for the target",
         %{scope: scope, shop: shop} do
      pool_fixture(scope)
      first = collection(scope)
      second = collection(scope, external_ref: "SHOP2", environment_ref: "env-2")
      now = DateTime.utc_now()
      earlier = DateTime.add(now, -600, :second)
      image = registry_image(scope.organisation.id, @digest)

      stale = record!(scope, first, built(now, image: @other_image, built_ref: "env-0"))
      record!(scope, second, built(earlier, built_ref: "env-2", image: image))

      assert Environments.image_for("amd64", scope.workspace.id, shop) == image

      Repo.delete_all(from r in Record, where: r.id != ^stale.id and r.arch == "amd64")
      assert Environments.image_for("amd64", scope.workspace.id, shop) == nil
    end

    @tag needs: [:factory, :registry]
    test "the workspace's policy sets an image: each architecture still shows the prebuilt image",
         %{conn: conn, scope: scope, path: path} do
      arm64!()
      pool_fixture(scope)
      shop_collection = collection(scope)
      record!(scope, shop_collection, built(DateTime.utc_now()))
      {:ok, _rule} = Policy.allow(scope, nil, %{host: "api.example"})
      set_policy_image!(scope)
      view = open(conn, path)

      # No run starts in the image a policy sets.
      assert has_element?(view, "#{line("amd64")}-image")
      assert has_element?(view, "#{line("arm64")}-held")
      refute render(view) =~ "Runs use the image set in this workspace's policy."

      for arch <- ["amd64", "arm64"],
          do: refute(has_element?(view, "#{line(arch)}-policy"))
    end

    test "no card where the reader is not shown the feature", %{
      conn: conn,
      scope: scope,
      path: path
    } do
      pool_fixture(scope)
      collection(scope)
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.HidesNamed)
      :ok = Apiary.EditionStubs.HidesNamed.put([:factory])

      view = open(conn, path)
      assert has_element?(view, "#target-overview")
      refute has_element?(view, "#target-environment")
    end
  end

  describe "Rebuild" do
    @tag needs: [:factory, :registry]
    test "an owner's: the image of each architecture marked stale, so runs wait for a build, with its toast; again, the same toast",
         %{conn: conn, scope: scope, path: path} do
      arm64!()
      pool_fixture(scope)
      shop = collection(scope)

      for arch <- ["amd64", "arm64"],
          do: record!(scope, shop, built(DateTime.utc_now(), arch: arch))

      view = open(conn, path)
      assert has_element?(view, "#{line("amd64")}-image")
      assert has_element?(view, "#{line("arm64")}-image")

      assert has_element?(
               view,
               "#target-environment-h + span + #target-environment-rebuild",
               "Rebuild"
             )

      assert has_element?(view, "#target-environment-rebuild .btn-busy", "Asking")

      # A click on Rebuild opens the dialog and marks nothing, nor does Cancel.
      view |> element("#target-environment-rebuild") |> render_click()
      assert has_element?(view, "#spend-dialog-title", "Rebuild?")
      assert has_element?(view, "#spend-dialog-go", "Rebuild")
      assert has_element?(view, ~s|#spend-dialog[data-return="target-environment-rebuild"]|)

      assert has_element?(
               view,
               "#spend-dialog-line",
               "In #{scope.workspace.name}, the next run on each machine architecture builds the image again first."
             )

      refute has_element?(view, "#spend-dialog-line", "model tokens")
      assert %Record{stale_at: nil} = Environments.fetch(shop.id, "amd64")
      view |> element("#spend-dialog-cancel") |> render_click()
      refute has_element?(view, "#spend-dialog")
      assert has_element?(view, "#{line("amd64")}-image")
      assert %Record{stale_at: nil} = Environments.fetch(shop.id, "amd64")

      view |> element("#target-environment-rebuild") |> render_click()
      view |> form("#spend-dialog-form") |> render_submit()

      assert has_element?(
               view,
               "#flash-info",
               "The next run of acme/shop builds its environment image again."
             )

      for arch <- ["amd64", "arm64"] do
        assert %Record{stale_at: %DateTime{}} = Environments.fetch(shop.id, arch)
        refute has_element?(view, "#{line(arch)}-image")

        assert has_element?(
                 view,
                 "#{line(arch)}-held",
                 "Runs wait until this repository's environment image is built."
               )
      end

      view |> element("#target-environment-rebuild") |> render_click()
      confirm_spend(view)

      assert has_element?(
               view,
               "#flash-info",
               "The next run of acme/shop builds its environment image again."
             )
    end

    # Rebuild's event, as the button sends it: without the feature `registry` the page
    # draws no Rebuild, and the dialog opens all the same.
    test "a URL change closes the dialog and marks nothing", %{
      conn: conn,
      scope: scope,
      path: path
    } do
      pool_fixture(scope)
      shop = collection(scope)
      record!(scope, shop, built(DateTime.utc_now(), image: @other_image))
      view = open(conn, path)

      render_click(view, "rebuild_environment", %{})
      assert has_element?(view, "#spend-dialog-title", "Rebuild?")

      render_patch(view, path <> "?from=search")
      refute has_element?(view, "#spend-dialog")
      render_hook(view, "spend_confirm", %{})
      refute has_element?(view, "#flash-info")
      assert %Record{stale_at: nil} = Environments.fetch(shop.id, "amd64")
    end

    @tag needs: [:factory, :registry]
    test "a member's, as every member may", %{scope: scope, path: path} do
      pool_fixture(scope)
      shop = collection(scope)
      record!(scope, shop, built(DateTime.utc_now()))
      %{user: member} = member_fixture(scope, :member)
      view = open(log_in_user(build_conn(), member), path)

      view |> element("#target-environment-rebuild") |> render_click()
      confirm_spend(view)

      assert has_element?(
               view,
               "#flash-info",
               "The next run of acme/shop builds its environment image again."
             )

      assert %Record{stale_at: %DateTime{}} = Environments.fetch(shop.id, "amd64")
      assert has_element?(view, "#{line("amd64")}-held")
    end

    test "a member who may not ask for a build sees no button; sent anyway, nothing is marked",
         %{scope: scope, path: path} do
      pool_fixture(scope)
      shop = collection(scope)
      record!(scope, shop, built(DateTime.utc_now(), image: @other_image))
      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.NoRebuild)
      %{user: member} = member_fixture(scope, :member)
      view = open(log_in_user(build_conn(), member), path)

      assert has_element?(view, "#target-environment")
      refute has_element?(view, "#target-environment-rebuild")

      render_click(view, "rebuild_environment", %{})
      confirm_spend(view)
      refute has_element?(view, "#flash-info")
      assert %Record{stale_at: nil} = Environments.fetch(shop.id, "amd64")
    end

    test "no button where the target's collection is not assigned to the workspace",
         %{conn: conn, scope: scope, path: path} do
      pool_fixture(scope)
      other = workspace_fixture(scope.organisation)
      collection(scope, workspace_id: other.id)
      view = open(conn, path)

      assert has_element?(view, "#target-environment-none")
      refute has_element?(view, "#target-environment-rebuild")
    end

    @tag needs: [:factory, :registry]
    test "Activity says it, about the target, and offers it in its filter",
         %{conn: conn, scope: scope, path: path} do
      pool_fixture(scope)
      shop = collection(scope)
      record!(scope, shop, built(DateTime.utc_now()))
      view = open(conn, path)
      view |> element("#target-environment-rebuild") |> render_click()
      confirm_spend(view)

      {:ok, activity, _html} = live(conn, "/#{scope.organisation.slug}/audit-log")
      render_async(activity)
      html = render(activity)

      assert html =~ "Asked for a build of its environment"
      assert html =~ "acme/shop"
      assert html =~ "Builds asked for"

      assert [%{"count" => 1}] =
               Repo.all(
                 from e in Apiary.Audit.Entry,
                   where: e.action == "target.rebuild_environment",
                   select: e.details
               )
    end
  end
end
