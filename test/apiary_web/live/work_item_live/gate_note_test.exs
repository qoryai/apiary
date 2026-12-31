defmodule ApiaryWeb.WorkItemLive.GateNoteTest do
  # The gate card's list of what runs changed since a member's last approval at any gate
  # (`ApiaryWeb.WorkItemLive.GateChanges.note/1`): a run records each change as a decided
  # question whose `decision.changed` is `criterion`, `check`, `answer` or `already_met`,
  # and the card lists each change with a link to its row in the Decisions frame. A
  # `criterion` or `check` record links the criteria version its run pushed: the next run
  # reads it, and Approve at the next gate records it. Three people: sam and alex, Build's
  # approvers, and kim, a member Build does not list.
  #
  # The fake changes the whole node (`ApiaryWeb.WorkflowFake.install/0`), so the module is
  # not async.
  use ApiaryWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import Apiary.StagesFixtures
  import Apiary.WorkItemsFixtures, only: [understood_result: 0]

  alias Apiary.{Artifacts, Processes, Repo, Stages, WorkItems}
  alias Apiary.Explore.Questions
  alias Apiary.OrganisationsFixtures, as: OF
  alias Apiary.WorkItems.WorkItem
  alias ApiaryWeb.WorkflowFake
  alias ApiaryWeb.WorkItemLive.Decision

  @moduletag needs: [:factory, :workflow_model]

  @shape "st_p9w5cvh311"
  @build "st_6ns22c4pav"
  @verify "st_m1mqbeywdg"

  @workflows ~w(shape-a-ticket plan-the-build verify-a-ticket)

  @note "#work-item-look-note"
  @criterion "#work-item-tab-output-acceptance-criteria-parts-ac-2"

  @ac1 %{
    "id" => "ac-1",
    "text" => "A member cancels a booking of theirs on My bookings.",
    "check" => "Demo: Cancel a booking on My bookings"
  }

  @ac3 %{
    "id" => "ac-3",
    "text" => "The member gets an email that confirms the cancellation.",
    "check" => "Tests"
  }

  @criteria_one %{
    "summary" => "Members cancel their bookings.",
    "criteria" => [
      @ac1,
      %{
        "id" => "ac-2",
        "text" => "The booking is cancelled at once.",
        "check" => "Demo: Cancel a booking"
      },
      @ac3
    ]
  }

  @criteria_two %{
    "summary" => "Members cancel their bookings.",
    "criteria" => [
      @ac1,
      %{
        "id" => "ac-2",
        "text" => "The booking is cancelled within 2 seconds.",
        "check" => "Demo: Cancel a booking"
      },
      @ac3
    ]
  }

  setup_all do
    previous = WorkflowFake.install()
    on_exit(fn -> WorkflowFake.uninstall(previous) end)
    :ok
  end

  setup do
    n = System.unique_integer([:positive])
    %{user: sam} = OF.sign_up_fixture(%{email: "sam#{n}@example.com"})
    scope = Apiary.Organisations.load_scope(Apiary.Accounts.Scope.for_user(sam))
    workspace = scope.workspace

    [alex, kim] =
      for name <- ~w(alex kim) do
        %{token: token} = OF.invitation_fixture(scope, %{"email" => "#{name}#{n}@example.com"})

        %{user: user} =
          OF.sign_up_fixture(%{email: "#{name}#{n}@example.com", invitation_token: token})

        user
      end

    :ok =
      Processes.record_declared(
        workspace,
        Processes.qory_workflows(Apiary.Stacks.Sources.chosen(workspace)) ++ @workflows
      )

    for workflow <- @workflows do
      Repo.insert!(%Apiary.Stacks.Stack{
        organisation_id: workspace.organisation_id,
        workspace_id: workspace.id,
        workflow: workflow,
        access: :read
      })
    end

    for name <- ~w(spec build-report) do
      {:ok, _type} =
        Artifacts.create_type(scope, workspace, %{
          "name" => name,
          "base_view" => "document",
          "size_limit" => 1_048_576,
          "max_files" => 1
        })
    end

    process!(scope, [sam.id, alex.id])
    %{scope: scope, sam: sam, alex: alex, kim: kim}
  end

  # The default process with Shape writing the spec and the acceptance criteria, Build
  # reading them and writing the build report, its gate listing `approvers`, and Verify
  # with a gate any member approves.
  defp process!(scope, approvers) do
    document = Processes.default_document("software")

    stages =
      Enum.map(document["stages"], fn
        %{"id" => @shape} = stage ->
          Map.merge(stage, %{
            "sequence" => [%{"workflow" => "shape-a-ticket"}],
            "outputs" => [
              %{"type" => "spec", "required" => false},
              %{"type" => "acceptance-criteria", "required" => false}
            ],
            "gate" => %{"kind" => "person", "approvers" => "members"}
          })

        %{"id" => @build} = stage ->
          Map.merge(stage, %{
            "inputs" => [
              %{"type" => "spec", "required" => false},
              %{"type" => "acceptance-criteria", "required" => false}
            ],
            "sequence" => [%{"workflow" => "plan-the-build"}],
            "outputs" => [%{"type" => "build-report", "required" => false}],
            "gate" => %{"kind" => "person", "approvers" => %{"members" => approvers}}
          })

        %{"id" => @verify} = stage ->
          Map.merge(stage, %{
            "inputs" => [%{"type" => "build-report", "required" => false}],
            "sequence" => [%{"workflow" => "verify-a-ticket"}],
            "outputs" => [],
            "gate" => %{"kind" => "person", "approvers" => "members"}
          })

        stage ->
          stage
      end)

    {:ok, _version} = Processes.save(scope, scope.workspace, %{document | "stages" => stages})
  end

  defp reload(%WorkItem{id: id}), do: Apiary.Stages.at_row(Repo.get!(WorkItem, id))

  defp page(scope, number, rest \\ ""),
    do: ~p"/#{scope.organisation}/#{scope.workspace}/work/#{number}" <> rest

  defp end_run(work_item, fun), do: work_item |> reload() |> end_run!(fun) |> reload()

  defp markdown!(run, type, text) do
    {:ok, _version} =
      Artifacts.push(
        {:run, run},
        Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
        type,
        [%{filename: "#{type}.md", content_type: "text/markdown", binary: text}],
        stage_id: run.stage_id
      )
  end

  defp json!(run, type, document) do
    {:ok, _version} =
      Stages.Artifacts.push_json(
        {:run, run},
        Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
        type,
        document,
        stage_id: run.stage_id
      )
  end

  defp passed!(run), do: json!(run, "verdict", %{"verdict" => "passed"})

  # A decided question about `about`, with `changed` as its `decision.changed` (nil for
  # none), `option` as what changed and `reason` as why, following `follows`.
  defp change(question, about, changed, option, reason, follows \\ []) do
    %{
      question: question,
      about: about,
      changed: changed,
      follows: follows,
      option: option,
      reason: reason
    }
  end

  defp criterion(id),
    do: %{"type" => "acceptance-criteria", "name" => "main", "item" => id}

  # The run `run`, registered as `registered`, records `changes` as decided questions
  # after the questions the newest version has.
  defp record!(run, registered, changes) do
    work_item = Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id))

    earlier =
      case Questions.newest(work_item) do
        {_version, document} -> document["questions"]
        nil -> []
      end

    at = DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()

    added =
      for {change, n} <- Enum.with_index(changes, length(earlier) + 1) do
        decision =
          %{
            "option" => change.option,
            "reason" => change.reason,
            "run" => registered.number,
            "at" => at
          }
          |> then(&if(change.changed, do: Map.put(&1, "changed", change.changed), else: &1))

        %{
          "id" => "q#{n}",
          "question" => change.question,
          "about" => change.about,
          "options" => [
            %{"title" => change.option, "explanation" => "What the run did."},
            %{"title" => "As approved", "explanation" => "What a person approved."}
          ],
          "state" => "decided",
          "asked" => %{"run" => registered.number, "at" => at},
          "decision" => decision
        }
        |> then(&if(change.follows == [], do: &1, else: Map.put(&1, "follows", change.follows)))
      end

    {:ok, _version} =
      Artifacts.push(
        {:run, run},
        work_item,
        "questions",
        [Questions.file(%{"questions" => earlier ++ added})],
        name: "main",
        stage_id: run.stage_id
      )
  end

  # A work item at Build's gate: Shape wrote the acceptance criteria v1, which sam approved;
  # Build's run wrote v2, with AC-2's text changed, and records `changes`.
  defp at_build!(scope, changes) do
    work_item = build_ran!(scope, changes)
    assert %WorkItem{stage_id: @build, stage_state: :at_gate} = work_item
    work_item
  end

  # A work item after Build's run: Shape wrote the acceptance criteria v1, which sam
  # approved; Build's run wrote v2, with AC-2's text changed, recorded `changes`, and
  # ended as `run_changes` say, passed for none.
  defp build_ran!(scope, changes, run_changes \\ %{}) do
    work_item = scope |> taken_in_fixture() |> end_run!(understood_result())
    {:ok, _confirmed} = WorkItems.confirm(scope, work_item, 1)

    work_item =
      end_run(work_item, fn run, _registered ->
        markdown!(run, "spec", "## Spec\n\nLet members cancel a booking.")
        json!(run, "acceptance-criteria", @criteria_one)
        passed!(run)
      end)

    {:ok, _at_build} = Stages.approve(scope, work_item, nil, expect_stage: @shape)

    result = fn run, registered ->
      markdown!(run, "build-report", "## Build report\n\nCancel within 2 seconds.")
      json!(run, "acceptance-criteria", @criteria_two)
      record!(run, registered, changes)
      if run_changes == %{}, do: passed!(run)
    end

    work_item |> reload() |> end_run!(result, run_changes) |> reload()
  end

  # Build as the last stage, with the acceptance criteria among its outputs and a gate
  # `none`: the stage passes its gate when its run ends.
  defp build_with_no_gate!(scope, opts \\ []) do
    document = Processes.current(scope.workspace).document

    # With `verify: true`, Verify follows, with its gate with a person, no input and no
    # output.
    kept =
      if opts[:verify],
        do:
          Enum.take_while(document["stages"], &(&1["id"] != @verify)) ++
            [
              document["stages"]
              |> Enum.find(&(&1["id"] == @verify))
              |> Map.merge(%{"inputs" => [], "outputs" => []})
            ],
        else: Enum.take_while(document["stages"], &(&1["id"] != @verify))

    stages =
      kept
      |> Enum.map(fn
        %{"id" => @build} = stage ->
          Map.merge(stage, %{
            "outputs" => [
              %{"type" => "build-report", "required" => false},
              %{"type" => "acceptance-criteria", "required" => false}
            ],
            "gate" => %{"kind" => "none"}
          })

        stage ->
          stage
      end)

    {:ok, _version} = Processes.save(scope, scope.workspace, %{document | "stages" => stages})
  end

  # The questions file of the work item's newest version, taken away until the returned
  # function puts it back.
  defp questions_away!(work_item) do
    {version, _document} = Questions.newest(work_item)
    [file] = version.files
    {:ok, path} = Artifacts.open_file(file)
    File.rename!(path, path <> ".away")
    back = fn -> File.rename(path <> ".away", path) end
    on_exit(back)
    back
  end

  # The numbers of the registered runs of Build's runs of the queue, oldest first.
  defp build_runs(work_item) do
    Repo.all(
      from r in Apiary.Runs.Run,
        join: d in Apiary.Dispatches.DispatchRun,
        on: d.id == r.dispatch_run_id,
        where: d.work_item_id == ^work_item.id and d.stage_id == ^@build,
        order_by: d.inserted_at,
        select: r.number
    )
  end

  defp changes do
    [
      change(
        "What should AC-2 say?",
        criterion("ac-2"),
        "criterion",
        "AC-2 allows 2 seconds.",
        "At once could not be met."
      ),
      change(
        "Which booking should the check for AC-3 use?",
        criterion("ac-3"),
        "check",
        "The check of AC-3 uses a booking made today.",
        "The booking of the approved check is in the past."
      ),
      change(
        "Where should the cancel button show?",
        %{"work_item" => true},
        "answer",
        "The cancel button shows on My bookings.",
        "The booking's page has no room for it.",
        ["q1"]
      ),
      change(
        "Does AC-1 need a change?",
        criterion("ac-1"),
        "already_met",
        "AC-1 was already met.",
        "The product already does this."
      )
    ]
  end

  # The decisions' rows on Build's tab: the questions are numbered in the order asked.
  defp row(n), do: "#work-item-tab-decisions-decision-#{n}"

  describe "the list" do
    test "lists each kind, each linked to its decision's row on Build's tab", %{
      conn: conn,
      scope: scope,
      sam: sam
    } do
      work_item = at_build!(scope, changes())
      {:ok, view, _html} = live(log_in_user(conn, sam), page(scope, work_item.number))

      assert has_element?(view, @note, "What Qory changed")

      for {line, n} <- Enum.with_index(changes(), 1) do
        assert has_element?(view, "#{@note}-#{n}-link", line.option)
        refute has_element?(view, "#{@note}-#{n}", line.reason)
      end

      # AC-2 changed: a link to its row, which has the changed words, and no line of what a
      # person asked for.
      assert has_element?(view, ~s(#{@note}-1-row[href="#{@criterion}"]), "AC-2")
      assert has_element?(view, "#{@criterion} del", "at once")
      assert has_element?(view, "#{@criterion}-mark", "Changed by Qory")
      refute has_element?(view, "#work-item-look-at")

      for n <- 2..4, do: refute(has_element?(view, "#{@note}-#{n}-row"))

      tab = page(scope, work_item.number, "/stages/#{@build}")

      for n <- 1..4 do
        href = view |> element("#{@note}-#{n}-link") |> render() |> href()
        assert href == tab <> row(n)
      end

      {:ok, tab_view, _html} = live(log_in_user(conn, sam), tab)
      assert has_element?(tab_view, row(1), "What should AC-2 say?")
      assert has_element?(tab_view, row(2), "Which booking should the check for AC-3 use?")
      assert has_element?(tab_view, row(3), "Where should the cancel button show?")
      assert has_element?(tab_view, row(4), "Does AC-1 need a change?")
    end

    test "a session's decision has them, and the criteria changed since a person's approval", %{
      scope: scope
    } do
      record =
        change(
          "How fast?",
          criterion("ac-2"),
          "criterion",
          "AC-2 allows 2 seconds.",
          "AC-2 said nothing of time."
        )

      work_item = at_build!(scope, [record])

      [%{versions: versions}] =
        for %{type: "acceptance-criteria"} = a <- Artifacts.list(work_item), do: a

      %{public_id: approved} = Enum.find(versions, &(&1.number == 1))
      # The record links the version of the run, which counts as approved for the next run.
      assert %{linked: true, public_id: written} = Enum.find(versions, &(&1.number == 2))

      decision = Decision.read(scope, work_item)
      said = "AC-2 allows 2 seconds. · AC-2"
      assert decision.notices == [%{kind: :qory_changed, text: said}]
      outputs = Map.new(decision.outputs, &{&1.type, &1})

      assert %{
               title: "Acceptance criteria",
               version: %{public_id: ^written},
               change: :changed,
               earlier: %{public_id: ^approved, files: [_]},
               mark: nil
             } = outputs["acceptance-criteria"]

      assert %{change: :new, earlier: nil} = outputs["build-report"]
    end

    test "a reader who may not decide sees the same list", %{conn: conn, scope: scope, kim: kim} do
      work_item = at_build!(scope, changes())
      {:ok, view, _html} = live(log_in_user(conn, kim), page(scope, work_item.number))

      refute has_element?(view, "#work-item-stage-gate-approve-go")

      for {line, n} <- Enum.with_index(changes(), 1) do
        assert has_element?(view, "#{@note}-#{n}-link", line.option)
        refute has_element?(view, "#{@note}-#{n}", line.reason)
      end
    end

    test "shows a kind Qory does not know, with the criterion of its about", %{
      conn: conn,
      scope: scope,
      sam: sam
    } do
      work_item = at_build!(scope, [%{hd(changes()) | changed: "reworded"}])
      {:ok, view, _html} = live(log_in_user(conn, sam), page(scope, work_item.number))

      assert has_element?(view, "#{@note}-1-link", hd(changes()).option)
      assert has_element?(view, "#{@note}-1-row", "AC-2")
    end

    test "shows nothing for a decision that changed nothing a person approved", %{
      conn: conn,
      scope: scope,
      sam: sam
    } do
      work_item =
        at_build!(scope, [
          change(
            "Which store keeps the baskets?",
            %{"work_item" => true},
            nil,
            "Redis",
            "The other services keep baskets in Redis."
          )
        ])

      {:ok, view, _html} = live(log_in_user(conn, sam), page(scope, work_item.number))

      assert has_element?(view, row(1), "Which store keeps the baskets?")
      refute has_element?(view, @note)
    end

    test "leaves out a change a member approved at an earlier stage's gate", %{
      conn: conn,
      scope: scope,
      sam: sam
    } do
      # Shape's run recorded a change, and sam approved Shape. Build's run recorded another.
      early =
        change(
          "Where should the cancel button show?",
          %{"work_item" => true},
          "answer",
          "The cancel button shows on My bookings.",
          "The booking's page has no room for it."
        )

      work_item = scope |> taken_in_fixture() |> end_run!(understood_result())
      {:ok, _confirmed} = WorkItems.confirm(scope, work_item, 1)

      work_item =
        end_run(work_item, fn run, registered ->
          json!(run, "acceptance-criteria", @criteria_one)
          record!(run, registered, [early])
          passed!(run)
        end)

      assert %WorkItem{stage_id: @shape, stage_state: :at_gate} = work_item
      {:ok, view, _html} = live(log_in_user(conn, sam), page(scope, work_item.number))
      assert has_element?(view, "#{@note}-1", early.option)

      {:ok, _at_build} = Stages.approve(scope, work_item, nil, expect_stage: @shape)

      work_item =
        end_run(work_item, fn run, registered ->
          json!(run, "acceptance-criteria", @criteria_two)
          record!(run, registered, [hd(changes())])
          passed!(run)
        end)

      assert %WorkItem{stage_id: @build, stage_state: :at_gate} = work_item
      {:ok, view, _html} = live(log_in_user(conn, sam), page(scope, work_item.number))

      refute has_element?(view, "#{@note}-1")
      assert has_element?(view, "#{@note}-2-link", hd(changes()).option)
    end

    test "leaves out an older decision about a criterion that is removed now", %{
      conn: conn,
      scope: scope,
      sam: sam
    } do
      met = fn n, id ->
        change(
          "Does AC-#{n} need a change?",
          criterion(id),
          "already_met",
          "AC-#{n} was already met.",
          "The product already does this."
        )
      end

      dropped =
        change(
          "Should AC-2 stay?",
          criterion("ac-2"),
          "criterion",
          "AC-2 is dropped.",
          "Another ticket has it."
        )

      # Shape's first run decided on each criterion. The second takes AC-3 out, as sam asked,
      # and AC-2 by its decision. No person approved the criteria yet.
      work_item = scope |> taken_in_fixture() |> end_run!(understood_result())
      {:ok, _confirmed} = WorkItems.confirm(scope, work_item, 1)

      work_item =
        end_run(work_item, fn run, registered ->
          json!(run, "acceptance-criteria", @criteria_one)
          record!(run, registered, [met.(1, "ac-1"), met.(2, "ac-2"), met.(3, "ac-3")])
          passed!(run)
        end)

      {:ok, view, _html} = live(log_in_user(conn, sam), page(scope, work_item.number))
      for n <- 1..3, do: assert(has_element?(view, "#{@note}-#{n}"))

      {:ok, _work_item} =
        Stages.request_changes(scope, work_item, "Take AC-3 out.", nil, expect_stage: @shape)

      removed = &Map.put(&1, "removed", %{"reason" => &2})
      [ac1, ac2, ac3] = @criteria_one["criteria"]

      criteria = [
        ac1,
        removed.(ac2, "Another ticket has it."),
        removed.(ac3, "A member took it out.")
      ]

      work_item =
        end_run(work_item, fn run, registered ->
          json!(run, "acceptance-criteria", %{@criteria_one | "criteria" => criteria})
          record!(run, registered, [dropped])
          passed!(run)
        end)

      assert %WorkItem{stage_id: @shape, stage_state: :at_gate} = work_item
      {:ok, view, _html} = live(log_in_user(conn, sam), page(scope, work_item.number))
      assert has_element?(view, "#{@note}-1", "AC-1 was already met.")
      refute has_element?(view, "#{@note}-2")
      refute has_element?(view, "#{@note}-3")
      assert has_element?(view, "#{@note}-4", "AC-2 is dropped.")
    end

    test "leaves out a change made before the gate's last approval by a member", %{
      conn: conn,
      scope: scope,
      sam: sam
    } do
      # Sam approved Build after its first run changed AC-2; Verify passed; sam moved the
      # work item back from Verify's gate, and Build's next run changed AC-3's check. The
      # move withdraws sam's approval, which still is the gate's last.
      work_item = at_build!(scope, [hd(changes())])
      {:ok, _at_verify} = Stages.approve(scope, work_item, nil, expect_stage: @build)
      work_item = end_run(work_item, fn run, _registered -> passed!(run) end)
      assert %WorkItem{stage_id: @verify, stage_state: :at_gate} = work_item

      {:ok, _moved} =
        Stages.move(scope, work_item, @build, "Check AC-3 again.", expect_stage: @verify)

      work_item =
        end_run(work_item, fn run, registered ->
          record!(run, registered, [Enum.at(changes(), 1)])
          passed!(run)
        end)

      assert %WorkItem{stage_id: @build, stage_state: :at_gate} = work_item
      {:ok, view, _html} = live(log_in_user(conn, sam), page(scope, work_item.number))

      refute has_element?(view, "#{@note}-1")
      assert has_element?(view, "#{@note}-2-link", Enum.at(changes(), 1).option)
    end
  end

  describe "an escalation a member accepted" do
    defp accepted_notes(work_item) do
      for %{kind: :escalation, resolution: :accept} = note <- Stages.notes(reload(work_item)),
          do: note.note
    end

    test "reaches a run of a later stage after the gate was approved, and no later take in", %{
      scope: scope
    } do
      failed = %{exit_state: "failed", outcome_state: "failed"}
      work_item = build_ran!(scope, [], failed)
      assert %WorkItem{stage_id: @build, stage_state: :escalated} = work_item

      {:ok, at_gate} =
        Stages.resolve_escalation(scope, work_item, :accept, "The report is enough.",
          expect_stage: @build
        )

      assert %WorkItem{stage_id: @build, stage_state: :at_gate} = at_gate
      assert accepted_notes(work_item) == ["The report is enough."]

      # Build's gate is approved: Verify's run still reads the accept, as the run API
      # sends it.
      {:ok, at_verify} = Stages.approve(scope, at_gate, nil, expect_stage: @build)
      assert %WorkItem{stage_id: @verify, stage_state: :running} = at_verify
      assert accepted_notes(work_item) == ["The report is enough."]

      assert [%{"kind" => "escalation", "resolution" => "accepted"}] =
               at_verify
               |> reload()
               |> ApiaryWeb.Contract.RunApi.Boundary.notes()
               |> ApiaryWeb.Contract.RunApi.Wire.notes()
               |> Jason.encode!()
               |> Jason.decode!()
               |> Enum.filter(&(&1["kind"] == "escalation"))

      # A take in again starts with no accept from the take in before.
      ticket = Repo.get!(Apiary.Sources.Item, reload(work_item).item_id)
      {:ok, _closed} = WorkItems.close(scope, reload(work_item))

      {:ok, _again} =
        WorkItems.take_in_again(scope, ticket.public_id, %{owner_id: scope.user.id})

      assert reload(work_item).take_in == 2
      assert accepted_notes(work_item) == []
    end
  end

  describe "an accept's note on the page" do
    test "shows while a stage is left to run, and not once the last stage is done", %{
      conn: conn,
      scope: scope,
      sam: sam
    } do
      failed = %{exit_state: "failed", outcome_state: "failed"}
      conn = log_in_user(conn, sam)

      # Verify follows Build: its run reads the accept, and the page lists it.
      build_with_no_gate!(scope, verify: true)
      work_item = build_ran!(scope, [], failed)

      {:ok, _accepted} =
        Stages.resolve_escalation(scope, work_item, :accept, "The report is enough.",
          expect_stage: @build
        )

      assert %WorkItem{stage_id: @verify, stage_state: :running} = reload(work_item)
      {:ok, view, _html} = live(conn, page(scope, work_item.number))
      assert has_element?(view, "#work-item-notes", "The report is enough.")

      # Build is the last stage: the accept ends the work, no run follows, and the page
      # lists no note. The run API's notes keep it.
      build_with_no_gate!(scope)
      work_item = build_ran!(scope, [], failed)

      {:ok, _accepted} =
        Stages.resolve_escalation(scope, work_item, :accept, "The report is enough.",
          expect_stage: @build
        )

      assert %WorkItem{stage_id: @build, stage_state: :done} = reload(work_item)
      assert accepted_notes(work_item) == ["The report is enough."]
      {:ok, view, _html} = live(conn, page(scope, work_item.number))
      refute has_element?(view, "#work-item-notes")
      refute render(view) =~ "Notes for the next run"
    end
  end

  describe "the runs since the last approval by a member" do
    test "a run a member cancelled is left out", %{scope: scope} do
      work_item = at_build!(scope, [hd(changes())])
      [number] = build_runs(work_item)
      assert MapSet.member?(Stages.runs_since_approval(work_item), number)

      {1, _rows} =
        Repo.update_all(from(r in Apiary.Runs.Run, where: r.number == ^number),
          set: [cancel_requested_at: DateTime.utc_now()]
        )

      refute MapSet.member?(Stages.runs_since_approval(work_item), number)
    end

    test "a member's approval starts the count again; an automatic approval does not", %{
      scope: scope
    } do
      work_item = at_build!(scope, [hd(changes())])
      [number] = build_runs(work_item)
      {:ok, _at_verify} = Stages.approve(scope, work_item, nil, expect_stage: @build)

      # Build's run was made before sam's approval of Build.
      refute MapSet.member?(Stages.runs_since_approval(work_item), number)

      # The same approval as a gate none records it: every run of the take in counts.
      {1, _rows} =
        Repo.update_all(
          from(d in Stages.GateDecision,
            where: d.work_item_id == ^work_item.id and d.stage_id == ^@build
          ),
          set: [user_id: nil, automatic: true]
        )

      assert MapSet.member?(Stages.runs_since_approval(work_item), number)
    end
  end

  describe "a criteria version a change record links" do
    # The acceptance criteria input of the work item's stage, as the next run reads it.
    defp criteria_input(work_item) do
      %{version: %{number: number}} =
        work_item |> Stages.inputs() |> Enum.find(&(&1.type == "acceptance-criteria"))

      number
    end

    defp approved_versions(work_item) do
      Repo.one!(
        from d in Stages.GateDecision,
          where: d.work_item_id == ^work_item.id and d.kind == :approve and d.stage_id == ^@build,
          select: d.versions
      )
    end

    defp newest_criteria(work_item) do
      [newest | _rest] =
        Artifacts.list(work_item)
        |> Enum.find(&(&1.type == "acceptance-criteria"))
        |> Map.fetch!(:versions)

      newest
    end

    # The acceptance criteria in the index a run reads (`GET artifacts`).
    defp criteria_index(work_item) do
      %{"artifacts" => artifacts} =
        work_item
        |> Stages.artifact_index()
        |> ApiaryWeb.Contract.RunApi.Wire.index()
        |> Jason.encode!()
        |> Jason.decode!()

      Enum.find(artifacts, &(&1["type"] == "acceptance-criteria"))
    end

    defp approvals_by_number(index),
      do: Map.new(index["versions"], &{&1["number"], length(&1["approvals"])})

    test "is the next run's input and the index's approved_version", %{scope: scope} do
      work_item = at_build!(scope, [hd(changes())])
      assert criteria_input(work_item) == 2

      index = criteria_index(work_item)
      assert index["approved_version"] == newest_criteria(work_item).public_id
      assert approvals_by_number(index) == %{1 => 1, 2 => 0}
    end

    test "a run's version no record links is not; the approved one is", %{scope: scope} do
      work_item =
        at_build!(scope, [
          change(
            "Which store keeps the baskets?",
            %{"work_item" => true},
            nil,
            "Redis",
            "The other services keep baskets in Redis."
          ),
          change(
            "What should AC-2 say?",
            criterion("ac-2"),
            nil,
            "AC-2 stays as approved.",
            "Nothing asks for another text."
          ),
          Enum.at(changes(), 2)
        ])

      assert criteria_input(work_item) == 1

      index = criteria_index(work_item)
      approved = Enum.find(index["versions"], &(&1["number"] == 1))
      assert index["approved_version"] == approved["id"]
      assert approvals_by_number(index) == %{1 => 1, 2 => 0}
    end

    test "Approve at the next gate records it", %{conn: conn, scope: scope, sam: sam} do
      work_item = at_build!(scope, changes())
      recorded = Stages.gate_frames(work_item, Processes.version_for(work_item), @build)
      newest = newest_criteria(work_item)

      {:ok, view, _html} = live(log_in_user(conn, sam), page(scope, work_item.number))
      assert has_element?(view, "#{@note}-1-link", hd(changes()).option)
      assert has_element?(view, "#work-item-stage-gate-approve-go", "Approve")
      {:ok, _at_verify} = Stages.approve(scope, work_item, nil, expect_stage: @build)

      versions = approved_versions(work_item)
      assert versions == Enum.map(recorded, & &1.version.public_id)
      assert newest.number == 2 and newest.public_id in versions
    end

    test "at a gate none: the approval leaves it out, and the gate stays passed", %{
      scope: scope
    } do
      build_with_no_gate!(scope)
      work_item = build_ran!(scope, [hd(changes())])
      assert %WorkItem{stage_id: @build, stage_state: :done} = work_item

      [report] =
        Artifacts.list(work_item)
        |> Enum.find(&(&1.type == "build-report"))
        |> Map.fetch!(:versions)

      newest = newest_criteria(work_item)
      assert newest.number == 2 and newest.linked

      # The gate none's approval lists the build report, and not the linked criteria: only
      # a person's approval lists a change.
      assert report.public_id in approved_versions(work_item)
      refute newest.public_id in approved_versions(work_item)

      # The version the approval left out does not open the gate again.
      assert Stages.status(work_item).state == :done
    end

    test "at a gate none: the approval lists a run's version no record links", %{scope: scope} do
      build_with_no_gate!(scope)

      work_item =
        build_ran!(scope, [
          change(
            "What should AC-2 say?",
            criterion("ac-2"),
            nil,
            "AC-2 stays as approved.",
            "Nothing asks for another text."
          )
        ])

      newest = newest_criteria(work_item)
      assert newest.number == 2 and not newest.linked
      assert newest.public_id in approved_versions(work_item)
      assert Stages.status(work_item).state == :done
    end

    test "with a questions file that cannot be read: no inputs for a run and no approval; the page opens",
         %{conn: conn, scope: scope, sam: sam} do
      work_item = at_build!(scope, [hd(changes())])
      assert {:ok, linked} = Questions.linked(Artifacts.list(work_item))
      assert MapSet.to_list(linked) == [newest_criteria(work_item).public_id]

      back = questions_away!(work_item)

      artifacts = Artifacts.list(work_item)
      assert Questions.linked(artifacts) == {:error, :store_unavailable}

      assert Enum.all?(artifacts, fn artifact ->
               Enum.all?(artifact.versions, &is_nil(&1.linked))
             end)

      # A run does not read v1 as its criteria, and Approve does not record the gate
      # without v2.
      assert_raise Stages.QuestionsUnreadable, fn -> Stages.inputs(work_item) end

      # Nor does the index give it v1 as the approved version; a page, which passes the
      # artifacts it read, gets the index.
      assert_raise Stages.QuestionsUnreadable, fn -> Stages.artifact_index(work_item) end
      assert [_ | _] = Stages.artifact_index(work_item, artifacts)

      assert {:error, :store_unavailable} =
               Stages.approve(scope, work_item, nil, expect_stage: @build)

      # Request changes is refused too, and writes nothing.
      assert {:error, :store_unavailable} =
               Stages.request_changes(scope, work_item, "Change AC-2.", nil, expect_stage: @build)

      assert Stages.starts_in(work_item, :request_changes, true) == :none

      refute Repo.exists?(
               from d in Apiary.Stages.GateDecision,
                 where: d.work_item_id == ^work_item.id and d.kind == :request_changes
             )

      refute Repo.exists?(
               from d in Stages.GateDecision,
                 where: d.work_item_id == ^work_item.id and d.stage_id == ^@build
             )

      assert {:ok, _view, _html} = live(log_in_user(conn, sam), page(scope, work_item.number))

      # Readable again, both go on as before.
      back.()
      assert criteria_input(work_item) == 2
      assert criteria_index(work_item)["approved_version"] == newest_criteria(work_item).public_id
      assert {:ok, _at_verify} = Stages.approve(scope, work_item, nil, expect_stage: @build)
    end

    test "with a questions file that cannot be read: an accept that passes a gate none writes nothing",
         %{scope: scope} do
      build_with_no_gate!(scope)
      failed = %{exit_state: "failed", outcome_state: "failed"}
      work_item = build_ran!(scope, [hd(changes())], failed)
      assert %WorkItem{stage_id: @build, stage_state: :escalated} = work_item

      back = questions_away!(work_item)

      assert {:error, :store_unavailable} =
               Stages.resolve_escalation(scope, work_item, :accept, nil, expect_stage: @build)

      assert %WorkItem{stage_state: :escalated} = reload(work_item)

      back.()

      assert {:ok, %WorkItem{stage_state: :done}} =
               Stages.resolve_escalation(scope, work_item, :accept, nil, expect_stage: @build)

      refute newest_criteria(work_item).public_id in approved_versions(work_item)
    end

    test "a member's accept at a gate none does not start the count: the next gate lists the change",
         %{conn: conn, scope: scope, sam: sam} do
      build_with_no_gate!(scope, verify: true)
      failed = %{exit_state: "failed", outcome_state: "failed"}
      work_item = build_ran!(scope, [hd(changes())], failed)
      assert %WorkItem{stage_id: @build, stage_state: :escalated} = work_item
      [number] = build_runs(work_item)

      # The accept passes Build's gate none and writes its approval with the member.
      {:ok, _accepted} =
        Stages.resolve_escalation(scope, work_item, :accept, nil, expect_stage: @build)

      assert %WorkItem{stage_id: @verify} = reload(work_item)
      assert MapSet.member?(Stages.runs_since_approval(reload(work_item)), number)

      work_item = end_run(reload(work_item), fn run, _registered -> passed!(run) end)
      assert %WorkItem{stage_id: @verify, stage_state: :at_gate} = work_item

      {:ok, view, _html} = live(log_in_user(conn, sam), page(scope, work_item.number))
      assert has_element?(view, @note, hd(changes()).option)
    end

    test "with a questions file that cannot be read: a step at a stage with a condition on an input is refused",
         %{scope: scope} do
      # Build's report is an output only when the work item has a spec, so the runner's
      # facts read the version of the spec that Build reads.
      document = Processes.current(scope.workspace).document

      stages =
        Enum.map(document["stages"], fn
          %{"id" => @build} = stage ->
            Map.put(stage, "outputs", [
              %{"type" => "build-report", "required" => true, "when" => %{"input" => "spec"}}
            ])

          stage ->
            stage
        end)

      {:ok, _version} = Processes.save(scope, scope.workspace, %{document | "stages" => stages})

      failed = %{exit_state: "failed", outcome_state: "failed"}
      work_item = build_ran!(scope, [hd(changes())], failed)
      assert %WorkItem{stage_id: @build, stage_state: :escalated} = work_item

      queued =
        Repo.aggregate(
          from(d in Apiary.Dispatches.DispatchRun, where: d.work_item_id == ^work_item.id),
          :count
        )

      back = questions_away!(work_item)

      assert {:error, :store_unavailable} =
               Stages.resolve_escalation(scope, work_item, :another_round, nil,
                 expect_stage: @build
               )

      # Nothing was written: no new run of the queue, and the escalation still waits.
      assert Repo.aggregate(
               from(d in Apiary.Dispatches.DispatchRun, where: d.work_item_id == ^work_item.id),
               :count
             ) == queued

      assert %WorkItem{stage_state: :escalated} = reload(work_item)
      assert Stages.starts_in(work_item, :another_round) == :none

      # The read at a click on Accept as it is gives nothing to start, and the accept
      # itself is refused.
      assert Map.delete(Stages.accept_starts(work_item), :version) == %{
               entry: nil,
               run: :none
             }

      assert {:error, :store_unavailable} =
               Stages.resolve_escalation(scope, work_item, :accept, nil, expect_stage: @build)

      back.()

      assert {:ok, %WorkItem{stage_state: :running}} =
               Stages.resolve_escalation(scope, work_item, :another_round, nil,
                 expect_stage: @build
               )
    end

    # The stage `id` with an output that counts only when the work item has a spec, so
    # the runner's facts read the version of the spec the stage reads.
    defp condition_at!(scope, id) do
      document = Processes.current(scope.workspace).document

      stages =
        Enum.map(document["stages"], fn
          %{"id" => ^id} = stage ->
            Map.update!(
              stage,
              "outputs",
              &(Enum.reject(&1, fn output -> output["type"] == "build-report" end) ++
                  [
                    %{
                      "type" => "build-report",
                      "required" => false,
                      "when" => %{"input" => "spec"}
                    }
                  ])
            )

          stage ->
            stage
        end)

      {:ok, _version} = Processes.save(scope, scope.workspace, %{document | "stages" => stages})
    end

    test "with a questions file that cannot be read: the next run of a person's send is refused, with nothing written",
         %{scope: scope} do
      condition_at!(scope, @build)
      failed = %{exit_state: "failed", outcome_state: "failed"}
      work_item = build_ran!(scope, [hd(changes())], failed)
      assert %WorkItem{stage_id: @build, stage_state: :escalated} = work_item
      back = questions_away!(work_item)

      next = fn ->
        Repo.transact(fn -> Stages.next_run(work_item.id, work_item.take_in) end)
      end

      assert next.() == {:error, :store_unavailable}
      assert %WorkItem{stage_state: :escalated} = reload(work_item)

      assert Repo.exists?(
               from e in Apiary.Stages.Escalation,
                 where: e.work_item_id == ^work_item.id and is_nil(e.resolved_at)
             )

      back.()
      assert {:ok, %Apiary.Dispatches.DispatchRun{}} = next.()
    end

    test "with a questions file that cannot be read: Approve on the proposal writes nothing, and the page stays",
         %{conn: conn, scope: scope} do
      # Explore's run proposes and writes a questions file with no question.
      work_item =
        scope
        |> taken_in_fixture()
        |> end_run!(fn run, registered ->
          Apiary.WorkItemsFixtures.push_result!(run, registered, understood_result())

          record!(run, registered, [])
        end)

      {:ok, view, _html} =
        live(log_in_user(conn, scope.user), page(scope, work_item.number) <> "/explore")

      back = questions_away!(work_item)

      view |> element("#work-item-step-go", "Approve") |> render_click()

      assert has_element?(view, "#work-item-step-go", "Approve")

      # The store's words stay under Approve: nothing was broadcast to clear them.
      assert view
             |> render()
             |> LazyHTML.from_document()
             |> LazyHTML.query("#work-item-step")
             |> LazyHTML.text() =~
               "Try again in a minute. The artifact store cannot be reached."

      assert WorkItems.confirm(scope, reload(work_item), 1) == {:error, :store_unavailable}
      assert Apiary.WorkItems.Explore.confirmation(work_item.id, 1) == nil
      assert reload(work_item).stage_id == work_item.stage_id

      back.()
      assert {:ok, _confirmed} = WorkItems.confirm(scope, reload(work_item), 1)
      assert %{} = Apiary.WorkItems.Explore.confirmation(work_item.id, 1)
    end

    test "with a questions file that cannot be read: Send on the page writes nothing and shows the store's words",
         %{conn: conn, scope: scope, sam: sam} do
      work_item = at_build!(scope, [hd(changes())])
      {:ok, view, _html} = live(log_in_user(conn, sam), page(scope, work_item.number))
      questions_away!(work_item)
      send_feedback(view, %{"comment" => "Change AC-2."})

      confirm_spend(view)

      assert has_element?(
               view,
               "#work-item-feedback-error",
               "Try again in a minute. The artifact store cannot be reached."
             )

      refute Repo.exists?(
               from d in Apiary.Stages.GateDecision,
                 where: d.work_item_id == ^work_item.id and d.kind == :request_changes
             )
    end

    test "with a questions file that cannot be read: a take in again is refused, with nothing written",
         %{scope: scope} do
      work_item = at_build!(scope, [hd(changes())])
      ticket = Repo.get!(Apiary.Sources.Item, work_item.item_id)
      {:ok, _closed} = WorkItems.close(scope, reload(work_item))
      back = questions_away!(work_item)

      again = fn ->
        WorkItems.take_in_again(scope, ticket.public_id, %{owner_id: scope.user.id})
      end

      assert again.() == {:error, :store_unavailable}
      assert reload(work_item).take_in == 1

      back.()
      assert {:ok, _again} = again.()
      assert reload(work_item).take_in == 2
    end

    test "the Backlog says a take in the store refused with the store's words", %{scope: scope} do
      assert ApiaryWeb.BacklogComponents.take_in_refused(:store_unavailable, scope, %{
               integration: "GitHub"
             }) == "Try again in a minute. The artifact store cannot be reached."
    end

    test "no questions: no version is linked" do
      assert Questions.linked([]) == {:ok, MapSet.new()}
    end

    test "Approve does not record a run's version no record links", %{scope: scope} do
      work_item =
        at_build!(scope, [
          change(
            "What should AC-2 say?",
            criterion("ac-2"),
            nil,
            "AC-2 stays as approved.",
            "Nothing asks for another text."
          )
        ])

      newest = newest_criteria(work_item)
      {:ok, _at_verify} = Stages.approve(scope, work_item, nil, expect_stage: @build)

      refute newest.public_id in approved_versions(work_item)
    end
  end

  defp href(html) do
    [_all, href] = Regex.run(~r/href="([^"]+)"/, html)
    String.replace(href, "&amp;", "&")
  end
end
