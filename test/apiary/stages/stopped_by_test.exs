defmodule Apiary.Stages.StoppedByTest do
  # How a run whose agent did not start, or whose machine stopped responding, reads on the
  # work item (`Apiary.Stages.StopCause.stopped_by/2`) and in the cause line of its
  # preparation (`Apiary.Runs.Preparation`).
  # Not async: a test makes the instance's pool, of which the instance has one at most.
  use Apiary.DataCase, async: false

  import Ecto.Query, only: [from: 2]
  import Apiary.AccessKeysFixtures
  import Apiary.DispatchedRunsFixtures
  import Apiary.NodesFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.RunEventsFixtures

  alias Apiary.Dispatches.{Dispatch, DispatchRun}
  alias Apiary.Runs.{Preparation, Projector, Run}
  alias Apiary.Stages.StopCause
  alias Apiary.WorkItems.WorkItem

  @moduletag needs: :factory

  setup do
    %{scope: scope} = sign_up_fixture()
    pool = pool_fixture(scope, %{name: "build-pool"})
    %{access_key: key} = enrolled_key_fixture(scope, pool)
    %{scope: scope, pool: pool, key: key}
  end

  # A run handed over on the pool of `place` (`:instance` or `:workspace`), whose
  # preparation ran `steps`, `{kind, name, state}` each, then ended: the registered run's
  # columns `changes`, and the run of the queue ended `end_cause`. The registered run, the
  # run of the queue and its work item.
  defp stopped!(ctx, place, steps, changes, end_cause \\ :run_ended) do
    %{run: run, dispatch: dispatch} = handed_over_fixture(ctx.scope, ctx.key)

    if place == :instance do
      pool =
        Repo.one(
          from n in Apiary.Nodes.Node, where: is_nil(n.organisation_id) and n.kind == :pool
        )

      pool = pool || instance_pool_fixture(%{name: "qory-pool"})

      {1, _rows} =
        Repo.update_all(from(d in Dispatch, where: d.id == ^dispatch.id), set: [pool_id: pool.id])
    end

    events =
      steps
      |> Enum.with_index(1)
      |> Enum.flat_map(fn {{kind, name, state}, n} ->
        [
          {2 * n - 1, "run.step_started", %{"step" => n, "name" => name, "kind" => kind}},
          {2 * n, "run.step_exited",
           %{"step" => n, "state" => state, "exit_code" => 1, "duration_ms" => 100}}
        ]
      end)

    events_fixture(run, events)
    {:ok, run} = Projector.project(run)
    run = run |> Ecto.Changeset.change(changes) |> Repo.update!()

    dispatch_run =
      DispatchRun
      |> Repo.get!(run.dispatch_run_id)
      |> Ecto.Changeset.change(state: :ended, end_cause: end_cause)
      |> Repo.update!()

    {run, dispatch_run, Apiary.Stages.at_row(Repo.get!(WorkItem, dispatch_run.work_item_id))}
  end

  defp no_session, do: %{state: "failed", exit_state: "failed", exit_reason: "no_session"}

  describe "a run whose agent did not start" do
    test "at the pull of the images, on the pool shared with every workspace", ctx do
      {_run, dispatch_run, work_item} =
        stopped!(
          ctx,
          :instance,
          [{"image", "pull registry.example.com/a:1", "failed"}],
          no_session()
        )

      cause =
        "The agent did not start, because the machine could not pull the image. " <>
          "Nothing in #{work_item.target_path} needs to change."

      assert StopCause.parts(dispatch_run, work_item) == {cause, nil}

      assert Apiary.Stages.Points.stopped(StopCause.parts(dispatch_run, work_item)) == [
               %{
                 "text" =>
                   "The agent did not start, because the machine could not " <>
                     "pull the image. Nothing in #{work_item.target_path} needs to change.",
                 "action" => "run_again"
               }
             ]
    end

    test "at the start of the agent or of the wall, on the pool shared with every workspace",
         ctx do
      for kind <- ["join", "wall"] do
        {_run, dispatch_run, work_item} =
          stopped!(ctx, :instance, [{kind, "#{kind} 1", "failed"}], no_session())

        assert StopCause.parts(dispatch_run, work_item) ==
                 {"The agent did not start on the machine. " <>
                    "Nothing in #{work_item.target_path} needs to change.", nil}
      end
    end

    test "a failed merge before the session is the host's: the failed start of the agent reads",
         ctx do
      {_run, dispatch_run, work_item} =
        stopped!(
          ctx,
          :instance,
          [{"merge", "merge main into work/3", "failed"}, {"join", "join 1", "failed"}],
          no_session()
        )

      assert StopCause.parts(dispatch_run, work_item) ==
               {"The agent did not start on the machine. " <>
                  "Nothing in #{work_item.target_path} needs to change.", nil}
    end

    test "a failed host step before the session is the host's: the failed start of the agent reads",
         ctx do
      {_run, dispatch_run, work_item} =
        stopped!(
          ctx,
          :instance,
          [{"host", "hook lint at start", "failed"}, {"join", "join 1", "failed"}],
          no_session()
        )

      assert StopCause.parts(dispatch_run, work_item) ==
               {"The agent did not start on the machine. " <>
                  "Nothing in #{work_item.target_path} needs to change.", nil}
    end

    test "an image code reads as the pull of the images, with no failed image step", ctx do
      for code <-
            ~w(image_registry_unreachable image_access_denied image_rate_limited image_missing) do
        {_run, dispatch_run, work_item} =
          stopped!(ctx, :instance, [], %{state: "failed", exit_state: "failed", exit_reason: code})

        assert {"The agent did not start, because the machine could not pull the image." <>
                  _nothing, nil} = StopCause.parts(dispatch_run, work_item)
      end
    end

    test "on a pool of the workspace, its admin can see the cause on the run's page", ctx do
      {run, dispatch_run, work_item} =
        stopped!(
          ctx,
          :workspace,
          [{"image", "pull registry.example.com/a:1", "failed"}],
          no_session()
        )

      assert StopCause.parts(dispatch_run, work_item) ==
               {"The agent did not start, because the machine could not pull the image.",
                "An admin of #{ctx.scope.workspace.name} can see the cause on the page of run ##{run.number}."}
    end

    test "a failed step of the workspace's side keeps the line of a run with no result", ctx do
      for steps <- [[{"fetch", "fetch git.example.com/acme/shop", "failed"}], []] do
        {_run, dispatch_run, work_item} = stopped!(ctx, :instance, steps, no_session())

        assert StopCause.parts(dispatch_run, work_item) ==
                 {"The stage ended without a result.", nil}
      end
    end
  end

  describe "many runs at once (stopped_by_all/1)" do
    test "reads each run as stopped_by/2 does, by its run of the queue", ctx do
      stopped = [
        stopped!(
          ctx,
          :instance,
          [{"image", "pull registry.example.com/a:1", "failed"}],
          no_session()
        ),
        stopped!(ctx, :workspace, [{"join", "join 1", "failed"}], no_session()),
        stopped!(ctx, :workspace, [], %{
          state: "failed",
          exit_state: "failed",
          exit_reason: "machine_setup_invalid"
        }),
        stopped!(ctx, :instance, [], %{
          state: "lost",
          exit_state: "lost",
          exit_reason: "session_lost"
        }),
        stopped!(ctx, :instance, [], %{state: "failed", exit_state: "failed"})
      ]

      pairs = for {run, dispatch_run, _work_item} <- stopped, do: {run, dispatch_run}
      [image, join, setup, lost, other] = Enum.map(pairs, fn {_run, d} -> d.id end)

      assert StopCause.stopped_by_all(pairs) == %{
               image => {:agent_did_not_start, :image, :instance},
               join => {:agent_did_not_start, :agent, :workspace},
               setup => {:end_code, "machine_setup_invalid", :workspace},
               lost => :machine_lost,
               other => nil
             }

      for {run, dispatch_run} <- pairs do
        assert StopCause.stopped_by_all(pairs)[dispatch_run.id] ==
                 StopCause.stopped_by(run, dispatch_run)
      end
    end
  end

  describe "a run whose machine stopped responding" do
    @lost "The stage stopped: it was lost, because its machine stopped responding."

    test "its exit is lost with session_lost", ctx do
      {_run, dispatch_run, work_item} =
        stopped!(ctx, :instance, [], %{
          state: "lost",
          exit_state: "lost",
          exit_reason: "session_lost"
        })

      assert StopCause.parts(dispatch_run, work_item) ==
               {:whole, @lost <> " Nothing in #{work_item.target_path} needs to change."}

      assert [
               %{
                 "text" =>
                   "The stage stopped: it was lost, because its machine stopped responding." <> _
               }
             ] =
               Apiary.Stages.Points.stopped(StopCause.parts(dispatch_run, work_item))
    end

    test "the lost-run check ended it for its silence", ctx do
      {_run, dispatch_run, work_item} =
        stopped!(ctx, :instance, [], %{state: "lost", silenced_at: DateTime.utc_now()}, :lost)

      assert StopCause.parts(dispatch_run, work_item) ==
               {:whole, @lost <> " Nothing in #{work_item.target_path} needs to change."}
    end

    test "another lost run keeps the line of a lost run", ctx do
      # Past its deadline or never attached: lost, with no silence.
      {_run, dispatch_run, work_item} = stopped!(ctx, :instance, [], %{state: "lost"}, :lost)

      assert StopCause.parts(dispatch_run, work_item) ==
               {"The stage stopped reporting.", nil}

      # Its end not recorded at the gateway.
      {_run, dispatch_run, work_item} =
        stopped!(ctx, :instance, [], %{
          state: "lost",
          exit_state: "lost",
          exit_reason: "gateway_lost"
        })

      assert StopCause.parts(dispatch_run, work_item) ==
               {"The stage ended without a result.", nil}
    end
  end

  describe "a run that ended with an end code" do
    defp ended!(ctx, place, code),
      do:
        stopped!(ctx, place, [], %{
          state: "failed",
          exit_state: "failed",
          exit_reason: code,
          reason: code
        })

    # The point the work item shows: its text, and its fix where it has one.
    defp point(dispatch_run, work_item) do
      [point] = Apiary.Stages.Points.stopped(StopCause.parts(dispatch_run, work_item))
      {point["text"], point["fix"]}
    end

    test "a cause on our side: nothing in the target needs to change", ctx do
      for {code, cause} <- [
            {"push_credential_missing",
             "The stage's work could not be sent, because the stage had no permission to send it."},
            {"push_not_recorded",
             "The stage sent its work to TARGET, but the sending was not recorded."},
            {"run_documents_invalid", "The machine could not read the run's settings."},
            {"machine_setup_invalid", "The machine was not set up for this run."}
          ] do
        {_run, dispatch_run, work_item} = ended!(ctx, :instance, code)
        t = work_item.target_path

        assert point(dispatch_run, work_item) ==
                 {String.replace(cause, "TARGET", t) <>
                    " Nothing in #{t} needs to change.", nil},
               code
      end
    end

    test "a machine of a pool of the workspace not set up: its admin can see the cause", ctx do
      {run, dispatch_run, work_item} = ended!(ctx, :workspace, "machine_setup_invalid")

      assert point(dispatch_run, work_item) ==
               {"The machine was not set up for this run.",
                "An admin of #{ctx.scope.workspace.name} can see the cause on the page of run ##{run.number}."}
    end

    test "a cause whose side the code does not say, and the agent's: another round", ctx do
      for {code, cause} <- [
            {"target_fetch_failed", "The machine could not fetch TARGET."},
            {"forge_unreachable", "The machine could not reach TARGET."},
            {"repository_check_failed", "A git step on TARGET failed on the machine."},
            {"runtime_install_failed", "The machine could not install the runtime."},
            {"step_out_of_disk", "A step ran out of disk space."},
            {"push_scope_refused",
             "The agent changed files that this step may not change, for example a file outside its plan, so the run's work was not sent."},
            {"push_key_found",
             "The stage's work contains the value of a secret, or is too large to check, so not all of it was sent."},
            {"history_rewritten",
             "The agent rewrote commits that the run started from, so nothing was pushed."}
          ] do
        {_run, dispatch_run, work_item} = ended!(ctx, :instance, code)

        assert point(dispatch_run, work_item) ==
                 {String.replace(cause, "TARGET", work_item.target_path), nil},
               code
      end
    end

    test "a cause on the workspace's side: its fix, then another round", ctx do
      {_run, dispatch_run, work_item} = ended!(ctx, :instance, "push_head_changed")
      t = work_item.target_path

      assert point(dispatch_run, work_item) ==
               {"The branch of this work item in #{t} has commits that Qory Apiary has no record of, so nothing was pushed.",
                "Set the branch back to the commit that the push step shows."}

      {_run, dispatch_run, work_item} = ended!(ctx, :instance, "push_refused")
      t = work_item.target_path

      assert point(dispatch_run, work_item) ==
               {"#{t} did not allow the push.",
                "Check that the integration for #{t} may push to branches whose names start with qory/, for example that no branch rule protects them."}
    end

    test "a harness that stopped the run: the workspace's, or the one built in", ctx do
      {_run, dispatch_run, work_item} = ended!(ctx, :instance, "harness_invalid")

      assert point(dispatch_run, work_item) ==
               {"The stage stopped: a problem in the harness.", nil}

      {_run, dispatch_run, work_item} = ended!(ctx, :instance, "harness_invalid")

      {1, _rows} =
        Repo.update_all(
          from(h in Apiary.Harnesses.RunHarness, where: h.dispatch_run_id == ^dispatch_run.id),
          set: [origin: :builtin, document: %{"extends" => %{"stack" => "core"}}]
        )

      assert point(dispatch_run, work_item) ==
               {"The stage stopped: a problem in the harness. " <>
                  "Nothing in #{work_item.target_path} needs to change.", nil}

      # The Qory harness of the workspace's type, which a walk takes where the workspace
      # chose none, is shared with every workspace too.
      {_run, dispatch_run, work_item} = ended!(ctx, :instance, "harness_invalid")

      {1, _rows} =
        Repo.update_all(
          from(h in Apiary.Harnesses.RunHarness, where: h.dispatch_run_id == ^dispatch_run.id),
          set: [origin: :setting, stack_id: nil, document: %{"extends" => %{"stack" => "core"}}]
        )

      assert {"The stage stopped: a problem in the harness." <> _nothing, nil} =
               point(dispatch_run, work_item)
    end

    test "a harness shared with every workspace that stopped the run pauses the stage",
         ctx do
      shared = fn dispatch_run ->
        {1, _rows} =
          Repo.update_all(
            from(h in Apiary.Harnesses.RunHarness, where: h.dispatch_run_id == ^dispatch_run.id),
            set: [origin: :setting, stack_id: nil, document: %{"extends" => %{"stack" => "core"}}]
          )

        dispatch_run
      end

      {_run, dispatch_run, _work_item} = ended!(ctx, :instance, "harness_invalid")
      refute StopCause.paused?(dispatch_run)

      {run, dispatch_run, _work_item} = ended!(ctx, :instance, "harness_invalid")
      assert dispatch_run |> shared.() |> StopCause.paused?()
      assert StopCause.paused_all([{run, dispatch_run}]) == MapSet.new([dispatch_run.id])

      # A run a member cancelled stopped because they did; another end code does not pause.
      run |> Ecto.Changeset.change(cancel_requested_at: DateTime.utc_now()) |> Repo.update!()
      refute StopCause.paused?(dispatch_run)

      {_run, dispatch_run, _work_item} = ended!(ctx, :instance, "push_key_found")
      refute dispatch_run |> shared.() |> StopCause.paused?()
      refute StopCause.paused?(nil)
    end

    # The walk of the run took the Qory harness, shared with every workspace.
    defp shared_harness!(dispatch_run) do
      {1, _rows} =
        Repo.update_all(
          from(h in Apiary.Harnesses.RunHarness, where: h.dispatch_run_id == ^dispatch_run.id),
          set: [origin: :setting, stack_id: nil, document: %{"extends" => %{"stack" => "core"}}]
        )

      dispatch_run
    end

    # Whether the escalation of the stopped run pauses its stage, as each read says it.
    defp pauses?(dispatch_run, cause \\ :run_stopped, points \\ []) do
      escalation = %Apiary.Stages.Escalation{cause: cause, points: points}
      paused = StopCause.paused_stage?(escalation, dispatch_run)
      run = Repo.one(from r in Run, where: r.dispatch_run_id == ^dispatch_run.id)

      assert paused ==
               (StopCause.paused_stages([{escalation, run, dispatch_run}]) ==
                  MapSet.new([dispatch_run.id]))

      if cause == :run_stopped and points == [],
        do: assert(StopCause.in_qory?(dispatch_run) == paused)

      paused
    end

    test "an end code pauses the stage where its cause is in Qory", ctx do
      no_session = &stopped!(ctx, &1, [{"join", "start the agent", "failed"}], no_session())

      image =
        &stopped!(ctx, &1, [], %{
          state: "failed",
          exit_state: "failed",
          exit_reason: "image_access_denied"
        })

      lost =
        &stopped!(ctx, &1, [], %{
          state: "lost",
          exit_state: "lost",
          exit_reason: "session_lost"
        })

      silent =
        &stopped!(ctx, &1, [], %{state: "lost", silenced_at: DateTime.utc_now()}, :lost)

      # On each pool, with the workspace's harness: `{stop, shared pool, workspace's pool}`.
      codes =
        for {code, shared, workspace} <- [
              {"run_documents_invalid", true, true},
              {"run_api_failed", true, true},
              {"next_session_failed", true, true},
              {"push_credential_missing", true, true},
              {"push_not_recorded", true, true},
              {"machine_setup_invalid", true, false},
              {"runtime_install_failed", true, false},
              {"step_out_of_disk", true, false},
              {"forge_unreachable", true, false},
              {"harness_invalid", false, false},
              {"target_fetch_failed", false, false},
              {"repository_check_failed", false, false},
              {"push_refused", false, false},
              {"push_head_changed", false, false},
              {"push_key_found", false, false},
              {"push_scope_refused", false, false},
              {"history_rewritten", false, false},
              {"model_key_unauthorized", false, false},
              {"timeout", false, false}
            ],
            do: {code, &ended!(ctx, &1, code), shared, workspace}

      for {name, stop, shared, workspace} <-
            [
              {"no agent", no_session, true, false},
              {"no image", image, true, false},
              {"machine lost", lost, true, false},
              {"machine silent", silent, true, false}
            ] ++ codes,
          {place, paused} <- [instance: shared, workspace: workspace] do
        {run, dispatch_run, _work_item} = stop.(place)
        assert {name, place, pauses?(dispatch_run)} == {name, place, paused}

        # A run that a member cancelled stopped because they did.
        run |> Ecto.Changeset.change(cancel_requested_at: DateTime.utc_now()) |> Repo.update!()
        refute pauses?(dispatch_run)
      end
    end

    test "on the harness shared with every workspace alone, more stops pause the stage", ctx do
      no_verdict = Apiary.Stages.Points.no_verdict()

      error = fn ->
        {_run, dispatch_run, _work_item} = ended!(ctx, :workspace, "exit_code")
        dispatch_run |> Ecto.Changeset.change(result_outcome: :error) |> Repo.update!()
      end

      ended = fn code, cause ->
        {_run, dispatch_run, _work_item} =
          stopped!(ctx, :workspace, [], %{state: "failed", exit_reason: code}, cause)

        dispatch_run
      end

      for {name, stop, cause, points} <- [
            {"error", error, :run_stopped, []},
            {"stopped reporting", fn -> ended.(nil, :lost) end, :run_stopped, []},
            {"no verdict", fn -> ended.(nil, :run_ended) end, :run_stopped, no_verdict},
            {"no output", fn -> ended.(nil, :run_ended) end, :check_failed, []},
            {"harness", fn -> ctx |> ended!(:workspace, "harness_invalid") |> elem(1) end,
             :run_stopped, []}
          ] do
        dispatch_run = stop.()
        assert {name, pauses?(dispatch_run, cause, points)} == {name, false}
        shared_harness!(dispatch_run)
        assert {name, pauses?(dispatch_run, cause, points)} == {name, true}
      end
    end

    test "a run that did not start pauses the stage where its line has no fix of a person's",
         ctx do
      person = fn cause, detail ->
        {_run, dispatch_run, work_item} = stopped!(ctx, :instance, [], %{})

        # Only a fault before the start that Qory Apiary found has an outcome.
        no_outcome = ~w(released closed undone collection_ended superseded prebuilt)a
        outcome = if cause not in [:run_refused | no_outcome], do: :error

        dispatch_run =
          dispatch_run
          |> Ecto.Changeset.change(end_cause: cause, end_detail: detail, result_outcome: outcome)
          |> Repo.update!()

        {dispatch_run, StopCause.text(dispatch_run, work_item)}
      end

      for {detail, paused} <- [
            {"internal", true},
            {"engine_unreachable", true},
            {"some_new_code", true},
            {nil, true},
            {"model_key_missing", false},
            {"wall_required", false},
            {"credential_conflict", false},
            {"run_configuration_invalid", false},
            {"tool_unknown", false},
            {"image_unknown", false},
            {"image_not_allowed", false},
            {"image_user_root", false},
            {"variable_reserved", false},
            {"placeholder_conflict", false},
            {"mount_mode_conflict", false},
            {"mount_contains_forager_files", false}
          ] do
        {dispatch_run, _text} = person.(:run_refused, detail)
        assert {detail, pauses?(dispatch_run)} == {detail, paused}
      end

      # Each other end before the start: one with no text of its own, and one that writes
      # with no work item to write for.
      for cause <- Ecto.Enum.values(DispatchRun, :end_cause) -- [:run_ended, :lost, :run_refused] do
        {dispatch_run, text} = person.(cause, nil)
        paused = text =~ "cannot describe" or cause == :write_without_work_item
        assert {cause, pauses?(dispatch_run)} == {cause, paused}
      end
    end

    test "escalate of a process beside the stage pauses by its points, on the shared harness",
         ctx do
      again = %{"text" => "It did not work.", "action" => "run_again"}
      answer = %{"text" => "Which side wins?", "action" => "answer"}
      variables = Map.put(again, "variables", ["SHOP_URL"])
      fix = Map.put(again, "fix", "Undo those changes.")
      {_run, dispatch_run, _work_item} = ended!(ctx, :workspace, "exit_code")

      beside? = fn points ->
        StopCause.paused_beside?(
          %Apiary.Stages.Escalation{cause: :escalate, points: points},
          dispatch_run
        )
      end

      refute beside?.([again])
      shared_harness!(dispatch_run)
      assert beside?.([again, again])
      for point <- [answer, variables, fix], do: refute(beside?.([again, point]))

      # The stage's verdict `escalate` is a person's decision.
      refute pauses?(dispatch_run, :escalate, [again])
    end

    test "paused_condition/0 agrees with paused?/1 on each kind of run", ctx do
      harness = fn dispatch_run, set ->
        {1, _rows} =
          Repo.update_all(
            from(h in Apiary.Harnesses.RunHarness, where: h.dispatch_run_id == ^dispatch_run.id),
            set: set
          )
      end

      builtin = [origin: :builtin, document: %{"extends" => %{"stack" => "core"}}]
      qory = [origin: :setting, stack_id: nil, document: %{"extends" => %{"stack" => "core"}}]

      # The workspace's choice of a harness, whose stack the walk read.
      %{id: stack_id} =
        Repo.insert!(%Apiary.Stacks.Stack{
          organisation_id: ctx.scope.workspace.organisation_id,
          workspace_id: ctx.scope.workspace.id,
          choice: :qory,
          version_kind: :branch,
          version_name: "main",
          harness: "extends:\n  git: #{Apiary.Harnesses.Qory.git()}\n  stack: core\n"
        })

      chosen = fn base, more ->
        [
          origin: :setting,
          stack_id: stack_id,
          document:
            Map.merge(
              %{"extends" => Map.merge(%{"ref" => "main", "stack" => "core"}, base)},
              more
            )
        ]
      end

      qory_stack = chosen.(%{"git" => Apiary.Harnesses.Qory.git()}, %{})

      qory_named =
        chosen.(%{"git" => Apiary.Harnesses.Qory.git()}, %{
          "name" => "Acme",
          "description" => "The harness of Acme's workspace."
        })

      acme_stack = chosen.(%{"git" => "https://code.example.com/acme/harness"}, %{})

      qory_with_modules =
        chosen.(%{"git" => Apiary.Harnesses.Qory.git()}, %{
          "modules" => [%{"git" => "https://code.example.com/acme/modules", "ref" => "main"}]
        })

      runs =
        for {set, changes, expected} <- [
              # The harness built into Qory Apiary, and the Qory harness of a type.
              {builtin, nil, true},
              {qory, nil, true},
              # The Qory harness that the workspace chose, through its stack.
              {qory_stack, nil, true},
              # With a name and a description, which add nothing to it.
              {qory_named, nil, true},
              # The workspace's harness: no walk of a stack, a harness repository, and the
              # Qory harness with modules of the workspace's.
              {[], nil, false},
              {acme_stack, nil, false},
              {qory_with_modules, nil, false},
              # A hidden harness; the Qory harness a workspace chose has nothing to hide.
              {qory ++ [harness_hidden: true], nil, false},
              {qory_stack ++ [harness_hidden: true], nil, true},
              # A run a member cancelled.
              {builtin, {:run, cancel_requested_at: DateTime.utc_now()}, false},
              # A run that sent a result with an error.
              {builtin, {:dispatch_run, result_outcome: :error}, false}
            ] do
          {run, dispatch_run, _work_item} = ended!(ctx, :instance, "harness_invalid")
          if set != [], do: harness.(dispatch_run, set)

          case changes do
            {:run, change} ->
              run |> Ecto.Changeset.change(change) |> Repo.update!()

            {:dispatch_run, change} ->
              dispatch_run |> Ecto.Changeset.change(change) |> Repo.update!()

            nil ->
              :ok
          end

          {run, dispatch_run, expected}
        end

      ids =
        Repo.all(
          from r in Run,
            as: :run,
            where: r.id in ^Enum.map(runs, fn {run, _dispatch_run, _expected} -> run.id end),
            where: ^StopCause.paused_condition(),
            select: r.id
        )

      for {run, dispatch_run, expected} <- runs do
        assert StopCause.paused?(Repo.get!(DispatchRun, dispatch_run.id)) == expected
        assert run.id in ids == expected
        assert StopCause.run_paused?(Repo.get!(Run, run.id)) == expected
      end
    end

    test "the fault's module decides where the harness is, before the walk", ctx do
      # The workspace's choice of the Qory harness, whose stack the walk read.
      %{id: stack_id} =
        Repo.insert!(%Apiary.Stacks.Stack{
          organisation_id: ctx.scope.workspace.organisation_id,
          workspace_id: ctx.scope.workspace.id,
          choice: :qory,
          version_kind: :branch,
          version_name: "main",
          harness: "extends:\n  git: #{Apiary.Harnesses.Qory.git()}\n  stack: core\n"
        })

      qory_base = %{"git" => Apiary.Harnesses.Qory.git(), "ref" => "main", "stack" => "core"}

      qory_stack = [
        origin: :setting,
        stack_id: stack_id,
        document: %{"extends" => qory_base}
      ]

      # A target's harness file, such as one that extends the Qory harness and adds a module
      # of its own: the walk keeps no document of it.
      file = [origin: :file, document: nil]

      exit = fn fault ->
        data = %{"state" => "failed", "reason" => "harness_invalid", "exit_code" => 1}
        if fault, do: Map.put(data, "fault", fault), else: data
      end

      qory = %{"module" => "core", "from" => "qory"}
      workspace = %{"module" => "acme-checks", "from" => "workspace"}
      other = %{"module" => "core", "from" => "vendor"}

      runs =
        for {walk, data, expected} <- [
              # A fault Qory's code wrote, in a harness the walk calls the target's.
              {file, exit.(qory), true},
              # A fault the workspace's module wrote, in a harness the walk calls Qory's.
              {qory_stack, exit.(workspace), false},
              # No fault, and a side Qory Apiary does not know: the walk decides.
              {file, exit.(nil), false},
              {qory_stack, exit.(nil), true},
              {file, exit.(other), false},
              {qory_stack, exit.(other), true}
            ] do
          {run, dispatch_run, work_item} = stopped!(ctx, :instance, [], %{})

          {1, _rows} =
            Repo.update_all(
              from(h in Apiary.Harnesses.RunHarness,
                where: h.dispatch_run_id == ^dispatch_run.id
              ),
              set: [state: :resolved] ++ walk
            )

          events_fixture(run, [{1, "run.exited", data}])
          {:ok, run} = Projector.project(run)
          assert run.exit_reason == "harness_invalid"

          {run, dispatch_run, work_item, expected}
        end

      ids =
        Repo.all(
          from r in Run,
            as: :run,
            where: r.id in ^Enum.map(runs, fn {run, _d, _w, _e} -> run.id end),
            where: ^StopCause.paused_condition(),
            select: r.id
        )

      for {run, dispatch_run, work_item, expected} <- runs do
        place = if expected, do: :instance, else: :workspace
        dispatch_run = Repo.get!(DispatchRun, dispatch_run.id)

        assert StopCause.stopped_by(Repo.get!(Run, run.id), dispatch_run) ==
                 {:end_code, "harness_invalid", place}

        assert StopCause.paused?(dispatch_run) == expected
        assert run.id in ids == expected
        assert StopCause.run_paused?(Repo.get!(Run, run.id)) == expected

        assert point(dispatch_run, work_item) ==
                 if(expected,
                   do:
                     {"The stage stopped: a problem in the harness. " <>
                        "Nothing in #{work_item.target_path} needs to change.", nil},
                   else: {"The stage stopped: a problem in the harness.", nil}
                 )
      end
    end

    test "a run whose provider refused every model key reads Stopped, and its stage does not pause",
         ctx do
      {refused, dispatch_run, _work_item} = ended!(ctx, :instance, "model_key_unauthorized")
      {cancelled, _dispatch_run, _work_item} = ended!(ctx, :instance, "model_key_unauthorized")

      cancelled
      |> Ecto.Changeset.change(cancel_requested_at: DateTime.utc_now())
      |> Repo.update!()

      assert StopCause.run_paused?(Repo.get!(Run, refused.id))
      refute StopCause.run_paused?(Repo.get!(Run, cancelled.id))
      refute StopCause.paused?(Repo.get!(DispatchRun, dispatch_run.id))
    end

    test "a run that stopped on a fault in Qory is in the Stopped family of the runs list",
         ctx do
      {paused, dispatch_run, _work_item} = ended!(ctx, :instance, "harness_invalid")

      {1, _rows} =
        Repo.update_all(
          from(h in Apiary.Harnesses.RunHarness, where: h.dispatch_run_id == ^dispatch_run.id),
          set: [origin: :builtin, document: %{"extends" => %{"stack" => "core"}}]
        )

      # A run that failed on the workspace's harness stays failed.
      {failed, _dispatch_run, _work_item} = ended!(ctx, :instance, "harness_invalid")

      scope = ctx.scope
      now = DateTime.utc_now()
      parse = &Apiary.Runs.Filters.parse(&1, :runs)

      ids = fn params ->
        Enum.map(Apiary.Runs.page_runs(scope, parse.(params), now).runs, & &1.id)
      end

      assert ids.(%{"state" => "paused"}) == [paused.id]
      assert ids.(%{"state" => "failed"}) == [failed.id]

      assert %{runs: runs} = Apiary.Runs.page_runs(scope, parse.(%{}), now)
      assert Enum.find(runs, &(&1.id == paused.id)).qory_paused
      refute Enum.find(runs, &(&1.id == failed.id)).qory_paused

      assert %{ended_badly: 1} = Apiary.Runs.view_counts(scope, parse.(%{}), now)

      facets = Apiary.Runs.run_facets(scope, parse.(%{}), now: now)
      assert {"paused", "paused", 1} in facets.state.options
      assert {"failed", "failed", 1} in facets.state.options

      assert [day] = Apiary.Runs.day_facts(scope, DateTime.add(now, -3600, :second))
      assert %{paused: 1, ended_badly: 1} = day

      [hit] = Apiary.Runs.search_runs(scope, paused.public_id)
      assert hit.qory_paused

      # The counts of a target leave it out of ended badly, as the overview does.
      target =
        Apiary.NodesFixtures.target_fixture(%{
          organisation_id: scope.organisation.id,
          workspace_id: scope.workspace.id,
          system: "github.example",
          path: "acme/shop"
        })

      {2, _runs} =
        Repo.update_all(from(r in Run, where: r.id in ^[paused.id, failed.id]),
          set: [target_id: target.id]
        )

      assert %{runs: 2, ended_badly: 1} = Apiary.Targets.summary(scope, target, now).window
      # Each run's queue made the row of its work item's target, with no run of its own.
      assert %{rows: rows} = Apiary.Targets.page(scope, %{}, now)
      assert %{runs: 2, ended_badly: 1} = Enum.find(rows, &(&1.target.id == target.id))
    end

    test "a cause that names the target reads as no result for a work item with no target",
         ctx do
      {_run, dispatch_run, work_item} = ended!(ctx, :instance, "push_refused")
      work_item = %{work_item | target_path: nil}
      dispatch_run = %{dispatch_run | target_id: nil}

      assert StopCause.parts(dispatch_run, work_item) ==
               {"The stage ended without a result.", nil}

      # One that names no target says its cause.
      {_run, dispatch_run, work_item} = ended!(ctx, :instance, "push_key_found")

      assert {"The stage's work contains the value of a secret" <> _rest, nil} =
               StopCause.parts(dispatch_run, %{work_item | target_path: nil})
    end

    test "the words of every code: the source's, with no software word", _ctx do
      facts = %{target: "acme/shop", workspace: "Shop", run: "#19", stage: "Build"}

      Gettext.with_locale(ApiaryWeb.Gettext, "en", fn ->
        assert %{cause: "acme/shop did not allow the run's work.", fix: fix} =
                 StopCause.end_code_words("push_refused", nil, facts)

        assert fix ==
                 "Check that the connection for acme/shop may change it, for example that no rule in acme/shop blocks the change."

        assert %{cause: "A step on the files of acme/shop failed on the machine."} =
                 StopCause.end_code_words("repository_check_failed", nil, facts)
      end)
    end
  end

  describe "the cause line of a failed pull" do
    @tag needs: [:factory, :registry]
    test "leaves out the reference of the environment image Qory Apiary built", ctx do
      image = registry_image(ctx.scope.organisation.id, String.duplicate("a", 64))

      {run, _dispatch_run, work_item} =
        stopped!(ctx, :instance, [{"image", image, "failed"}], no_session())

      assert %{
               stopped: %{what: "Pull the images failed with exit code 1.", detail: nil} = stopped
             } =
               Preparation.read(ctx.scope, run)

      assert stopped.fix == "Nothing in #{work_item.target_path} needs to change."
    end

    test "keeps the reference of an image the workspace named", ctx do
      {run, _dispatch_run, _work_item} =
        stopped!(
          ctx,
          :instance,
          [{"image", "registry.example.com/acme/storefront-dev:1", "failed"}],
          no_session()
        )

      assert %{stopped: %{what: what}} = Preparation.read(ctx.scope, run)

      assert what ==
               "Pull the images failed with exit code 1 (registry.example.com/acme/storefront-dev:1)."
    end

    test "on a pool of the workspace keeps its admin as who reads the cause", ctx do
      {run, _dispatch_run, _work_item} =
        stopped!(
          ctx,
          :workspace,
          [{"image", "registry.example.com/acme/a:1", "failed"}],
          no_session()
        )

      assert %{stopped: %{fix: fix}} = Preparation.read(ctx.scope, run)

      assert fix ==
               "An admin of #{ctx.scope.workspace.name} reads the cause in the step's output."
    end
  end

  test "a registered run is read with what stopped_by reads", ctx do
    {run, dispatch_run, _work_item} =
      stopped!(ctx, :instance, [{"join", "join 1", "failed"}], no_session())

    assert StopCause.stopped_by(Repo.get!(Run, run.id), dispatch_run) ==
             {:agent_did_not_start, :agent, :instance}
  end

  describe "what each reader does about an end code, on every page" do
    # The readers of the scope's workspace: a member, an owner (an admin of the
    # organisation and of the workspace) and a member who is an instance admin.
    defp readers(ctx) do
      %{scope: member} = member_fixture(ctx.scope)
      %{scope: instance_admin} = member_fixture(ctx.scope)
      {:ok, _grant} = Apiary.Organisations.grant_instance_admin(instance_admin.user)
      in_workspace = &%{&1 | organisation: ctx.scope.organisation, workspace: ctx.scope.workspace}

      [
        member: in_workspace.(member),
        owner: ctx.scope,
        instance_admin: in_workspace.(instance_admin)
      ]
    end

    # What `scope`'s person reads below the cause of the run: on the work item, as its
    # escalation's point takes it (`Apiary.Stages.status/3`), on Explore's tab and on the
    # run page; one text, nil for none.
    defp read(scope, run, dispatch_run, work_item) do
      work_item_line = StopCause.action(:read, dispatch_run, work_item, StopCause.reader(scope))
      run_page = Preparation.read(scope, Repo.get!(Run, run.id)).action

      %{run: %{action: explore}} = Apiary.WorkItems.explore(scope, work_item)

      assert run_page == work_item_line
      assert explore == work_item_line
      work_item_line
    end

    test "each code, at each place, for each reader", ctx do
      readers = readers(ctx)
      ws = ctx.scope.workspace.name
      org = ctx.scope.organisation.name

      for {code, place} <- [
            {"push_refused", :workspace},
            {"target_fetch_failed", :workspace},
            {"forge_unreachable", :workspace},
            {"repository_check_failed", :workspace},
            {"run_api_failed", :workspace},
            {"runtime_install_failed", :workspace},
            {"step_out_of_disk", :workspace},
            {"machine_setup_invalid", :workspace},
            {"forge_unreachable", :instance},
            {"repository_check_failed", :instance},
            {"run_api_failed", :instance},
            {"runtime_install_failed", :instance},
            {"step_out_of_disk", :instance},
            {"machine_setup_invalid", :instance},
            {"harness_invalid", :workspace},
            {"history_rewritten", :workspace},
            {"prebuilt_image_too_large", :workspace},
            {"push_head_changed", :workspace}
          ] do
        {run, dispatch_run, work_item} = ended!(ctx, place, code)
        t = work_item.target_path
        n = "##{run.number}"

        expected =
          case {code, place} do
            {"push_refused", _place} ->
              ask =
                "Ask an admin of #{org} to check that the integration for #{t} may push to branches whose names start with qory/."

              %{
                member: ask,
                owner:
                  "Check that the integration for #{t} may push to branches whose names start with qory/, for example that no branch rule protects them.",
                instance_admin: ask
              }

            {"target_fetch_failed", _place} ->
              ask =
                "Ask an admin of #{org} to check that the connection for #{t} still reaches it."

              %{
                member: ask,
                owner: "Check that the connection for #{t} still reaches it.",
                instance_admin: ask
              }

            {"machine_setup_invalid", :workspace} ->
              ask = "Ask an admin of #{ws} to see the cause on the page of run #{n}."
              %{member: ask, owner: "See the cause on the page of run #{n}.", instance_admin: ask}

            {_code, :workspace}
            when code in ~w(forge_unreachable repository_check_failed run_api_failed
                            runtime_install_failed step_out_of_disk) ->
              ask =
                "If it fails again, ask an admin of #{ws} to see the cause on the page of run #{n}."

              %{
                member: ask,
                owner: "If it fails again, see the cause on the page of run #{n}.",
                instance_admin: ask
              }

            {_code, :instance} ->
              %{member: nil, owner: nil, instance_admin: "See the cause on the page of run #{n}."}

            {"harness_invalid", _place} ->
              ask = "Ask an admin of #{ws} to correct the harness."

              %{
                member: ask,
                owner:
                  "Correct the harness on the set-up step Harness or in the harness file of #{t}.",
                instance_admin: ask
              }

            {"history_rewritten", _place} ->
              ask = "If it happens again, ask an admin of #{ws} to check the harness's workflow."

              %{
                member: ask,
                owner:
                  "If it happens again, check that the harness's workflow does not rebase, amend or reset commits.",
                instance_admin: ask
              }

            {"prebuilt_image_too_large", _place} ->
              %{
                member: nil,
                owner: nil,
                instance_admin:
                  "Make the image smaller, or raise Largest environment image in Instance settings › Configuration."
              }

            {"push_head_changed", _place} ->
              %{member: nil, owner: nil, instance_admin: nil}
          end

        for {name, scope} <- readers do
          assert read(scope, run, dispatch_run, work_item) == expected[name],
                 "#{code} #{place} #{name}"
        end
      end
    end
  end
end
