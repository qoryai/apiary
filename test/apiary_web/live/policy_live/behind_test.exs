defmodule ApiaryWeb.PolicyLive.BehindTest do
  @moduledoc """
  The runs behind the policy in force, on the workspace's Policy page
  (`ApiaryWeb.PolicyLive.Behind`).
  """
  use ApiaryWeb.ConnCase, async: true

  # The security policy: left out of a run without the security feature.
  @moduletag needs: :security

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import Apiary.OrganisationsFixtures
  import Apiary.RunListFixtures

  alias Apiary.{Policy, Repo}
  alias Apiary.Policy.{ComposedConfiguration, RunConfiguration}
  alias Apiary.Runs.Run

  setup :register_and_log_in_user

  # A broadcast is followed by its reload as the next message, and no test waits.
  setup do
    Application.put_env(:apiary, ApiaryWeb.PolicyLive, reload_window: 0, nav_window: 0)
    :ok
  end

  defp open(conn, scope) do
    {:ok, view, _html} = live(conn, workspace_path(scope, "/policy"))
    render_async(view, 5_000)
    view
  end

  defp text(view, selector) do
    view
    |> element(selector)
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.text()
    |> String.replace(~r/\s+/, " ")
    |> String.trim()
  end

  # Allows two hosts in turn: the configuration the first made, and the one in force.
  defp two_versions(scope, target \\ nil) do
    {:ok, _} = Policy.allow(scope, target, %{host: "one.example"})
    {:ok, old} = Policy.current_configuration(scope, target)
    {:ok, _} = Policy.allow(scope, target, %{host: "two.example"})
    {:ok, new} = Policy.current_configuration(scope, target)
    {old, new}
  end

  # In force long enough for a run still on the one before to be behind.
  defp long_in_force(%RunConfiguration{id: id}, seconds \\ 600) do
    Repo.update_all(from(c in RunConfiguration, where: c.id == ^id),
      set: [rendered_at: DateTime.add(DateTime.utc_now(), -seconds, :second)]
    )
  end

  defp reports(run, digest, set \\ []) do
    Repo.update_all(from(r in Run, where: r.id == ^run.id),
      set: [reported_run_configuration_digest: digest] ++ set
    )
  end

  defp target(scope, run) do
    {:ok, target} = Policy.get_target(scope, Repo.get!(Run, run.id).target_id)
    target
  end

  test "a run on an older version is listed with both versions and what changed; one on the version in force is not",
       %{conn: conn, scope: scope} do
    behind = started_run(scope, shop(), ago: 0, about: %{"title" => "nightly-mirror"})
    current = started_run(scope, shop(), ago: 0)
    silent = started_run(scope, shop(), ago: 0)
    {old, new} = two_versions(scope)
    long_in_force(new)
    reports(behind, old.digest)
    reports(current, new.digest)

    view = open(conn, scope)

    assert text(view, "#policy-behind-h") == "Behind the policy in force"
    assert text(view, "#policy-behind-n") == "1"
    row = "#behind-#{behind.public_id}"
    assert text(view, row) =~ "acme/shop"
    assert text(view, row) =~ "On v#{old.version}; v#{new.version} in force"

    assert has_element?(
             view,
             "#{row} a[href='#{workspace_path(scope, "/runs/#{behind.number}")}'][title='nightly-mirror']",
             "Run #{behind.number}"
           )

    compare = workspace_path(scope, "/policy/versions/#{new.version}?compare=#{old.version}")

    assert has_element?(
             view,
             "#{row}-act[href='#{compare}'][aria-label='What changed for Run #{behind.number}']",
             "What changed"
           )

    refute has_element?(view, "#behind-#{current.public_id}")
    refute has_element?(view, "#behind-#{silent.public_id}")
  end

  test "nothing shows while no run is behind: none runs, the policy is new, or the run ended or is silent",
       %{conn: conn, scope: scope} do
    {old, new} = two_versions(scope)
    refute has_element?(open(conn, scope), "#policy-behind")

    # The run has not had two heartbeats to reload the policy.
    run = started_run(scope, shop(), ago: 0)
    reports(run, old.digest)
    long_in_force(new, 45)
    refute has_element?(open(conn, scope), "#policy-behind")

    long_in_force(new)
    assert has_element?(open(conn, scope), "#policy-behind")

    # Its heartbeats stopped.
    long_ago = DateTime.add(DateTime.utc_now(), -300, :second)
    reports(run, old.digest, last_heartbeat_at: long_ago, inserted_at: long_ago)
    refute has_element?(open(conn, scope), "#policy-behind")

    now = DateTime.utc_now()
    reports(run, old.digest, last_heartbeat_at: now, state: "completed")
    refute has_element?(open(conn, scope), "#policy-behind")
  end

  test "the list is read again when the policy changes", %{conn: conn, scope: scope} do
    run = started_run(scope, shop(), ago: 0)
    {old, new} = two_versions(scope)
    long_in_force(new)
    reports(run, old.digest)

    view = open(conn, scope)
    assert has_element?(view, "#behind-#{run.public_id}")

    # The version just made is in force for no two heartbeats yet.
    {:ok, _} = Policy.allow(scope, nil, %{host: "three.example"})
    _ = render(view)
    render_async(view, 5_000)
    refute has_element?(view, "#policy-behind")
  end

  test "a run on a configuration the workspace doesn't have says so", %{conn: conn, scope: scope} do
    run = started_run(scope, %{}, ago: 0)
    {_old, new} = two_versions(scope)
    long_in_force(new)
    reports(run, "sha256=" <> String.duplicate("0", 64))

    view = open(conn, scope)

    assert text(view, "#behind-#{run.public_id}") =~
             "On another configuration; v#{new.version} in force"

    assert text(view, "#behind-#{run.public_id}") =~ "no repository"

    assert has_element?(
             view,
             "#behind-#{run.public_id}-act[href='#{workspace_path(scope, "/policy/versions/#{new.version}")}']"
           )
  end

  test "a run behind a shared target's policy compares at the target's address", %{
    conn: conn,
    scope: scope
  } do
    run = started_run(scope, shop(), ago: 0)
    # Another system has the path: the target is named, and addressed, with its system.
    started_run(scope, shop("gitlab.example"), ago: 0)
    {old, new} = two_versions(scope, target(scope, run))
    long_in_force(new)
    reports(run, old.digest)

    view = open(conn, scope)

    compare =
      target_page_path(
        scope,
        "github.example",
        "acme/shop",
        "/policy/versions/#{new.version}?compare=#{old.version}"
      )

    assert has_element?(view, ~s(#behind-#{run.public_id}-act[href="#{compare}"]), "What changed")
    assert text(view, "#behind-#{run.public_id}") =~ "github.example/acme/shop"
  end

  test "a run given an image compares by the policy it was composed from", %{
    conn: conn,
    scope: scope
  } do
    image = "registry.example.com/acme/shop-env@sha256:" <> String.duplicate("3b9d", 16)
    current = started_run(scope, shop(), ago: 0)
    behind = started_run(scope, shop(), ago: 0)
    {old, new} = two_versions(scope, target(scope, current))
    long_in_force(new)

    for {run, configuration} <- [{current, new}, {behind, old}] do
      {:ok, row} =
        ComposedConfiguration.serve(
          scope.organisation.id,
          scope.workspace.id,
          configuration,
          image,
          false
        )

      reports(run, row.digest, configured_image: image)
    end

    view = open(conn, scope)

    refute has_element?(view, "#behind-#{current.public_id}")

    compare =
      target_page_path(
        scope,
        "github.example",
        "acme/shop",
        "/policy/versions/#{new.version}?compare=#{old.version}"
      )

    assert has_element?(view, ~s(#behind-#{behind.public_id}-act[href="#{compare}"]))
  end

  test "a run whose start was kept compares by the policy its reload was composed from", %{
    conn: conn,
    scope: scope
  } do
    run = started_run(scope, shop(), ago: 0)
    target = target(scope, run)
    {_old, current} = two_versions(scope, target)

    # A version whose policy names an image, written as it is: the run, which started in
    # no image, is given it without the image.
    naming =
      String.replace(current.document, ~s(]}}), ~s(]},"image":"with-docker"}), global: false)

    assert Jason.decode!(naming)["security_policy"]["image"] == "with-docker"

    newer =
      Repo.insert!(%RunConfiguration{
        organisation_id: scope.organisation.id,
        workspace_id: scope.workspace.id,
        target_id: target.id,
        version: current.version + 1,
        document: naming,
        digest: Policy.Render.digest(naming),
        rendered_at: DateTime.add(DateTime.utc_now(), -600, :second)
      })

    {:ok, row} =
      ComposedConfiguration.serve(
        scope.organisation.id,
        scope.workspace.id,
        newer,
        :none,
        false,
        true
      )

    reports(run, row.digest, started_image_from: "none")
    refute has_element?(open(conn, scope), "#policy-behind")
  end

  test "another workspace's run is not listed", %{conn: conn, scope: scope} do
    other = %{scope | workspace: workspace_fixture(scope.organisation)}
    run = started_run(other, shop(), ago: 0)
    {old, new} = two_versions(other)
    long_in_force(new)
    reports(run, old.digest)

    refute has_element?(open(conn, scope), "#policy-behind")
    assert has_element?(open(conn, other), "#behind-#{run.public_id}")
  end

  defmodule NoRuns do
    @moduledoc false
    def check(_scope, :"run.read", _subject), do: {:error, :forbidden}
    def check(scope, action, subject), do: Apiary.Edition.module().check(scope, action, subject)
  end

  test "a reader who may not read the runs does not see the list", %{conn: conn, scope: scope} do
    run = started_run(scope, shop(), ago: 0)
    {old, new} = two_versions(scope)
    long_in_force(new)
    reports(run, old.digest)

    Apiary.Edition.put_test_stub(NoRuns)
    view = open(conn, scope)
    assert has_element?(view, "#policy-rules")
    refute has_element?(view, "#policy-behind")
  end

  test "a member, who may not set the mode, reads the list too", %{scope: scope} do
    run = started_run(scope, shop(), ago: 0)
    {old, new} = two_versions(scope)
    long_in_force(new)
    reports(run, old.digest)

    %{user: member} = member_fixture(scope, :member)
    view = open(log_in_user(build_conn(), member), scope)
    refute has_element?(view, "#policy-mode-change")
    assert has_element?(view, "#behind-#{run.public_id}-act", "What changed")
  end
end
