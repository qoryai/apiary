defmodule Apiary.Dispatches.HandoverVariablesTest do
  # The variables a claim gives the run it registers (`Apiary.Dispatches.Handover.register/2`,
  # through `Apiary.Dispatches.claim/3`): what the run's workspace and target resolve to,
  # with the organisation's level above them, stored with the run
  # (`runs.registration_variables`) beside the run's two names; a name Forager leaves out
  # of a run is not given; and a run whose chain sets more than 63, or more than 64 KiB
  # of names and values, does not start, with the count or the size kept as the end's
  # detail. A run that builds its target's environment image gets them as any run does.
  # Not async: the features are the whole node's, and some tests turn one off.
  use Apiary.DataCase, async: false

  import ExUnit.CaptureLog
  import Ecto.Query, only: [from: 2]
  import Apiary.DispatchedRunsFixtures, only: [handover_place_fixture: 2, walked_claim: 3]
  import Apiary.NodesFixtures, only: [collection_fixture: 2]
  import Apiary.OrganisationsFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.{Dispatches, Features, Variables}
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Kinds.Placeholders
  alias Apiary.Runs.{Run, RunSecrets}
  alias Apiary.Stages.StopCause
  alias Apiary.Variables.Variable
  alias ApiaryPro.OrganisationVariables

  @moduletag needs: [:factory, :organisation_variables]
  # The tests that turn a feature off put the features back when they end.
  @moduletag with_features: Features.all()

  @body ~s({"version":3,"time":"2026-10-18T12:00:00Z"})
  @own %{"QORY_RUN_SYSTEM" => "forge.example.com", "QORY_RUN_REPOSITORIES" => "acme/shop"}

  setup do
    %{scope: scope} = sign_up_fixture()

    {target, of} = ticket_target_fixture(scope)

    # The gateway's key may receive stored secrets, which a run with a secret in force is
    # given.
    scope
    |> handover_place_fixture(allow_secrets: true)
    |> Map.merge(%{scope: scope, target: target, of: of})
  end

  defp queued!(ctx) do
    work_item = work_item_fixture(ctx.scope, Map.put(ctx.of, :external_ref, ticket_ref()))
    {:ok, run} = Repo.transact(fn -> Dispatches.queue(work_item, 1) end)
    {work_item, run}
  end

  # A fresh ticket ref, as two work items of one connection have two.
  defp ticket_ref, do: "acme/shop##{System.unique_integer([:positive])}"

  defp claim(ctx), do: walked_claim(ctx.key, Dispatches.now(), @body)

  # The run a claim registered: its stored variables.
  defp claimed!(ctx) do
    {:ok, %{dispatch: %Apiary.Dispatches.Dispatch{}} = claimed} = claim(ctx)
    Repo.get!(Run, claimed.registered.id).registration_variables
  end

  defp queue_run!(%DispatchRun{id: id}), do: Repo.get!(DispatchRun, id)

  defp workspace!(ctx, name, value, attrs \\ %{}) do
    {:ok, variable} =
      Variables.create_variable(
        ctx.scope,
        :workspace,
        Map.merge(%{name: name, value: value}, attrs)
      )

    variable
  end

  defp target!(ctx, name, value) do
    {:ok, variable} =
      Variables.create_variable(ctx.scope, ctx.target, %{name: name, value: value})

    variable
  end

  defp organisation!(ctx, name, value, locked \\ false) do
    {:ok, variable} =
      OrganisationVariables.create(ctx.scope, %{name: name, value: value, locked: locked})

    variable
  end

  # Rows written around the saves' checks: the state a claim must still refuse, as a
  # holder that was within the limits before a name was added to the deny list, or a
  # row written by hand, is in.
  defp rows!(ctx, variables, target_id \\ nil) do
    now = DateTime.utc_now()

    {_count, _rows} =
      Repo.insert_all(
        Variable,
        for {name, value} <- variables do
          %{
            id: Ecto.UUID.generate(),
            organisation_id: ctx.scope.organisation.id,
            workspace_id: ctx.scope.workspace.id,
            target_id: target_id,
            name: name,
            value: value,
            locked: false,
            created_by_id: ctx.scope.user.id,
            updated_by_id: ctx.scope.user.id,
            inserted_at: now,
            updated_at: now
          }
        end
      )

    :ok
  end

  # AGENT_ names by default: they have no copy, so each is one name of the run.
  defp names(count, prefix \\ "AGENT_V"),
    do: for(n <- 1..count, do: {prefix <> String.pad_leading(Integer.to_string(n), 3, "0"), "x"})

  # The run of the queue ended `variables_invalid` with `detail`, its run failed before it
  # started, and the stop cause reads the detail as the claim wrote it: `line` and the fix.
  defp refused!(ctx, {work_item, queued}, detail, line) do
    assert %DispatchRun{
             state: :ended,
             end_cause: :variables_invalid,
             end_detail: ^detail,
             result_outcome: :error
           } = run = queue_run!(queued)

    assert %Run{state: "failed", reason: "variables_invalid"} =
             Repo.get_by!(Run, dispatch_run_id: queued.id)

    assert StopCause.text(run, work_item) ==
             line <>
               "\nOwners and admins of #{ctx.scope.workspace.name} remove variables or secrets on Secrets and variables of the repository, its workspace or its organisation, then run Explore again."
  end

  defp off!(feature),
    do: Application.put_env(:apiary, :features, Features.enabled() -- [feature])

  describe "the variables of a run" do
    test "are the organisation's, the workspace's and the target's, the more specific winning and a lock holding",
         ctx do
      # The organisation's level.
      organisation!(ctx, "ORG_ONLY", "from the organisation")
      organisation!(ctx, "SHARED", "from the organisation")
      organisation!(ctx, "ORG_DEFAULT", "from the organisation")

      # The workspace's, overriding the organisation's where the organisation does not lock.
      workspace!(ctx, "WORKSPACE_ONLY", "from the workspace")
      workspace!(ctx, "SHARED", "from the workspace")
      workspace!(ctx, "ORG_DEFAULT", "from the workspace")
      workspace!(ctx, "LOCKED_BELOW", "set by the workspace before the organisation's lock")

      # The target's, overriding the workspace's and the organisation's.
      target!(ctx, "TARGET_ONLY", "from the target")
      target!(ctx, "SHARED", "from the target")
      target!(ctx, "LOCKED_BY_WORKSPACE", "set by the target before the workspace's lock")

      # A lock set after the names below it were set: the lock wins.
      organisation!(ctx, "LOCKED_BELOW", "from the organisation, locked", true)
      workspace!(ctx, "LOCKED_BY_WORKSPACE", "from the workspace, locked", %{locked: true})

      {_work_item, queued} = queued!(ctx)

      assert claimed!(ctx) ==
               Map.merge(@own, %{
                 "ORG_ONLY" => "from the organisation",
                 "ORG_DEFAULT" => "from the workspace",
                 "WORKSPACE_ONLY" => "from the workspace",
                 "TARGET_ONLY" => "from the target",
                 "SHARED" => "from the target",
                 "LOCKED_BELOW" => "from the organisation, locked",
                 "LOCKED_BY_WORKSPACE" => "from the workspace, locked",
                 # Each value in force, again for the agent.
                 "AGENT_ORG_ONLY" => "from the organisation",
                 "AGENT_ORG_DEFAULT" => "from the workspace",
                 "AGENT_WORKSPACE_ONLY" => "from the workspace",
                 "AGENT_TARGET_ONLY" => "from the target",
                 "AGENT_SHARED" => "from the target",
                 "AGENT_LOCKED_BELOW" => "from the organisation, locked",
                 "AGENT_LOCKED_BY_WORKSPACE" => "from the workspace, locked"
               })

      assert queue_run!(queued).state == :claimed
    end

    test "leave out a variable a secret overrides or locks, at each level, and no secret is a variable",
         ctx do
      {:ok, org_secret} =
        Apiary.Secrets.create_organisation_secret(ctx.scope, %{name: "ORG_LOCKED", value: "s"})

      {:ok, _locked} = Apiary.Secrets.lock_secret(ctx.scope, org_secret)

      {:ok, _secret} =
        Apiary.Secrets.create_organisation_secret(ctx.scope, %{name: "ORG_SECRET", value: "s"})

      organisation!(ctx, "BY_WORKSPACE_SECRET", "from the organisation")
      workspace!(ctx, "BY_TARGET_SECRET", "from the workspace")
      workspace!(ctx, "KEPT", "from the workspace")

      {:ok, _secret} =
        Apiary.Secrets.create_secret(ctx.scope, %{name: "BY_WORKSPACE_SECRET", value: "s"})

      {:ok, _secret} =
        Apiary.Secrets.create_secret(
          ctx.scope,
          %{name: "BY_TARGET_SECRET", value: "s"},
          ctx.target
        )

      # A save below the organisation's lock is refused, as a variable's is.
      assert {:error, %Ecto.Changeset{}} =
               Variables.create_variable(ctx.scope, :workspace, %{name: "ORG_LOCKED", value: "v"})

      {_work_item, queued} = queued!(ctx)

      {:ok, %{registered: registered}} = claim(ctx)

      assert Repo.get!(Run, registered.id).registration_variables ==
               Map.merge(@own, %{
                 "KEPT" => "from the workspace",
                 "AGENT_KEPT" => "from the workspace"
               })

      assert queue_run!(queued).state == :claimed

      # The secrets reach the run as its session secrets.
      assert RunSecrets.session_names(RunSecrets.rows(registered)) ==
               ~w(BY_TARGET_SECRET BY_WORKSPACE_SECRET ORG_LOCKED ORG_SECRET)
    end

    test "are the workspace's alone for a target the workspace has no row of", ctx do
      Repo.delete!(ctx.target)
      workspace!(ctx, "WORKSPACE_ONLY", "from the workspace")
      {_work_item, _queued} = queued!(ctx)

      assert claimed!(ctx) ==
               Map.merge(@own, %{
                 "WORKSPACE_ONLY" => "from the workspace",
                 "AGENT_WORKSPACE_ONLY" => "from the workspace"
               })
    end

    test "are the run's two names where no level sets one", ctx do
      {_work_item, _queued} = queued!(ctx)
      assert claimed!(ctx) == @own
    end

    test "are read once: a change after the claim leaves the stored run as it was", ctx do
      variable = workspace!(ctx, "NODE_ENV", "production")
      {_work_item, _queued} = queued!(ctx)
      {:ok, %{registered: registered}} = claim(ctx)

      stored = Repo.get!(Run, registered.id).registration_variables

      assert stored ==
               Map.merge(@own, %{"NODE_ENV" => "production", "AGENT_NODE_ENV" => "production"})

      {:ok, _changed} = Variables.update_variable(ctx.scope, variable, %{value: "development"})
      workspace!(ctx, "EXTRA", "later")

      assert Repo.get!(Run, registered.id).registration_variables == stored

      # The next run takes them as they are then.
      {_work_item, _next} = queued!(ctx)
      {:ok, %{registered: next}} = claim(ctx)

      assert Repo.get!(Run, next.id).registration_variables ==
               Map.merge(@own, %{
                 "NODE_ENV" => "development",
                 "AGENT_NODE_ENV" => "development",
                 "EXTRA" => "later",
                 "AGENT_EXTRA" => "later"
               })
    end

    @tag needs: [:factory, :organisation_variables, :registry]
    test "of a run that builds its target's environment image are those of any run", ctx do
      organisation!(ctx, "ORG_ONLY", "from the organisation")
      workspace!(ctx, "WORKSPACE_ONLY", "from the workspace")
      target!(ctx, "TARGET_ONLY", "from the target")

      _collection =
        collection_fixture(ctx.scope,
          target_system: ctx.target.system,
          target_path: ctx.target.path
        )

      {_work_item, queued} = queued!(ctx)

      assert claimed!(ctx) ==
               Map.merge(@own, %{
                 "ORG_ONLY" => "from the organisation",
                 "WORKSPACE_ONLY" => "from the workspace",
                 "TARGET_ONLY" => "from the target",
                 "AGENT_ORG_ONLY" => "from the organisation",
                 "AGENT_WORKSPACE_ONLY" => "from the workspace",
                 "AGENT_TARGET_ONLY" => "from the target"
               })

      assert DispatchRun.builds?(queue_run!(queued))
    end
  end

  describe "the features" do
    test "without organisation_variables, the organisation's level is absent", ctx do
      organisation!(ctx, "ORG_ONLY", "from the organisation")
      workspace!(ctx, "WORKSPACE_ONLY", "from the workspace")
      {_work_item, _queued} = queued!(ctx)

      off!(:organisation_variables)

      assert claimed!(ctx) ==
               Map.merge(@own, %{
                 "WORKSPACE_ONLY" => "from the workspace",
                 "AGENT_WORKSPACE_ONLY" => "from the workspace"
               })
    end

    test "without secrets, the run has its two names alone", ctx do
      organisation!(ctx, "ORG_ONLY", "from the organisation")
      workspace!(ctx, "WORKSPACE_ONLY", "from the workspace")
      target!(ctx, "TARGET_ONLY", "from the target")
      {_work_item, _queued} = queued!(ctx)

      # `factory` needs `secrets`, so no value of QORY_FEATURES gives these features: the
      # claim asks for `secrets` itself.
      off!(:secrets)

      assert claimed!(ctx) == @own
    end
  end

  describe "a name Forager leaves out" do
    test "is not given to the run, whatever its level and its case", ctx do
      # A name on the deny list is saved, and the page warns.
      workspace!(ctx, "PATH", "/tmp")
      workspace!(ctx, "no_proxy", "example.com")
      workspace!(ctx, "BUN_OPTIONS", "--smol")
      workspace!(ctx, "GH_TOKEN", "a forge token")
      organisation!(ctx, "ANTHROPIC_API_KEY", "a model key")
      target!(ctx, "HTTPS_PROXY", "http://proxy.example")
      target!(ctx, "NODE_ENV", "production")
      {_work_item, _queued} = queued!(ctx)

      assert claimed!(ctx) ==
               Map.merge(@own, %{"NODE_ENV" => "production", "AGENT_NODE_ENV" => "production"})
    end

    test "QORY_RUN_SYSTEM at a level above the run's own is not given: the run keeps its value",
         ctx do
      # A save refuses the name, so each level is written around it.
      rows!(ctx, [{"QORY_RUN_SYSTEM", "workspace.example"}])
      rows!(ctx, [{"QORY_RUN_SYSTEM", "target.example"}], ctx.target.id)

      Repo.insert_all(ApiaryPro.OrganisationVariables.Variable, [
        %{
          id: Ecto.UUID.generate(),
          organisation_id: ctx.scope.organisation.id,
          name: "QORY_RUN_SYSTEM",
          value: "organisation.example",
          locked: true,
          created_by_id: ctx.scope.user.id,
          updated_by_id: ctx.scope.user.id,
          inserted_at: DateTime.utc_now(),
          updated_at: DateTime.utc_now()
        }
      ])

      {_work_item, _queued} = queued!(ctx)

      assert claimed!(ctx) == @own
    end

    test "is refused on save when it begins QORY_", ctx do
      assert {:error, %Ecto.Changeset{}} =
               Variables.create_variable(ctx.scope, :workspace, %{name: "QORY_X", value: "1"})
    end

    test "is still a name a placeholder may take, when it is a forge token" do
      for name <- ["GH_TOKEN", "GITHUB_TOKEN", "GITLAB_TOKEN", "GL_TOKEN"],
          do: refute(Placeholders.conflict?(name), name)

      for name <- ["PATH", "BUN_OPTIONS", "HTTP_PROXY", "QORY_TOKEN"],
          do: assert(Placeholders.conflict?(name), name)
    end
  end

  describe "the limits of a run" do
    test "63 variables, with their copies and the run's two names, are 128, which a run takes",
         ctx do
      rows!(ctx, names(63, "V"))
      {_work_item, _queued} = queued!(ctx)

      stored = claimed!(ctx)
      assert map_size(stored) == 128
      assert Map.take(stored, Map.keys(@own)) == @own
    end

    test "64 variables are more than a run takes, so no run starts and the count is kept",
         ctx do
      rows!(ctx, names(64, "V"))
      queued = queued!(ctx)

      log = capture_log(fn -> assert claim(ctx) == {:ok, :none} end)

      refused!(
        ctx,
        queued,
        "names_64",
        "The stage did not start: a stage takes at most 63 variables and secrets."
      )

      assert Apiary.Dispatches.Slots.held(ctx.pool.id) == 0

      assert [line] =
               log |> String.split("\n") |> Enum.filter(&(&1 =~ "end_cause=variables_invalid"))

      assert line =~ "run_id=#{elem(queued, 1).run_id}"
      assert line =~ "names=64"
    end

    test "a variable over the contract's value limit ends the run with no detail, and the log names it only",
         ctx do
      # The table's check keeps a value to 4096 bytes; the sandbox's transaction drops it
      # for this test and rolls the drop back.
      Repo.query!("ALTER TABLE variables DROP CONSTRAINT variables_value_check")
      value = String.duplicate("secretvalue", 400)
      rows!(ctx, [{"AGENT_TOO_LONG", value}])
      {_work_item, queued} = queued!(ctx)

      log = capture_log(fn -> assert claim(ctx) == {:ok, :none} end)

      assert %DispatchRun{
               state: :ended,
               end_cause: :variables_invalid,
               end_detail: nil,
               result_outcome: :error
             } = queue_run!(queued)

      assert [line] =
               log |> String.split("\n") |> Enum.filter(&(&1 =~ "end_cause=variables_invalid"))

      assert line =~ "variable=AGENT_TOO_LONG"
      refute log =~ "secretvalue"
    end

    test "a name left out of the run counts, as a save counts it", ctx do
      rows!(ctx, names(62, "V") ++ [{"PATH", "/tmp"}])
      {_work_item, _queued} = queued!(ctx)

      # 62 names and their copies, and the run's two: PATH and its copy are not given.
      assert map_size(claimed!(ctx)) == 126
    end

    test "a stored secret of the chain counts once, with hosts or without", ctx do
      {:ok, _secret} =
        Apiary.Secrets.create_secret(ctx.scope, %{name: "TOKEN", value: "s"}, ctx.target)

      {:ok, _secret} =
        Apiary.Secrets.create_secret(ctx.scope, %{
          name: "NPM_TOKEN",
          value: "s",
          package_source: %{hosts: ["npm.example.com"], scheme: "bearer"}
        })

      # 62 variables and the two secrets are 64.
      rows!(ctx, names(62, "V"))

      queued = queued!(ctx)
      capture_log(fn -> assert claim(ctx) == {:ok, :none} end)

      refused!(
        ctx,
        queued,
        "names_64",
        "The stage did not start: a stage takes at most 63 variables and secrets."
      )
    end

    test "names of the target's chain count once, wherever they are set, and their copies besides",
         ctx do
      rows!(ctx, names(50, "V"))
      rows!(ctx, names(10, "V"), ctx.target.id)
      rows!(ctx, names(5, "T"), ctx.target.id)
      {_work_item, _queued} = queued!(ctx)

      # 50 names, of which the target sets 10 again, its 5 others, the copies of all 55 for
      # the agent, and the run's two.
      assert map_size(claimed!(ctx)) == 112
    end

    test "names and values of 64 KiB are within the run's limit, and one byte more are not",
         ctx do
      # 15 names of 10 bytes and 4090-byte values, and one name of 7 bytes, to 65,536.
      big =
        for n <- 1..15,
            do:
              {"AGENT_V" <> String.pad_leading(Integer.to_string(n), 2, "0") <> "_",
               String.duplicate("a", 4090)}

      rows!(ctx, big ++ [{"AGENT_W", String.duplicate("b", 65_536 - 15 * 4100 - 7)}])
      {_work_item, queued} = queued!(ctx)

      assert map_size(claimed!(ctx)) == 18
      assert queue_run!(queued).state == :claimed

      {1, _rows} =
        Repo.update_all(from(v in Variable, where: v.name == "AGENT_W"),
          set: [value: String.duplicate("b", 65_536 - 15 * 4100 - 7 + 1)]
        )

      over = queued!(ctx)

      log = capture_log(fn -> assert claim(ctx) == {:ok, :none} end)

      refused!(
        ctx,
        over,
        "bytes_65537",
        "The stage did not start: its variables take 65 KiB, and a stage takes at most 64 KiB."
      )

      assert log =~ "bytes=65537"
    end
  end

  describe "the stored secrets of a run" do
    @org_session "fixture-org-session-value"
    @org_host "fixture-org-host-value"
    @workspace_shared "fixture-workspace-shared-value"
    @workspace_host "fixture-workspace-host-value"
    @target_shared "fixture-target-shared-value"
    @target_session "fixture-target-session-value"

    defp secret!(ctx, holder, name, value, source \\ nil) do
      attrs = %{name: name, value: value}
      attrs = if source, do: Map.put(attrs, :package_source, source), else: attrs

      {:ok, secret} =
        if holder == :organisation,
          do: Apiary.Secrets.create_organisation_secret(ctx.scope, attrs),
          else: Apiary.Secrets.create_secret(ctx.scope, attrs, holder)

      secret
    end

    # The run configuration a run's gateway fetches, without its labels and its about.
    defp run_configuration!(sealed) do
      {key, _seed} = sealed.secrets_key

      {:ok, %{settings: settings}} =
        Apiary.Runs.Registration.fetch(
          key,
          sealed.run.node_run_id,
          Apiary.ContractFixtures.instance_id()
        )

      settings
    end

    test "reach it from each level, the most specific winning: with hosts as credentials, without as session secrets",
         _ctx do
      # A workspace of its own: the sealed run's gateway is its first, so its pool claims
      # through it.
      %{scope: scope} = sign_up_fixture()
      {target, of} = ticket_target_fixture(scope)
      ctx = %{scope: scope, target: target, of: of}

      _org_session = secret!(ctx, :organisation, "ORG_SIGNING_KEY", @org_session)

      org_host =
        secret!(ctx, :organisation, "ORG_NPM_TOKEN", @org_host, %{
          hosts: ["npm.example.com"],
          paths: ["/npm/*"],
          scheme: "bearer",
          reads_only: true
        })

      _shared = secret!(ctx, :workspace, "SHARED_KEY", @workspace_shared)

      workspace_host =
        secret!(ctx, :workspace, "WORKSPACE_TOKEN", @workspace_host, %{
          hosts: ["pypi.example.com"],
          scheme: "bearer"
        })

      target_shared = secret!(ctx, ctx.target, "SHARED_KEY", @target_shared)
      target_session = secret!(ctx, ctx.target, "TARGET_KEY", @target_session)

      # Neither a secret of several values nor a model provider's keys is sent.
      {:ok, several} =
        Apiary.Secrets.create_secret(ctx.scope, %{
          name: "SEVERAL",
          values: [
            %{value_id: "one", value: "fixture-several-value-1"},
            %{value_id: "two", value: "fixture-several-value-2"}
          ]
        })

      {:ok, provider} =
        Apiary.Connections.create_provider(
          ctx.scope,
          %{provider: "anthropic", keys: [%{value_id: "main", value: "sk-fixture-key-0123"}]},
          :workspace
        )

      sealed =
        Apiary.SealedRunsFixtures.sealed_run_fixture(ctx.scope,
          work_item: Map.put(ctx.of, :external_ref, ticket_ref())
        )

      rows = RunSecrets.rows(sealed.run)

      assert [
               %RunSecrets{kind: :credential, name: "secret-1", placeholder: "ORG_NPM_TOKEN"} =
                 one,
               %RunSecrets{kind: :credential, name: "secret-2", placeholder: "WORKSPACE_TOKEN"} =
                 two,
               %RunSecrets{kind: :session, name: "ORG_SIGNING_KEY"},
               %RunSecrets{kind: :session, name: "SHARED_KEY"} = shared,
               %RunSecrets{kind: :session, name: "TARGET_KEY"} = target_key
             ] = rows

      assert {one.secret_id, one.steps} == {org_host.id, "read"}
      assert {two.secret_id, two.steps} == {workspace_host.id, nil}
      assert {shared.secret_id, shared.target_id} == {target_shared.id, ctx.target.id}
      assert target_key.secret_id == target_session.id

      sent = Enum.map(rows, & &1.secret_id)
      refute several.id in sent
      refute provider.secret_id in sent
      refute sealed.provider.secret_id in sent

      document = run_configuration!(sealed)
      decoded = Jason.decode!(document)

      assert Enum.take(decoded["credentials"], -2) == [
               %{
                 "name" => "secret-1",
                 "apply" => [
                   %{"hosts" => ["npm.example.com"], "scheme" => "bearer", "paths" => ["/npm/*"]}
                 ],
                 "placeholders" => ["ORG_NPM_TOKEN"],
                 "steps" => "read"
               },
               %{
                 "name" => "secret-2",
                 "apply" => [%{"hosts" => ["pypi.example.com"], "scheme" => "bearer"}],
                 "placeholders" => ["WORKSPACE_TOKEN"]
               }
             ]

      assert decoded["session_secrets"] == ["ORG_SIGNING_KEY", "SHARED_KEY", "TARGET_KEY"]
      allow_first = decoded["security_policy"]["egress"]["allow_first"]
      assert "npm.example.com" in allow_first
      assert "pypi.example.com" in allow_first

      # A secret is no variable of the run, and no value is in the document.
      refute Map.has_key?(decoded["variables"] || %{}, "SHARED_KEY")
      refute Map.has_key?(sealed.run.registration_variables, "SHARED_KEY")

      for value <- [
            @org_session,
            @org_host,
            @workspace_shared,
            @workspace_host,
            @target_shared,
            @target_session,
            "fixture-several-value-1"
          ],
          do: refute(document =~ value, value)

      assert Apiary.ForagerSchemas.validate("run-configuration.schema.json", document) == :ok
    end

    test "of the organisation reach it only where the edition seals them", ctx do
      Apiary.Edition.put_test_stub(Apiary.EditionStubs.GrantsOrganisationSecretsWithoutSealing)
      _org = secret!(ctx, :organisation, "ORG_SIGNING_KEY", @org_session)
      _workspace = secret!(ctx, :workspace, "WORKSPACE_KEY", @workspace_shared)
      {_work_item, queued} = queued!(ctx)

      {:ok, %{registered: registered}} = claim(ctx)

      assert queue_run!(queued).state == :claimed
      assert RunSecrets.session_names(RunSecrets.rows(registered)) == ["WORKSPACE_KEY"]
    end

    test "with hosts more than the 16 credentials leave room for end variables_invalid, with the count and the room",
         ctx do
      # Without a model choice, the run's credentials but its secrets are its registry
      # credential alone, where `registry` is on.
      room = if Features.on?(:registry), do: 15, else: 16

      host! = fn n ->
        number = String.pad_leading(Integer.to_string(n), 2, "0")

        secret!(ctx, :workspace, "HOST_TOKEN_#{number}", "fixture-host-value-#{number}", %{
          hosts: ["host-#{number}.example.com"],
          scheme: "bearer"
        })
      end

      for n <- 1..room, do: host!.(n)
      {_work_item, queued} = queued!(ctx)

      {:ok, %{registered: registered}} = claim(ctx)
      assert queue_run!(queued).state == :claimed
      assert length(RunSecrets.rows(registered)) == room

      host!.(room + 1)
      {_work_item, over} = queued!(ctx)

      log = capture_log(fn -> assert claim(ctx) == {:ok, :none} end)
      detail = "hosts_#{room + 1}_#{room}"

      assert %DispatchRun{
               state: :ended,
               end_cause: :variables_invalid,
               end_detail: ^detail,
               result_outcome: :error
             } = queue_run!(over)

      assert %Run{state: "failed", reason: "variables_invalid"} =
               Repo.get_by!(Run, dispatch_run_id: over.id)

      assert Repo.aggregate(RunSecrets, :count) == room

      assert [line] =
               log |> String.split("\n") |> Enum.filter(&(&1 =~ "end_cause=variables_invalid"))

      assert line =~ "hosts=#{room + 1} room=#{room}"
      refute log =~ "fixture-host-value-"
    end
  end
end
