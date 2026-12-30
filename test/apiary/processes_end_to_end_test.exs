defmodule Apiary.ProcessesEndToEndTest do
  # The processes of the software factory's process file, end to end, with no stub:
  # an adapter signs its events (`POST /v1/work-item-events`); a gateway claims, attaches
  # and ends each run and signs every run API request, `next-session` included, as qory
  # sends them; people act through the stage runner (`Apiary.Stages`). The file is a
  # `qory.process/v2` document with the processes of the harness's
  # `modules/software-factory/process.yaml` at commit fa823190, saved.
  #
  # Deliver, the taken-in process: Build, with no gate, then Verify and Release, each with
  # a person's gate. The processes that start on an event or a note, each of one stage
  # with no gate: Resolve conflicts, Analyze feedback, Fix failed checks and Update from
  # base, whose stage has no workflow. Every case starts with a work item whose runs went
  # through Build and Verify, and whose change request is the adapter's `#34`.
  #
  #   1. At Release's gate, the adapter reports a conflict: a run of Resolve conflicts
  #      starts. qory's merge at session 0 stops on conflicts; resolve-conflicts runs,
  #      makes a new version of the change and passes on a clean merge; the run ends. The
  #      adapter clears the conflict. The work item stays at Release, Verify does not run
  #      again, the gate shows the change, and Approve covers the new version.
  #   2. At Verify's gate, a member's note starts Analyze feedback. Its `passed` keeps the
  #      work item at Verify. A second note's `changes-requested` moves it to Build, as the
  #      process's `then` names, and it goes through Verify again.
  #   3. At Release's gate, the base fails and then the change's checks fail: the run of
  #      Fix failed checks waits, and no claim takes it. A member's note starts Analyze
  #      feedback in a run of its own, with its base merge held, and the checks stay open;
  #      after it, a run for the checks waits again. Once the adapter clears the base, it
  #      runs fix-failed-checks.
  #   4. At Release's gate, the adapter reports the change out of date: a run of Update
  #      from base starts. qory merges the base at session 0, and the run ends with no
  #      session. A clean merge handles the record. On a conflict, a run of Resolve
  #      conflicts goes first; then Update from base runs again, merges cleanly and
  #      handles the record.
  #   5. The adapter lists the change kind `pull-request`, so each version of the change
  #      is sent to its change feed, and the adapter replies to the entries. Build's
  #      approval sends the first version with `handed_over` false. Release, the stage
  #      with `hands_over`, writes the entry again with `handed_over` true. Then either:
  #      a run of Resolve conflicts at Release makes a new version, which Release's
  #      Approve sends with `handed_over` true, with no entry in between; or a note at
  #      Release whose Analyze feedback asks for changes moves the work item to Build,
  #      and the entry is written again with `handed_over` false. Every entry has
  #      `must_understand` `["/handed_over"]`.
  #   6. A comment that no member acts on starts the next run of Build.
  #   7. The workflow of Verify has the level write-no-push, and its run merges the base
  #      before its first session: it starts at Build's commit, pushes the merge, and holds
  #      the branch until it ends. On a conflict it runs no session, and Verify starts
  #      again after a run of Resolve conflicts.
  #   8. The documents of each run of a process that an event or a note starts have
  #      `unfinished_held` true, however the run started: an event, a note, a member, an
  #      answer or a continuation. The runs of Deliver, one that Analyze feedback sent the
  #      work item back to included, and of a process that only a member starts, have none.
  #   9. Resolve conflicts ends `changes-requested` with a `go_back` point: its `then` moves
  #      the work item back to Build, never forward, and Build's runs read that verdict
  #      until Build's gate passes.
  #  10. A new version of the file is saved while a run of Fix failed checks waits: the run
  #      waits on in the new version, and the stage goes on as it was. It ends where the
  #      new version has no Fix failed checks, or not the stage of the work item.
  #
  # The harness walk is not under test: each run's walk is written resolved, as its job
  # writes it after reading the target's harness file (`@walk`). The type `pull-request`
  # is a workspace type that the process version's template delivers. In cases 1 to 4 the
  # change request `#34` is a stored row: the adapter lists no change kind, so no version
  # is sent. In case 5 the send opens the row, and the adapter's reply
  # (`/v1/work-items/changes/submitted`) gives it the ref `34`.
  #
  # Not async: the store's folder and the modules the stage runner and the run API call
  # are the application's settings.
  use ApiaryWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest, only: [live: 2]
  import Apiary.ContractFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.WorkflowEndToEnd

  alias Apiary.{Dispatches, Processes, Repo, Stages, WorkItems}
  alias Apiary.Artifacts.{Delivery, Version}
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Facts.Fact
  alias Apiary.Nodes.Node
  alias Apiary.Runs.Run
  alias Apiary.Stages.{Escalation, GateDecision, Session}
  alias Apiary.WorkItems.WorkItem

  @moduletag needs: [:workflow_model, :factory]
  @moduletag :tmp_dir

  # The processes and stages of the software factory's file (harness fa823190). Shape is in
  # the file of `with_shape/1` alone.
  @deliver "pr_7whv0xsbsg"
  @shape "st_p9w5cvh311"
  @build "st_6ns22c4pav"
  @verify "st_m1mqbeywdg"
  @release "st_k9kpv17xmy"
  @conflicts "pr_8htn51amwd"
  @resolve_stage "st_7j81k6kkdz"
  @feedback "pr_sh3kxwa7kb"
  @checks "pr_1s52kpm3y1"
  @update "pr_mk63qn1fdz"
  @update_stage "st_2p9202s6j9"

  @collection "R_1001"
  @ref "34"
  @draft String.duplicate("d", 40)
  @base String.duplicate("b", 40)
  @merged String.duplicate("c", 40)

  # A run's harness walk as its job writes it once it read the target's harness file: the
  # level write, and the level of each workflow of the other processes, as the software
  # stack of that harness declares it (stacks/software/qory-stack.yaml).
  @walk [
    origin: :file,
    target_version: String.duplicate("0a", 20),
    access_level: :write,
    workflow_levels: %{
      "resolve-conflicts" => :write,
      "analyze-feedback" => :write,
      "fix-failed-checks" => :write
    }
  ]

  # The walk of a run of Verify, whose workflow has the level write-no-push (case 7).
  @verify_walk Keyword.merge(@walk,
                 access_level: :write_no_push,
                 workflow_levels: %{"verify-implementation" => :write_no_push}
               )

  @vendored Path.expand("../fixtures/contract", __DIR__)

  # The run contract's schemas by their URL: the vendored ones, and Forager's from its
  # contract directory (`Apiary.ContractFixtures.contract_dir/0`). Nothing is fetched.
  defmodule Resolver do
    @moduledoc false
    @behaviour JSV.Resolver

    @impl JSV.Resolver
    def resolve("https://qory.dev/contracts/" <> path, roots) do
      Enum.find_value(roots, {:error, {:not_vendored, path}}, fn root ->
        case File.read(Path.join(root, path)) do
          {:ok, json} -> Jason.decode(json)
          _none -> nil
        end
      end)
    end

    def resolve(url, _roots), do: {:error, {:not_vendored, url}}
  end

  setup %{tmp_dir: tmp_dir} do
    put_env(:artifacts_dir, Path.join(tmp_dir, "store"))
    put_env(Apiary.Stages.Artifacts, Apiary.Artifacts)
    put_env(ApiaryWeb.Contract.RunApi.Boundary, [])

    unique = System.unique_integer([:positive])

    %{scope: scope} =
      sign_up_fixture(%{email: "dana-#{unique}@example.com", organisation_name: "Acme #{unique}"})

    # The adapter of the work item's ticket and change request: connected, with a key
    # that signs its events, and the event kinds of the integrations contract.
    %{adapter: adapter, access_key: key, pair: pair} =
      Apiary.NodesFixtures.connectable_adapter_fixture()

    adapter = Apiary.NodesFixtures.describe_source(adapter, "example-source-events.json")
    {connection, _nonce} = Apiary.NodesFixtures.connection_fixture(scope, adapter, :connected)

    %{
      scope: scope,
      place: Apiary.DispatchedRunsFixtures.handover_place_fixture(scope),
      adapter: adapter,
      adapter_key: {key, pair.secret},
      connection: connection
    }
  end

  ## The tests

  test "1. a conflict at Release's gate is resolved in one run; Approve covers the new version",
       ctx do
    ctx = at_release!(ctx)
    %{scope: scope} = ctx
    verify_runs = stage_runs(ctx.work_item, @verify)

    event!(ctx, "change.conflicted", "open")
    assert_place(reload(ctx.work_item), @release, :at_gate, 1)
    assert %DispatchRun{list_entry_id: @conflicts} = waiting(ctx)

    run = claim!(ctx, @walk)

    # The run's documents name its process, what started it and the place it writes.
    assert %{
             "process" => %{"id" => @conflicts, "stage" => "st_7j81k6kkdz"},
             "trigger" => "event",
             "started_by" => %{"event" => "change.conflicted"},
             "write_place" => %{"collection" => @collection, "kind" => "work_branch"},
             "shared_run" => true
           } = documents(run)

    # qory's merge at session 0 stops on conflicts: resolve-conflicts runs first.
    assert %{"next" => "session", "session" => 1, "workflow" => "resolve-conflicts"} =
             next!(ctx, run, %{
               "session" => 0,
               "state" => nil,
               "reason" => nil,
               "base" => "conflicted",
               "base_version" => @base
             })

    pushed = push_change!(ctx, run, "Gift cards, merged with the newer checkout")
    verdict!(ctx, run, %{"verdict" => "passed"})

    # The merge before the run ends is clean, on the version the session made: the run
    # ends.
    assert next!(ctx, run, %{
             "session" => 1,
             "state" => "succeeded",
             "reason" => nil,
             "draft_version" => @draft,
             "base" => "merged",
             "base_version" => @base
           }) == %{"next" => "end"}

    assert %Fact{handled_at: %DateTime{}} = fact("change.conflicted")
    event!(ctx, "change.conflicted", "cleared")
    assert %Fact{state: :cleared} = fact("change.conflicted")
    end_run!(ctx, run)

    # The work item stays at Release, and Verify does not run again.
    work_item = reload(ctx.work_item)
    assert_place(work_item, @release, :at_gate, 1)
    assert stage_runs(work_item, @verify) == verify_runs
    assert Enum.all?(runs(work_item), &(&1.state == :ended))

    # The session and its verdict keep the version of the change it ended on.
    dispatch_run = Repo.get!(DispatchRun, run.dispatch_run_id)

    assert %{draft_version: @draft} =
             Stages.Artifacts.newest_of_run(dispatch_run, "verdict", "main")

    assert %Session{draft_version: @draft, base: "merged", workflow: "resolve-conflicts"} =
             Repo.get_by!(Session, dispatch_run_id: dispatch_run.id, sequence: 1)

    # The run made the change's second version, after the one of Build's run.
    version = Repo.get_by!(Version, public_id: pushed["version"]["id"])
    assert version.number == 2

    # The gate shows what the run of Resolve conflicts changed since Dana approved Verify.
    assert %{
             stage_id: @verify,
             user_id: user_id,
             runs: [
               %{
                 number: number,
                 version: version_id,
                 merged: true,
                 sessions: [%{process: "Resolve conflicts", list_entry_id: @conflicts}]
               }
             ]
           } =
             Stages.changes_since(
               work_item,
               Stages.Artifacts.list(work_item),
               nil,
               Processes.version_for(work_item)
             )

    assert {user_id, number, version_id} == {scope.user.id, run.number, version.public_id}

    # Approve covers the new version, not the first.
    {:ok, _work_item} = Stages.approve(scope, work_item, nil, expect_stage: @release)
    assert [%GateDecision{versions: [^version_id]}] = decisions(work_item, @release)
    refute version_id == ctx.first_change.public_id
  end

  test "2. a note at Verify's gate: passed keeps the work item there; changes-requested moves it to Build",
       ctx do
    ctx = at_verify!(ctx)

    # The first note: Analyze feedback passes, and the work item stays at Verify.
    {:ok, _work_item} = note!(ctx, @verify, "Round the gift card total down.")
    assert_place(reload(ctx.work_item), @verify, :at_gate, 1)
    assert %DispatchRun{list_entry_id: @feedback} = waiting(ctx)

    run = claim!(ctx, @walk)

    assert %{"process" => %{"id" => @feedback}, "trigger" => "feedback"} = documents(run)
    assert %{"workflow" => "analyze-feedback", "session" => 1} = first_session!(ctx, run)
    verdict!(ctx, run, %{"verdict" => "passed"})
    assert next!(ctx, run, ended(1)) == %{"next" => "end"}
    end_run!(ctx, run)

    work_item = reload(ctx.work_item)
    assert_place(work_item, @verify, :at_gate, 1)
    assert Enum.all?(runs(work_item), &(&1.state == :ended))
    assert length(stage_runs(work_item, @verify)) == 1

    # The second note: Analyze feedback asks for changes, and its `then` moves the work
    # item to Build, whose run starts.
    {:ok, _work_item} = note!(ctx, @verify, "Show both gift cards on the receipt.")
    run = claim!(ctx, @walk)
    assert %{"workflow" => "analyze-feedback"} = first_session!(ctx, run)
    verdict!(ctx, run, %{"verdict" => "changes-requested"})
    assert next!(ctx, run, ended(1)) == %{"next" => "end"}
    end_run!(ctx, run)

    work_item = reload(ctx.work_item)
    assert %WorkItem{stage_id: @build, stage_state: :running} = work_item

    assert %DispatchRun{state: :waiting, stage_id: @build, list_entry_id: nil} =
             newest_run(work_item)

    # Build's run passes, and the work item goes through Verify again.
    assert pass!(ctx)
    assert_place(reload(work_item), @verify, :running, 1)
    assert pass!(ctx)
    assert_place(reload(work_item), @verify, :at_gate, 1)
    assert length(stage_runs(work_item, @verify)) == 2
  end

  test "3. a red base holds the run for failing checks until the base clears",
       ctx do
    ctx = at_release!(ctx)

    # The base fails, then the change's checks: the run of Fix failed checks waits, and no
    # claim takes it.
    event!(ctx, "change.base_failed", "open")
    event!(ctx, "change.checks_failed", "open")
    held = waiting(ctx)
    assert %DispatchRun{list_entry_id: @checks} = held
    no_claim!(ctx)

    # A member's note starts Analyze feedback in a run of its own, which merges no base,
    # and the checks stay open.
    {:ok, _work_item} = note!(ctx, @release, "Keep the old receipt layout.")
    run = claim!(ctx, @walk)
    refute run.dispatch_run_id == held.id
    assert %{"process" => %{"id" => @feedback}, "base_held" => true} = documents(run)

    assert %{"workflow" => "analyze-feedback", "session" => 1} =
             next!(ctx, run, %{"session" => 0, "state" => nil, "reason" => nil})

    verdict!(ctx, run, %{"verdict" => "passed"})
    assert next!(ctx, run, ended(1)) == %{"next" => "end"}
    end_run!(ctx, run)
    assert %Fact{state: :open, handled_at: nil} = fact("change.checks_failed")
    assert_place(reload(ctx.work_item), @release, :at_gate, 1)

    # The base is still red: a run for the checks waits again.
    held = waiting(ctx)
    assert %DispatchRun{list_entry_id: @checks} = held
    no_claim!(ctx)

    # The adapter clears the base: a claim takes the run, and it runs fix-failed-checks.
    event!(ctx, "change.base_failed", "cleared")
    run = claim!(ctx, @walk)
    assert run.dispatch_run_id == held.id
    refute documents(run)["base_held"]
    assert %{"workflow" => "fix-failed-checks", "session" => 1} = first_session!(ctx, run)
  end

  describe "4. an out-of-date change at Release's gate starts a run of Update from base" do
    test "whose clean merge handles the record", ctx do
      {ctx, run} = out_of_date!(ctx)
      assert next!(ctx, run, merge("merged")) == %{"next" => "end"}
      end_run!(ctx, run)

      assert %Fact{handled_at: %DateTime{}} = fact("change.out_of_date")
      assert_place(reload(ctx.work_item), @release, :at_gate, 1)
    end

    test "whose conflict passes the record to a run of Resolve conflicts", ctx do
      {ctx, run} = out_of_date!(ctx)
      assert next!(ctx, run, merge("conflicted")) == %{"next" => "end"}
      end_run!(ctx, run)

      assert %Fact{handled_at: nil} = fact("change.out_of_date")

      # The next claim takes the run of Resolve conflicts, which resolves the conflict.
      run = claim!(ctx, @walk)
      assert %{"process" => %{"id" => @conflicts}} = documents(run)

      assert %{"session" => 1, "workflow" => "resolve-conflicts"} =
               next!(ctx, run, merge("conflicted"))

      push_change!(ctx, run, "Gift cards, merged with the newer checkout")
      verdict!(ctx, run, %{"verdict" => "passed"})

      assert next!(ctx, run, %{
               "session" => 1,
               "state" => "succeeded",
               "reason" => nil,
               "draft_version" => @draft,
               "base" => "merged",
               "base_version" => @base
             }) == %{"next" => "end"}

      end_run!(ctx, run)

      # Then the waiting run of Update from base merges the base cleanly, and handles the
      # record.
      run = claim!(ctx, @walk)
      assert %{"process" => %{"id" => @update}} = documents(run)
      assert next!(ctx, run, merge("merged")) == %{"next" => "end"}
      end_run!(ctx, run)
      assert %Fact{handled_at: %DateTime{}} = fact("change.out_of_date")
    end
  end

  test "the header says Queued while the run of a process waits, and Running while it runs",
       ctx do
    # Resolve conflicts passed starts Fix failed checks.
    then = %{"passed" => %{"process" => @checks, "stage" => "st_dv07zvw92x"}}

    document =
      update_in(document(), ["processes", Access.filter(&(&1["id"] == @conflicts))], fn process ->
        Map.put(process, "then", then)
      end)

    ctx = at_release!(Map.put(ctx, :document, document))
    event!(ctx, "change.conflicted", "open")
    run = claim!(ctx, @walk)
    assert %{"workflow" => "resolve-conflicts"} = next!(ctx, run, merge("conflicted"))
    assert header_lines(ctx) == ["Resolve conflicts · Running"]

    push_change!(ctx, run, "Gift cards, merged with the newer checkout")
    verdict!(ctx, run, %{"verdict" => "passed"})
    merged = Map.merge(merge("merged"), %{"session" => 1, "state" => "succeeded"})
    assert next!(ctx, run, Map.put(merged, "draft_version", @draft)) == %{"next" => "end"}
    end_run!(ctx, run)
    assert %DispatchRun{list_entry_id: @checks} = waiting(ctx)
    assert header_lines(ctx) == ["Fix failed checks · Queued"]

    run = claim!(ctx, @walk)
    assert %{"workflow" => "fix-failed-checks"} = first_session!(ctx, run)
    assert header_lines(ctx) == ["Fix failed checks · Running"]
  end

  # The lines of the work item's header for its processes other than the taken-in one.
  defp header_lines(%{scope: scope, work_item: work_item} = ctx) do
    path = ~p"/#{scope.organisation}/#{scope.workspace}/work/#{work_item.number}"
    {:ok, _view, html} = ctx.conn |> log_in_user(scope.user) |> live(path)

    for line <- html |> LazyHTML.from_document() |> LazyHTML.query("#work-item-head-meta ~ p"),
        do: line |> LazyHTML.text() |> String.split() |> Enum.join(" ")
  end

  describe "5. the change request entries say whether the change is handed over" do
    test "from Release on, and a resolved conflict there keeps it so", ctx do
      {ctx, cursor} = handed_over!(ctx)

      # A run of Resolve conflicts at Release makes a new version of the change.
      event!(ctx, "change.conflicted", "open")
      run = claim!(ctx, @walk)

      assert %{"session" => 1, "workflow" => "resolve-conflicts"} =
               next!(ctx, run, merge("conflicted"))

      second =
        push_change!(ctx, run, "Gift cards, merged with the newer checkout")["version"]["id"]

      verdict!(ctx, run, %{"verdict" => "passed"})

      assert next!(ctx, run, %{
               "session" => 1,
               "state" => "succeeded",
               "reason" => nil,
               "draft_version" => @draft,
               "base" => "merged",
               "base_version" => @base
             }) == %{"next" => "end"}

      event!(ctx, "change.conflicted", "cleared")
      end_run!(ctx, run)
      assert_place(reload(ctx.work_item), @release, :at_gate, 1)

      # The change request passes Release's gate, not a person. The pass sends the new
      # version, handed over; no entry in between took the handover back.
      assert Stages.approve(ctx.scope, reload(ctx.work_item), nil, expect_stage: @release) ==
               {:error, :stage_changed}

      event!(ctx, "change.accepted", "open")
      assert %WorkItem{state: :closed} = reload(ctx.work_item)

      assert {[%{"change_request_id" => ^second, "handed_over" => true} = kept], _cursor} =
               changes!(ctx, cursor)

      assert kept["must_understand"] == ["/handed_over"]
    end

    test "and a move back to Build takes the handover back", ctx do
      {ctx, cursor} = handed_over!(ctx)

      # A note at Release: Analyze feedback asks for changes, and the work item moves to
      # Build.
      {:ok, _work_item} = note!(ctx, @release, "Show both gift cards on the receipt.")
      run = claim!(ctx, @walk)
      assert %{"workflow" => "analyze-feedback"} = first_session!(ctx, run)
      verdict!(ctx, run, %{"verdict" => "changes-requested"})
      assert next!(ctx, run, ended(1)) == %{"next" => "end"}
      end_run!(ctx, run)
      assert %WorkItem{stage_id: @build} = reload(ctx.work_item)

      first = ctx.first_change.public_id

      assert {[%{"change_request_id" => ^first, "handed_over" => false} = back], _cursor} =
               changes!(ctx, cursor)

      assert back["must_understand"] == ["/handed_over"]
    end
  end

  describe "6. a comment on the change request that no member acts on" do
    # Build starts with analyze-feedback on new feedback, and Verify returns to Build.
    setup do
      update = fn document, id, key, fun ->
        stages = [Access.key("processes"), Access.at(0), Access.key("stages"), Access.all()]

        update_in(document, stages, fn stage ->
          if stage["id"] == id, do: Map.update!(stage, key, fun), else: stage
        end)
      end

      document =
        document()
        |> update.(
          @build,
          "sequence",
          &[%{"workflow" => "analyze-feedback", "when" => %{"feedback" => "new"}} | &1]
        )
        |> update.(@verify, "sequence", fn [entry] ->
          [Map.put(entry, "return", %{"stage" => @build, "limit" => 2})]
        end)

      %{document: document}
    end

    test "comes while a run goes on: the next run of Build starts by itself and reads it first",
         ctx do
      ctx = to_verify!(ctx)
      verify = claim!(ctx, @walk)
      assert %{"workflow" => "verify-implementation"} = first_session!(ctx, verify)
      comment!(ctx)
      assert %Fact{acted_at: nil, handled_at: nil} = fact("change.review_commented")
      assert newest_run(ctx.work_item).id == verify.dispatch_run_id

      # Verify reads no feedback, so its run has no note of it.
      assert notes(ctx, verify) == []

      verdict!(ctx, verify, %{"verdict" => "changes-requested"})
      assert next!(ctx, verify, ended(1)) == %{"next" => "end"}
      end_run!(ctx, verify)
      assert %WorkItem{stage_id: @build, stage_state: :running} = reload(ctx.work_item)

      build = claim!(ctx, @walk)
      assert %{"workflow" => "analyze-feedback"} = first_session!(ctx, build)
      stored = fact("change.review_commented").inserted_at |> DateTime.truncate(:second)

      assert [
               %{
                 "id" => nil,
                 "kind" => "comment",
                 "stage_id" => nil,
                 "by" => %{"name" => "Riley Example"},
                 "acted_by" => nil,
                 "note" => "Round the tax too.",
                 "artifact_version_id" => nil,
                 "at" => at
               }
             ] = notes(ctx, build)

      assert at == DateTime.to_iso8601(stored)

      verdict!(ctx, build, %{"verdict" => "passed"})
      assert %{"session" => 2, "workflow" => "implement-plan"} = next!(ctx, build, ended(1))
      assert notes(ctx, build) == []

      assert %Fact{handled_at: %DateTime{}, acted_at: nil, acted_dispatch_run_id: id} =
               fact("change.review_commented")

      assert id == build.dispatch_run_id
    end

    test "comes once Build's run waits for a machine: the claim starts it with the comment",
         ctx do
      ctx = to_verify!(ctx)
      assert pass!(ctx)
      work_item = reload(ctx.work_item)

      {:ok, _work_item} =
        Stages.move(ctx.scope, work_item, @build, nil, expect_stage: @verify)

      assert %DispatchRun{stage_entry: 1, workflow: "implement-plan"} = waits = waiting(ctx)
      comment!(ctx)

      # The entry is picked at a claim, and the harness walked again for its workflow.
      no_claim!(ctx)
      assert %DispatchRun{stage_entry: 0, workflow: "analyze-feedback"} = again = waiting(ctx)
      assert again.id == waits.id
      assert %WorkItem{stage_entry: 0} = reload(ctx.work_item)

      build = claim!(ctx, @walk)
      assert %{"workflow" => "analyze-feedback"} = first_session!(ctx, build)
      assert [%{"kind" => "comment"}] = notes(ctx, build)

      # Nothing changes after the claim: a later comment waits for the next run.
      later = comment!(ctx, "And the discount.", "c2")
      verdict!(ctx, build, %{"verdict" => "passed"})
      assert %{"session" => 2, "workflow" => "implement-plan"} = next!(ctx, build, ended(1))
      assert [%{"note" => "And the discount."}] = notes(ctx, build)
      assert Repo.reload!(later).handled_at == nil
    end

    # As `at_verify!/1`, with Verify's run waiting.
    defp to_verify!(ctx) do
      ctx = at_verify!(Map.put(ctx, :stop, :running))
      assert %DispatchRun{stage_id: @verify, state: :waiting} = newest_run(ctx.work_item)
      ctx
    end

    defp comment!(ctx, text \\ "Round the tax too.", key \\ "c1") do
      event!(ctx, "change.review_commented", "open", key, %{
        "comment" => %{
          "author_name" => "Riley Example",
          "text" => text,
          "url" => "https://code.example.com/acme/shop/pull/34#c1"
        }
      })

      Repo.get_by!(Fact, kind: "change.review_commented", key: key)
    end

    # The comments among the notes of `run`.
    defp notes(ctx, run) do
      answer = json_response(read!(ctx, run, "/work-item"), 200)
      for %{"kind" => "comment"} = note <- answer["notes"], do: note
    end
  end

  describe "7. Verify's run merges the base before its first session" do
    setup ctx, do: %{ctx: ctx |> Map.put(:stop, :running) |> at_verify!()}

    test "from Build's commit, and the next run reads the merge that it pushed", %{ctx: ctx} do
      [build] = stage_runs(ctx.work_item, @build)
      run = claim!(ctx, @verify_walk)

      assert %{"access" => "write", "shared_run" => true, "write_place" => place} =
               documents = documents(run)

      refute documents["base_held"]

      # qory starts at the commit that the artifact of the target's collection confirms.
      # With `deliver` it reads the types listed there, else each type: both are Build's.
      delivered = for %{"type" => type} <- documents["deliver"], do: type
      index = json_response(read!(ctx, run, "/artifacts"), 200)
      name = Delivery.name(@collection)
      named = for %{"name" => ^name} = artifact <- index["artifacts"], do: artifact
      assert [%{"type" => "pull-request"}] = named
      assert Enum.filter(named, &(&1["type"] in delivered)) == named
      assert ctx.first_change.run_id == build

      assert [%{"commit" => @draft, "cancelled" => false}] = pushed_commits(ctx, run)

      # qory pushes the merge and reports it, then the session starts.
      pushed!(ctx, run, place["ref"], @merged)
      assert %{"workflow" => "verify-implementation"} = next!(ctx, run, merge("merged"))
      verdict!(ctx, run, %{"verdict" => "changes-requested"})
      assert next!(ctx, run, ended(1)) == %{"next" => "end"}
      end_run!(ctx, run)

      # The verification sends no change: the change has Build's version alone.
      assert Apiary.Artifacts.newest(ctx.work_item, "pull-request", name).id ==
               ctx.first_change.id

      event!(ctx, "change.checks_failed", "open")
      next = claim!(ctx, @walk)

      assert [%{"commit" => @draft}, %{"commit" => @merged}] = pushed_commits(ctx, next)
    end

    test "and a run for failed checks waits until Verify's run ends", %{ctx: ctx} do
      verify = claim!(ctx, @verify_walk)
      assert %{"workflow" => "verify-implementation"} = next!(ctx, verify, merge("merged"))

      event!(ctx, "change.checks_failed", "open")
      no_claim!(ctx)

      verdict!(ctx, verify, %{"verdict" => "passed"})
      assert next!(ctx, verify, ended(1)) == %{"next" => "end"}
      end_run!(ctx, verify)
      assert %{"process" => %{"id" => @checks}} = ctx |> claim!(@walk) |> documents()
    end

    test "but not while the base is red", %{ctx: ctx} do
      event!(ctx, "change.base_failed", "open")
      run = claim!(ctx, @verify_walk)
      assert %{"access" => "write", "base_held" => true} = documents(run)
    end

    test "and a conflict runs Resolve conflicts, then Verify again", %{ctx: ctx} do
      [first] = stage_runs(ctx.work_item, @verify)
      run = claim!(ctx, @verify_walk)
      assert run.dispatch_run_id == first

      # No session of Verify runs.
      assert next!(ctx, run, merge("conflicted")) == %{"next" => "end"}
      end_run!(ctx, run)

      # Both runs wait, and the one for the conflict goes first.
      assert [^first, again] = stage_runs(ctx.work_item, @verify)
      resolve = claim!(ctx, @walk)
      assert %{"process" => %{"id" => @conflicts}} = documents(resolve)
      no_claim!(ctx)
      assert %{"workflow" => "resolve-conflicts"} = next!(ctx, resolve, merge("conflicted"))
      push_change!(ctx, resolve, "Gift cards, merged with the newer checkout")
      verdict!(ctx, resolve, %{"verdict" => "passed"})
      resolved = Map.merge(ended(1), %{"draft_version" => @draft, "base" => "merged"})
      assert next!(ctx, resolve, Map.put(resolved, "base_version", @base)) == %{"next" => "end"}
      end_run!(ctx, resolve)

      run = claim!(ctx, @verify_walk)
      assert run.dispatch_run_id == again
      assert %{"workflow" => "verify-implementation"} = next!(ctx, run, merge("merged"))
      assert_place(reload(ctx.work_item), @verify, :running, 1)
    end
  end

  describe "8. unfinished_held is in the documents of a run" do
    test "of a process that an event starts, in its second round and continued too", ctx do
      ctx = at_release!(ctx)
      event!(ctx, "change.conflicted", "open")
      run = claim!(ctx, @walk)
      assert %{"process" => %{"id" => @conflicts}, "trigger" => "event"} = documents(run)
      assert_held(run)

      # Its session asks a person, whose answer starts a run of the process's row, which
      # has no `list_entry_id`.
      assert %{"session" => 1} = next!(ctx, run, merge("conflicted"))
      points = [%{"text" => "Which total is right?", "action" => "run_again"}]
      verdict!(ctx, run, %{"verdict" => "escalate", "points" => points})
      assert next!(ctx, run, ended(1)) == %{"next" => "end"}
      end_run!(ctx, run)

      {:ok, _work_item} =
        Stages.resolve_escalation(ctx.scope, reload(ctx.work_item), :another_round, nil,
          expect_stage: "st_7j81k6kkdz"
        )

      assert %DispatchRun{list_entry_id: nil, work_item_process_id: row} = waiting(ctx)
      assert is_binary(row)
      second = claim!(ctx, @walk)
      assert_held(second)

      # That run pauses: the run that continues it.
      assert {:ok, %DispatchRun{id: id}} =
               Repo.transact(fn ->
                 DispatchRun
                 |> Repo.get!(second.dispatch_run_id)
                 |> Ecto.Changeset.change(state: :ended, end_cause: :run_ended)
                 |> Repo.update!()
                 |> Dispatches.requeue_for_pause(nil, nil)
               end)

      continued = claim!(ctx, @walk)
      assert continued.dispatch_run_id == id
      assert_held(continued)
    end

    test "of a process with no workflow", ctx do
      {_ctx, run} = out_of_date!(ctx)
      assert_held(run)
    end

    test "of a process that a note starts, not of the Build that its then goes back to", ctx do
      ctx = at_verify!(ctx)
      for id <- runs_of_deliver(ctx), do: refute_held(%{id: id})

      {:ok, _work_item} = note!(ctx, @verify, "Show both gift cards on the receipt.")
      run = claim!(ctx, @walk)
      assert %{"process" => %{"id" => @feedback}, "trigger" => "feedback"} = documents(run)
      assert_held(run)

      first_session!(ctx, run)
      verdict!(ctx, run, %{"verdict" => "changes-requested"})
      assert next!(ctx, run, ended(1)) == %{"next" => "end"}
      end_run!(ctx, run)

      build = claim!(ctx, @walk)
      assert %{"process" => %{"id" => @deliver, "stage" => @build}} = documents(build)
      refute_held(build)
    end

    test "that a member starts, only where an event or a note starts its process too", ctx do
      by_member = "pr_0000000c00"

      process = %{
        "id" => by_member,
        "name" => "Tidy up",
        "start" => %{"member" => true},
        "stages" => [stage("st_0000000c01", "Tidy up", ["tidy-up"], %{"kind" => "none"})]
      }

      document = update_in(document(), ["processes"], &(&1 ++ [process]))
      ctx = at_verify!(Map.put(ctx, :document, document))
      walk = put_in(@walk, [:workflow_levels, "tidy-up"], :write)

      for {id, assert_documents} <- [{@checks, &assert_held/1}, {by_member, &refute_held/1}] do
        assert {:ok, _work_item} =
                 Stages.member_start(ctx.scope, reload(ctx.work_item), id, expect_stage: @verify)

        run = claim!(ctx, walk)
        assert %{"process" => %{"id" => ^id}, "trigger" => "member"} = documents(run)
        assert_documents.(run)
        first_session!(ctx, run)
        verdict!(ctx, run, %{"verdict" => "passed"})
        assert next!(ctx, run, ended(1)) == %{"next" => "end"}
        end_run!(ctx, run)
      end
    end

    # A qory that does not know the member runs the run all the same.
    defp assert_held(run) do
      documents = documents(run)
      assert documents["unfinished_held"] == true
      refute "/unfinished_held" in Map.get(documents, "must_understand", [])
    end

    defp refute_held(run), do: refute(Map.has_key?(documents(run), "unfinished_held"))

    # The registered runs of Build and Verify.
    defp runs_of_deliver(ctx) do
      queued = stage_runs(ctx.work_item, @build) ++ stage_runs(ctx.work_item, @verify)
      ids = Repo.all(from r in Apiary.Runs.Run, where: r.dispatch_run_id in ^queued, select: r.id)
      assert length(ids) == 2
      ids
    end
  end

  describe "9. Resolve conflicts ends changes-requested with a go_back point" do
    @reason "The checkout shows 20 rows on a page, and the base now shows 10."

    test "from Verify's gate: the work item goes back to Build, which reads why until its gate passes",
         ctx do
      ctx = ctx |> with_shape() |> at_verify!()
      event!(ctx, "change.conflicted", "open")
      run = claim!(ctx, @walk)
      assert %{"process" => %{"id" => @conflicts}} = documents(run)
      sent_back!(ctx, run)

      # Build alone waits: the event is handled, and no other run started.
      assert_place(reload(ctx.work_item), @build, :running, 1)
      assert [%DispatchRun{stage_id: @build, list_entry_id: nil}] = waiting_runs(ctx)
      assert %Fact{handled_at: %DateTime{}} = fact("change.conflicted")
      assert length(sessions(run)) == 1

      # The page says so, with the verdict's point.
      assert page_text(ctx, "#work-item-tab-wait-h", @build) ==
               "Build is queued again, sent back by Resolve conflicts."

      assert page_text(ctx, "#work-item-tab-wait-findings", @build) =~ @reason

      build = claim!(ctx, @walk)
      assert_valid(documents(build))
      assert [%{"type" => "verdict", "required" => false} = input] = returns(ctx, build)
      assert %{"version" => %{"id" => id, "number" => number}} = input
      assert %{"number" => ^number, "stage_id" => @resolve_stage} = indexed(ctx, build, id)

      # Build stops and a person runs it again: the next run still reads the verdict.
      escalate!(ctx, build)

      {:ok, _work_item} =
        Stages.resolve_escalation(ctx.scope, reload(ctx.work_item), :another_round, nil,
          expect_stage: @build
        )

      again = claim!(ctx, @walk)
      assert returns(ctx, again) == [input]

      # Build's gate passes, and Verify reads it no more.
      first_session!(ctx, again)
      verdict!(ctx, again, %{"verdict" => "passed"})
      assert next!(ctx, again, ended(1)) == %{"next" => "end"}
      end_run!(ctx, again)
      assert_place(reload(ctx.work_item), @verify, :running, 1)
      assert returns(ctx, claim!(ctx, @walk)) == []
    end

    test "the red checks of its push start no run beside Build; those left after Build's push do",
         ctx do
      ctx = at_verify!(ctx)
      event!(ctx, "change.conflicted", "open")
      # This run of Fix failed checks waits for the run that resolves the conflict.
      event!(ctx, "change.checks_failed", "open", "1a2b3c4d5e6f")
      assert %DispatchRun{list_entry_id: @checks} = waiting(ctx)
      sent_back!(ctx, claim!(ctx, @walk))
      assert [%DispatchRun{stage_id: @build, list_entry_id: nil}] = waiting_runs(ctx)

      event!(ctx, "change.checks_failed", "cleared", "1a2b3c4d5e6f")
      event!(ctx, "change.checks_failed", "open", "2b3c4d5e6f7a")
      assert [%DispatchRun{stage_id: @build, list_entry_id: nil}] = waiting_runs(ctx)

      build = claim!(ctx, @walk)
      first_session!(ctx, build)
      pushed!(ctx, build, documents(build)["write_place"]["ref"], String.duplicate("e", 40))
      event!(ctx, "change.checks_failed", "cleared", "2b3c4d5e6f7a")
      event!(ctx, "change.checks_failed", "open", "3c4d5e6f7a8b")
      assert [%DispatchRun{list_entry_id: @checks}] = waiting_runs(ctx)
    end

    test "a red check that stays open starts its run once Build pushed and its run ended", ctx do
      ctx = at_verify!(ctx)
      event!(ctx, "change.conflicted", "open")
      run = claim!(ctx, @walk)
      event!(ctx, "change.checks_failed", "open")
      sent_back!(ctx, run)
      assert [%DispatchRun{stage_id: @build, list_entry_id: nil}] = waiting_runs(ctx)

      build = claim!(ctx, @walk)
      first_session!(ctx, build)
      pushed!(ctx, build, documents(build)["write_place"]["ref"], String.duplicate("e", 40))
      verdict!(ctx, build, %{"verdict" => "passed"})
      assert next!(ctx, build, ended(1)) == %{"next" => "end"}
      end_run!(ctx, build)

      assert [%DispatchRun{stage_id: @verify}, %DispatchRun{list_entry_id: @checks}] =
               waiting_runs(ctx)
    end

    test "a paused Fix failed checks shows no stop in place of Build's question until Build pushed",
         ctx do
      ctx = ctx |> with_shape() |> at_verify!()
      event!(ctx, "change.checks_failed", "open", "1a2b3c4d5e6f")
      # A run on Qory's harness that gives up pauses the work item.
      qory = [origin: :setting, document: %{"extends" => %{"stack" => "software"}}]
      escalate!(ctx, claim!(ctx, Keyword.merge(@walk, qory)))
      assert Stages.paused?(reload(ctx.work_item))

      event!(ctx, "change.conflicted", "open")
      sent_back!(ctx, claim!(ctx, @walk))
      escalate!(ctx, claim!(ctx, @walk))
      assert_place(reload(ctx.work_item), @build, :escalated, 1)
      assert page_text(ctx, "#work-item-needs-points", @build) =~ "Which total is right?"
      assert page_text(ctx, "#work-item-needs-paused", @build) == ""
      assert Stages.paused_work_items([ctx.work_item.id]) == MapSet.new()

      assert {:ok, _work_item} =
               Stages.resolve_escalation(ctx.scope, reload(ctx.work_item), :another_round, nil,
                 expect_stage: @build
               )

      # Build pushes, and the checks still fail: the stop shows again.
      build = claim!(ctx, @walk)
      pushed!(ctx, build, documents(build)["write_place"]["ref"], String.duplicate("e", 40))
      escalate!(ctx, build)
      assert Stages.paused?(reload(ctx.work_item))
      assert page_text(ctx, "#work-item-needs-paused", @build) != ""

      # A check that fails on the push lets Fix failed checks go on.
      event!(ctx, "change.checks_failed", "cleared", "1a2b3c4d5e6f")
      event!(ctx, "change.checks_failed", "open", "2b3c4d5e6f7a")
      assert [%DispatchRun{list_entry_id: @checks}] = waiting_runs(ctx)
      refute Stages.paused?(reload(ctx.work_item))
    end

    test "from Build's run that met the conflict: its waiting run ends, and one new run waits",
         ctx do
      ctx = ctx |> with_shape() |> at_build!()
      [met, again] = conflict!(ctx)
      run = claim!(ctx, @walk)
      sent_back!(ctx, run)

      assert %DispatchRun{state: :ended, end_cause: :superseded} = Repo.get!(DispatchRun, again)
      assert [%DispatchRun{id: id, stage_id: @build}] = waiting_runs(ctx)
      assert id not in [met, again]

      assert page_text(ctx, "#work-item-tab-wait-h", @build) ==
               "Build is queued again, sent back by Resolve conflicts."

      # The page of the run that sent it back says so too, from the stage it was at.
      %Run{number: number} = Repo.get!(Run, run.id)
      path = ~p"/#{ctx.scope.organisation}/#{ctx.scope.workspace}/runs/#{number}"
      assert text_at(ctx, "#run-sent-back", path) =~ ~r/^Sent back to Build\. .*#{@reason}/

      build = claim!(ctx, @walk)
      assert [%{"version" => %{"id" => version}}] = returns(ctx, build)
      assert %{"stage_id" => @resolve_stage} = indexed(ctx, build, version)
    end

    test "from Verify that waits for a person: its question closes, and processes can start",
         ctx do
      ctx = at_verify!(Map.put(ctx, :stop, :running))
      assert_question_closes!(ctx, @verify)
    end

    test "a question of Verify's return limit that closes starts no new count of its returns",
         ctx do
      stages = ["processes", Access.filter(&(&1["id"] == @deliver)), "stages"]
      sequence = stages ++ [Access.filter(&(&1["id"] == @verify)), "sequence", Access.at(0)]
      back = %{"stage" => @build, "limit" => 1}
      document = update_in(document(), sequence, &Map.put(&1, "return", back))
      ctx = at_verify!(Map.merge(ctx, %{document: document, stop: :running}))

      # Verify returns the work item once, then asks.
      changes_requested!(ctx)
      assert_place(reload(ctx.work_item), @build, :running, 1)
      pass!(ctx)
      changes_requested!(ctx)
      assert [%Escalation{cause: :return_limit}] = open_escalations(ctx)

      event!(ctx, "change.conflicted", "open")
      sent_back!(ctx, claim!(ctx, @walk))
      assert open_escalations(ctx) == []
      pass!(ctx)
      changes_requested!(ctx)
      assert [%Escalation{cause: :return_limit}] = open_escalations(ctx)
    end

    test "from Build that waits for a person: its question closes, and processes can start",
         ctx do
      ctx = at_build!(ctx)
      change_request!(ctx)
      assert_question_closes!(ctx, @build)
    end

    test "Build and Resolve conflicts that go back and forth ask at the chain limit", ctx do
      ctx = at_build!(ctx)

      ids =
        for _start <- 1..5 do
          conflict!(ctx)
          sent_back!(ctx, claim!(ctx, @walk))
          assert_place(reload(ctx.work_item), @build, :running, 1)
          assert [%{"version" => %{"id" => id}}] = listed(ctx)
          id
        end

      # The newest verdict replaced the one before it.
      assert ids == Enum.uniq(ids)

      conflict!(ctx)
      sent_back!(ctx, claim!(ctx, @walk))
      assert_place(reload(ctx.work_item), @build, :escalated, 1)

      # Continue sends it back, and counts from 0.
      {:ok, _work_item} =
        Stages.resolve_escalation(ctx.scope, reload(ctx.work_item), :another_round, nil,
          expect_stage: @build
        )

      assert_place(reload(ctx.work_item), @build, :running, 1)
      assert [%DispatchRun{stage_id: @build, list_entry_id: nil}] = waiting_runs(ctx)
      assert [_newest] = listed(ctx)
      conflict!(ctx)
      sent_back!(ctx, claim!(ctx, @walk))
      assert_place(reload(ctx.work_item), @build, :running, 1)
    end

    test "before Build it moves nothing: the gate waits on, and the finding goes to nobody",
         ctx do
      ctx = ctx |> with_shape() |> taken_in!()
      assert pass!(ctx)
      assert_place(reload(ctx.work_item), @shape, :at_gate, 1)
      change_request!(ctx)
      event!(ctx, "change.conflicted", "open")
      run = claim!(ctx, @walk)
      sent_back!(ctx, run)

      assert_place(reload(ctx.work_item), @shape, :at_gate, 1)
      assert Enum.all?(runs(ctx.work_item), &(&1.state == :ended))
      assert %DispatchRun{returned_to: nil} = Repo.get!(DispatchRun, run.dispatch_run_id)
      assert %Fact{handled_at: %DateTime{}} = fact("change.conflicted")
      assert length(sessions(run)) == 1

      {:ok, _work_item} =
        Stages.approve(ctx.scope, reload(ctx.work_item), nil, expect_stage: @shape)

      assert_place(reload(ctx.work_item), @build, :running, 1)
      assert listed(ctx) == []
    end

    test "Analyze feedback's then moves a work item that is before Build nowhere either", ctx do
      ctx = ctx |> with_shape() |> at_verify!()
      {:ok, _work_item} = note!(ctx, @verify, "Show both gift cards on the receipt.")
      run = claim!(ctx, @walk)
      first_session!(ctx, run)

      # A member moves the work item back to Shape while the run goes on.
      {:ok, _work_item} =
        Stages.move(ctx.scope, reload(ctx.work_item), @shape, nil, expect_stage: @verify)

      verdict!(ctx, run, %{"verdict" => "changes-requested"})
      assert next!(ctx, run, ended(1)) == %{"next" => "end"}
      end_run!(ctx, run)
      assert_place(reload(ctx.work_item), @shape, :running, 1)
      assert [%DispatchRun{stage_id: @shape}] = waiting_runs(ctx)
    end

    test "Analyze feedback's then goes back to Build as before, and Build lists no verdict",
         ctx do
      ctx = at_verify!(ctx)
      {:ok, _work_item} = note!(ctx, @verify, "Show both gift cards on the receipt.")
      run = claim!(ctx, @walk)
      first_session!(ctx, run)
      verdict!(ctx, run, %{"verdict" => "changes-requested"})
      assert next!(ctx, run, ended(1)) == %{"next" => "end"}
      end_run!(ctx, run)
      assert_place(reload(ctx.work_item), @build, :running, 1)
      assert listed(ctx) == []
    end

    # The run of the stage `stage_id` asks a person, and Resolve conflicts then sends the work
    # item back to Build.
    defp assert_question_closes!(ctx, stage_id) do
      escalate!(ctx, claim!(ctx, @walk))
      assert_place(reload(ctx.work_item), stage_id, :escalated, 1)
      assert [%Escalation{}] = open_escalations(ctx)
      event!(ctx, "change.conflicted", "open")
      sent_back!(ctx, claim!(ctx, @walk))

      assert_place(reload(ctx.work_item), @build, :running, 1)
      assert [%DispatchRun{stage_id: @build, list_entry_id: nil}] = waiting_runs(ctx)
      assert open_escalations(ctx) == []
      starts = for %{id: id} <- Stages.member_starts(reload(ctx.work_item)), do: id
      assert starts == [@conflicts, @feedback, @checks]
    end

    defp open_escalations(ctx),
      do:
        Repo.all(
          from e in Escalation,
            where: e.work_item_id == ^ctx.work_item.id and is_nil(e.resolved_at)
        )

    # The waiting run of Verify ends `changes-requested`.
    defp changes_requested!(ctx) do
      run = claim!(ctx, @walk)
      first_session!(ctx, run)
      points = [%{"text" => "The total is wrong.", "action" => "run_again"}]
      verdict!(ctx, run, %{"verdict" => "changes-requested", "points" => points})
      assert next!(ctx, run, ended(1)) == %{"next" => "end"}
      end_run!(ctx, run)
    end

    # The run asks a person in its first session, and ends.
    defp escalate!(ctx, run) do
      first_session!(ctx, run)
      points = [%{"text" => "Which total is right?", "action" => "run_again"}]
      verdict!(ctx, run, %{"verdict" => "escalate", "points" => points})
      assert next!(ctx, run, ended(1)) == %{"next" => "end"}
      end_run!(ctx, run)
    end

    # Build's run meets a conflict as it merges the base: it runs no session, and a run of
    # Resolve conflicts and one of Build wait. The ids of Build's two newest runs.
    defp conflict!(ctx) do
      build = claim!(ctx, @walk)
      assert next!(ctx, build, merge("conflicted")) == %{"next" => "end"}
      end_run!(ctx, build)
      assert length(waiting_runs(ctx)) == 2
      ctx.work_item |> stage_runs(@build) |> Enum.take(-2)
    end

    # The run of Resolve conflicts pushes the merge, with the base's side where the work item
    # no longer fits, and ends `changes-requested` with a `go_back` point.
    defp sent_back!(ctx, run) do
      assert %{"process" => %{"id" => @conflicts}} = documents(run)
      assert %{"workflow" => "resolve-conflicts"} = next!(ctx, run, merge("conflicted"))
      pushed!(ctx, run, documents(run)["write_place"]["ref"], @merged)
      points = [%{"text" => @reason, "action" => "go_back"}]
      verdict!(ctx, run, %{"verdict" => "changes-requested", "points" => points})
      merged = Map.merge(ended(1), %{"draft_version" => @merged, "base_version" => @base})
      assert next!(ctx, run, merged) == %{"next" => "end"}
      end_run!(ctx, run)
    end

    defp waiting_runs(ctx), do: Enum.filter(runs(ctx.work_item), &(&1.state == :waiting))

    defp sessions(run),
      do:
        Repo.all(
          from s in Session, where: s.dispatch_run_id == ^run.dispatch_run_id and s.sequence >= 1
        )

    # The verdicts that returned the work item, as the run reads them with its work item.
    defp returns(ctx, run) do
      inputs = json_response(read!(ctx, run, "/work-item"), 200)["inputs"]
      Enum.filter(inputs, &(&1["from"] == "return"))
    end

    # The same, as the next run of the work item's stage will read them.
    defp listed(ctx) do
      for %{from: :return, type: type, version: %{id: id}} <- Stages.inputs(ctx.work_item),
          do: %{"type" => type, "version" => %{"id" => id}}
    end

    # The version `id` of the verdict as the run reads it in the artifact index.
    defp indexed(ctx, run, id) do
      index = json_response(read!(ctx, run, "/artifacts"), 200)

      Enum.find_value(index["artifacts"], fn %{"type" => type, "versions" => versions} ->
        if type == "verdict", do: Enum.find(versions, &(&1["id"] == id))
      end)
    end

    # The text of `selector` on the tab of the stage `stage_id`.
    defp page_text(%{scope: scope, work_item: work_item} = ctx, selector, stage_id) do
      path =
        ~p"/#{scope.organisation}/#{scope.workspace}/work/#{work_item.number}/stages/#{stage_id}"

      text_at(ctx, selector, path)
    end

    # The text of `selector` on the page at `path`.
    defp text_at(ctx, selector, path) do
      {:ok, _view, html} = ctx.conn |> log_in_user(ctx.scope.user) |> live(path)

      html
      |> LazyHTML.from_document()
      |> LazyHTML.query(selector)
      |> LazyHTML.text()
      |> String.split()
      |> Enum.join(" ")
    end

    defp assert_valid(documents) do
      schema = "https://qory.dev/contracts/run/v1/documents.schema.json"

      roots =
        case contract_dir() do
          nil -> [@vendored]
          dir -> [@vendored, Path.expand("../..", dir)]
        end

      validator = JSV.build!(%{"$ref" => schema}, resolver: {Resolver, roots}, formats: true)
      assert {:ok, _documents} = JSV.validate(documents, validator)
    end
  end

  describe "10. a new version of the file while a run of Fix failed checks waits" do
    test "keeps the run, and Verify's run that works steps the stage", ctx do
      ctx = ctx |> Map.put(:stop, :running) |> at_verify!()
      verify = claim!(ctx, @verify_walk)
      assert %{"workflow" => "verify-implementation"} = next!(ctx, verify, merge("merged"))
      event!(ctx, "change.checks_failed", "open")
      checks = waiting(ctx)
      assert %DispatchRun{list_entry_id: @checks, stage_id: @verify, trigger: :event} = checks

      version = save!(ctx, &renamed/1)

      assert for(run <- runs(ctx.work_item), do: {run.workflow, run.state}) == [
               {"implement-plan", :ended},
               {"verify-implementation", :handed_over},
               {"fix-failed-checks", :waiting}
             ]

      assert_moved!(checks, version)

      verdict!(ctx, verify, %{"verdict" => "passed"})
      assert next!(ctx, verify, ended(1)) == %{"next" => "end"}
      end_run!(ctx, verify)
      assert_place(reload(ctx.work_item), @verify, :at_gate, 1)
      assert claim!(ctx, @walk).dispatch_run_id == checks.id
    end

    test "with no Fix failed checks ends the run alone", ctx do
      ctx = ctx |> Map.put(:stop, :running) |> at_verify!()
      verify = claim!(ctx, @verify_walk)
      assert %{"workflow" => "verify-implementation"} = next!(ctx, verify, merge("merged"))
      event!(ctx, "change.checks_failed", "open")
      checks = waiting(ctx)

      save!(ctx, fn document ->
        update_in(document["processes"], &Enum.reject(&1, fn p -> p["id"] == @checks end))
      end)

      assert %DispatchRun{state: :ended, end_cause: :superseded} = Repo.reload!(checks)
      assert waiting_runs(ctx) == []
      assert_place(reload(ctx.work_item), @verify, :running, 1)

      verdict!(ctx, verify, %{"verdict" => "passed"})
      assert next!(ctx, verify, ended(1)) == %{"next" => "end"}
      end_run!(ctx, verify)
      assert_place(reload(ctx.work_item), @verify, :at_gate, 1)
    end

    test "keeps the run beside a gate", ctx do
      ctx = at_verify!(ctx)
      event!(ctx, "change.checks_failed", "open")
      checks = waiting(ctx)

      # Update from base has no workflow: its run has the one of Resolve conflicts.
      event!(ctx, "change.out_of_date", "open")
      update = waiting(ctx)
      assert %DispatchRun{list_entry_id: @update, workflow: "resolve-conflicts"} = update
      stage_runs = stage_runs(ctx.work_item, @verify)

      version = save!(ctx, &renamed/1)
      for run <- [checks, update], do: assert_moved!(run, version)
      assert stage_runs(ctx.work_item, @verify) == stage_runs
      assert_place(reload(ctx.work_item), @verify, :at_gate, 1)

      run = claim!(ctx, @walk)
      assert run.dispatch_run_id == checks.id
      assert %{"workflow" => "fix-failed-checks"} = first_session!(ctx, run)
      verdict!(ctx, run, %{"verdict" => "passed"})
      assert next!(ctx, run, ended(1)) == %{"next" => "end"}
      end_run!(ctx, run)
      assert_place(reload(ctx.work_item), @verify, :at_gate, 1)
    end

    test "without the stage ends the run alone, and the checks start one after the next stage's run",
         ctx do
      ctx = at_verify!(ctx)
      event!(ctx, "change.checks_failed", "open")
      checks = waiting(ctx)

      save!(ctx, &without_verify/1)

      assert %DispatchRun{state: :ended, end_cause: :superseded} = Repo.reload!(checks)
      assert waiting_runs(ctx) == []
      assert_place(reload(ctx.work_item), @verify, :at_gate, 1)

      work_item = reload(ctx.work_item)
      {:ok, _moved} = Stages.move(ctx.scope, work_item, @build, nil, expect_stage: @verify)
      pass!(ctx)
      assert %DispatchRun{list_entry_id: @checks} = waiting(ctx)
    end

    test "keeps the run beside Verify's that waits, which starts again only with another workflow",
         ctx do
      ctx = ctx |> Map.put(:stop, :running) |> at_verify!()
      verify = waiting(ctx)
      event!(ctx, "change.checks_failed", "open")
      checks = waiting(ctx)

      version = save!(ctx, &renamed/1)
      assert_moved!(verify, version)
      assert_moved!(checks, version)
      assert length(waiting_runs(ctx)) == 2

      version =
        save!(ctx, fn document ->
          update_in(
            document,
            ["processes", at_id(@deliver), "stages", at_id(@verify), "sequence"],
            fn
              [entry] -> [%{entry | "workflow" => "verify-the-change"}]
            end
          )
        end)

      assert %DispatchRun{state: :ended, end_cause: :superseded} = Repo.reload!(verify)
      assert_moved!(checks, version)

      assert [%DispatchRun{workflow: "verify-the-change", list_entry_id: nil}] =
               waiting_runs(ctx) |> Enum.reject(&(&1.id == checks.id))

      assert_place(reload(ctx.work_item), @verify, :running, 1)
    end

    test "gives the run the version's machine type and workflow, at the save and at a claim",
         ctx do
      large = Apiary.MachineTypesFixtures.machine_type_fixture(key: "large")
      ctx = at_verify!(ctx)
      event!(ctx, "change.checks_failed", "open")
      checks = waiting(ctx)
      assert %DispatchRun{machine_type_was_default: true} = checks

      version =
        save!(ctx, fn document ->
          document
          |> put_in(["processes", at_id(@checks), "machine"], "large")
          |> put_in(
            ["processes", at_id(@checks), "stages", Access.at(0), "sequence"],
            [%{"workflow" => "repair-checks"}]
          )
        end)

      new = %{machine_type: "large", workflow: "repair-checks"}
      assert_moved!(checks, version, new)

      # As a run that the save passed over: the claim renews it.
      old = Map.take(checks, [:process_version_id, :machine_type, :machine_spec, :workflow])
      Repo.update_all(from(r in DispatchRun, where: r.id == ^checks.id), set: Map.to_list(old))
      no_claim!(ctx)
      assert_moved!(checks, version, new)

      # The test's pool takes the default type alone.
      Apiary.MachineTypesFixtures.make_default!(large)

      run = claim!(ctx, Keyword.put(@walk, :workflow_levels, %{"repair-checks" => :write}))
      assert run.dispatch_run_id == checks.id
      assert %{"process" => %{"id" => @checks}, "workflow" => "repair-checks"} = documents(run)
    end

    test "keeps the run queued at a stage that the work item left, and a claim takes it", ctx do
      {ctx, again} = left_stage!(ctx)
      version = save!(ctx, &renamed/1)
      assert_moved!(again, version)

      # Build's run goes first, and asks a person.
      escalate!(ctx, claim!(ctx, @walk))
      assert claim!(ctx, @walk).dispatch_run_id == again.id
      assert_place(reload(ctx.work_item), @build, :escalated, 1)
    end

    test "without the stage that the work item left ends the run queued there", ctx do
      {ctx, again} = left_stage!(ctx)
      save!(ctx, &without_verify/1)
      assert %DispatchRun{state: :ended, end_cause: :superseded} = Repo.reload!(again)
      assert [%DispatchRun{stage_id: @build, list_entry_id: nil}] = waiting_runs(ctx)
    end

    # A run of Fix failed checks began at Verify's gate, a member moved the work item back
    # to Build, and the run is queued again, as its image was missing: `{ctx, that run}`.
    defp left_stage!(ctx) do
      ctx = at_verify!(ctx)
      event!(ctx, "change.checks_failed", "open")
      run = claim!(ctx, @walk)
      work_item = reload(ctx.work_item)
      {:ok, _moved} = Stages.move(ctx.scope, work_item, @build, nil, expect_stage: @verify)

      {:ok, again} =
        Repo.transact(fn ->
          Repo.get!(DispatchRun, run.dispatch_run_id)
          |> Ecto.Changeset.change(state: :ended, end_cause: :run_ended)
          |> Repo.update!()
          |> Dispatches.requeue_for_image()
        end)

      assert %DispatchRun{state: :waiting, list_entry_id: @checks, stage_id: @verify} = again
      {ctx, again}
    end

    # The file with `change` saved, current.
    defp save!(%{scope: scope}, change) do
      {:ok, version} = Processes.save(scope, scope.workspace, change.(document()))
      version
    end

    # `run` waits in `version`, with the fields `changed` and else as it was.
    defp assert_moved!(run, version, changed \\ %{}) do
      kept =
        ~w(stage_id stage_entry loop_entry round workflow machine_type trigger started_by)a ++
          ~w(queued_at attempt target_id)a

      now = Repo.reload!(run)
      assert %DispatchRun{state: :waiting} = now
      assert now.process_version_id == version.id
      assert Map.take(now, kept) == run |> Map.take(kept) |> Map.merge(changed)
    end

    # No stage changes.
    defp renamed(document),
      do: put_in(document, ["processes", at_id(@update), "name"], "Update the branch")

    defp without_verify(document),
      do:
        update_in(document, ["processes", at_id(@deliver), "stages"], fn stages ->
          Enum.reject(stages, &(&1["id"] == @verify))
        end)

    defp at_id(id), do: Access.filter(&(&1["id"] == id))
  end

  # A work item whose change is sent and handed over: the adapter lists the change kind
  # `pull-request`, Build's approval sends the first version with `handed_over` false,
  # and Verify's approval moves the work item to Release, which writes the entry again
  # with `handed_over` true. The adapter replies to each entry. Returns the context and
  # the adapter's cursor after the entry written again.
  defp handed_over!(ctx) do
    ctx = ctx |> sends!() |> at_verify!()
    first = ctx.first_change.public_id

    {[%{"change_request_id" => ^first, "handed_over" => false} = sent], cursor} =
      changes!(ctx, nil)

    assert sent["must_understand"] == ["/handed_over"]

    {:ok, _work_item} =
      Stages.approve(ctx.scope, reload(ctx.work_item), nil, expect_stage: @verify)

    assert_place(reload(ctx.work_item), @release, :at_gate, 1)

    {[%{"change_request_id" => ^first, "handed_over" => true} = handed], cursor} =
      changes!(ctx, cursor)

    assert handed["must_understand"] == ["/handed_over"]
    assert handed["previous"]["address"]["ref"] == @ref
    reply!(ctx, ctx.first_change, "updated")
    {ctx, cursor}
  end

  # A work item at Release's gate, the adapter's `change.out_of_date` about `#34`, and the
  # run of Update from base that it starts, claimed.
  defp out_of_date!(ctx) do
    ctx = at_release!(ctx)
    event!(ctx, "change.out_of_date", "open")
    assert %DispatchRun{list_entry_id: @update} = waiting(ctx)
    run = claim!(ctx, @walk)

    assert %{
             "process" => %{"id" => @update, "stage" => @update_stage},
             "workflow" => "resolve-conflicts",
             "trigger" => "event",
             "started_by" => %{"event" => "change.out_of_date"},
             "write_place" => %{"collection" => @collection, "kind" => "work_branch"}
           } = documents(run)

    {ctx, run}
  end

  ## The way to the gates

  # The file saved, and a work item taken in, at the first stage of its process, whose run
  # waits.
  defp taken_in!(%{scope: scope} = ctx) do
    {:ok, version} = Processes.save(scope, scope.workspace, ctx[:document] || document())
    delivers!(scope, version)

    ticket =
      Apiary.WorkItemsFixtures.backlog_ticket_fixture(scope, %{
        connection: ctx.connection,
        collection: %{
          external_ref: @collection,
          target_system: "code.example.com",
          target_path: "acme/shop"
        },
        title: "Add gift cards to the Web shop checkout"
      })

    {:ok, taken} = WorkItems.take_in(scope, ticket.public_id)
    Map.put(ctx, :work_item, Apiary.WorkItemsFixtures.confirmed_target!(taken))
  end

  # `taken_in!/1`, with Shape passed and approved where the file has it (`with_shape/1`):
  # Build's first run waits.
  defp at_build!(ctx) do
    ctx = taken_in!(ctx)

    if ctx.work_item.stage_id == @shape do
      pass!(ctx)

      {:ok, _work_item} =
        Stages.approve(ctx.scope, reload(ctx.work_item), nil, expect_stage: @shape)
    end

    assert_place(reload(ctx.work_item), @build, :running, 1)
    ctx
  end

  # The file with the stage Shape, with a person's gate, before Build.
  defp with_shape(ctx) do
    person = %{"kind" => "person", "approvers" => "members"}
    shape = stage(@shape, "Shape", ["write-specification"], person)
    stages = ["processes", Access.filter(&(&1["id"] == @deliver)), "stages"]
    Map.put(ctx, :document, update_in(document(), stages, &[shape | &1]))
  end

  # The work item's change request `#34`, which a run opened.
  defp change_request!(ctx),
    do:
      Apiary.DeliveryFixtures.change_request_fixture(ctx.work_item,
        adapter_id: ctx.adapter.id,
        collection: @collection,
        external_ref: @ref
      )

  # A work item whose runs of Build and Verify passed (`at_build!/1`): the
  # work item is at Verify's gate. Build's run made the first version of the change, pushed
  # its commit `@draft` and opened the change request `#34` before it ended. Where the context `sends` (case 5),
  # Build's approval sends that version instead, and the adapter's reply opens `#34`.
  defp at_verify!(ctx) do
    %{work_item: work_item} = ctx = at_build!(ctx)

    run = claim!(ctx, @walk)
    assert %{"session" => 1, "workflow" => "implement-plan"} = first_session!(ctx, run)
    push_change!(ctx, run, "Gift cards at checkout")
    pushed!(ctx, run, documents(run)["write_place"]["ref"], @draft)
    first_change = Apiary.Artifacts.newest(work_item, "pull-request", Delivery.name(@collection))
    assert first_change.number == 1

    change_request = unless ctx[:sends], do: change_request!(ctx)

    verdict!(ctx, run, %{"verdict" => "passed"})
    assert next!(ctx, run, ended(1)) == %{"next" => "end"}
    end_run!(ctx, run)
    if ctx[:sends], do: reply!(ctx, first_change, "created")
    assert_place(reload(work_item), @verify, :running, 1)

    # `stop: :running` leaves Verify's run waiting.
    unless ctx[:stop] == :running do
      assert pass!(ctx)
      assert_place(reload(work_item), @verify, :at_gate, 1)
    end

    Map.merge(ctx, %{change_request: change_request, first_change: first_change})
  end

  # `at_verify!/1`, and Verify approved: the work item is at Release's gate.
  defp at_release!(ctx) do
    ctx = at_verify!(ctx)

    {:ok, _work_item} =
      Stages.approve(ctx.scope, reload(ctx.work_item), nil, expect_stage: @verify)

    assert_place(reload(ctx.work_item), @release, :at_gate, 1)
    ctx
  end

  # The waiting run of the work item's stage claimed; it passes and ends. Where its
  # documents have `shared_run`, as for a run of a stage with `shared_run`, qory asks
  # before its session and after it: the answers are the stage's workflow, then the end.
  # Returns whether it asked.
  defp pass!(ctx) do
    run = claim!(ctx, @walk)
    %DispatchRun{workflow: workflow} = Repo.get!(DispatchRun, run.dispatch_run_id)
    shared? = documents(run)["shared_run"] == true

    if shared?,
      do: assert(%{"session" => 1, "workflow" => ^workflow} = first_session!(ctx, run))

    verdict!(ctx, run, %{"verdict" => "passed"})
    if shared?, do: assert(next!(ctx, run, ended(1)) == %{"next" => "end"})
    end_run!(ctx, run)
    shared?
  end

  # A member's note at the gate of `stage_id`.
  defp note!(ctx, stage_id, note),
    do:
      Stages.request_changes(ctx.scope, reload(ctx.work_item), note, nil, expect_stage: stage_id)

  # The software factory's file (harness fa823190), with Deliver's stages cut to Build,
  # Verify and Release and no `start_stage`, one workflow a stage, no stage's inputs, and
  # of the outputs only Build's `pull-request`. Resolve conflicts has the `then` that the
  # harness gave it later.
  defp document do
    person = %{"kind" => "person", "approvers" => "members"}
    none = %{"kind" => "none"}

    deliver = %{
      "id" => @deliver,
      "name" => "Deliver",
      "start" => %{"take_in" => true},
      "stages" => [
        @build
        |> stage("Build", ["implement-plan"], none)
        |> Map.put("outputs", [%{"type" => "pull-request", "required" => true}]),
        stage(@verify, "Verify", ["verify-implementation"], person),
        @release |> stage("Release", [], person, false) |> Map.put("hands_over", true)
      ]
    }

    %{
      "schema" => "qory.process/v2",
      "machine" => "default",
      "chain_limit" => 5,
      "processes" => [
        deliver,
        %{
          "id" => @conflicts,
          "name" => "Resolve conflicts",
          "start" => %{"event" => "change.conflicted", "member" => true},
          "round_limit" => 2,
          "stages" => [stage(@resolve_stage, "Resolve conflicts", ["resolve-conflicts"], none)],
          "then" => %{"changes-requested" => %{"process" => @deliver, "stage" => @build}}
        },
        %{
          "id" => @feedback,
          "name" => "Analyze feedback",
          "start" => %{
            "feedback" => "new",
            "member" => true,
            "when" => %{"stage_reached" => %{"process" => @deliver, "stage" => @build}}
          },
          "round_limit" => 2,
          "stages" => [stage("st_zr4p98sye1", "Analyze feedback", ["analyze-feedback"], none)],
          "then" => %{"changes-requested" => %{"process" => @deliver, "stage" => @build}}
        },
        %{
          "id" => @checks,
          "name" => "Fix failed checks",
          "start" => %{"event" => "change.checks_failed", "member" => true},
          "round_limit" => 2,
          "stages" => [stage("st_dv07zvw92x", "Fix failed checks", ["fix-failed-checks"], none)]
        },
        %{
          "id" => @update,
          "name" => "Update from base",
          "start" => %{"event" => "change.out_of_date"},
          "round_limit" => 2,
          "access" => "write",
          "stages" => [
            %{
              "id" => @update_stage,
              "name" => "Update from base",
              "sequence" => [],
              "gate" => none
            }
          ]
        }
      ]
    }
  end

  defp stage(id, name, workflows, gate, shared_run \\ true) do
    %{
      "id" => id,
      "name" => name,
      "shared_run" => shared_run,
      "inputs" => [],
      "sequence" => Enum.map(workflows, &%{"workflow" => &1}),
      "outputs" => [],
      "gate" => gate
    }
  end

  ## The adapter

  # The adapter's event of `kind` in `state`, signed, each one second later than the one
  # before: about the base of the collection for `change.base_failed`, else about the
  # change request `#34`; with the members `extra`.
  defp event!(ctx, kind, state, event_key \\ "3e2d1c0b9a8f", extra \\ %{}) do
    {key, seed} = ctx.adapter_key
    second = Process.get(:event_second, 0)
    Process.put(:event_second, second + 1)

    subject =
      if kind == "change.base_failed",
        do: %{"collection_ref" => @collection},
        else: %{"change_ref" => %{"collection" => @collection, "ref" => @ref}}

    body =
      Map.merge(subject, %{
        "version" => 1,
        "time" =>
          DateTime.utc_now()
          |> DateTime.add(second, :second)
          |> DateTime.truncate(:second)
          |> DateTime.to_iso8601(),
        "kind" => kind,
        "key" => event_key,
        "state" => state,
        "summary" => "The change needs work."
      })
      |> Map.merge(extra)

    conn =
      signed_post(build_conn(), key.key_id, seed, Jason.encode!(body),
        target: "/v1/work-item-events",
        content_type: "application/json",
        delivery: nil
      )

    assert conn.status == 204, conn.resp_body
  end

  defp fact(kind), do: Repo.get_by!(Fact, kind: kind)

  # The adapter lists the change kind `pull-request`, so each version of the change with
  # a target is sent to it.
  defp sends!(ctx) do
    {1, _rows} =
      Repo.update_all(from(n in Node, where: n.id == ^ctx.adapter.id),
        set: [change_kinds: ["pull-request"]]
      )

    Map.put(ctx, :sends, true)
  end

  # The `change_request` entries that the adapter reads from its change feed after
  # `cursor`, from the start for nil (`GET /v1/work-items/changes`), in order, and the
  # cursor the answer ends at.
  defp changes!(ctx, cursor) do
    {key, seed} = ctx.adapter_key
    query = if cursor, do: "?after=" <> cursor, else: ""
    conn = signed_get(build_conn(), key.key_id, seed, "/v1/work-items/changes" <> query)
    assert signed_answer?(conn)
    answer = json_response(conn, 200)

    {for(%{"kind" => "change_request"} = entry <- answer["changes"], do: entry), answer["cursor"]}
  end

  # The adapter's reply to the newest entry of `version`, signed: `action`, with the
  # address of the pull request `#34`.
  defp reply!(ctx, version, action) do
    {key, seed} = ctx.adapter_key

    body = %{
      "version" => 1,
      "time" => DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601(),
      "change_request_id" => version.public_id,
      "target" => %{"collection" => @collection},
      "action" => action,
      "address" => %{"url" => "https://code.example.com/acme/shop/pull/34", "ref" => @ref}
    }

    conn =
      signed_post(build_conn(), key.key_id, seed, Jason.encode!(body),
        target: "/v1/work-items/changes/submitted",
        content_type: "application/json",
        delivery: nil
      )

    assert conn.status == 204, conn.resp_body
    assert %Version{delivery: :delivered} = Repo.get!(Version, version.id)
  end

  ## The gateway (`Apiary.WorkflowEndToEnd`)

  # A claim of the pool takes no run.
  defp no_claim!(ctx) do
    walk!(ctx, @walk)
    assert Dispatches.claim(ctx.place.key, Dispatches.now()) == {:ok, :none}
  end

  ## The run API (`Apiary.WorkflowEndToEnd`)

  # The request before the first session, on a base that is current.
  defp first_session!(ctx, run),
    do:
      next!(ctx, run, %{
        "session" => 0,
        "state" => nil,
        "reason" => nil,
        "base" => "current",
        "base_version" => @base
      })

  # qory's request before the first session, after its merge of the base ended `base`.
  defp merge(base),
    do: %{
      "session" => 0,
      "state" => nil,
      "reason" => nil,
      "base" => base,
      "base_version" => @base
    }

  # The run pushes a version of the change, the delivered type `pull-request`, with its
  # target where the context `sends`.
  defp push_change!(ctx, run, title) do
    content = %{"title" => title}

    content =
      if ctx[:sends],
        do: Map.put(content, "target", %{"collection" => @collection}),
        else: content

    body =
      "pull-request"
      |> push_body("pull-request.json", content)
      |> Map.put("name", Delivery.name(@collection))

    pushed = json_response(write!(ctx, run, "/artifacts", body), 201)
    assert %{"type" => "pull-request"} = pushed["artifact"]
    pushed["artifact"]
  end

  # The run reports that it pushed `commit` to the branch `ref`.
  defp pushed!(ctx, run, ref, commit) do
    repository = %{
      "system" => "code.example.com",
      "path" => "acme/shop",
      "collection" => @collection,
      "write_path" => ref,
      "commit" => commit
    }

    body = %{"repositories" => [repository]}
    assert write!(ctx, run, "/pushed-commits", body).status == 204
  end

  ## Reading

  # The commits of the earlier runs, as the run reads them with its work item.
  defp pushed_commits(ctx, run),
    do: json_response(read!(ctx, run, "/work-item"), 200)["pushed_commits"]

  # The ids of the runs of Deliver at `stage_id`.
  defp stage_runs(work_item, stage_id),
    do:
      for(
        %DispatchRun{stage_id: ^stage_id, list_entry_id: nil} = run <- runs(work_item),
        do: run.id
      )
end
