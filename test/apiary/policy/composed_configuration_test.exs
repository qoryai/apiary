defmodule Apiary.Policy.ComposedConfigurationTest do
  # The run configurations composed for a run: the bytes, what each kind of run is given,
  # the rows kept and read by digest, and the badges and lookups that read a composed
  # digest as the configuration it was composed from.
  use Apiary.DataCase, async: true

  import Ecto.Query, only: [from: 2]

  @moduletag needs: :security

  import Apiary.ContractFixtures, only: [contract_key_fixture: 1]
  import Apiary.OrganisationsFixtures
  import Apiary.RunEventsFixtures, only: [run_fixture: 2]

  alias Apiary.Policy
  alias Apiary.Policy.{ComposedConfiguration, Render, RunConfiguration, Schema, Serving}
  alias Apiary.Runs.{Batch, RunCredential, RunCredentials, RunSecrets}
  alias ApiaryWeb.ConnectionLive.Rules

  @image "registry.example.com/acme/shop-env@sha256:" <> String.duplicate("3b9d", 16)
  @other "registry.example.com/acme/shop-env@sha256:" <> String.duplicate("7e0a", 16)
  @policy ~s({"version":1,"egress":{"mode":"enforce","allow":["api.example"]}})
  @document ~s({"version":1,"security_policy":#{@policy}})
  @naming ~s({"version":1,"security_policy":{"version":1,"egress":{"mode":"observe","allow":["api.example"]},"image":"with-docker"}})

  setup do
    %{scope: scope} = sign_up_fixture()
    {:ok, _rule} = Policy.allow(scope, nil, %{host: "api.example"})
    {:ok, configuration} = Policy.current_configuration(scope, nil)
    %{scope: scope, configuration: configuration}
  end

  # A version of the baseline written as it is, past the policy's rendering: what a policy
  # that names an image is stored as.
  defp stored!(scope, document) do
    {:ok, current} = Policy.current_configuration(scope, nil)

    Repo.insert!(%RunConfiguration{
      organisation_id: scope.organisation.id,
      workspace_id: scope.workspace.id,
      version: current.version + 1,
      document: document,
      digest: Render.digest(document),
      rendered_at: DateTime.utc_now()
    })
  end

  defp serve(scope, configuration, image),
    do:
      ComposedConfiguration.serve(
        scope.organisation.id,
        scope.workspace.id,
        configuration,
        image,
        false
      )

  describe "the bytes" do
    test "put the image beside the security_policy, which stays as it was, byte for byte" do
      composed = ComposedConfiguration.compose(@document, @image)

      assert composed ==
               ~s({"version":1,"image":"#{@image}","security_policy":#{@policy}})

      assert Schema.validate(composed) == :ok
      refute Map.has_key?(Jason.decode!(composed)["security_policy"], "image")
    end

    test "with no document are the version and the image alone" do
      assert ComposedConfiguration.compose(nil, @image) ==
               ~s({"version":1,"image":"#{@image}"})

      assert Schema.validate(ComposedConfiguration.compose(nil, @image)) == :ok
    end

    test "without the policy's image leave out that image and nothing else" do
      assert ComposedConfiguration.without_image(@naming) ==
               ~s({"version":1,"security_policy":{"version":1,"egress":{"mode":"observe","allow":["api.example"]}}})
    end

    test "are the same for the same document and image, so is their digest" do
      assert ComposedConfiguration.compose(@document, @image) ==
               ComposedConfiguration.compose(@document, @image)

      assert ComposedConfiguration.digest(@document, @image, false) ==
               Render.digest(ComposedConfiguration.compose(@document, @image))

      refute ComposedConfiguration.digest(@document, @image, false) ==
               ComposedConfiguration.digest(@document, @other, false)
    end
  end

  describe "what a run is given" do
    test "is the document as it is without an image, and composed with one" do
      assert ComposedConfiguration.shape(@document, nil, false) == :as_is
      assert ComposedConfiguration.shape(@document, nil, true) == :as_is
      assert ComposedConfiguration.shape(nil, nil, false) == :as_is
      assert ComposedConfiguration.digest(@document, nil, false) == nil

      assert ComposedConfiguration.shape(@document, @image, false) ==
               {:composed, ComposedConfiguration.compose(@document, @image), @image}

      assert ComposedConfiguration.shape(nil, @image, false) ==
               {:composed, ComposedConfiguration.compose(nil, @image), @image}
    end

    test "under a policy that sets an image is the policy without it, beside the run's image" do
      without = ComposedConfiguration.without_image(@naming)

      # Before the attach and after it, for a run that builds its environment image and
      # any other run: no run starts in the image a policy sets.
      for builds? <- [false, true], fixed? <- [false, true] do
        assert ComposedConfiguration.shape(@naming, nil, builds?, fixed?) ==
                 {:composed, without, nil}

        assert ComposedConfiguration.shape(@naming, @image, builds?, fixed?) ==
                 {:composed, ComposedConfiguration.compose(without, @image), @image}
      end

      assert ComposedConfiguration.digest(@naming, @image, false, true) ==
               Render.digest(ComposedConfiguration.compose(without, @image))

      for image <- [nil, @image, :none],
          {:composed, bytes, _image} <- [ComposedConfiguration.shape(@naming, image, false)] do
        refute Map.has_key?(Jason.decode!(bytes)["security_policy"], "image")
      end

      # A policy that names no image is composed as at the attach.
      assert ComposedConfiguration.shape(@document, @image, false, true) ==
               ComposedConfiguration.shape(@document, @image, false)
    end

    test "that started in no image is given the policy without the image it comes to name" do
      assert ComposedConfiguration.shape(@naming, :none, false, true) ==
               {:composed, ComposedConfiguration.without_image(@naming), nil}

      assert ComposedConfiguration.shape(@document, :none, false, true) == :as_is
      assert ComposedConfiguration.shape(nil, :none, false, true) == :as_is
    end

    test "is read from what the run started in" do
      run = %Apiary.Runs.Run{}
      assert ComposedConfiguration.started(nil) == nil
      assert ComposedConfiguration.started(run) == nil
      assert ComposedConfiguration.started(%{run | configured_image: @image}) == @image

      assert ComposedConfiguration.started(%{
               run
               | started_image_from: "top_level",
                 started_image: @image,
                 configured_image: @image
             }) == @image

      # A run that started in its policy's image, as a run could before, is read as one
      # whose start was not kept: it was given no image at the top level.
      assert ComposedConfiguration.started(%{
               run
               | started_image_from: "policy",
                 started_image: "with-docker"
             }) == nil

      assert ComposedConfiguration.started(%{run | started_image_from: "none"}) == :none
    end
  end

  describe "the rows" do
    test "are one per document of a workspace, written once and read after", ctx do
      assert serve(ctx.scope, ctx.configuration, nil) == :as_is

      assert {:ok, %ComposedConfiguration{} = first} =
               serve(ctx.scope, ctx.configuration, @image)

      assert first.document == ComposedConfiguration.compose(ctx.configuration.document, @image)
      assert first.digest == Render.digest(first.document)
      assert first.run_configuration_id == ctx.configuration.id
      assert first.image == @image

      assert {:ok, again} = serve(ctx.scope, ctx.configuration, fn -> @image end)
      assert again.id == first.id

      assert {:ok, other} = serve(ctx.scope, ctx.configuration, @other)
      refute other.id == first.id

      assert {:ok, none} = serve(ctx.scope, nil, @image)
      assert none.run_configuration_id == nil
      assert none.document == ~s({"version":1,"image":"#{@image}"})

      assert Repo.aggregate(
               from(c in ComposedConfiguration, where: c.workspace_id == ^ctx.scope.workspace.id),
               :count
             ) == 3

      assert ComposedConfiguration.fetch(ctx.scope.workspace.id, first.digest).id == first.id
    end

    test "of a run under a policy that sets an image keep no image", ctx do
      naming = stored!(ctx.scope, @naming)

      assert {:ok, row} = serve(ctx.scope, naming, nil)
      assert row.image == nil
      assert row.run_configuration_id == naming.id
      assert row.document == ComposedConfiguration.without_image(@naming)
    end

    test "of another organisation are not reachable", ctx do
      {:ok, mine} = serve(ctx.scope, nil, @image)

      %{scope: other} = sign_up_fixture()
      assert ComposedConfiguration.fetch(other.workspace.id, mine.digest) == nil
      assert ComposedConfiguration.policy_digests(other.workspace.id, [mine.digest]) == %{}

      # The same bytes in the other workspace are another row, of that workspace.
      {:ok, theirs} = serve(other, nil, @image)
      assert theirs.digest == mine.digest
      refute theirs.id == mine.id
      assert theirs.workspace_id == other.workspace.id
    end

    test "go with their run configuration", ctx do
      naming = stored!(ctx.scope, @naming)
      {:ok, row} = serve(ctx.scope, naming, nil)

      Repo.delete!(naming)
      assert ComposedConfiguration.fetch(ctx.scope.workspace.id, row.digest) == nil
    end
  end

  # P2: `p1` with an image added to its security_policy, nothing else changed: leaving the
  # image out of P2 gives P1's bytes.
  defp image_only!(scope, p1) do
    %Jason.OrderedObject{values: members} =
      Jason.decode!(p1.document, objects: :ordered_objects)

    members =
      Enum.map(members, fn
        {"security_policy", %Jason.OrderedObject{values: values}} ->
          {"security_policy", Jason.OrderedObject.new(values ++ [{"image", "with-docker"}])}

        member ->
          member
      end)

    stored!(scope, Jason.encode!(Jason.OrderedObject.new(members), escape: :json))
  end

  describe "a policy that comes to name an image and nothing else" do
    test "reloads a run given an image under a row of the new version, behind nothing", ctx do
      p1 = ctx.configuration
      {:ok, attached} = serve(ctx.scope, p1, @image)

      p2 = image_only!(ctx.scope, p1)
      assert ComposedConfiguration.without_image(p2.document) == p1.document

      {:ok, reloaded} =
        ComposedConfiguration.serve(
          ctx.scope.organisation.id,
          ctx.scope.workspace.id,
          p2,
          @image,
          false,
          true
        )

      # The same bytes, kept twice: each row names the version it was composed from.
      assert reloaded.digest == attached.digest
      refute reloaded.id == attached.id
      assert reloaded.run_configuration_id == p2.id
      assert Repo.reload!(attached).run_configuration_id == p1.id

      run =
        run_fixture(ctx.scope, %{
          configured_image: @image,
          reported_run_configuration_digest: reloaded.digest,
          run_configuration_digest: reloaded.digest
        })

      assert Policy.digests(ctx.scope, run) == %{
               in_force: p2.digest,
               reported: p2.digest,
               applied: p2.digest,
               drift: false
             }

      assert Policy.answered_digest(ctx.scope, run) == reloaded.digest
      assert %{n: 3} = Rules.version(ctx.scope, nil, reloaded.digest)
    end

    test "never takes a stored version's digest for a run's document of the same bytes",
         ctx do
      p1 = ctx.configuration
      p2 = image_only!(ctx.scope, p1)

      # A run under P2 is given P2 without its image: P1's bytes, kept as composed from
      # P2.
      {:ok, given} = serve(ctx.scope, p2, nil)
      assert given.digest == p1.digest
      assert given.run_configuration_id == p2.id

      # A run a node registered itself that reports P1's bytes is behind nothing: P2
      # without its image is those bytes.
      run =
        run_fixture(ctx.scope, %{
          reported_run_configuration_digest: p1.digest,
          run_configuration_digest: p1.digest
        })

      assert %{in_force: in_force, drift: false} = Policy.digests(ctx.scope, run)
      assert in_force == p2.digest

      # P1's digest still reads as P1's version, never as P2's.
      assert Policy.policy_digest(ctx.scope, p1.digest) == p1.digest
      assert %{n: 2} = Rules.version(ctx.scope, nil, p1.digest)

      # A run the events endpoint does not know, reporting P1's bytes, is told the digest
      # it would be answered: P2 without its image, under P1's digest.
      %{access_key: key} = contract_key_fixture(ctx.scope)
      batch = %Batch{subject: Ecto.UUID.generate(), events: []}
      assert Serving.digest_for(key, nil, batch, p1.digest) == p1.digest
    end
  end

  describe "a composed digest" do
    test "maps back to the configuration it was composed from, or to no policy", ctx do
      {:ok, composed} = serve(ctx.scope, ctx.configuration, @image)
      {:ok, none} = serve(ctx.scope, nil, @image)
      unknown = "sha256=" <> String.duplicate("0", 64)
      no_policy = Render.digest(Render.no_policy_document())

      assert ComposedConfiguration.policy_digests(ctx.scope.workspace.id, [
               composed.digest,
               none.digest,
               unknown,
               nil
             ]) == %{composed.digest => ctx.configuration.digest, none.digest => no_policy}

      assert Policy.policy_digest(ctx.scope, composed.digest) == ctx.configuration.digest
      assert Policy.policy_digest(ctx.scope, unknown) == unknown
      assert Policy.policy_digest(ctx.scope, nil) == nil
    end

    test "is no drift while its policy is in force, and drift once the policy changes", ctx do
      {:ok, composed} = serve(ctx.scope, ctx.configuration, @image)

      run =
        run_fixture(ctx.scope, %{
          configured_image: @image,
          reported_run_configuration_digest: composed.digest,
          run_configuration_digest: composed.digest
        })

      assert Policy.digests(ctx.scope, run) == %{
               in_force: ctx.configuration.digest,
               reported: ctx.configuration.digest,
               applied: ctx.configuration.digest,
               drift: false
             }

      assert %{n: 2, digest: digest} = Rules.version(ctx.scope, nil, composed.digest)
      assert digest == ctx.configuration.digest

      {:ok, _rule} = Policy.allow(ctx.scope, nil, %{host: "cdn.example"})
      {:ok, newer} = Policy.current_configuration(ctx.scope, nil)

      assert %{in_force: in_force, reported: reported, drift: true} =
               Policy.digests(ctx.scope, run)

      assert in_force == newer.digest
      assert reported == ctx.configuration.digest
    end

    test "is in force for the events endpoint only for a run it would be answered to", ctx do
      {:ok, composed} = serve(ctx.scope, ctx.configuration, @image)
      %{access_key: key} = contract_key_fixture(ctx.scope)
      batch = %Batch{subject: Ecto.UUID.generate(), events: []}

      # A run given the image whose target is not known yet is answered the digest it
      # reported, while that is what its reload would give.
      run = run_fixture(ctx.scope, %{configured_image: @image})
      assert Serving.digest_for(key, run, batch, composed.digest) == composed.digest

      # A run the endpoint does not know is given no image: the composed digest is no
      # answer of its, and it is told the baseline's.
      assert Serving.digest_for(key, nil, batch, composed.digest) == ctx.configuration.digest

      {:ok, _rule} = Policy.allow(ctx.scope, nil, %{host: "cdn.example"})
      {:ok, newer} = Policy.current_configuration(ctx.scope, nil)

      assert Serving.digest_for(key, run, batch, composed.digest) ==
               ComposedConfiguration.digest(newer.document, @image, false)
    end
  end

  # The run configuration a reload gives the gateway of a sealed run, without the members
  # the answer adds around it, and its digest.
  defp fetched(ctx) do
    {key, _seed} = ctx.secrets_key

    {:ok, %{settings: settings, digest: digest}} =
      Apiary.Runs.Registration.fetch(
        key,
        ctx.run.node_run_id,
        Apiary.ContractFixtures.instance_id()
      )

    document =
      settings
      |> Jason.decode!(objects: :ordered_objects)
      |> Map.get(:values)
      |> Enum.reject(fn {name, _value} -> name in ["labels", "about"] end)
      |> Jason.OrderedObject.new()
      |> Jason.encode!(escape: :json)

    %{document: document, digest: digest}
  end

  # For `before_claim` of a sealed run: stores a workspace's secret for each
  # `{name, source}`, with those hosts, or none for nil, its value a text with the name.
  defp marked!(scope, sources) do
    fn _provider ->
      for {name, source} <- sources do
        attrs = %{name: name, value: "token-of-" <> name}
        attrs = if source, do: Map.put(attrs, :package_source, source), else: attrs
        {:ok, _secret} = Apiary.Secrets.create_secret(scope, attrs)
      end
    end
  end

  describe "a run with a work credential entry" do
    @describetag needs: :factory

    @apply [
      %{
        "hosts" => ["git.example.com"],
        "scheme" => "basic",
        "username" => "token-user",
        "paths" => ["/{target.path}.git/*", "/{target.path}/*"]
      },
      %{"hosts" => ["api.git.example.com"], "scheme" => "bearer"}
    ]

    # A sealed run (`Apiary.SealedRunsFixtures.sealed_run_fixture/1`) of a workspace in
    # `mode`, whose ticket's adapter declares `@apply` and whose ticket's collection can
    # change its target, with the work entry its claim would record
    # (`Apiary.Runs.RunCredentials.form_work/4`) and, for the level `:write`, its push entry
    # (`push_from/3`), and the document its reload gives.
    defp work_run!(scope, mode, level \\ nil, fixture_opts \\ []) do
      {:ok, _mode} = Policy.set_mode(scope, mode)
      ctx = Apiary.SealedRunsFixtures.sealed_run_fixture(scope, fixture_opts)
      dispatch_run = Repo.get!(Apiary.Dispatches.DispatchRun, ctx.run.dispatch_run_id)

      work_item =
        Apiary.Stages.at_row(Repo.get!(Apiary.WorkItems.WorkItem, dispatch_run.work_item_id))

      {1, _rows} =
        Repo.update_all(
          from(n in Apiary.Nodes.Node, where: n.id == ^work_item.adapter_id),
          set: [source_apply: @apply]
        )

      Apiary.WorkItemsFixtures.target_candidate!(work_item)

      {:ok, entry} =
        RunCredentials.form_work(
          dispatch_run,
          work_item,
          %{system: work_item.target_system, path: work_item.target_path},
          level
        )

      RunCredentials.insert!(entry, ctx.run)

      if push =
           RunCredentials.push_from(entry, level, ["refs/heads/qory/" <> work_item.place_name]),
         do: RunCredentials.insert!(push, ctx.run)

      ctx |> Map.merge(fetched(ctx)) |> Map.put(:work_item, work_item)
    end

    test "is given work-1 last in credentials, and its hosts in allow_first and allow under enforce",
         ctx do
      %{document: document} = work = work_run!(ctx.scope, "enforce")
      decoded = Jason.decode!(document)

      assert List.last(decoded["credentials"]) == %{
               "name" => "work-1",
               "purpose" => "work",
               "apply" => [
                 %{
                   "hosts" => ["git.example.com"],
                   "scheme" => "basic",
                   "username" => "token-user",
                   "paths" => ["/acme/shop.git/*", "/acme/shop/*"]
                 },
                 %{"hosts" => ["api.git.example.com"], "scheme" => "bearer"}
               ]
             }

      # The model key comes first, and the registry credential, where the feature is on,
      # before the work entry.
      assert hd(decoded["credentials"])["name"] == "#{work.provider.public_id}-1"
      refute document =~ ~s("token")

      {"credentials", entries} =
        document
        |> Jason.decode!(objects: :ordered_objects)
        |> Map.get(:values)
        |> List.keyfind("credentials", 0)

      assert Enum.map(List.last(entries).values, &elem(&1, 0)) == ~w(name purpose apply)

      egress = decoded["security_policy"]["egress"]
      assert egress["mode"] == "enforce"
      assert "git.example.com" in egress["allow_first"]
      assert "api.git.example.com" in egress["allow_first"]
      assert egress["allow_first"] == Enum.sort(egress["allow_first"])
      assert "git.example.com" in egress["allow"]
      assert "api.git.example.com" in egress["allow"]

      assert Schema.validate(document) == :ok
      assert Apiary.ForagerSchemas.validate("run-configuration.schema.json", document) == :ok
      assert work.digest == Render.digest(document)
    end

    # The registry credential is in the run's credentials only where `registry` is on.
    @tag needs: [:factory, :registry]
    test "a write run is given push-1 after work-1, with the branch and the same hosts", ctx do
      %{document: document, work_item: work_item} = work_run!(ctx.scope, "enforce", :write)
      decoded = Jason.decode!(document)
      branch = "refs/heads/qory/" <> work_item.place_name

      # The model key and the registry credential come first.
      assert [model, %{"name" => "registry"}, work, push] = decoded["credentials"]
      assert model["name"] =~ ~r/-1\z/
      assert %{"name" => "work-1", "purpose" => "work"} = work
      refute inspect(work) =~ "push_ref"

      assert push == %{
               "name" => "push-1",
               "purpose" => "push",
               "apply" => [
                 %{
                   "hosts" => ["git.example.com"],
                   "scheme" => "basic",
                   "username" => "token-user",
                   "paths" => ["/acme/shop.git/*", "/acme/shop/*"],
                   "push_refs" => [branch]
                 },
                 %{
                   "hosts" => ["api.git.example.com"],
                   "scheme" => "bearer",
                   "push_refs" => [branch]
                 }
               ]
             }

      {"credentials", entries} =
        document
        |> Jason.decode!(objects: :ordered_objects)
        |> Map.get(:values)
        |> List.keyfind("credentials", 0)

      assert Enum.map(List.last(entries).values, &elem(&1, 0)) == ~w(name purpose apply)

      # The hosts are the same for both entries, each once.
      egress = decoded["security_policy"]["egress"]
      assert egress["allow"] == Enum.uniq(egress["allow"])
      assert egress["allow_first"] == Enum.uniq(egress["allow_first"])
      assert "git.example.com" in egress["allow"]
      assert "api.git.example.com" in egress["allow_first"]

      assert Schema.validate(document) == :ok
      assert Apiary.ForagerSchemas.validate("run-configuration.schema.json", document) == :ok
    end

    # The registry credential is in the run's credentials only where `registry` is on.
    @tag needs: [:factory, :registry]
    test "a write run with 6 model keys has 9 credentials, and its documents are composed",
         ctx do
      keys = for n <- 1..6, do: %{value_id: "k#{n}", value: "sk-ant-fixture-key-#{n}-0123456789"}
      %{document: document, run: run} = work_run!(ctx.scope, "enforce", :write, keys: keys)

      names = for entry <- Jason.decode!(document)["credentials"], do: entry["name"]
      assert length(names) == 9
      assert Enum.take(names, -3) == ["registry", "work-1", "push-1"]
      assert length(Enum.uniq(names)) == 9
      assert %{name: "push-1"} = RunCredentials.push(run)
    end

    for level <- [nil, :read, :write_no_push] do
      test "a run with the level #{inspect(level)} has no push entry", ctx do
        %{document: document, run: run} = work_run!(ctx.scope, "enforce", unquote(level))
        names = for entry <- Jason.decode!(document)["credentials"], do: entry["name"]
        assert List.last(names) == "work-1"
        refute "push-1" in names
        refute document =~ "push_ref"
        assert RunCredentials.push(run) == nil
      end
    end

    test "a run's harness entries come after push-1, with their hosts in no egress list",
         ctx do
      work = work_run!(ctx.scope, "enforce", :write)
      run = work.run

      [work_row] =
        Repo.all(from c in RunCredential, where: c.run_id == ^run.id and c.purpose == :work)

      connection = Repo.get!(Apiary.Adapters.Connection, work_row.connection_id)

      grant =
        Apiary.HarnessReadsFixtures.live_grant_fixture(
          connection.organisation_id,
          %{id: connection.adapter_id},
          connection,
          "G_harness"
        )

      harness = [
        %{
          "hosts" => ["code.example.org"],
          "scheme" => "basic",
          "username" => "x-access",
          "paths" => ["/acme/harness.git/*"]
        }
      ]

      for {name, apply} <- [
            {"harness-1", harness},
            {"harness-2", [%{"hosts" => ["tools.example.org"], "scheme" => "bearer"}]}
          ] do
        Repo.insert!(%{
          Ecto.put_meta(work_row, state: :built)
          | id: nil,
            name: name,
            purpose: :harness,
            access: :read,
            connection_id: nil,
            grant_id: grant.id,
            resources: [%{"resource_ref" => "R_" <> name, "sources" => []}],
            apply: apply,
            placeholders: nil
        })
      end

      {key, _seed} = work.secrets_key

      {:ok, %{settings: settings}} =
        Apiary.Runs.Registration.fetch(
          key,
          run.node_run_id,
          Apiary.ContractFixtures.instance_id()
        )

      decoded = Jason.decode!(settings)
      names = for entry <- decoded["credentials"], do: entry["name"]
      assert Enum.take(names, -4) == ["work-1", "push-1", "harness-1", "harness-2"]

      assert List.last(decoded["credentials"]) == %{
               "name" => "harness-2",
               "purpose" => "harness",
               "apply" => [%{"hosts" => ["tools.example.org"], "scheme" => "bearer"}]
             }

      assert Enum.at(decoded["credentials"], -2)["apply"] == harness

      egress = decoded["security_policy"]["egress"]

      for host <- ["code.example.org", "tools.example.org"] do
        refute host in egress["allow_first"]
        refute host in egress["allow"]
      end

      assert Apiary.ForagerSchemas.validate("run-configuration.schema.json", settings) == :ok

      assert [%{name: "harness-1", hosts: ["code.example.org"]}, %{name: "harness-2"}] =
               RunCredentials.harness(run)

      assert RunCredentials.harness(nil) == []
    end

    test "under observe has its hosts in allow_first alone", ctx do
      %{document: document} = work_run!(ctx.scope, "observe")
      egress = Jason.decode!(document)["security_policy"]["egress"]

      assert egress["mode"] == "observe"
      assert "git.example.com" in egress["allow_first"]
      assert "api.git.example.com" in egress["allow_first"]
      refute "git.example.com" in egress["allow"]
      refute "api.git.example.com" in egress["allow"]
      assert Apiary.ForagerSchemas.validate("run-configuration.schema.json", document) == :ok
    end

    test "is read back by RunCredentials.work/1 with its hosts, and a run with none has nil",
         ctx do
      %{run: run} = work_run!(ctx.scope, "enforce")
      assert %{name: "work-1", hosts: hosts} = RunCredentials.work(run)
      assert hosts == ["git.example.com", "api.git.example.com"]
      assert RunCredentials.work(%{id: Ecto.UUID.generate()}) == nil
      assert RunCredentials.work(nil) == nil
      assert RunCredentials.push(%{id: Ecto.UUID.generate()}) == nil
      assert RunCredentials.push(nil) == nil
    end

    test "a secrets request may leave work-1 out, and one that names it is refused", ctx do
      work = work_run!(ctx.scope, "enforce")
      {key, _seed} = work.secrets_key
      now = ApiaryWeb.Contract.SignedRequest.now()

      answer =
        &Apiary.Runs.SecretsRequest.answer(key, &1, Apiary.ContractFixtures.instance_id(), now)

      request = &Apiary.SealedRunsFixtures.secrets_request(work.run, work.digest, &1, now)
      model = "#{work.provider.public_id}-1"

      assert answer.(request.(["work-1"])) == {:error, :credential_unavailable}
      assert answer.(request.([model, "work-1"])) == {:error, :credential_unavailable}
      assert answer.(request.(["work-0"])) == {:error, :credentials_differ}
      assert {:ok, _sealed} = answer.(request.([model]))
    end
  end

  describe "the stack hosts" do
    defp pin(git), do: %{"git" => git, "ref" => "main", "at" => String.duplicate("a1", 20)}

    test "are the host of one source" do
      assert ComposedConfiguration.stack_hosts([pin("https://git.example/acme/stack")]) ==
               ["git.example"]
    end

    test "list a host once for several sources on it, in the order of the pins" do
      pins = [
        pin("https://git.example/acme/base"),
        pin("https://code.example.org/acme/tools"),
        pin("https://git.example/acme/modules")
      ]

      assert ComposedConfiguration.stack_hosts(pins) == ["git.example", "code.example.org"]
    end

    test "leave out the user information, the port, the path and the case" do
      pins = [pin("https://token-user:secret@Code.Example.ORG:8443/acme/stack.git")]
      assert ComposedConfiguration.stack_hosts(pins) == ["code.example.org"]
    end

    test "leave out a source with no network host, and a host no entry takes" do
      pins = [
        pin("file:///srv/stacks/base"),
        pin("/srv/stacks/base"),
        pin("stacks/base"),
        pin("https://[2001:db8::1]/acme/stack"),
        %{"ref" => "main"}
      ]

      assert ComposedConfiguration.stack_hosts(pins) == []

      assert ComposedConfiguration.stack_hosts([pin("https://192.0.2.10/acme/stack")]) ==
               ["192.0.2.10"]
    end

    test "are none for no source" do
      assert ComposedConfiguration.stack_hosts([]) == []
      assert ComposedConfiguration.stack_hosts(nil) == []
    end
  end

  describe "a run that receives stored secrets" do
    @describetag needs: [:factory, :secrets]

    @npm %{
      hosts: ["npm.example.com", "npm-cdn.example.com"],
      paths: ["/npm/*", "/tarballs/*"],
      scheme: "bearer",
      reads_only: true
    }
    @pypi %{
      hosts: ["pypi.example.com"],
      paths: ["/simple/*"],
      scheme: "basic",
      username: "reader"
    }

    defp package_run!(scope, mode, sources) do
      {:ok, _mode} = Policy.set_mode(scope, mode)

      ctx =
        Apiary.SealedRunsFixtures.sealed_run_fixture(scope, before_claim: marked!(scope, sources))

      Map.merge(ctx, fetched(ctx))
    end

    test "is given secret-N last in credentials, by the secrets' names, with its placeholder and steps read for reads only",
         ctx do
      %{document: document, run: run} =
        package_run!(ctx.scope, "enforce", [{"PYPI_TOKEN", @pypi}, {"npm_token", @npm}])

      decoded = Jason.decode!(document)

      # The secrets in the order of their names, whatever their case; no entry has a
      # `purpose`, so each is a work credential of the contract.
      assert Enum.take(decoded["credentials"], -2) == [
               %{
                 "name" => "secret-1",
                 "steps" => "read",
                 "placeholders" => ["npm_token"],
                 "apply" => [
                   %{
                     "hosts" => ["npm.example.com", "npm-cdn.example.com"],
                     "scheme" => "bearer",
                     "paths" => ["/npm/*", "/tarballs/*"]
                   }
                 ]
               },
               %{
                 "name" => "secret-2",
                 "placeholders" => ["PYPI_TOKEN"],
                 "apply" => [
                   %{
                     "hosts" => ["pypi.example.com"],
                     "scheme" => "basic",
                     "username" => "reader",
                     "paths" => ["/simple/*"]
                   }
                 ]
               }
             ]

      {"credentials", entries} =
        document
        |> Jason.decode!(objects: :ordered_objects)
        |> Map.get(:values)
        |> List.keyfind("credentials", 0)

      assert Enum.map(Enum.at(entries, -2).values, &elem(&1, 0)) ==
               ~w(name apply placeholders steps)

      assert Enum.map(List.last(entries).values, &elem(&1, 0)) == ~w(name apply placeholders)

      # No value is in the document, and no secret without hosts is listed.
      refute document =~ "token-of-"
      refute Map.has_key?(decoded, "session_secrets")

      egress = decoded["security_policy"]["egress"]
      assert egress["mode"] == "enforce"

      for host <- ~w(npm.example.com npm-cdn.example.com pypi.example.com) do
        assert host in egress["allow_first"]
        assert host in egress["allow"]
      end

      assert egress["allow_first"] == Enum.uniq(egress["allow_first"])
      assert Schema.validate(document) == :ok
      assert Apiary.ForagerSchemas.validate("run-configuration.schema.json", document) == :ok

      # The rows the claim stored: the secret and the fingerprint of its value, no value.
      rows = RunSecrets.rows(run)

      assert [%{name: "secret-1", row: one}, %{name: "secret-2", hosts: ["pypi.example.com"]}] =
               RunSecrets.entries(rows)

      assert %RunSecrets{position: 1, kind: :credential, placeholder: "npm_token", steps: "read"} =
               one

      assert byte_size(one.fingerprint) == 32
      {:ok, secrets} = Apiary.Secrets.list_secrets(ctx.scope)
      assert one.secret_id == Enum.find(secrets, &(&1.name == "npm_token")).id
      refute inspect(rows, limit: :infinity, printable_limit: :infinity) =~ "token-of-"
      assert RunSecrets.rows(%{id: Ecto.UUID.generate()}) == []
      assert RunSecrets.rows(nil) == []
      assert RunSecrets.entries([]) == []
    end

    test "is given a secret without hosts in session_secrets, and one with hosts and no paths for every path",
         ctx do
      %{document: document, run: run} =
        package_run!(ctx.scope, "enforce", [
          {"SIGNING_KEY", nil},
          {"DATABASE_PASSWORD", nil},
          {"NPM_TOKEN", %{hosts: ["npm.example.com"], scheme: "bearer"}}
        ])

      decoded = Jason.decode!(document, objects: :ordered_objects)
      names = Enum.map(decoded.values, &elem(&1, 0))

      # After the model key's name, in the schema's order.
      assert Enum.drop_while(names, &(&1 != "credentials")) ==
               ~w(credentials default_model_provider_credential_name session_secrets)

      plain = Jason.decode!(document)
      assert plain["session_secrets"] == ["DATABASE_PASSWORD", "SIGNING_KEY"]

      assert List.last(plain["credentials"]) == %{
               "name" => "secret-1",
               "placeholders" => ["NPM_TOKEN"],
               "apply" => [%{"hosts" => ["npm.example.com"], "scheme" => "bearer"}]
             }

      refute document =~ "token-of-"
      assert Schema.validate(document) == :ok
      assert Apiary.ForagerSchemas.validate("run-configuration.schema.json", document) == :ok

      # The rows: the secret with hosts first, then those without, by name.
      assert [
               %RunSecrets{position: 1, kind: :credential, name: "secret-1", steps: nil},
               %RunSecrets{
                 position: 2,
                 kind: :session,
                 name: "DATABASE_PASSWORD",
                 apply: nil,
                 placeholder: nil
               },
               %RunSecrets{position: 3, kind: :session, name: "SIGNING_KEY"}
             ] = rows = RunSecrets.rows(run)

      assert RunSecrets.session_names(rows) == ["DATABASE_PASSWORD", "SIGNING_KEY"]
      assert [%{row: %{position: 1}}] = RunSecrets.credentials(rows) |> RunSecrets.entries()
    end

    test "under observe has its hosts in allow_first alone", ctx do
      %{document: document} = package_run!(ctx.scope, "observe", [{"NPM_TOKEN", @npm}])
      decoded = Jason.decode!(document)
      egress = decoded["security_policy"]["egress"]

      assert List.last(decoded["credentials"])["name"] == "secret-1"
      assert egress["mode"] == "observe"
      assert "npm.example.com" in egress["allow_first"]
      assert "npm-cdn.example.com" in egress["allow_first"]
      refute "npm.example.com" in egress["allow"]
      refute "npm-cdn.example.com" in egress["allow"]
      assert Apiary.ForagerSchemas.validate("run-configuration.schema.json", document) == :ok
    end

    test "keeps its entries when the secret changes or goes after the claim", ctx do
      %{run: run, digest: digest} =
        ctx =
        Map.merge(
          ctx,
          package_run!(ctx.scope, "enforce", [{"NPM_TOKEN", @npm}, {"SIGNING_KEY", nil}])
        )

      {:ok, secrets} = Apiary.Secrets.list_secrets(ctx.scope)
      secret = Enum.find(secrets, &(&1.name == "NPM_TOKEN"))
      session = Enum.find(secrets, &(&1.name == "SIGNING_KEY"))

      {:ok, changed} =
        Apiary.Secrets.mark_package_source(ctx.scope, secret, %{
          hosts: ["other.example.com"],
          scheme: "bearer"
        })

      {:ok, _marked} =
        Apiary.Secrets.mark_package_source(ctx.scope, session, %{
          hosts: ["other.example.com"],
          scheme: "bearer"
        })

      assert %{digest: ^digest} = fetched(ctx)

      {:ok, _unmarked} = Apiary.Secrets.unmark_package_source(ctx.scope, changed)
      {:ok, _deleted} = Apiary.Secrets.delete_secret(ctx.scope, secret)
      assert %{digest: ^digest, document: document} = fetched(ctx)
      assert document =~ "npm.example.com"
      refute document =~ "other.example.com"
      assert Jason.decode!(document)["session_secrets"] == ["SIGNING_KEY"]

      assert [%{name: "secret-1", row: %{secret_id: nil}}] =
               run |> RunSecrets.rows() |> RunSecrets.entries()
    end

    test "a run that receives none has no entry and no session_secrets", ctx do
      %{document: document, run: run} = package_run!(ctx.scope, "enforce", [])

      refute document =~ "secret-"
      refute document =~ ~s("steps")
      refute document =~ ~s("placeholders")
      refute document =~ "session_secrets"
      assert RunSecrets.rows(run) == []
    end

    # The registry credential and the push entry are in the run's credentials only where
    # `registry` is on.
    @tag needs: [:factory, :secrets, :registry]
    test "a write run is given its secrets with hosts after push-1", ctx do
      %{document: document} =
        work_run!(ctx.scope, "enforce", :write,
          before_claim: marked!(ctx.scope, [{"NPM_TOKEN", @npm}])
        )

      names = for entry <- Jason.decode!(document)["credentials"], do: entry["name"]
      assert Enum.take(names, -4) == ["registry", "work-1", "push-1", "secret-1"]
      assert Schema.validate(document) == :ok
      assert Apiary.ForagerSchemas.validate("run-configuration.schema.json", document) == :ok
    end
  end

  describe "a document composed with credentials" do
    defp package_members(count) do
      for n <- 1..count//1 do
        %{
          name: "secret-#{n}",
          entry: %{"name" => "secret-#{n}"},
          hosts: ["packages-#{n}.example.com"]
        }
      end
    end

    test "counts the secrets with hosts among its 16" do
      members = Map.put(key_members(6), :package, package_members(10))

      assert {:composed, bytes, nil} =
               ComposedConfiguration.shape(@document, nil, false, false, members)

      decoded = Jason.decode!(bytes)
      assert length(decoded["credentials"]) == 16
      assert List.last(decoded["credentials"]) == %{"name" => "secret-10"}
      assert "packages-10.example.com" in decoded["security_policy"]["egress"]["allow_first"]

      members = Map.put(key_members(6), :package, package_members(11))

      assert ComposedConfiguration.shape(@document, nil, false, false, members) ==
               {:error, {:credentials_too_many, 17}}

      # Secrets with hosts alone compose a document.
      alone = %{variables: nil, credential: nil, package: package_members(1)}

      assert {:composed, bytes, nil} =
               ComposedConfiguration.shape(@document, nil, false, false, alone)

      assert Jason.decode!(bytes)["credentials"] == [%{"name" => "secret-1"}]
    end

    test "has session_secrets after the model key's name, before stack_hosts, and alone composes a document" do
      members =
        Map.merge(key_members(1), %{
          session_secrets: ["SIGNING_KEY", "DATABASE_PASSWORD"],
          stack_hosts: ["git.example"]
        })

      assert {:composed, bytes, nil} =
               ComposedConfiguration.shape(@document, nil, false, false, members)

      decoded = Jason.decode!(bytes, objects: :ordered_objects)

      assert Enum.map(decoded.values, &elem(&1, 0)) ==
               ~w(version security_policy credentials default_model_provider_credential_name session_secrets stack_hosts)

      # In the rows' order, as given.
      assert Jason.decode!(bytes)["session_secrets"] == ["SIGNING_KEY", "DATABASE_PASSWORD"]

      alone = %{variables: nil, credential: nil, session_secrets: ["SIGNING_KEY"]}

      assert {:composed, bytes, nil} =
               ComposedConfiguration.shape(@document, nil, false, false, alone)

      assert Enum.map(Jason.decode!(bytes, objects: :ordered_objects).values, &elem(&1, 0)) ==
               ~w(version security_policy session_secrets)

      assert Apiary.ForagerSchemas.validate("run-configuration.schema.json", bytes) == :ok

      # None leaves the document as it is.
      assert ComposedConfiguration.shape(
               @document,
               nil,
               false,
               false,
               %{variables: nil, credential: nil, session_secrets: []}
             ) == :as_is
    end

    defp key_members(count) do
      keys = for n <- 1..count, do: %{name: "con_1-#{n}", entry: %{"name" => "con_1-#{n}"}}
      %{variables: nil, credential: %{name: "con_1-1", hosts: [], keys: keys}}
    end

    test "takes 16 and refuses 17, with credentials_too_many" do
      assert {:composed, bytes, nil} =
               ComposedConfiguration.shape(@document, nil, false, false, key_members(16))

      assert length(Jason.decode!(bytes)["credentials"]) == 16

      assert ComposedConfiguration.shape(@document, nil, false, false, key_members(17)) ==
               {:error, {:credentials_too_many, 17}}
    end
  end

  describe "a document composed with stack hosts" do
    defp hosts(count), do: for(n <- 1..count, do: "git#{n}.example")

    defp stack_members(hosts, more \\ %{}),
      do: Map.merge(%{variables: nil, credential: nil, stack_hosts: hosts}, more)

    test "has stack_hosts after the document, before harness_hidden, and no egress change" do
      members = stack_members(["git.example", "code.example.org"], %{harness_hidden: true})

      assert {:composed, bytes, nil} =
               ComposedConfiguration.shape(@document, nil, false, false, members)

      decoded = Jason.decode!(bytes, objects: :ordered_objects)

      assert Enum.map(decoded.values, &elem(&1, 0)) ==
               ~w(version security_policy stack_hosts harness_hidden)

      assert Jason.decode!(bytes)["stack_hosts"] == ["git.example", "code.example.org"]
      assert Jason.decode!(bytes)["security_policy"] == Jason.decode!(@policy)
      assert Schema.validate(bytes) == :ok
      assert Apiary.ForagerSchemas.validate("run-configuration.schema.json", bytes) == :ok
    end

    test "has resume after stack_hosts, before harness_hidden, as the contract orders it" do
      resume = %{
        "run_id" => "0192f0c1-7d4e-7a2b-8c3d-4e5f6a7b8c9d",
        "session_id" => "5f2c9a1e",
        "path" => "~/.claude/projects/-workspace/5f2c9a1e.jsonl",
        "runs" => ["0192f0c1-1111-7a2b-8c3d-4e5f6a7b8c9d", "0192f0c1-7d4e-7a2b-8c3d-4e5f6a7b8c9d"]
      }

      members = stack_members(["git.example"], %{resume: resume, harness_hidden: true})

      assert {:composed, bytes, nil} =
               ComposedConfiguration.shape(@document, nil, false, false, members)

      decoded = Jason.decode!(bytes, objects: :ordered_objects)

      assert Enum.map(decoded.values, &elem(&1, 0)) ==
               ~w(version security_policy stack_hosts resume harness_hidden)

      assert Enum.map(decoded["resume"].values, &elem(&1, 0)) == ~w(run_id session_id path runs)
      assert Jason.decode!(bytes)["resume"] == resume
      assert Schema.validate(bytes) == :ok
      assert Apiary.ForagerSchemas.validate("run-configuration.schema.json", bytes) == :ok

      # A resume its claim stored before it kept runs has none.
      before = Map.delete(resume, "runs")

      assert {:composed, bytes, nil} =
               ComposedConfiguration.shape(
                 @document,
                 nil,
                 false,
                 false,
                 stack_members([], %{resume: before})
               )

      assert Jason.decode!(bytes)["resume"] == before
      assert Schema.validate(bytes) == :ok
      assert Apiary.ForagerSchemas.validate("run-configuration.schema.json", bytes) == :ok

      # A resume alone composes a document; none leaves the document as it is.
      assert {:composed, _bytes, nil} =
               ComposedConfiguration.shape(
                 @document,
                 nil,
                 false,
                 false,
                 stack_members([], %{resume: resume})
               )

      assert ComposedConfiguration.shape(
               @document,
               nil,
               false,
               false,
               stack_members([], %{resume: nil})
             ) == :as_is
    end

    test "drops a resume the stored document has, and keeps the paused run's" do
      written = %{"run_id" => Ecto.UUID.generate(), "session_id" => "a1", "path" => "~/a.jsonl"}

      resume = %{
        "run_id" => "0192f0c1-7d4e-7a2b-8c3d-4e5f6a7b8c9d",
        "session_id" => "5f2c9a1e",
        "path" => "~/.claude/projects/-workspace/5f2c9a1e.jsonl"
      }

      document = Jason.encode!(Map.put(Jason.decode!(@document), "resume", written))

      for members <- [nil, stack_members([], %{resume: nil})] do
        assert {:composed, bytes, nil} =
                 ComposedConfiguration.shape(document, nil, false, false, members)

        refute Map.has_key?(Jason.decode!(bytes), "resume")
        assert Jason.decode!(bytes)["security_policy"] == Jason.decode!(@policy)
      end

      assert {:composed, bytes, nil} =
               ComposedConfiguration.shape(
                 document,
                 nil,
                 false,
                 false,
                 stack_members([], %{resume: resume})
               )

      assert Jason.decode!(bytes)["resume"] == resume
      assert bytes |> String.split(~s("resume")) |> length() == 2
    end

    test "with no host has no stack_hosts" do
      assert ComposedConfiguration.shape(@document, nil, false, false, stack_members([])) ==
               :as_is

      assert {:composed, bytes, nil} =
               ComposedConfiguration.shape(
                 @document,
                 nil,
                 false,
                 false,
                 stack_members([], %{harness_hidden: true})
               )

      refute Map.has_key?(Jason.decode!(bytes), "stack_hosts")
    end

    test "takes 32 hosts, and 33 compose no document", ctx do
      assert {:composed, bytes, nil} =
               ComposedConfiguration.shape(@document, nil, false, false, stack_members(hosts(32)))

      assert length(Jason.decode!(bytes)["stack_hosts"]) == 32
      assert Apiary.ForagerSchemas.validate("run-configuration.schema.json", bytes) == :ok

      assert ComposedConfiguration.shape(@document, nil, false, false, stack_members(hosts(33))) ==
               {:error, {:stack_hosts_too_many, 33}}

      {result, log} =
        ExUnit.CaptureLog.with_log(fn ->
          ComposedConfiguration.serve(
            ctx.scope.organisation.id,
            ctx.scope.workspace.id,
            ctx.configuration,
            nil,
            false,
            false,
            stack_members(hosts(33))
          )
        end)

      assert result == {:error, {:stack_hosts_too_many, 33}}
      assert log =~ "its stack_hosts would have 33 hosts, more than the 32"
    end
  end

  describe "a run whose harness walk pinned sources" do
    @describetag needs: :factory

    # A sealed run whose walk has `pins` and no link, as for a public stack, and whose
    # stored documents are `documents`, unchanged for nil; `run` as stored after both.
    defp walked_run!(scope, pins, documents) do
      ctx = Apiary.SealedRunsFixtures.sealed_run_fixture(scope)

      {1, _rows} =
        Repo.update_all(
          from(h in Apiary.Harnesses.RunHarness,
            where: h.dispatch_run_id == ^ctx.run.dispatch_run_id
          ),
          set: [pins: pins, harness_links: []]
        )

      if documents do
        {1, _rows} =
          Repo.update_all(from(r in Apiary.Runs.Run, where: r.id == ^ctx.run.id),
            set: [run_documents: documents]
          )
      end

      %{ctx | run: Repo.get!(Apiary.Runs.Run, ctx.run.id)}
    end

    # The run's walk with `pins` and no link, and the document its reload gives.
    defp pinned_run!(scope, pins, documents \\ nil) do
      ctx = walked_run!(scope, pins, documents)
      {key, _seed} = ctx.secrets_key

      {:ok, %{settings: settings, digest: digest}} =
        Apiary.Runs.Registration.fetch(
          key,
          ctx.run.node_run_id,
          Apiary.ContractFixtures.instance_id()
        )

      document =
        settings
        |> Jason.decode!(objects: :ordered_objects)
        |> Map.get(:values)
        |> Enum.reject(fn {name, _value} -> name in ["labels", "about"] end)
        |> Jason.OrderedObject.new()
        |> Jason.encode!(escape: :json)

      Map.merge(ctx, %{document: document, digest: digest})
    end

    test "is given their hosts in stack_hosts, and none in its egress", ctx do
      pins = [
        pin("https://code.example.org/acme/base"),
        pin("https://git.example/public/stack"),
        pin("https://code.example.org/acme/tools")
      ]

      %{document: document, digest: digest} = pinned_run!(ctx.scope, pins)
      decoded = Jason.decode!(document)

      assert decoded["stack_hosts"] == ["code.example.org", "git.example"]

      egress = decoded["security_policy"]["egress"]
      refute Enum.any?(["code.example.org", "git.example"], &(&1 in egress["allow"]))

      refute Enum.any?(
               ["code.example.org", "git.example"],
               &(&1 in (egress["allow_first"] || []))
             )

      assert digest == Render.digest(document)
      assert Schema.validate(document) == :ok
      assert Apiary.ForagerSchemas.validate("run-configuration.schema.json", document) == :ok
    end

    test "with no pin is given no stack_hosts", ctx do
      %{document: document} = pinned_run!(ctx.scope, [])
      refute Map.has_key?(Jason.decode!(document), "stack_hosts")
    end

    defp pins(count), do: for(n <- 1..count, do: pin("https://git#{n}.example/acme/stack"))

    test "gets the served digest from the events endpoint, which reads the run's row", ctx do
      %{run: run, document: document, digest: digest, secrets_key: {key, _seed}} =
        pinned_run!(ctx.scope, [pin("https://git.example/acme/stack")])

      assert Jason.decode!(document)["stack_hosts"] == ["git.example"]

      # A batch of a run the caller does not hold: the run is read by its subject.
      batch = %Batch{subject: run.node_run_id, events: []}
      assert Serving.digest_for(key, nil, batch, nil) == digest
      assert Serving.digest_for(key, run, batch, nil) == digest
    end

    test "with 33 pins of other hosts composes no document: 33 stack hosts", ctx do
      %{run: run, secrets_key: {key, _seed}} = walked_run!(ctx.scope, pins(33), nil)
      assert {:ok, members} = ComposedConfiguration.members(run)
      assert length(members.stack_hosts) == 33

      assert ComposedConfiguration.shape(@document, nil, false, false, members) ==
               {:error, {:stack_hosts_too_many, 33}}

      instance_id = Apiary.ContractFixtures.instance_id()

      assert Apiary.Runs.Registration.fetch(key, run.node_run_id, instance_id) ==
               {:error, :unavailable}
    end

    test "takes no host from a source in the run's stored documents", ctx do
      module = %{
        "name" => "forge-submit",
        "source" => %{"git" => "https://modules.example.org/acme/m", "ref" => "main"}
      }

      documents =
        Jason.encode!(
          Jason.OrderedObject.new([
            {"step", "explore"},
            {"submit_module", module},
            {"submit", %{"type" => "code-change", "send" => "end_of_run"}},
            {"inputs", %{"version" => 1}}
          ])
        )

      %{document: document} =
        pinned_run!(ctx.scope, [pin("https://git.example/acme/stack")], documents)

      assert Jason.decode!(document)["stack_hosts"] == ["git.example"]
    end
  end
end
