defmodule ApiaryWeb.WorkItemLive.GateChangesPageTest do
  # The gate after a person's Request changes: Build's second run stores a new
  # version of the acceptance criteria with that request as its `decision`, and the work
  # item page marks the version on its frame on Build's tab, marks the changed words of each
  # changed, added or removed criterion in its row, and links the rows above, until a
  # person's approval lists the version. Every state comes from real runs and a real
  # Request changes. Three people: the person who asked, another approver of Build, and a
  # member Build does not list.
  #
  # The fake changes the whole node (`ApiaryWeb.WorkflowFake.install/0`), so the module is
  # not async.
  use ApiaryWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import Apiary.StagesFixtures
  import Apiary.WorkItemsFixtures, only: [understood_result: 0]

  alias Apiary.{Artifacts, DeliveryFixtures, Processes, Repo, Stages, WorkItems}
  alias Apiary.OrganisationsFixtures, as: OF
  alias Apiary.WorkItems.WorkItem
  alias ApiaryWeb.WorkflowFake

  @moduletag needs: [:factory, :workflow_model]

  @explore "st_r79kph11eg"
  @shape "st_p9w5cvh311"
  @build "st_6ns22c4pav"
  @verify "st_m1mqbeywdg"

  @workflows ~w(shape-a-ticket plan-the-build verify-a-ticket)

  @note "Change the acceptance criteria: let members cancel up to 12 hours before the start, not 24."

  @ac1 %{
    "id" => "ac-1",
    "text" => "A member cancels a booking of theirs on My bookings with Cancel booking.",
    "check" => "Demo: Cancel a booking on My bookings"
  }

  @ac3 %{
    "id" => "ac-3",
    "text" => "The member gets an email that confirms the cancellation.",
    "check" => "Tests"
  }

  @criteria_one %{
    "summary" => "Members cancel their bookings on the booking site.",
    "criteria" => [
      @ac1,
      %{
        "id" => "ac-2",
        "text" => "A member can cancel up to 24 hours before the booking starts.",
        "check" => "Demo: Cancel 23 and 25 hours before the start"
      },
      @ac3
    ]
  }

  @criteria_two %{
    "summary" => "Members cancel their bookings on the booking site.",
    "criteria" => [
      @ac1,
      %{
        "id" => "ac-2",
        "text" => "A member can cancel up to 12 hours before the booking starts.",
        "check" => "Demo: Cancel 11 hours before the start"
      },
      Map.put(@ac3, "removed", %{"reason" => "The club sends no emails yet."}),
      %{
        "id" => "ac-4",
        "text" => "The court shows as free on the booking page right after the cancellation.",
        "check" => "Demo: Open the booking page after a cancellation"
      }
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

    for name <- ~w(spec build-report verify-report) do
      {:ok, _type} =
        Artifacts.create_type(scope, workspace, %{
          "name" => name,
          "base_view" => "document",
          "size_limit" => 1_048_576,
          "max_files" => 1
        })
    end

    process!(scope, [sam.id, alex.id])

    %{
      scope: scope,
      sam: sam,
      alex: alex,
      kim: kim,
      names: %{sam: "sam#{n}", alex: "alex#{n}"},
      alex_scope: OF.workspace_scope(alex, workspace)
    }
  end

  # The default process with Shape writing the spec and the acceptance criteria, Build
  # reading them and writing the build report, which it requires, its gate listing
  # `approvers`, and Verify, with the fields of `verify` in place of these. With `none?`,
  # Build's gate is a gate `none`, and Verify's entry does not run on the track
  # "fast-track", so on that track Verify starts no run and waits at its gate. Build has the
  # fields of `build` in place of these.
  defp process!(scope, approvers, none? \\ false, verify \\ %{}, build \\ %{}) do
    document = Processes.default_document("software")

    stages =
      Enum.map(document["stages"], fn
        %{"id" => @explore, "gate" => gate} = stage when none? ->
          %{stage | "gate" => Map.put(gate, "tracks", ["standard", "fast-track"])}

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
            "gate" =>
              if(none?,
                do: %{"kind" => "none"},
                else: %{"kind" => "person", "approvers" => %{"members" => approvers}}
              )
          })
          |> Map.merge(build)

        %{"id" => @verify} = stage ->
          Map.merge(stage, %{
            "inputs" => [
              %{"type" => "acceptance-criteria", "required" => false},
              %{"type" => "build-report", "required" => false}
            ],
            "sequence" => [
              Map.merge(
                %{"workflow" => "verify-a-ticket"},
                if(none?, do: %{"unless" => %{"track" => "fast-track"}}, else: %{})
              )
            ],
            "outputs" => [],
            "gate" => %{"kind" => "person", "approvers" => "members"}
          })
          |> Map.merge(verify)

        stage ->
          stage
      end)

    tracks =
      for id <- ~w(standard fast-track), none?, do: %{"id" => id, "name" => id}

    document = if tracks == [], do: document, else: Map.put(document, "tracks", tracks)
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

  defp json!(run, type, document, opts \\ []) do
    {:ok, _version} =
      Stages.Artifacts.push_json(
        {:run, run},
        Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
        type,
        document,
        Keyword.put(opts, :stage_id, run.stage_id)
      )
  end

  defp passed!(run), do: json!(run, "verdict", %{"verdict" => "passed"})

  # A work item at Build's gate with acceptance criteria v2, which Build's second run
  # stored after the person of `asker` picked Request changes at Build's gate, with that
  # request as its `decision`. `more` stores more versions in that run, with the run and the
  # decision, after which the stage waits as `waits` says.
  defp changed!(scope, asker \\ nil, more \\ fn _run, _decision -> :ok end, waits \\ :at_gate) do
    work_item = scope |> taken_in_fixture() |> end_run!(understood_result())
    {:ok, _confirmed} = WorkItems.confirm(scope, work_item, 1)

    work_item =
      end_run(work_item, fn run, _registered ->
        markdown!(run, "spec", "## Spec\n\nLet members cancel a booking.")
        json!(run, "acceptance-criteria", @criteria_one)
        passed!(run)
      end)

    {:ok, _at_build} = Stages.approve(scope, work_item, nil, expect_stage: @shape)

    work_item =
      end_run(work_item, fn run, _registered ->
        markdown!(run, "build-report", "## Build report\n\nA cancel rule of 24 hours.")
        passed!(run)
      end)

    assert %WorkItem{stage_id: @build, stage_state: :at_gate} = work_item

    {:ok, _again} =
      Stages.request_changes(asker || scope, work_item, @note, nil, expect_stage: @build)

    decision =
      Repo.one!(
        from d in Stages.GateDecision,
          where: d.work_item_id == ^work_item.id and d.kind == :request_changes,
          select: d.public_id
      )

    work_item =
      end_run(work_item, fn run, _registered ->
        json!(run, "acceptance-criteria", @criteria_two, decision: decision)
        markdown!(run, "build-report", "## Build report\n\nA cancel rule of 12 hours.")
        more.(run, decision)
        passed!(run)
      end)

    assert %WorkItem{stage_id: @build, stage_state: ^waits} = work_item
    work_item
  end

  # A work item at Verify's gate, on the track "fast-track", where Verify starts no run,
  # with acceptance criteria v2: Build's second run stored it after the reader moved the
  # work item back from Verify's gate with a note, the version's `decision`, and Build's
  # gate `none` passed it on. Needs `process!/4` with `none?`.
  defp passed_to_verify!(scope) do
    work_item = scope |> taken_in_fixture() |> end_run!(understood_result())
    {:ok, _confirmed} = WorkItems.confirm(scope, work_item, 1, track: "fast-track")

    work_item =
      end_run(work_item, fn run, _registered ->
        markdown!(run, "spec", "## Spec\n\nLet members cancel a booking.")
        json!(run, "acceptance-criteria", @criteria_one)
        passed!(run)
      end)

    {:ok, _at_build} = Stages.approve(scope, work_item, nil, expect_stage: @shape)

    work_item =
      end_run(work_item, fn run, _registered ->
        markdown!(run, "build-report", "## Build report\n\nA cancel rule of 24 hours.")
        passed!(run)
      end)

    # Verify starts no run on the track: the work item waits at its gate.
    assert %WorkItem{stage_id: @verify, stage_state: :at_gate} = work_item
    {:ok, _moved} = Stages.move(scope, work_item, @build, @note, expect_stage: @verify)

    decision =
      Repo.one!(
        from d in Stages.GateDecision,
          where: d.work_item_id == ^work_item.id and d.kind == :move,
          select: d.public_id
      )

    work_item =
      end_run(work_item, fn run, _registered ->
        json!(run, "acceptance-criteria", @criteria_two, decision: decision)
        markdown!(run, "build-report", "## Build report\n\nA cancel rule of 12 hours.")
        passed!(run)
      end)

    # Build's gate none passed the change on; no person's approval lists it.
    assert %WorkItem{stage_id: @verify, stage_state: :at_gate} = work_item
    work_item
  end

  # `work_item`, from `changed!/2`, with the decision of its acceptance criteria v2 set to
  # a note of `kind` by the person of `scope`: an answer to a run's question (`:answer`,
  # `an_…`) or the comment of Run another round (`:comment`, `rc_…`). The documents and the
  # event are those a member's move writes.
  defp linked!(work_item, kind, scope) do
    at = "2026-11-25T10:00:00Z"
    by = %{"name" => "sam"}
    member = {:member_action, scope}
    json = &%{filename: &1, content_type: "application/json", binary: Jason.encode!(&2)}

    {:ok, _questions} =
      Artifacts.push(member, work_item, "questions", [
        json.("questions.json", %{
          "questions" => [
            %{
              "id" => "q1",
              "question" => "Which cancel rule?",
              "options" => [],
              "state" => "answered",
              "about" => %{"work_item" => true},
              "asked" => %{"run" => 1, "at" => at},
              "answer" => %{"option" => nil, "note" => "12 hours.", "by" => by, "at" => at}
            }
          ]
        })
      ])

    {:ok, _comments} =
      Artifacts.push(member, work_item, "review-comments", [
        json.("review-comments.json", %{
          "review_comments" => [
            %{
              "id" => "c1",
              "on" => %{"run" => 1},
              "text" => "Use 12 hours.",
              "by" => by,
              "at" => at,
              "state" => "open"
            }
          ]
        })
      ])

    data =
      case kind do
        :answer -> %{"questions" => ["q1"]}
        :comment -> %{"review_comment" => "c1", "round_comment" => true}
      end

    event =
      Repo.insert!(%Apiary.WorkItems.WorkItemEvent{
        organisation_id: work_item.organisation_id,
        workspace_id: work_item.workspace_id,
        work_item_id: work_item.id,
        kind: :answered,
        actor_kind: :person,
        actor_id: scope.user.id,
        at: DateTime.utc_now(),
        data: Map.merge(%{"take_in" => work_item.take_in, "attempt" => 1, "count" => 1}, data)
      })

    id =
      case kind do
        :answer -> Apiary.PublicId.derive("an", event.id <> ":q1")
        :comment -> Apiary.PublicId.derive("rc", event.id <> ":c1")
      end

    {1, _rows} =
      Repo.update_all(
        from(v in Artifacts.Version,
          join: a in assoc(v, :artifact),
          where: a.work_item_id == ^work_item.id and a.type == "acceptance-criteria",
          where: v.number == 2
        ),
        set: [decision_id: id]
      )

    work_item
  end

  # The text of `selector` on the page, its white space as one space each.
  defp text(view, selector) do
    view
    |> element(selector)
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.text()
    # The test client drops the space between two marked words.
    |> String.replace("Added:", " Added:")
    |> String.split()
    |> Enum.join(" ")
  end

  @card "#work-item-stage-gate"
  @look "#work-item-look"
  @rows "#work-item-tab-output-acceptance-criteria-parts"

  # The lines of `selector` on the page, one for each paragraph, as `text/2` has them.
  defp lines(view, selector) do
    view
    |> element(selector)
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("p")
    |> Enum.map(&(&1 |> LazyHTML.text() |> String.split() |> Enum.join(" ")))
  end

  # The lines of the row of each criterion, the changed ones first, the same for every reader
  # but the mark.
  defp assert_criteria(view, mark, rows \\ @rows) do
    assert text(view, "#{rows}-ac-2 td:nth-child(2)") ==
             "A member can cancel up to Removed: 24 Added: 12 hours before the booking starts. " <>
               "#{mark} Check: Demo: Cancel Removed: 23 and 25 Added: 11 hours before the start"

    assert text(view, "#{rows}-ac-3 td:nth-child(2)") ==
             "Removed: The member gets an email that confirms the cancellation. " <>
               "Removed · #{mark} The club sends no emails yet."

    assert text(view, "#{rows}-ac-4 td:nth-child(2)") ==
             "The court shows as free on the booking page right after the cancellation. " <>
               "New · #{mark} Check: Demo: Open the booking page after a cancellation"

    assert text(view, "#{rows}-ac-1") =~ "AC-1 A member cancels a booking of theirs"
    refute has_element?(view, "#{rows}-ac-1-mark")

    assert ids(view, "#{rows}-rows > tr") == for(id <- ~w(2 4 3 1), do: "ac-#{id}")
    assert has_element?(view, "#{rows}-ac-2 del.q-word-del", "24")
    assert has_element?(view, "#{rows}-ac-2 ins.q-word-ins", "12")
    assert has_element?(view, "#{rows}-ac-2-mark.text-warning")

    # The row above each: a line with a link to each.
    assert text(view, "#{@look}-changed") == "#{mark}: AC-2, AC-3, AC-4"
    assert has_element?(view, ~s(#{@look}-changed a[href="#{rows}-ac-3"]), "AC-3")
    # The frame of the changed criteria is open.
    assert has_element?(view, "#work-item-tab-output-acceptance-criteria details[open]")
  end

  # The id of the criterion of each row of `selector`.
  defp ids(view, selector) do
    view
    |> render()
    |> LazyHTML.from_document()
    |> LazyHTML.query(selector)
    |> LazyHTML.attribute("id")
    |> Enum.map(&String.replace(&1, ~r/\A.*-(ac-\d+)\z/, "\\1"))
  end

  # The marks on the frame's caption on Build's tab, and how the output's check went.
  defp assert_marks(view, mark) do
    assert text(view, "#work-item-tab-output-acceptance-criteria-s .q-xp-cap") ==
             "Version 2 · #{mark}"

    assert has_element?(
             view,
             "#work-item-tab-output-acceptance-criteria-changed.text-warning",
             mark
           )

    # The build report, Build's output, has no decision: no mark.
    assert text(view, "#work-item-tab-output-build-report-s .q-xp-cap") == "Version 2 · Passed"
  end

  test "the person who asked: the marks, the changed criteria above their rows, both controls",
       %{conn: conn, scope: scope, sam: sam} do
    work_item = changed!(scope)
    conn = log_in_user(conn, sam)
    {:ok, view, _html} = live(conn, page(scope, work_item.number, "/stages/#{@build}"))

    mark = "Changed on your request"
    assert_marks(view, mark)
    assert_criteria(view, mark)

    # What to read stands above the outputs, and none of it is in the card.
    assert view
           |> render()
           |> LazyHTML.from_document()
           |> LazyHTML.query("#{@look}, #work-item-tab-output-acceptance-criteria")
           |> LazyHTML.attribute("id") ==
             ~w(work-item-look work-item-tab-output-acceptance-criteria)

    refute text(view, @card) =~ "AC-"
    refute has_element?(view, "#{@card}-look")

    # For an approver the line about who may approve stays, and both controls show.
    assert text(view, "#{@card}-approvers") == "Only the members this stage lists can approve."
    assert has_element?(view, "#{@card}-approve-go", "Approve")
    assert has_element?(view, "#work-item-feedback-send", "Send")

    # On another tab the card links to it by its heading.
    {:ok, view, _html} = live(conn, page(scope, work_item.number, "/stages/#{@shape}"))
    refute has_element?(view, @look)
    build = page(scope, work_item.number, "/stages/#{@build}")

    link =
      ~s(#{@card}-look a[href="#{build}#work-item-look"], a#{@card}-look[href="#{build}#work-item-look"])

    view |> element(link, "Look at this before you merge") |> render_click()
    assert_patch(view, build)
    assert has_element?(view, @look)
  end

  test "each criterion has the mark of the request or answer that changed it",
       %{conn: conn, scope: scope, sam: sam, alex_scope: alex_scope, names: names} do
    # v2 on sam's request; v3 changes AC-1 alone, on alex's.
    work_item = changed!(scope)

    {:ok, _again} =
      Stages.request_changes(alex_scope, work_item, "Say it for every member.", nil,
        expect_stage: @build
      )

    decision =
      Repo.one!(
        from d in Stages.GateDecision,
          where: d.work_item_id == ^work_item.id and d.kind == :request_changes,
          order_by: [desc: d.inserted_at],
          limit: 1,
          select: d.public_id
      )

    three =
      update_in(@criteria_two["criteria"], fn [ac1 | rest] ->
        [%{ac1 | "text" => String.replace(ac1["text"], "A member", "Any member")} | rest]
      end)

    work_item =
      end_run(work_item, fn run, _registered ->
        json!(run, "acceptance-criteria", three, decision: decision)
        passed!(run)
      end)

    {:ok, view, _html} =
      conn |> log_in_user(sam) |> live(page(scope, work_item.number, "/stages/#{@build}"))

    assert lines(view, "#{@look}-changed") == [
             "Changed on #{names.alex}'s request: AC-1",
             "Changed on your request: AC-2, AC-3, AC-4"
           ]

    assert text(view, "#{@rows}-ac-1-mark") == "Changed on #{names.alex}'s request"
    assert text(view, "#{@rows}-ac-2-mark") == "Changed on your request"
  end

  test "the note of an escalation, with no criterion ticked, gives its mark by the version's " <>
         "link; a version that links no note is Qory's change",
       %{conn: conn, scope: scope, sam: sam, alex: alex, names: names} do
    work_item = scope |> taken_in_fixture() |> end_run!(understood_result())
    {:ok, _confirmed} = WorkItems.confirm(scope, work_item, 1)

    work_item =
      end_run(work_item, fn run, _registered ->
        json!(run, "acceptance-criteria", @criteria_one)
        passed!(run)
      end)

    {:ok, _at_build} = Stages.approve(scope, work_item, nil, expect_stage: @shape)

    work_item =
      end_run(work_item, fn run, _registered ->
        json!(run, "verdict", %{
          "verdict" => "escalate",
          "points" => [%{"text" => "Which rule counts?", "action" => "run_again"}]
        })
      end)

    assert %WorkItem{stage_id: @build, stage_state: :escalated} = work_item

    {:ok, _again} =
      Stages.resolve_escalation(scope, work_item, :another_round, @note, expect_stage: @build)

    assert %{public_id: note, criteria: []} =
             Repo.get_by!(Stages.Escalation, work_item_id: work_item.id)

    # The run changes AC-1 by itself, then the other criteria for the note.
    any = &%{&1 | "text" => String.replace(&1["text"], "A member", "Any member")}
    alone = update_in(@criteria_one["criteria"], fn [ac1 | rest] -> [any.(ac1) | rest] end)
    asked = update_in(@criteria_two["criteria"], fn [ac1 | rest] -> [any.(ac1) | rest] end)

    work_item =
      end_run(work_item, fn run, _registered ->
        json!(run, "acceptance-criteria", alone)
        json!(run, "acceptance-criteria", asked, decision: note)
        passed!(run)
      end)

    assert %WorkItem{stage_id: @build, stage_state: :at_gate} = work_item

    for {user, mark} <- [
          {sam, "Changed on your request"},
          {alex, "Changed on #{names.sam}'s request"}
        ] do
      {:ok, view, _html} =
        conn |> log_in_user(user) |> live(page(scope, work_item.number, "/stages/#{@build}"))

      assert text(view, "#{@look}-changed") == "#{mark}: AC-2, AC-3, AC-4"
      assert text(view, "#{@rows}-ac-1-mark") == "Changed by Qory"
      assert text(view, "#{@rows}-ac-2-mark") == mark
    end
  end

  test "a change after a member's answer or comment: the marks read \"answer\" or \"comment\"",
       %{conn: conn, scope: scope, sam: sam, alex: alex, names: names} do
    for {kind, word} <- [answer: "answer", comment: "comment"] do
      work_item = scope |> changed!() |> linked!(kind, scope)

      {:ok, view, _html} =
        conn |> log_in_user(sam) |> live(page(scope, work_item.number, "/stages/#{@build}"))

      assert_marks(view, "Changed after your #{word}")

      {:ok, view, _html} =
        build_conn()
        |> log_in_user(alex)
        |> live(page(scope, work_item.number, "/stages/#{@build}"))

      assert_marks(view, "Changed after #{names.sam}'s #{word}")

      assert_criteria(view, "Changed after #{names.sam}'s #{word}")
    end
  end

  test "an answer that adds a criterion and a scenario: the tab shows both, the scenario " <>
         "with its title and steps; another type shows only the mark",
       %{conn: conn, scope: scope, sam: sam} do
    {:ok, _type} =
      Artifacts.create_type(scope, scope.workspace, %{
        "name" => "demo-script",
        "base_view" => "file"
      })

    script = %{
      "scenario" => 1,
      "title" => "Cancel 11 hours before the start",
      "steps" => [
        %{
          "title" => "Book a court for 11 hours from now",
          "expected" => "The booking is listed."
        },
        %{"title" => "Pick Cancel booking"}
      ]
    }

    # Build's second run stores the scenario and the spec v2 beside the acceptance criteria
    # v2, after the same note.
    more = fn run, decision ->
      json!(run, "demo-script", script, name: "scenario-1", decision: decision)
      markdown!(run, "spec", "## Spec\n\nLet members cancel up to 12 hours before.")

      {1, _rows} =
        Repo.update_all(
          from(v in Artifacts.Version,
            join: a in assoc(v, :artifact),
            where: a.work_item_id == ^run.work_item_id and a.type == "spec" and v.number == 2
          ),
          set: [decision_id: decision]
        )
    end

    work_item = scope |> changed!(nil, more) |> linked!(:answer, scope)

    # linked!/3 set the criteria's decision to the answer: the same for the other two.
    answer =
      Repo.one!(
        from v in Artifacts.Version,
          join: a in assoc(v, :artifact),
          where: a.work_item_id == ^work_item.id and a.type == "acceptance-criteria",
          where: v.number == 2,
          select: v.decision_id
      )

    {2, _rows} =
      Repo.update_all(
        from(v in Artifacts.Version,
          join: a in assoc(v, :artifact),
          where: a.work_item_id == ^work_item.id and a.type in ["demo-script", "spec"],
          where: not is_nil(v.decision_id)
        ),
        set: [decision_id: answer]
      )

    {:ok, view, _html} =
      conn |> log_in_user(sam) |> live(page(scope, work_item.number, "/stages/#{@build}"))

    mark = "Changed after your answer"
    assert_criteria(view, mark)

    line = "#work-item-tab-output-demo-script--scenario-1--"
    assert has_element?(view, "#{line}-changed.text-warning", mark)

    assert text(view, "#{line}-scenario-h") == "Scenario 1: Cancel 11 hours before the start"

    assert text(view, "#{line}-scenario-steps") ==
             "Step 1: Book a court for 11 hours from now Expected: The booking is listed. " <>
               "Step 2: Pick Cancel booking"

    # The spec, another type, shows the mark and nothing under it.
    assert text(view, "#work-item-tab-output-spec-s .q-xp-cap") == "Version 2 · #{mark}"
    refute has_element?(view, "#work-item-tab-output-spec-scenario")
    refute has_element?(view, "#work-item-tab-output-acceptance-criteria-scenario")
  end

  test "a demo script among Build's outputs: a changed one shows its scenario in its frame; " <>
         "an unchanged one, or one whose file is not a JSON object, shows none",
       %{conn: conn, scope: scope, sam: sam, alex: alex} do
    {:ok, _type} =
      Artifacts.create_type(scope, scope.workspace, %{
        "name" => "demo-script",
        "base_view" => "file"
      })

    outputs = [
      %{"type" => "build-report", "required" => false},
      %{"type" => "demo-script", "required" => false}
    ]

    process!(scope, [sam.id, alex.id], false, %{}, %{"outputs" => outputs})

    script = %{
      "title" => "Cancel 11 hours before the start",
      "steps" => [%{"title" => "Pick Cancel booking", "expected" => "The booking stays."}]
    }

    # Build's second run, after Sam's request, changes scenario 1 and scenario 3, whose file
    # is a JSON list, and stores scenario 2 with no decision.
    more = fn run, decision ->
      json!(run, "demo-script", script, name: "scenario-1", decision: decision)
      json!(run, "demo-script", script, name: "scenario-2")
      json!(run, "demo-script", ["Pick Cancel booking"], name: "scenario-3", decision: decision)
    end

    work_item = changed!(scope, nil, more)

    {:ok, view, _html} =
      conn |> log_in_user(sam) |> live(page(scope, work_item.number, "/stages/#{@build}"))

    row = "#work-item-tab-output-demo-script--scenario-1--"
    assert text(view, "#{row}-scenario-h") == "Scenario 1: Cancel 11 hours before the start"

    assert text(view, "#{row}-scenario-steps") ==
             "Step 1: Pick Cancel booking Expected: The booking stays."

    assert has_element?(view, "#work-item-tab-output-demo-script--scenario-3--")
    assert has_element?(view, "#work-item-tab-output-demo-script--scenario-3---changed")
    refute has_element?(view, "#work-item-tab-output-demo-script--scenario-3---scenario")
    assert has_element?(view, "#work-item-tab-output-demo-script--scenario-2--")
    refute has_element?(view, "#work-item-tab-output-demo-script--scenario-2---changed")
    refute has_element?(view, "#work-item-tab-output-demo-script--scenario-2---scenario")
  end

  test "another approver: the person's name in every mark",
       %{conn: conn, scope: scope, alex: alex, names: names} do
    work_item = changed!(scope)
    conn = log_in_user(conn, alex)
    {:ok, view, _html} = live(conn, page(scope, work_item.number, "/stages/#{@build}"))

    mark = "Changed on #{names.sam}'s request"
    assert_marks(view, mark)

    assert_criteria(view, mark)
    assert text(view, "#{@card}-approvers") == "Only the members this stage lists can approve."
    assert has_element?(view, "#{@card}-approve-go", "Approve")
    assert has_element?(view, "#work-item-feedback-send", "Send")
  end

  test "a member who may not approve: who decides; no controls",
       %{conn: conn, scope: scope, kim: kim, names: names} do
    work_item = changed!(scope)
    conn = log_in_user(conn, kim)
    {:ok, view, _html} = live(conn, page(scope, work_item.number, "/stages/#{@build}"))

    mark = "Changed on #{names.sam}'s request"
    assert_marks(view, mark)

    assert text(view, "#{@card}-approvers") ==
             "An approver of Build decides: #{names.sam} and #{names.alex}."

    assert_criteria(view, mark)

    refute has_element?(view, "#{@card}-approve")
    refute has_element?(view, "#work-item-feedback-send")
    refute has_element?(view, "[phx-click=feedback_open]")
  end

  test "a member who may not approve, where change requests pass the gate: not who decides",
       %{conn: conn, scope: scope, kim: kim, names: names} do
    work_item = changed!(scope)

    # Build is the last stage and hands the change over, and its run sent a change
    # request.
    version = Processes.current(scope.workspace)
    {stages, _after} = Enum.split_while(version.document["stages"], &(&1["id"] != @verify))
    document = %{version.document | "stages" => stages}

    version
    |> Ecto.Changeset.change(
      document: update_stage(document, @build, &Map.put(&1, "hands_over", true))
    )
    |> Repo.update!()

    Repo.update_all(from(n in Apiary.Nodes.Node, where: n.id == ^work_item.adapter_id),
      set: [event_kinds: [%{"kind" => "change.accepted", "label" => "Accepted"}]]
    )

    row =
      DeliveryFixtures.change_request_fixture(work_item,
        adapter_id: work_item.adapter_id,
        external_ref: "#34",
        url: "https://code.example.com/acme/shop/pull/34"
      )

    work_item
    |> DeliveryFixtures.artifact_fixture("pull-request", "t-1")
    |> DeliveryFixtures.version_fixture(1,
      writer: :run,
      run_id: newest_run(work_item).id,
      delivery: :delivered,
      delivery_adapter_id: work_item.adapter_id,
      delivery_collection_ref: row.collection,
      change_request_id: row.id
    )

    conn = log_in_user(conn, kim)
    {:ok, view, _html} = live(conn, page(scope, work_item.number, "/stages/#{@build}"))

    assert has_element?(view, "#{@card}-change-requests", "#34")
    assert_criteria(view, "Changed on #{names.sam}'s request")
    refute has_element?(view, "#{@card}-approvers")
  end

  test "a writer whose account is gone: a member's request",
       %{conn: conn, scope: scope, sam: sam, alex: alex, alex_scope: alex_scope} do
    work_item = changed!(scope, alex_scope)
    {:ok, _deleted} = Apiary.Accounts.delete_user(alex)

    conn = log_in_user(conn, sam)
    {:ok, view, _html} = live(conn, page(scope, work_item.number, "/stages/#{@build}"))

    mark = "Changed on a member's request"
    assert_marks(view, mark)

    assert_criteria(view, mark)
  end

  test "after a move back to Shape, Shape's approval of v1 no longer counts: the change " <>
         "keeps its mark, with no approval mark and no changed criteria",
       %{conn: conn, scope: scope, sam: sam} do
    work_item = changed!(scope)
    {:ok, moved} = Stages.move(scope, work_item, @shape, nil, expect_stage: @build)
    work_item = end_run(moved, fn run, _registered -> passed!(run) end)
    assert %WorkItem{stage_id: @shape, stage_state: :at_gate} = work_item

    conn = log_in_user(conn, sam)
    {:ok, view, _html} = live(conn, page(scope, work_item.number, "/stages/#{@shape}"))

    mark = "Changed on your request"

    # The move back withdrew Shape's approval of v1, so no approved version is there to
    # compare v2 with: no "Approved v1" mark and no changed criteria.
    assert text(view, "#work-item-tab-output-acceptance-criteria-s .q-xp-cap") ==
             "Version 2 · Passed · #{mark}"

    refute has_element?(view, "#{@rows}-ac-2-mark")
    refute has_element?(view, @look)
    assert has_element?(view, "#{@card}-approve-go", "Approve")
    assert has_element?(view, "#work-item-feedback-send", "Send")
  end

  test "with a required output missing at a stage that ran nothing, the card has Send alone",
       %{conn: conn, scope: scope, sam: sam, alex: alex} do
    # Verify has no workflow and requires a verify report, which no run writes: it waits at
    # its gate with the output missing.
    process!(scope, [sam.id, alex.id], true, %{
      "sequence" => [],
      "outputs" => [%{"type" => "verify-report", "required" => true}]
    })

    work_item = passed_to_verify!(scope)
    assert %{missing_outputs: ["verify-report"]} = Stages.status(work_item, scope)

    conn = log_in_user(conn, sam)
    {:ok, view, _html} = live(conn, page(scope, work_item.number))

    refute has_element?(view, "#{@card}-approve-go")
    assert has_element?(view, "#work-item-feedback-send", "Send")

    # The stage's tab has no list of the criteria, so the changed ones are a list above.
    assert text(view, "#{@look}-criterion-ac-2-text") ==
             "AC-2 A member can cancel up to Removed: 24 Added: 12 hours before the booking starts."

    assert text(view, "#{@look}-criterion-ac-2-mark") == "Changed on your request"

    assert ids(view, "li[id^=work-item-look-criterion-ac-]") == ~w(ac-2 ac-3 ac-4)
    assert has_element?(view, "#{@look}-missing", "Verify needs the verify report")
  end

  test "a change that Build's gate none passed: Verify's gate, which started no run, marks " <>
         "it and its criteria",
       %{conn: conn, scope: scope, sam: sam, alex: alex} do
    process!(scope, [sam.id, alex.id], true)
    work_item = passed_to_verify!(scope)

    conn = log_in_user(conn, sam)
    {:ok, view, _html} = live(conn, page(scope, work_item.number))

    mark = "Changed on your request"

    # Verify's gate lists the change, so its frame is one of the gate's (`recorded`), with
    # the version and the mark. The build report, which has no decision, is an input frame
    # with the run that made it.
    assert text(view, "#work-item-tab-output-acceptance-criteria-s .q-xp-cap") ==
             "Version 2 · #{mark}"

    assert has_element?(
             view,
             "#work-item-tab-output-acceptance-criteria-changed.text-warning",
             mark
           )

    assert text(view, "#work-item-tab-output-build-report-s .q-xp-cap") =~
             ~r/\AVersion 2 · from Build, attempt 4\z/

    assert_criteria(view, mark)
    assert has_element?(view, "#{@card}-approve-go", "Approve")
  end

  test "a change at Verify after a change approved at Build: the tab compares it with " <>
         "the version approved at Build",
       %{conn: conn, scope: scope, sam: sam} do
    # v1 approved at Shape, v2 changed on sam's request and approved at Build.
    work_item = changed!(scope)
    {:ok, _at_verify} = Stages.approve(scope, reload(work_item), nil, expect_stage: @build)
    work_item = end_run(work_item, fn run, _registered -> passed!(run) end)
    assert %WorkItem{stage_id: @verify, stage_state: :at_gate} = work_item

    # v3 changed on sam's Request changes at Verify.
    {:ok, _again} =
      Stages.request_changes(scope, work_item, "Make it 6 hours.", nil, expect_stage: @verify)

    decision =
      Repo.one!(
        from d in Stages.GateDecision,
          where:
            d.work_item_id == ^work_item.id and d.kind == :request_changes and
              d.stage_id == @verify,
          select: d.public_id
      )

    six =
      update_in(@criteria_two["criteria"], fn criteria ->
        Enum.map(criteria, fn
          %{"id" => "ac-2"} = ac2 ->
            %{ac2 | "text" => "A member can cancel up to 6 hours before the booking starts."}

          criterion ->
            criterion
        end)
      end)

    work_item =
      end_run(work_item, fn run, _registered ->
        json!(run, "acceptance-criteria", six, decision: decision)
        passed!(run)
      end)

    assert %WorkItem{stage_id: @verify, stage_state: :at_gate} = work_item

    conn = log_in_user(conn, sam)
    {:ok, view, _html} = live(conn, page(scope, work_item.number))

    mark = "Changed on your request"

    assert text(view, "#work-item-tab-output-acceptance-criteria-s .q-xp-cap") ==
             "Version 3 · #{mark}"

    assert text(view, "#{@look}-changed") == "#{mark}: AC-2"

    assert text(view, "#{@rows}-ac-2 td:nth-child(2)") =~
             "A member can cancel up to Removed: 12 Added: 6 hours before the booking starts. #{mark}"
  end

  # What `run` leaves besides: a finding that does not block, the record of a change it made
  # to AC-1's check, and an open question with a recommended option.
  defp asked!(run, _decision) do
    number = Repo.get_by!(Apiary.Runs.Run, dispatch_run_id: run.id).number
    asked = %{"run" => number, "at" => "2026-01-05T10:00:00Z"}
    options = for title <- ~w(One All), do: %{"title" => title, "explanation" => "It fits."}
    changed = "The check of AC-1 uses a booking made today."

    decided = %{
      "id" => "q1",
      "question" => "Which booking should the check of AC-1 use?",
      "about" => %{"type" => "acceptance-criteria", "name" => "main", "item" => "ac-1"},
      "options" => [
        %{"title" => changed, "explanation" => "The approved booking is in the past."},
        %{"title" => "As approved", "explanation" => "The check keeps its booking."}
      ],
      "state" => "decided",
      "asked" => asked,
      "decision" =>
        Map.merge(asked, %{
          "option" => changed,
          "reason" => "The approved booking is in the past.",
          "changed" => "check"
        })
    }

    open = %{
      "id" => "q2",
      "question" => "Which browsers?",
      "about" => %{"work_item" => true},
      "options" => List.update_at(options, 0, &Map.put(&1, "recommended", true)),
      "state" => "open",
      "asked" => asked
    }

    {:ok, _version} =
      Artifacts.push(
        {:run, run},
        Apiary.Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
        "questions",
        [Apiary.Explore.Questions.file(%{"questions" => [decided, open]})],
        name: "main",
        stage_id: run.stage_id
      )

    blocking_finding!(run, "The total is wrong")
    Repo.update_all(Apiary.Findings.Finding, set: [severity: "non-blocking"])
  end

  test "while questions wait, the tab has what it has at the gate, before and after the picks",
       %{conn: conn, scope: scope, sam: sam, kim: kim} do
    work_item = changed!(scope, nil, &asked!/2, :waiting_answers)
    build = page(scope, work_item.number, "/stages/#{@build}")
    {:ok, view, _html} = live(log_in_user(conn, sam), build)

    shown = fn ->
      assert_criteria(view, "Changed on your request")

      assert text(view, "#{@look}-note") =~
               "What Qory changed The check of AC-1 uses a booking made today."

      assert text(view, "#{@look}-unfixed-list-0-0") == "Not blocking The total is wrong."

      # In the gate's order.
      ids = Enum.map(~w(at note unfixed), &"work-item-look-#{&1}")

      assert view
             |> render()
             |> LazyHTML.from_document()
             |> LazyHTML.query(Enum.map_join(ids, ", ", &"##{&1}"))
             |> LazyHTML.attribute("id") == ids
    end

    assert has_element?(view, "#{@card}-approve-go[disabled]")
    shown.()

    view
    |> element("#work-item-tab-questions-open-form")
    |> render_change(%{"answers" => %{"q2" => %{"option" => "1", "note" => ""}}})

    assert has_element?(view, "#{@card}-approve-go:not([disabled])")
    shown.()

    # A member who may not approve has none of it.
    {:ok, view, _html} = live(log_in_user(build_conn(), kim), build)
    refute has_element?(view, @look)
  end

  test "after a person's approval lists the version, no mark and no criteria",
       %{conn: conn, scope: scope, alex_scope: alex_scope, sam: sam} do
    work_item = changed!(scope)
    {:ok, _at_verify} = Stages.approve(alex_scope, reload(work_item), nil, expect_stage: @build)
    assert %WorkItem{stage_id: @verify} = reload(work_item)

    conn = log_in_user(conn, sam)
    {:ok, view, html} = live(conn, page(scope, work_item.number, "/stages/#{@build}"))

    assert text(view, "#work-item-tab-output-acceptance-criteria-s .q-xp-cap") == "Version 2"
    refute has_element?(view, "#work-item-tab-output-acceptance-criteria-changed")
    refute has_element?(view, @look)
    refute html =~ "Changed on"

    # Verify reads v2 at its gate, with no mark.
    work_item = end_run(work_item, fn run, _registered -> passed!(run) end)
    assert %WorkItem{stage_id: @verify, stage_state: :at_gate} = work_item
    {:ok, view, html} = live(conn, page(scope, work_item.number))
    assert has_element?(view, "#{@card}-approve-go")
    refute html =~ "Changed on"
    refute has_element?(view, @look)
  end
end
