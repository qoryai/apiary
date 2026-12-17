defmodule Apiary.Stages.StopCauseTest do
  # Why a run of a stage stopped, as an escalation shows it (`Apiary.Stages.StopCause`):
  # for a run that ended before it started, the cause, then who fixes it and where.
  use Apiary.DataCase, async: true

  import Ecto.Query, only: [from: 2]

  import Apiary.OrganisationsFixtures

  alias Apiary.Connections
  alias Apiary.Connections.Connection
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Nodes.Node
  alias Apiary.Stages.StopCause
  alias Apiary.WorkItems.WorkItem

  setup do
    %{scope: scope} = sign_up_fixture()
    workspace = scope.workspace
    organisation = scope.organisation

    work_item = %WorkItem{
      id: Ecto.UUID.generate(),
      workspace_id: workspace.id,
      organisation_id: organisation.id,
      number: 12,
      adapter_id: Ecto.UUID.generate(),
      target_collection_external_ref: "acme/web-shop",
      target_system: "git.example.com",
      target_path: "acme/web-shop"
    }

    %{work_item: work_item, ws: workspace.name, org: organisation.name, scope: scope}
  end

  defp text(cause, work_item, fields \\ [], context \\ %{}) do
    run =
      struct(
        %DispatchRun{
          id: Ecto.UUID.generate(),
          workspace_id: work_item.workspace_id,
          organisation_id: work_item.organisation_id,
          state: :ended,
          end_cause: cause
        },
        fields
      )

    StopCause.text(run, work_item, context)
  end

  test "a cause of the model choice names the owners and admins and Workspace settings › Model",
       %{work_item: work_item, ws: ws} do
    assert text(:key_gone, work_item) ==
             "The stage did not start, because the chosen model provider has no key.\n" <>
               "Owners and admins of #{ws} choose another provider on the set-up step Model, or add a key to that provider in Organisation settings › Model provider keys."

    assert text(:provider_gone, work_item) ==
             "The stage did not start, because the model provider of its model choice was removed, or no longer applies to #{ws}.\n" <>
               "Owners and admins of #{ws} choose another model provider in Workspace settings › Model."

    assert text(:runtime_unserved, work_item) =~
             "\nOwners and admins of #{ws} choose another runtime or model provider in Workspace settings › Model."

    assert text(:model_gone, work_item) =~
             "\nOwners and admins of #{ws} choose another model or effort in Workspace settings › Model."
  end

  test "a missing model key", %{work_item: work_item, ws: ws} do
    assert text(:run_refused, work_item, end_detail: "model_key_missing") ==
             "The stage did not start, because no model key is set.\n" <>
               "Owners and admins of #{ws} add a model key on the set-up step Model."
  end

  test "a ticket that is gone, and an input that breaks its rule", %{work_item: work_item} do
    assert text(:ticket_gone, work_item) ==
             "The stage did not start, because the work item's ticket is no longer in Qory Apiary.\n" <>
               "Close the work item, or take the ticket in again."

    assert text(:inputs_invalid, work_item) =~
             ~r/\AThe stage did not start, because a value in the ticket or the work item breaks a rule for the agent's input, such as its size limit.\n/

    assert text(:inputs_invalid, work_item) =~
             "\nWhoever can edit the ticket where it comes from shortens or corrects it, then takes it in again."
  end

  test "neither, of a work item taken in from a change request", %{work_item: work_item} do
    work_item = %{work_item | source_change_request_id: Ecto.UUID.generate()}

    for cause <- [:ticket_gone, :inputs_invalid],
        do: assert(text(cause, work_item) == "The stage did not start.")
  end

  # A run lost before a claim registered it is the one case with no run that built found.
  test "a failed build with no run that built found is Qory's, in the domain's words",
       %{work_item: work_item} do
    assert text(:build_failed, work_item) ==
             "The stage did not start, because Qory could not prepare the environment for repository acme/web-shop. " <>
               "Nothing in acme/web-shop needs to change."

    held = %DispatchRun{end_cause: :build_failed, updated_at: DateTime.utc_now()}
    assert StopCause.build_run(held, work_item) == nil
  end

  describe "build_failure/1" do
    # The line of each code of a build (`Apiary.Dispatches.RunEnd.build_failures/0`). A code
    # added there without its line here fails the first test.
    @lines %{
      "build_config_missing" => :config_missing,
      "build_config_refused" => :config_refused,
      "build_commands_failed" => :commands_failed,
      "build_platform_failed" => :qory,
      "prebuilt_image_too_large" => :too_large,
      "environment_image_missing" => :qory,
      "prebuild_failed" => :failed
    }

    test "maps each code of a build to its line" do
      assert Enum.sort(Map.keys(@lines)) == Enum.sort(Apiary.Dispatches.RunEnd.build_failures())

      for {code, line} <- @lines do
        assert StopCause.build_failure(%{exit_state: "failed", exit_reason: code}) == line, code
      end
    end

    test "gives no code that says the side the line of builds recorded before those codes" do
      assert StopCause.build_failure(%{exit_state: "failed", exit_reason: "prebuild_failed"}) ==
               :failed

      for code <- ~w(build_config_missing build_config_refused build_commands_failed
                     build_platform_failed) do
        refute StopCause.build_failure(%{exit_state: "failed", exit_reason: code}) == :failed,
               code
      end
    end

    test "gives Qory's line to a code that is no build's" do
      assert StopCause.build_failure(%{exit_state: "failed", exit_reason: "made_up_code"}) ==
               :qory
    end

    test "gives Qory's line to a build with no failed exit, and to no run found" do
      assert StopCause.build_failure(%{exit_state: "lost", exit_reason: nil}) == :qory
      assert StopCause.build_failure(%{workspace_id: nil, target: "acme/shop"}) == :qory
      assert StopCause.build_failure(nil) == :qory
    end

    test "failed_build?/2 is true for a failed exit with each code of a build" do
      run = %DispatchRun{environment_ref: "env-1", build_over_at: nil}

      for code <- Map.keys(@lines) do
        assert StopCause.failed_build?(%{exit_state: "failed", exit_reason: code}, run), code
      end

      refute StopCause.failed_build?(%{exit_state: "failed", exit_reason: "session_lost"}, run)
    end
  end

  test "a run variable names the variable and its rule", %{work_item: work_item, org: org} do
    work_item = %{work_item | target_system: "Not_A_Host"}

    assert text(:variables_invalid, work_item) ==
             "The stage did not start, because the address of target acme/web-shop is not a host name: use a-z, 0-9, dots and dashes, with no dot at either end and no two dots in a row.\n" <>
               "Owners and admins of #{org} check the integration that brings in target acme/web-shop in Organisation settings › Integrations."

    work_item = %{work_item | target_system: "git.example.com", target_path: "-acme/web-shop"}

    assert text(:variables_invalid, work_item) =~
             "The stage did not start, because the list of repositories that -acme/web-shop also reads is not valid"

    # No variable breaks its rule when the text is written: no variable is named.
    work_item = %{work_item | target_path: "acme/web-shop"}

    assert text(:variables_invalid, work_item) ==
             "The stage did not start, because one of its variables breaks its rule.\n" <>
               "Contact support with work item #12."
  end

  # `work_item` at `system` and `path`, of a new adapter, with the workspace's target row
  # of that adapter and collection ref, as a take in finds it.
  defp at(work_item, scope, system, path) do
    adapter_id = Apiary.WorkItemsFixtures.ticket_connection_fixture(scope).adapter_id
    work_item = %{work_item | adapter_id: adapter_id, target_system: system, target_path: path}
    target = WorkItem.target(work_item)
    _id = Apiary.Runs.Target.id_of(scope.organisation.id, scope.workspace.id, target)
    work_item
  end

  # The further repositories `paths` on the target row of `work_item`.
  defp further!(work_item, paths) do
    {1, _rows} =
      Repo.update_all(
        Apiary.Runs.Target.by_key(work_item.workspace_id, WorkItem.target(work_item)),
        set: [further_repositories: paths]
      )
  end

  test "a further repository that the target's integration does not list: the cause and the fix",
       %{work_item: work_item, ws: ws, scope: scope} do
    work_item = at(work_item, scope, "git.example.com", "acme/web-shop")
    further!(work_item, ["acme/docs"])

    assert text(:variables_invalid, work_item) ==
             "The stage did not start, because the runs of target acme/web-shop also read a repository that its integration does not list.\n" <>
               "Owners and admins of #{ws} correct the targets its runs also read, on the page of target acme/web-shop, under Targets."
  end

  test "a further repository that is the target itself: the cause and the fix",
       %{work_item: work_item, ws: ws, scope: scope} do
    work_item = at(work_item, scope, "git.example.com", "acme/web-shop")

    connection =
      Repo.one!(
        from k in Apiary.Adapters.Connection, where: k.adapter_id == ^work_item.adapter_id
      )

    # acme/mirror is a collection of the target's adapter whose target is acme/web-shop.
    Repo.insert!(%Apiary.Adapters.Collection{
      public_id: Apiary.PublicId.generate(Apiary.Adapters.Collection.prefix()),
      organisation_id: work_item.organisation_id,
      adapter_id: work_item.adapter_id,
      connection_id: connection.id,
      workspace_id: work_item.workspace_id,
      external_ref: "R_mirror",
      url: "https://git.example.com/acme/mirror",
      title: "acme/mirror",
      target_collection_external_ref: "acme/web-shop",
      target_system: "git.example.com",
      target_path: "acme/mirror",
      last_listed_at: DateTime.utc_now(:second)
    })

    further!(work_item, ["acme/mirror"])

    assert text(:variables_invalid, work_item) ==
             "The stage did not start, because target acme/web-shop is among the repositories its runs also read.\n" <>
               "Owners and admins of #{ws} correct the targets its runs also read, on the page of target acme/web-shop, under Targets."
  end

  test "variables over the count a run takes show the count, and who removes some, and where",
       %{work_item: work_item, ws: ws} do
    assert text(:variables_invalid, work_item, end_detail: "names_129") ==
             "The stage did not start: it has 129 variables, and a stage takes at most 126.\n" <>
               "Owners and admins of #{ws} remove variables on the Variables page of the workspace or its organisation, then run the stage again."

    # The run's two names count toward the contract's 128, so 127 variables are over it.
    assert text(:variables_invalid, work_item, end_detail: "names_127") =~
             "it has 127 variables, and a stage takes at most 126."
  end

  test "variables over the size a run takes show it in whole KiB, rounded up",
       %{work_item: work_item, ws: ws} do
    assert text(:variables_invalid, work_item, end_detail: "bytes_70000") ==
             "The stage did not start: its variables take 69 KiB, and a stage takes at most 64 KiB.\n" <>
               "Owners and admins of #{ws} remove variables on the Variables page of the workspace or its organisation, then run the stage again."

    # One byte over the limit reads as more than it, never as the limit.
    assert text(:variables_invalid, work_item, end_detail: "bytes_65537") =~
             "its variables take 65 KiB, and"
  end

  test "a detail of a variables refusal that is no number reads as a rule broken",
       %{work_item: work_item} do
    for detail <- ["names_", "names_many", "bytes_0", "bytes_-5", "names_12x"] do
      assert text(:variables_invalid, work_item, end_detail: detail) ==
               "The stage did not start, because one of its variables breaks its rule.\n" <>
                 "Contact support with work item #12."
    end
  end

  test "a missing model key, or a provider with no key, links the set-up step Model",
       %{work_item: work_item} do
    run = %DispatchRun{state: :ended, end_cause: :run_refused, end_detail: "model_key_missing"}
    assert StopCause.set_up_step(run) == :model
    assert StopCause.set_up_step(%DispatchRun{end_cause: :key_gone}) == :model
    assert StopCause.set_up_step(%DispatchRun{end_cause: :provider_gone}) == nil
    assert text(:key_gone, work_item) =~ "the chosen model provider has no key."
  end

  test "a gateway without stored secrets names the gateway and who adds a key, by its level",
       %{work_item: work_item, org: org, ws: ws} do
    keys = [%{allow_secrets: false}]
    instance = %Node{kind: :gateway, name: "edge-1"}

    # The context in the shape the claim passes (`Apiary.Dispatches.Handover.gateway/1`):
    # the gateway with the claim's workspace.
    context = fn gateway, keys -> %{gateway: {gateway, nil}, keys: keys} end

    # The instance's gateway is not named: the person sees neither it nor its keys.
    for keys <- [keys, [%{allow_secrets: true}]] do
      assert text(:secrets_not_allowed, work_item, [], context.(instance, keys)) ==
               "The stage did not start, because its gateway is not allowed to receive the secrets of this stage.\n" <>
                 "Contact support with work item #12."
    end

    organisation = %{instance | organisation_id: work_item.organisation_id}

    assert text(:secrets_not_allowed, work_item, [], context.(organisation, keys)) ==
             "The stage did not start, because gateway edge-1 is not allowed to receive the secrets of this stage.\n" <>
               "Owners and admins of #{org} add an access key for edge-1 with stored secrets allowed, on Gateways › edge-1 › Access key."

    workspace = %{organisation | workspace_id: work_item.workspace_id}

    assert text(:secrets_not_allowed, work_item, [], context.(workspace, keys)) ==
             "The stage did not start, because gateway edge-1 is not allowed to receive the secrets of this stage.\n" <>
               "Owners and admins of #{ws} add an access key for edge-1 with stored secrets allowed, on Machines › edge-1 › Access key."

    # Every key read after the claim allows stored secrets, on a gateway of the run's
    # organisation or workspace: a key changed after the claim.
    for gateway <- [organisation, workspace] do
      assert text(
               :secrets_not_allowed,
               work_item,
               [],
               context.(gateway, [%{allow_secrets: true}])
             ) ==
               "The stage did not start, because the access key of gateway edge-1 changed after the stage started.\n" <>
                 "Run the stage again. It then uses the current access key of edge-1."
    end

    # A gateway of another organisation may not receive the model key.
    other = %{organisation | organisation_id: Ecto.UUID.generate()}

    assert text(:secrets_not_allowed, work_item, [], context.(other, [%{allow_secrets: true}])) ==
             "The stage did not start, because the model key of its model choice may not be sent to gateway edge-1, which belongs to another organisation.\n" <>
               "Owners and admins of #{ws} choose a model provider of #{org} in Workspace settings › Model."
  end

  @tag needs: [:factory, :secrets]
  test "a provider whose key is never sealed for a gateway shows the support line",
       %{work_item: work_item, scope: scope} do
    keys = [%{value_id: "main", value: "sk-ant-fixture-main-0123456789"}]
    {:ok, provider} = Connections.create_provider(scope, %{provider: "anthropic", keys: keys})

    # A provider of a chain other than the organisation's: its key is never sealed for a
    # gateway, so another round would end the same way.
    Repo.update_all(from(c in Connection, where: c.id == ^provider.id),
      set: [chain: "operator"]
    )

    gateway = %Node{
      kind: :gateway,
      name: "edge-1",
      organisation_id: work_item.organisation_id,
      workspace_id: work_item.workspace_id
    }

    assert text(:secrets_not_allowed, work_item, [model_provider_ids: [provider.id]], %{
             gateway: {gateway, nil},
             keys: [%{allow_secrets: true}]
           }) ==
             "The stage did not start, because its gateway is not allowed to receive the secrets of this stage.\n" <>
               "Contact support with work item #12."
  end

  test "a target no collection of the workspace reaches any more", %{
    work_item: work_item,
    org: org
  } do
    assert text(:target_access_gone, work_item) ==
             "The stage did not start, because no integration of #{org} reaches target acme/web-shop.\n" <>
               "Owners and admins of #{org} connect one in Organisation settings › Integrations."
  end

  test "a write run with no work item needs one, for its branch", %{work_item: work_item} do
    assert text(:write_without_work_item, work_item) ==
             "The stage did not start, because it writes and has no work item to take its branch from.\n" <>
               "Contact support."
  end

  test "a run that may not write to the change request named for it", %{work_item: work_item} do
    assert text(:change_request_unwritable, work_item) ==
             "Qory can't change this change request."
  end

  test "a shared stage whose access no longer differs names no workflow, and runs the round again",
       %{work_item: work_item} do
    assert text(:shared_access_differs, work_item) ==
             "The stage did not start, because the workflows of the stage mix access levels that cannot share one run.\n" <>
               "Run the stage again."
  end

  test "a harness with no walk row, and an unknown cause, show the code with a description",
       %{work_item: work_item} do
    assert text(:harness_unresolved, work_item) =~
             ~r/\AQory Apiary could not read the harness of .+ \(a failure Qory Apiary has no description for\)\.\nContact support with work item #12\.\z/

    assert text(:collection_ended, work_item) ==
             "The stage ended before it started. Qory Apiary cannot describe the cause (code collection_ended).\n" <>
               "Contact support with work item #12."

    assert text(:run_refused, work_item, end_detail: "machine_busy") ==
             "The stage did not start. Qory Apiary cannot describe the cause (code machine_busy).\n" <>
               "Contact support with work item #12."
  end

  describe "a harness walk that failed" do
    @describetag needs: :factory

    # The run of a work item queued, its walk failed with `failure` at `source`.
    defp walk_failed(scope, failure, source) do
      work_item = Apiary.WorkItemsFixtures.work_item_fixture(scope)
      {:ok, run} = Repo.transact(fn -> Apiary.Dispatches.queue(work_item, 1) end)

      {1, _rows} =
        Repo.update_all(
          from(h in Apiary.Harnesses.RunHarness, where: h.dispatch_run_id == ^run.id),
          set: [state: :failed, origin: nil, failure: failure, failed_source: source]
        )

      {%{run | state: :ended, end_cause: :harness_unresolved}, work_item}
    end

    test "a private assigned source with no read token: connect an account, with the reason or without" do
      %{scope: scope} = sign_up_fixture()
      source = "https://code.example.com/acme/harness"

      {run, work_item} = walk_failed(scope, "assigned_without_token", source)

      assert StopCause.text(run, work_item) ==
               "Connect an account that can read #{source} to this organisation, then take the work item in again. #{source} is a private harness source, and the access assigned to this organisation gives runs no read token for it."

      {run, work_item} = walk_failed(scope, "assigned_gateway", source)

      assert StopCause.text(run, work_item) ==
               "Connect an account that can read #{source} to this organisation, then take the work item in again."
    end

    test "a hidden harness: no source in the token causes and the case failure" do
      %{scope: scope} = sign_up_fixture()
      ws = scope.workspace.name

      for code <- ["assigned_without_token", "assigned_gateway"] do
        {run, work_item} = walk_failed(scope, code, nil)

        assert StopCause.text(run, work_item) ==
                 "Connect an account that can read the workspace's private harness sources to this organisation, then take the work item in again.",
               code
      end

      # A hidden harness's case failure has no address to show.
      {run, work_item} = walk_failed(scope, "source_case", nil)

      assert StopCause.text(run, work_item) ==
               "Ask an owner or admin of #{ws} to write the harness sources in the case the forge names them, then take the work item in again."
    end

    test "entries the claim refused: the fix by the reason, with or without a host or a source" do
      %{scope: scope} = sign_up_fixture()
      ws = scope.workspace.name
      source = "https://code.example.com/acme/harness"

      rule! = fn run, values ->
        {1, _rows} =
          Repo.update_all(
            from(h in Apiary.Harnesses.RunHarness, where: h.dispatch_run_id == ^run.id),
            set: [failure_rule: %{"rule" => "harness_entries", "values" => values}]
          )
      end

      for {source, values, line} <- [
            {nil, %{"reason" => "overlap", "host" => "code.example.com"},
             "Take the private harness sources on code.example.com through one account, then take the work item in again. A run reads each forge through one account."},
            {nil, %{"reason" => "too_many_paths", "host" => "code.example.com"},
             "Take fewer private harness sources from code.example.com, then take the work item in again."},
            {source, %{"reason" => "path_refused"},
             "Write the path of #{source} without spaces or any of * ? # { } // .., then take the work item in again."},
            {nil,
             %{
               "reason" => "nested_sources",
               "host" => "code.example.com",
               "first" => "https://code.example.com/acme/tools",
               "second" => "https://code.example.com/acme/tools/sub"
             },
             "Take only one of https://code.example.com/acme/tools and https://code.example.com/acme/tools/sub, which nest on code.example.com, then take the work item in again."},
            {nil, %{"reason" => "integration_overlap", "host" => "code.example.com"},
             "Ask your Qory Apiary admin to update the code.example.com integration, then take the work item in again."},
            # A hidden harness shows no host and no source, and neither does a rule
            # with none.
            {nil, %{"reason" => "overlap"},
             "Ask an owner or admin of #{ws} to take the private harness sources on each forge through one account, then take the work item in again."},
            {nil, %{"reason" => "too_many_paths"},
             "Ask an owner or admin of #{ws} to take fewer private harness sources from one forge, then take the work item in again."},
            {nil, %{"reason" => "path_refused"},
             "Ask an owner or admin of #{ws} to correct the harness source addresses, then take the work item in again."},
            {nil, %{"reason" => "nested_sources"},
             "Ask an owner or admin of #{ws} to take only one of the nested private harness sources on each forge, then take the work item in again."},
            {nil, %{"reason" => "nested_sources", "host" => "code.example.com"},
             "Ask an owner or admin of #{ws} to take only one of the nested private harness sources on each forge, then take the work item in again."},
            {nil, %{"reason" => "integration_overlap"},
             "Ask your Qory Apiary admin to update the integration for this workspace's harness sources, then take the work item in again."}
          ] do
        {run, work_item} = walk_failed(scope, "harness_entries", source)
        rule!.(run, values)
        assert StopCause.text(run, work_item) == line
      end

      # A reason with no words shows the code.
      {run, work_item} = walk_failed(scope, "harness_entries", nil)
      rule!.(run, %{"reason" => "other"})
      assert StopCause.text(run, work_item) =~ "with the code harness_entries"
    end

    test "too many accounts: at most five accounts and assigned repositories" do
      %{scope: scope} = sign_up_fixture()
      {run, work_item} = walk_failed(scope, "too_many", nil)

      assert StopCause.text(run, work_item) ==
               "Take the private harness sources from at most 5 accounts and assigned repositories, then take the work item in again."

      assert StopCause.set_up_step(run) == :harness
    end

    test "a source in another letter case than the forge's: write it in the forge's case" do
      %{scope: scope} = sign_up_fixture()

      {run, work_item} =
        walk_failed(scope, "source_case", "https://code.example.com/Acme/Harness")

      {1, _rows} =
        Repo.update_all(
          from(h in Apiary.Harnesses.RunHarness, where: h.dispatch_run_id == ^run.id),
          set: [
            failure_rule: %{
              "rule" => "source_case",
              "values" => %{"canonical" => "https://code.example.com/acme/harness"}
            }
          ]
        )

      assert StopCause.text(run, work_item) ==
               "Write the harness source as https://code.example.com/acme/harness, the case the forge names it in, then take the work item in again."
    end

    test "a source at an address its repository has left: write its current address" do
      %{scope: scope} = sign_up_fixture()
      ws = scope.workspace.name

      {run, work_item} =
        walk_failed(scope, "source_moved", "https://code.example.com/acme/old-harness")

      {1, _rows} =
        Repo.update_all(
          from(h in Apiary.Harnesses.RunHarness, where: h.dispatch_run_id == ^run.id),
          set: [
            failure_rule: %{
              "rule" => "source_moved",
              "values" => %{"canonical" => "https://code.example.com/acme/harness"}
            }
          ]
        )

      assert StopCause.text(run, work_item) ==
               "Write the harness source as https://code.example.com/acme/harness, its current address on the forge, then take the work item in again."

      # A hidden harness's rule has no address.
      {run, work_item} = walk_failed(scope, "source_moved", nil)

      assert StopCause.text(run, work_item) ==
               "Ask an owner or admin of #{ws} to correct the harness source addresses, then take the work item in again."
    end

    test "a source only an item the run drops covers: the integration's fix, with its host or without" do
      %{scope: scope} = sign_up_fixture()

      {run, work_item} =
        walk_failed(scope, "integration_hosts", "https://code.example.com/acme/harness")

      {1, _rows} =
        Repo.update_all(
          from(h in Apiary.Harnesses.RunHarness, where: h.dispatch_run_id == ^run.id),
          set: [
            failure_rule: %{
              "rule" => "integration_hosts",
              "values" => %{"host" => "code.example.com"}
            }
          ]
        )

      assert StopCause.text(run, work_item) ==
               "Ask your Qory Apiary admin to update the code.example.com integration, then take the work item in again."

      # A hidden harness's rule has no host.
      {run, work_item} = walk_failed(scope, "integration_hosts", nil)

      assert StopCause.text(run, work_item) ==
               "Ask your Qory Apiary admin to update the integration for this workspace's harness sources, then take the work item in again."
    end

    test "on the workspace's choice, the fix is on the set-up step Harness" do
      %{scope: scope} = sign_up_fixture()
      ws = scope.workspace.name
      {run, work_item} = walk_failed(scope, "no_harness", nil)

      assert StopCause.text(run, work_item) ==
               "Qory Apiary could not read the harness of #{ws} (the target has no harness file, and the workspace sets no harness).\n" <>
                 "Owners and admins of #{ws} choose a harness on the set-up step Harness."

      assert StopCause.set_up_step(run) == :harness

      {run, _work_item} = walk_failed(scope, "invalid", "https://code.example.com/team/stacks")
      assert StopCause.set_up_step(run) == nil
      assert StopCause.set_up_step(%DispatchRun{end_cause: :provider_gone}) == nil
    end

    test "an address in the form user@host:path: it isn't https, and the fix is on the set-up step Harness" do
      %{scope: scope} = sign_up_fixture()
      ws = scope.workspace.name
      source = "code.example.com:acme/harness"
      {run, work_item} = walk_failed(scope, "scp_form", source)

      assert StopCause.text(run, work_item) ==
               "Qory Apiary could not read the harness #{source} (its address isn't https).\n" <>
                 "Owners and admins of #{ws} write it as an https address on the set-up step Harness."
    end

    test "a built-in harness at a branch its repository does not have: contact support, and no set-up step" do
      %{scope: scope} = sign_up_fixture()
      url = Apiary.Harnesses.Builtin.git()
      {run, work_item} = walk_failed(scope, "ref_missing", url)

      {1, _rows} =
        Repo.update_all(
          from(h in Apiary.Harnesses.RunHarness, where: h.dispatch_run_id == ^run.id),
          set: [
            failure_rule: %{
              "rule" => "claim",
              "values" => %{"url" => url, "ref" => "gone", "builtin" => true}
            }
          ]
        )

      assert StopCause.text(run, work_item) ==
               "Reading the harness from #{url} failed: the repository has no branch gone.\n" <>
                 "Contact support."

      assert StopCause.set_up_step(run) == nil
    end

    test "a harness file with hooks and no extends: the fix first, as the stop line and the whole point; another invalid rule keeps the general line" do
      %{scope: scope} = sign_up_fixture()
      source = "https://code.example.com/acme/app"

      # The rule's failure, and the stop line, which is also the point's text.
      hooks =
        for file <- ["qory.yaml", "harness.yaml"] do
          {%{"rule" => "hooks_without_extends", "values" => %{"file" => file}},
           "Add extends: with the workspace's stack to #{file}. Explore stopped: hooks run only in a harness file that extends a stack.",
           :whole}
        end

      general =
        {%{"rule" => "both_files", "values" => %{}},
         "Qory Apiary could not read the harness #{source} (it breaks the harness format).\n" <>
           "Whoever maintains the harness corrects it where it is kept.", :general}

      for {rule, line, kind} <- hooks ++ [general] do
        {run, work_item} = walk_failed(scope, "invalid", source)

        {1, _rows} =
          Repo.update_all(
            from(h in Apiary.Harnesses.RunHarness, where: h.dispatch_run_id == ^run.id),
            set: [failure_rule: rule]
          )

        assert StopCause.text(run, work_item) == line, rule["values"]["file"] || rule["rule"]
        assert StopCause.set_up_step(run) == nil

        point = run |> StopCause.parts(work_item) |> Apiary.Stages.Points.stopped()

        case kind do
          :whole ->
            assert point == [%{"text" => line, "action" => "run_again"}]

          :general ->
            assert point == [
                     %{
                       "text" =>
                         "Qory Apiary could not read the harness #{source} (it breaks the harness format).",
                       "action" => "run_again",
                       "fix" => "Whoever maintains the harness corrects it where it is kept."
                     }
                   ]
        end
      end
    end

    @tag needs: [:factory, :workflow_model]
    test "a harness file with hooks and no extends: the line names the stage the run was in" do
      %{scope: scope} = sign_up_fixture()

      stage = %{
        "id" => "st_6ns22c4pav",
        "name" => "Build",
        "inputs" => [],
        "sequence" => [%{"workflow" => "capture-demo"}],
        "outputs" => [],
        "gate" => %{"kind" => "none"}
      }

      document = %{"schema" => "qory.process/v1", "machine" => "default", "stages" => [stage]}
      {:ok, version} = Apiary.Processes.save(scope, scope.workspace, document)
      {run, work_item} = walk_failed(scope, "invalid", nil)

      {1, _rows} =
        Repo.update_all(
          from(h in Apiary.Harnesses.RunHarness, where: h.dispatch_run_id == ^run.id),
          set: [
            failure_rule: %{
              "rule" => "hooks_without_extends",
              "values" => %{"file" => "qory.yaml"}
            }
          ]
        )

      run = %{run | stage_id: stage["id"], process_version_id: version.id}

      assert StopCause.text(run, work_item) ==
               "Add extends: with the workspace's stack to qory.yaml. Build stopped: hooks run only in a harness file that extends a stack."
    end

    test "with no source shown, the line starts with a capital and the fix does not" do
      %{scope: scope} = sign_up_fixture()
      org = scope.organisation.name
      ws = scope.workspace.name
      {run, work_item} = walk_failed(scope, "not_covered", nil)

      assert StopCause.text(run, work_item) ==
               "The harness of #{ws} is not public, or does not exist, and no connection of #{org} reaches it.\n" <>
                 "Owners and admins of #{org} connect an integration that covers the harness of #{ws} in Organisation settings › Integrations."
    end

    test "with a source that is not public and no connection that reaches it" do
      %{scope: scope} = sign_up_fixture()
      org = scope.organisation.name
      source = "https://code.example.com/team/stacks"
      {run, work_item} = walk_failed(scope, "not_covered", source)

      assert StopCause.text(run, work_item) ==
               "#{source} is not public, or does not exist, and no connection of #{org} reaches it.\n" <>
                 "Owners and admins of #{org} connect an integration that covers #{source} in Organisation settings › Integrations."
    end
  end

  describe "a read-only run qory closed" do
    @describetag needs: :factory

    @wall "This stage only reads, and the machine has no wall."
    @inside "This stage only reads, and the machine runs its setup inside the agent's container."

    # The run of a work item queued, whose registered run failed with `reason` on `node`.
    defp read_run(scope, reason, node) do
      work_item = Apiary.WorkItemsFixtures.work_item_fixture(scope)
      {:ok, run} = Repo.transact(fn -> Apiary.Dispatches.queue(work_item, 1) end)

      %Apiary.Runs.Run{
        number: Apiary.RunEventsFixtures.next_run_number(run.organisation_id, run.workspace_id),
        organisation_id: run.organisation_id,
        workspace_id: run.workspace_id,
        node_run_id: run.run_id,
        dispatch_run_id: run.id,
        node_id: node && node.id,
        state: "failed",
        exit_state: "failed",
        reason: reason
      }
      |> Ecto.Changeset.change()
      |> Apiary.RunEventsFixtures.insert_run!()

      {%{run | state: :ended, end_cause: :run_ended, result_outcome: :none}, work_item}
    end

    defp words(scope, reason, node) do
      {run, work_item} = read_run(scope, reason, node)
      StopCause.text(run, work_item)
    end

    test "each reason has its fix, then its cause, on a pool of the workspace" do
      %{scope: scope} = sign_up_fixture()
      pool = Apiary.NodesFixtures.pool_fixture(scope)

      for {reason, text} <- [
            {"read_needs_wall",
             "Ask the admin of your machines to set a wall in forager.yaml, then run Explore again. " <>
               @wall},
            {"read_needs_setup_outside",
             "Ask the admin of your machines to set wall.setup to outside in forager.yaml, or remove it, then run Explore again. " <>
               @inside},
            {"read_needs_setup_removed",
             "Run Explore again. The machine did not remove the setup container, so a process in it could still write the files."}
          ] do
        assert words(scope, reason, pool) == text
      end
    end

    test "a target has its workspace's domain's word: repository, or account" do
      %{scope: scope} = sign_up_fixture()
      docker = "read_needs_no_nested_docker"

      assert words(scope, docker, nil) ==
               "Ask the admin of your machines to choose an image without nested Docker in the repository\'s environment, then run Explore again. This stage only reads, and its environment image uses nested Docker."

      {1, _rows} =
        Repo.update_all(
          from(w in Apiary.Organisations.Workspace, where: w.id == ^scope.workspace.id),
          set: [domain: "example"]
        )

      assert words(scope, docker, nil) ==
               "Ask the admin of your machines to choose an image without nested Docker in the account\'s environment, then run Explore again. This stage only reads, and its environment image uses nested Docker."
    end
  end

  describe "a run that writes and has no wall" do
    @describetag needs: :factory

    @fix "Ask the admin of your machines to set a wall in forager.yaml, then run Explore again."

    test "has its fix, then its cause, on a pool of the workspace" do
      %{scope: scope} = sign_up_fixture()
      pool = Apiary.NodesFixtures.pool_fixture(scope)

      assert words(scope, "write_needs_wall", pool) ==
               @fix <>
                 " This stage writes, and the machine has no wall."
    end

    test "splits into the cause and the fix for the escalation's point" do
      %{scope: scope} = sign_up_fixture()
      pool = Apiary.NodesFixtures.pool_fixture(scope)
      {run, work_item} = read_run(scope, "write_needs_wall", pool)

      assert StopCause.parts(run, work_item) ==
               {"This stage writes, and the machine has no wall.", @fix}
    end

    test "calls the copy by its workspace's domain's word: checkout, or copy" do
      %{scope: scope} = sign_up_fixture()
      pool = Apiary.NodesFixtures.pool_fixture(scope)

      {1, _rows} =
        Repo.update_all(
          from(w in Apiary.Organisations.Workspace, where: w.id == ^scope.workspace.id),
          set: [domain: "example"]
        )

      assert words(scope, "write_needs_wall", pool) ==
               @fix <> " This stage writes, and the machine has no wall."
    end

    test "a read-only reason is not one: a run with another reason ends without a result" do
      %{scope: scope} = sign_up_fixture()
      pool = Apiary.NodesFixtures.pool_fixture(scope)

      assert words(scope, "write_needs_something", pool) == "The stage ended without a result."
    end
  end

  describe "a run that reached its time limit" do
    @describetag needs: [:factory, :workflow_model]

    @stage "st_6ns22c4pav"

    # The run of `read_run/3` as the third attempt, in the stage `name` of a saved process.
    defp placed(scope, reason, name) do
      document = %{
        "schema" => "qory.process/v1",
        "machine" => "default",
        "stages" => [
          %{
            "id" => @stage,
            "name" => name,
            "inputs" => [],
            "sequence" => [%{"workflow" => "capture-demo"}],
            "outputs" => [],
            "gate" => %{"kind" => "none"}
          }
        ]
      }

      {:ok, version} = Apiary.Processes.save(scope, scope.workspace, document)
      {run, work_item} = read_run(scope, reason, nil)

      {%{run | attempt: 3, stage_id: @stage, process_version_id: version.id}, work_item}
    end

    test "has the attempt and the stage's name, and no fix", %{scope: scope} do
      {run, work_item} = placed(scope, "timeout", "Build")
      cause = "Attempt 3 reached its time limit, so Build has no result."

      assert StopCause.text(run, work_item) == cause
      assert StopCause.parts(run, work_item) == {cause, nil}
    end

    test "names the stage of the work item for a run with no stage", %{scope: scope} do
      {run, work_item} = placed(scope, "timeout", "Verify")
      work_item = %{work_item | stage_id: @stage}

      assert StopCause.text(%{run | stage_id: nil, process_version_id: nil}, work_item) ==
               "Attempt 3 reached its time limit, so Verify has no result."
    end

    test "says the stage for a run placed in no stage", %{scope: scope} do
      {run, work_item} = read_run(scope, "timeout", nil)
      work_item = %{work_item | stage_id: nil}
      run = %{run | attempt: 2, stage_id: nil, process_version_id: nil}

      assert StopCause.text(run, work_item) ==
               "Attempt 2 reached its time limit, so the stage has no result."
    end

    test "a lost run keeps its line", %{scope: scope} do
      {run, work_item} = placed(scope, "timeout", "Build")

      assert StopCause.text(%{run | end_cause: :lost}, work_item) ==
               "The stage stopped reporting."
    end

    test "a run with another reason keeps its line", %{scope: scope} do
      {run, work_item} = placed(scope, "no_session", "Build")

      assert StopCause.text(run, work_item) == "The stage ended without a result."
    end
  end

  describe "a run qory closed with an end code for a known cause" do
    @describetag needs: [:factory, :workflow_model]

    # The run of `read_run/3`, closed with `reason`, in the stage Build of a saved process
    # whose stage declares `outputs`.
    defp closed(scope, reason, outputs \\ [], extra \\ %{}) do
      stage =
        Map.merge(
          %{
            "id" => @stage,
            "name" => "Build",
            "inputs" => [],
            "sequence" => [%{"workflow" => "capture-demo"}],
            "outputs" => outputs,
            "gate" => %{"kind" => "none"}
          },
          extra
        )

      document = %{"schema" => "qory.process/v1", "machine" => "default", "stages" => [stage]}

      {:ok, version} = Apiary.Processes.save(scope, scope.workspace, document)
      {run, work_item} = read_run(scope, reason, nil)

      {%{run | stage_id: @stage, process_version_id: version.id}, work_item}
    end

    # The run's registered run started, and the run has a session row for each
    # `{sequence, forager_session}` of `sessions`, of the workflow capture-demo, or
    # `{sequence, forager_session, workflow}`.
    defp ran_sessions!(run, sessions) do
      {1, _rows} =
        Repo.update_all(from(r in Apiary.Runs.Run, where: r.dispatch_run_id == ^run.id),
          set: [started_at: DateTime.utc_now()]
        )

      for session <- sessions do
        {sequence, forager_session, workflow} =
          case session do
            {sequence, forager_session} -> {sequence, forager_session, "capture-demo"}
            {_sequence, _forager_session, _workflow} -> session
          end

        Repo.insert!(%Apiary.Stages.Session{
          organisation_id: run.organisation_id,
          workspace_id: run.workspace_id,
          dispatch_run_id: run.id,
          sequence: sequence,
          forager_session: forager_session,
          stage_entry: 0,
          round: 1,
          workflow: workflow
        })
      end
    end

    # The point's text on the work item page.
    defp page_line(run, work_item) do
      [%{"text" => text, "action" => "run_again"} = point] =
        run |> StopCause.parts(work_item) |> Apiary.Stages.Points.stopped()

      refute Map.has_key?(point, "fix")
      text
    end

    test "next_session_failed: after the second session, the request to start the next", %{
      scope: scope
    } do
      {run, work_item} = closed(scope, "next_session_failed")
      ran_sessions!(run, [{1, 1}, {2, 2}])

      assert page_line(run, work_item) ==
               "Build stopped after the session capture-demo (2): Qory Apiary refused or did not answer the request to start the next session. Run Build again."

      # A run placed in no stage or no version: the line opens with a capital.
      run = %{run | stage_id: nil, process_version_id: nil}
      work_item = %{work_item | stage_id: nil}

      assert page_line(run, work_item) ==
               "The stage stopped after the session capture-demo (2): Qory Apiary refused or did not answer the request to start the next session. Run the stage again."
    end

    test "next_session_failed: a session whose answer the run did not get is not counted", %{
      scope: scope
    } do
      {run, work_item} = closed(scope, "next_session_failed")

      # Qory Apiary wrote session 3 with its answer to the end of session 2, but the run's
      # events started only sessions 1 and 2.
      ran_sessions!(run, [{1, 1}, {2, 2}, {3, nil}])
      registered = Repo.get_by!(Apiary.Runs.Run, dispatch_run_id: run.id)

      Apiary.RunEventsFixtures.events_fixture(registered, [
        {1, "session.started", Apiary.RunEventsFixtures.session_started_data()},
        {2, "session.started", Apiary.RunEventsFixtures.session_started_data(%{"session" => 2})}
      ])

      assert page_line(run, work_item) ==
               "Build stopped after the session capture-demo (2): Qory Apiary refused or did not answer the request to start the next session. Run Build again."
    end

    test "next_session_failed: after a gap, the place of the last session the run page lists",
         %{scope: scope} do
      {run, work_item} = closed(scope, "next_session_failed")
      ran_sessions!(run, [{1, 1}, {2, 2}, {3, 5}])
      registered = Repo.get_by!(Apiary.Runs.Run, dispatch_run_id: run.id)

      # Session 3 is bare, which the run page lists no row for; 4 is an agent hook's. The
      # page lists four sessions.
      Apiary.RunEventsFixtures.events_fixture(
        registered,
        for {{n, bare}, i} <-
              Enum.with_index([{1, false}, {2, false}, {3, true}, {4, false}, {5, false}], 1) do
          data = if bare, do: %{"session" => n, "bare" => true}, else: %{"session" => n}
          {i, "session.started", Apiary.RunEventsFixtures.session_started_data(data)}
        end
      )

      assert page_line(run, work_item) ==
               "Build stopped after the session capture-demo (4): Qory Apiary refused or did not answer the request to start the next session. Run Build again."
    end

    test "next_session_failed: names the session as the run page does, with its count", %{
      scope: scope
    } do
      {run, work_item} = closed(scope, "next_session_failed")

      :ok =
        Apiary.Processes.record_declared(scope.workspace, %{
          "plan-implementation" => %{access: :read, name: "Plan implementation"},
          "write-checks" => %{access: :read, name: "Write the checks"}
        })

      # The third session runs the first workflow again.
      ran_sessions!(run, [
        {1, 1, "plan-implementation"},
        {2, 2, "write-checks"},
        {3, 3, "plan-implementation"}
      ])

      registered = Repo.get_by!(Apiary.Runs.Run, dispatch_run_id: run.id)

      Apiary.RunEventsFixtures.events_fixture(
        registered,
        for n <- 1..3 do
          {n, "session.started", Apiary.RunEventsFixtures.session_started_data(%{"session" => n})}
        end
      )

      assert page_line(run, work_item) ==
               "Build stopped after the session Plan implementation (2): Qory Apiary refused or did not answer the request to start the next session. Run Build again."
    end

    test "next_session_failed: with no events, names the session from its records", %{
      scope: scope
    } do
      {run, work_item} = closed(scope, "next_session_failed")
      ran_sessions!(run, [{1, 1}, {2, 2}])
      registered = Repo.get_by!(Apiary.Runs.Run, dispatch_run_id: run.id)

      # Retention deleted the events; the records keep each session's workflow.
      for {number, workflow} <- [{1, "write-checks"}, {2, "write-checks"}] do
        Repo.insert!(%Apiary.Runs.SessionRecord{
          organisation_id: run.organisation_id,
          workspace_id: run.workspace_id,
          run_id: registered.id,
          dispatch_run_id: run.id,
          work_item_id: run.work_item_id,
          session_number: number,
          workflow: workflow
        })
      end

      assert page_line(run, work_item) ==
               "Build stopped after the session write-checks (2): Qory Apiary refused or did not answer the request to start the next session. Run Build again."
    end

    test "ticket_gone and inputs_invalid, of a work item taken in from a change request: the session it ended after",
         %{scope: scope} do
      {run, work_item} = closed(scope, "next_session_failed")
      ran_sessions!(run, [{1, 1}, {2, 2}])
      work_item = %{work_item | source_change_request_id: Ecto.UUID.generate()}

      for cause <- [:ticket_gone, :inputs_invalid] do
        assert StopCause.text(%{run | end_cause: cause}, work_item) ==
                 "The stage ended after the session capture-demo (2)."
      end
    end

    test "a session with no workflow keeps its number", %{scope: scope} do
      {run, work_item} = closed(scope, "next_session_failed")
      ran_sessions!(run, [{1, 1}])
      registered = Repo.get_by!(Apiary.Runs.Run, dispatch_run_id: run.id)

      # Retention deleted the events; the record has no workflow.
      Repo.insert!(%Apiary.Runs.SessionRecord{
        organisation_id: run.organisation_id,
        workspace_id: run.workspace_id,
        run_id: registered.id,
        dispatch_run_id: run.id,
        work_item_id: run.work_item_id,
        session_number: 1,
        workflow: nil
      })

      assert page_line(run, work_item) ==
               "Build stopped after session 1: Qory Apiary refused or did not answer the request to start session 2. Run Build again."

      work_item = %{work_item | source_change_request_id: Ecto.UUID.generate()}

      assert StopCause.text(%{run | end_cause: :ticket_gone}, work_item) ==
               "The stage ended after session 1."
    end

    test "next_session_failed: a run of a stage without shared_run, of a work item with a change request",
         %{scope: scope} do
      {run, work_item} = closed(scope, "next_session_failed")
      Apiary.DeliveryFixtures.change_request_fixture(work_item)

      {1, _rows} =
        Repo.update_all(from(d in Apiary.Dispatches.DispatchRun, where: d.id == ^run.id),
          set: [explore: false]
        )

      # The claim kept the run's one session, and the run reported its end.
      ran_sessions!(run, [{1, 1}])

      assert page_line(%{run | explore: false}, work_item) ==
               "Build stopped after the session capture-demo: Qory Apiary refused or did not answer the request to start the next session. Run Build again."
    end

    for shared? <- [true, false] do
      test "next_session_failed: a run whose request before the first session failed (shared_run #{shared?})",
           %{scope: scope} do
        extra = if unquote(shared?), do: %{"shared_run" => true}, else: %{}
        {run, work_item} = closed(scope, "next_session_failed", [], extra)

        # A stage without shared_run keeps a session for a work item with a change request.
        unless unquote(shared?), do: Apiary.DeliveryFixtures.change_request_fixture(work_item)

        {1, _rows} =
          Repo.update_all(from(d in Apiary.Dispatches.DispatchRun, where: d.id == ^run.id),
            set: [explore: false]
          )

        run = %{run | explore: false}

        # The claim kept the first session; the run reported and started none.
        ran_sessions!(run, [{1, nil}])
        assert Apiary.Stages.ended_after_session(run) == nil

        assert page_line(run, work_item) ==
                 "The run stopped: Qory Apiary refused or did not answer the request to start the first session."

        # The same run, ended for its ticket or its input, did not start.
        assert StopCause.text(%{run | end_cause: :ticket_gone}, work_item) =~
                 "The stage did not start, because the work item's ticket is no longer in Qory Apiary."

        assert StopCause.text(%{run | end_cause: :inputs_invalid}, work_item) =~
                 "The stage did not start, because a value in the ticket or the work item breaks a rule"
      end
    end

    test "next_session_failed: a run with no session has the line of a run with no result", %{
      scope: scope
    } do
      {run, work_item} = closed(scope, "next_session_failed")

      assert StopCause.text(run, work_item) == "The stage ended without a result."
    end

    test "outputs_invalid: names the stage's one output", %{scope: scope} do
      {run, work_item} =
        closed(scope, "outputs_invalid", [%{"type" => "walkthrough", "required" => true}])

      assert page_line(run, work_item) ==
               "The run stopped: before sending its work, because the output walkthrough is missing or does not match its type."
    end

    test "outputs_invalid: names the output that the run's end names", %{scope: scope} do
      {run, work_item} =
        closed(scope, "outputs_invalid", [%{"type" => "walkthrough", "required" => true}])

      registered = Repo.get_by!(Apiary.Runs.Run, dispatch_run_id: run.id)

      Apiary.RunEventsFixtures.events_fixture(registered, [
        {1, "run.exited",
         %{
           "state" => "failed",
           "reason" => "outputs_invalid",
           "exit_code" => 1,
           "outputs" => ["release-notes"]
         }}
      ])

      assert {:ok, %Apiary.Runs.Run{exit_outputs: ["release-notes"]}} =
               Apiary.Runs.Projector.project(registered)

      assert Repo.get!(Apiary.Runs.Run, registered.id).exit_outputs == ["release-notes"]

      assert page_line(run, work_item) ==
               "Build stopped before sending its work: the output release-notes is missing or does not match its type. Run Build again."

      # A run placed in no stage or no version: the line opens with a capital.
      run = %{run | stage_id: nil, process_version_id: nil}
      work_item = %{work_item | stage_id: nil}

      assert page_line(run, work_item) ==
               "The stage stopped before sending its work: the output release-notes is missing or does not match its type. Run the stage again."
    end

    test "outputs_invalid: lists the stage's outputs, in their order", %{scope: scope} do
      outputs = [
        %{"type" => "walkthrough", "required" => true},
        %{"type" => "decision-record", "required" => false}
      ]

      {run, work_item} = closed(scope, "outputs_invalid", outputs)

      assert page_line(run, work_item) ==
               "The run stopped: before sending its work, because one of its outputs (walkthrough, decision-record) is missing or does not match its type."
    end

    test "outputs_invalid: a stage with no output known says an output", %{scope: scope} do
      {run, work_item} = closed(scope, "outputs_invalid")

      assert page_line(run, work_item) ==
               "The run stopped: before sending its work, because an output is missing or does not match its type."

      # A run placed in no stage or no version.
      run = %{run | stage_id: nil, process_version_id: nil}
      work_item = %{work_item | stage_id: nil}

      assert page_line(run, work_item) ==
               "The run stopped: before sending its work, because an output is missing or does not match its type."
    end

    test "run_api_failed: a call from qory to Qory Apiary failed", %{scope: scope} do
      {run, work_item} = closed(scope, "run_api_failed")

      assert page_line(run, work_item) ==
               "Build stopped: a call from qory to Qory Apiary failed. Run Build again."

      # A run placed in no stage or no version: the line opens with a capital.
      run = %{run | stage_id: nil, process_version_id: nil}
      work_item = %{work_item | stage_id: nil}

      assert page_line(run, work_item) ==
               "The stage stopped: a call from qory to Qory Apiary failed. Run the stage again."
    end
  end

  describe "a run whose harness has no skill for its workflow" do
    @describetag needs: :factory

    # The run of a work item queued, its walk resolved with `walk`, and its registered run
    # failed with `reason`.
    defp gap(scope, walk, reason \\ "workflow_not_in_harness") do
      work_item = Apiary.WorkItemsFixtures.work_item_fixture(scope)
      {:ok, run} = Repo.transact(fn -> Apiary.Dispatches.queue(work_item, 1) end)

      {1, _rows} =
        Repo.update_all(
          from(h in Apiary.Harnesses.RunHarness, where: h.dispatch_run_id == ^run.id),
          set: Keyword.merge([state: :resolved, workflow: "explore-a-ticket"], walk)
        )

      %Apiary.Runs.Run{
        number: Apiary.RunEventsFixtures.next_run_number(run.organisation_id, run.workspace_id),
        organisation_id: run.organisation_id,
        workspace_id: run.workspace_id,
        node_run_id: run.run_id,
        dispatch_run_id: run.id,
        state: "failed",
        exit_state: "failed",
        reason: reason
      }
      |> Ecto.Changeset.change()
      |> Apiary.RunEventsFixtures.insert_run!()

      run = %{run | state: :ended, end_cause: :run_ended, result_outcome: :none}
      {run, %{work_item | target_path: "acme/web-shop"}}
    end

    test "names the workflow and where the harness comes from, by the walk's origin" do
      %{scope: scope} = sign_up_fixture()
      {:ok, choice} = Apiary.Stacks.Sources.choose(scope, :qory)
      missing = "The harness has no skill for workflow explore-a-ticket."

      {run, work_item} = gap(scope, origin: :file)

      assert StopCause.text(run, work_item) ==
               missing <>
                 " The harness comes from the harness file at the root of repository acme/web-shop."

      base = %{"git" => "https://code.example.com/acme/harness", "ref" => "main"}

      for {extends, from} <- [
            {Map.put(base, "stack", "triage"), " stack triage."},
            {Map.put(base, "path", "stacks/web"), " folder stacks/web."}
          ] do
        {run, work_item} =
          gap(scope, origin: :setting, stack_id: choice.id, document: %{"extends" => extends})

        assert StopCause.text(run, work_item) ==
                 missing <>
                   " The harness comes from https://code.example.com/acme/harness," <> from
      end

      {run, work_item} =
        gap(scope, origin: :setting, stack_id: choice.id, document: %{"extends" => base})

      assert StopCause.text(run, work_item) ==
               missing <> " The harness comes from https://code.example.com/acme/harness."

      {run, work_item} =
        gap(scope,
          origin: :setting,
          stack_id: choice.id,
          document: %{"modules" => [%{"name" => "core"}]}
        )

      assert StopCause.text(run, work_item) ==
               missing <> " The harness is the workspace's harness."

      {run, work_item} = gap(scope, origin: :setting, document: %{"extends" => base})
      assert StopCause.text(run, work_item) == missing <> " The harness is the Qory harness."

      # A hidden harness shows no source.
      {run, work_item} = gap(scope, origin: :file, harness_hidden: true)
      assert StopCause.text(run, work_item) == missing
    end

    test "a target has its workspace's domain's word: account in the example domain" do
      %{scope: scope} = sign_up_fixture()

      {1, _rows} =
        Repo.update_all(
          from(w in Apiary.Organisations.Workspace, where: w.id == ^scope.workspace.id),
          set: [domain: "example"]
        )

      {run, work_item} = gap(scope, origin: :file)

      assert StopCause.text(run, work_item) ==
               "The harness has no skill for workflow explore-a-ticket. The harness comes from the harness file at the root of account acme/web-shop."
    end

    test "any other reason is a run that ended without a result" do
      %{scope: scope} = sign_up_fixture()
      {run, work_item} = gap(scope, [origin: :file], "no_session")
      assert StopCause.text(run, work_item) == "The stage ended without a result."
    end
  end
end
