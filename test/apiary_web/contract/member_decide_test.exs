defmodule ApiaryWeb.Contract.MemberDecideTest do
  # What a member decides about the work item that they have in a program on their
  # computer: the decision in the answer to a take (`ApiaryWeb.WorkItemLive.Decision`),
  # `POST /v1/work-items/<work_item_id>/decide`, the files of the work item, and the
  # program on the Activity page. Not async: the stubs of the run API are the whole node's
  # (`ApiaryWeb.RunApiStubs`).
  use ApiaryWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import ExUnit.CaptureLog
  import Apiary.ContractFixtures

  import Apiary.DeliveryFixtures,
    only: [
      artifact_fixture: 3,
      change_request_fixture: 1,
      change_request_fixture: 2,
      seen_change_request_fixture: 2,
      version_fixture: 3
    ]

  import Apiary.MemberRunsFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.StagesFixtures
  import Apiary.WorkItemsFixtures
  import ApiaryWeb.MemberCalls
  import Phoenix.LiveViewTest

  alias Apiary.Accounts.Scope
  alias Apiary.Audit.Entry
  alias Apiary.ChangeRequests.{ChangeRequest, Link}
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Facts.Fact
  alias Apiary.Findings.{Event, Finding}
  alias Apiary.Harnesses.RunHarness
  alias Apiary.Nodes.Node
  alias Apiary.Stages.Escalation
  alias Apiary.{Artifacts, Processes, Repo, Stages, WorkItems}
  alias Apiary.WorkItems.{Feedback, WorkItem}
  alias ApiaryWeb.{RunApiStubs, WorkflowFake}
  alias ApiaryWeb.WorkItemLive.{Decision, Workflow}

  @moduletag needs: [:workflow_model, :factory, :secrets]

  @explore "st_r79kph11eg"
  @shape "st_p9w5cvh311"

  setup {Apiary.DataCase, :without_registry}

  setup do
    :ok = RunApiStubs.install()
    %{scope: owner} = sign_up_fixture()
    %{scope: scope} = member_fixture(owner)
    %{owner: owner, scope: scope, key: login(scope)}
  end

  ## Set up

  defp decision(ctx, work_item) do
    assert %{"decision" => decision} = answer = ctx |> take(work_item) |> signed!(200)
    refute is_map_key(answer, "run") or is_map_key(answer, "waits_for")
    decision
  end

  defp act(%{"acts" => acts}, label) do
    assert %{} = act = Enum.find(acts, &(&1["label"] == label)), inspect(acts)
    act
  end

  defp labels(%{"acts" => acts}), do: Enum.map(acts, & &1["label"])

  # What the member may do on the page only.
  defp on_page(decision), do: decision["on_page"] || []

  # Each act of `ids`, which `decision` does not have, is refused and changes nothing.
  defp page_only!(ctx, work_item, decision, ids) do
    row = stage(work_item)

    for id <- ids do
      refute id in Enum.map(decision["acts"], & &1["id"])

      ctx
      |> decide(work_item, decision, "Close work item", %{"act" => id})
      |> refused!(409, "changed")
    end

    assert stage(work_item) == row
  end

  # What the member does on the page.
  defp approve!(ctx, work_item) do
    row = stage(work_item)
    {:ok, _approved} = Stages.approve(ctx.scope, row, nil, expect_stage: row.stage_id)
  end

  defp confirm!(ctx, work_item, opts \\ []) do
    row = stage(work_item)
    {:ok, _confirmed} = WorkItems.confirm(ctx.scope, row, newest_run(row).attempt, opts)
  end

  defp accept!(ctx, work_item) do
    row = %{stage(work_item) | process_version: Processes.current(ctx.owner.workspace)}
    page = Workflow.page(ctx.scope, row, [])
    {:ok, _accepted} = Workflow.decide(ctx.scope, row, page, {:resolve, :accept, nil})
  end

  # A decide of the act labelled `label` of `decision`; `changes` change the body, nil
  # removes a member.
  defp decide(ctx, work_item, decision, label, changes \\ %{}) do
    body =
      %{
        "version" => 1,
        "time" => body_time(),
        "runtime" => "claude",
        "seen" => decision["seen"],
        "act" => act(decision, label)["id"]
      }
      |> Map.merge(changes)
      |> Map.reject(fn {_name, value} -> is_nil(value) end)

    member_post(ctx, "/v1/work-items/#{work_item.public_id}/decide", body)
  end

  defp done!(conn) do
    assert conn.status == 204, conn.resp_body
    assert signed_answer?(conn)
  end

  defp refused!(conn, status, error),
    do: assert(%{"error" => ^error} = signed!(conn, status))

  defp stage(work_item), do: Stages.at_row(stored(work_item))

  defp asked!(scope), do: scope |> taken_in_fixture() |> end_run!(questions_result())
  defp stopped!(scope), do: scope |> taken_in_fixture() |> end_run!(nil)

  # The process of the workspace with only `approvers` at the gate of `stage`.
  defp approvers!(scope, approvers, stage \\ @shape) do
    document =
      update_stage(
        Processes.current(scope.workspace).document,
        stage,
        &put_in(&1, ["gate", "approvers"], %{
          "members" => Enum.map(approvers, fn s -> s.user.id end)
        })
      )

    {:ok, _version} = Processes.save(scope, scope.workspace, document)
  end

  # A comment from outside on the change request of `work_item`.
  defp comment!(work_item, change_request, key) do
    Repo.insert!(%Fact{
      organisation_id: change_request.organisation_id,
      workspace_id: change_request.workspace_id,
      change_request_id: change_request.id,
      work_item_id: work_item.id,
      adapter_id: work_item.adapter_id,
      kind: "change.review_commented",
      key: key,
      state: :open,
      summary: "Riley Example commented on the change.",
      reported_at: DateTime.utc_now(),
      comment_author_name: "Riley Example",
      comment_text: "Show the order total, #{key}.",
      comment_url: "https://example.com/pull/7#comment-#{key}"
    })
  end

  # A process of Shape, which runs a loop of one round, then Build, each with a gate for
  # any member.
  defp two_stages!(scope) do
    round = [%{"loop" => %{"rounds" => 1, "body" => [%{"workflow" => "shape-a-ticket"}]}}]
    shape = @shape |> stage_of("Shape", []) |> Map.put("sequence", round)
    process!(scope, [shape, stage_of(build(), "Build", ["implement-changes"])])
  end

  # A work item in Shape, whose run asks two questions with a recommended option each and
  # passes, so that the recommended answers let the stage be approved.
  defp recommended!(scope) do
    two_stages!(scope)

    questions =
      for {text, title} <- [{"Which cards?", "Both"}, {"Which shops?", "All shops"}] do
        %{
          "question" => text,
          "options" => [
            %{"title" => title, "explanation" => "It fits.", "recommended" => true},
            %{"title" => "Neither", "explanation" => "It is less work."}
          ]
        }
      end

    scope
    |> taken_in_fixture()
    |> end_run!(fn run, registered ->
      push_output!(run, registered, questions_result(questions))
      verdict_passed!(run)
    end)
  end

  # A work item whose start run ended with no stage picked, so a member picks it.
  defp start_picked!(scope) do
    work_item = start_waits!(scope)

    Repo.update_all(from(r in DispatchRun, where: r.work_item_id == ^work_item.id),
      set: [state: :ended, end_cause: :lost]
    )

    work_item
  end

  # A work item in no stage, whose start run waits.
  defp start_waits!(scope) do
    {_connection, row} = change_request!(scope)

    process!(scope, [
      first_stage(),
      stage_of(@shape, "Shape", ["shape-a-ticket"]),
      stage_of(build(), "Build", ["implement-changes"])
    ])

    triage = %{
      "id" => "triage",
      "workflow" => "triage-review",
      "when" => %{"feedback" => "new"}
    }

    starts_fixture(scope.workspace, [triage], "triage")
    {:ok, work_item} = WorkItems.take_in_change_request(scope, row.public_id, %{})
    work_item
  end

  defp verdict_passed!(run), do: verdict!(run, %{"verdict" => "passed"})

  defp verdict!(run, verdict) do
    work_item = Stages.at_row(Repo.get!(WorkItem, run.work_item_id))

    {:ok, _version} =
      Stages.Artifacts.push_json({:run, run}, work_item, "verdict", verdict,
        stage_id: run.stage_id
      )
  end

  defp again(text), do: %{"text" => text, "action" => "run_again"}

  # An open finding with the point `point` that the live run `run` raises.
  defp finding!({run, registered}, point, severity \\ "blocking") do
    number = blocking_finding!(run, point, registered.id)

    {1, _rows} =
      Repo.update_all(
        from(f in Finding, where: f.work_item_id == ^run.work_item_id and f.number == ^number),
        set: [severity: severity]
      )

    :ok
  end

  # One more open finding of `work_item`, as another run raises it.
  defp another_finding!(work_item, point, severity) do
    newest =
      Repo.one!(
        from f in Finding,
          where: f.work_item_id == ^work_item.id,
          order_by: [desc: f.number],
          limit: 1
      )

    raised = Repo.get_by!(Event, finding_id: newest.id, position: 1)
    more = copy!(newest, number: newest.number + 1, point: point, severity: severity)
    copy!(raised, finding_id: more.id)
  end

  defp copy!(%{__meta__: %Ecto.Schema.Metadata{} = meta} = row, changes),
    do: Repo.insert!(struct!(row, [__meta__: %{meta | state: :built}, id: nil] ++ changes))

  defp points(%{"findings" => findings}), do: Enum.map(findings, & &1["point"])

  defp notices(decision, kind),
    do: for(%{"kind" => ^kind, "text" => text} <- decision["notices"] || [], do: text)

  # A work item of the current process at `stage_id`, with nothing that runs.
  defp placed!(scope, stage_id, state, entry \\ 0) do
    work_item = work_item_fixture(scope)

    :ok =
      place_row!(work_item.id,
        stage_id: stage_id,
        stage_state: state,
        stage_round: 1,
        stage_entry: entry
      )

    work_item
  end

  # The statements of this process on the database during `fun`, in their order.
  defp queries(fun) do
    test = self()
    handler = "member-decide-#{System.unique_integer([:positive])}"

    tell = fn _event, _measured, meta, _config ->
      if self() == test, do: send(test, {:query, meta.query})
    end

    :ok = :telemetry.attach(handler, [:apiary, :repo, :query], tell, nil)
    fun.()
    :telemetry.detach(handler)
    told([])
  end

  # Where in `queries` the statements with each of these words are.
  defp places(queries, from, lock) do
    for {query, at} <- Enum.with_index(queries),
        String.contains?(query, from) and String.contains?(query, lock),
        do: at
  end

  defp told(queries) do
    receive do
      {:query, query} -> told([query | queries])
    after
      0 -> Enum.reverse(queries)
    end
  end

  # Shape, which writes the acceptance criteria, with the gate `gate`, then Build, which may
  # not change them by itself.
  defp criteria_process!(scope, gate \\ %{"kind" => "person", "approvers" => "members"}) do
    criteria = [%{"type" => "acceptance-criteria", "required" => false}]
    shape = stage_of(@shape, "Shape", ["shape-a-ticket"])
    build = stage_of(build(), "Build", ["implement-changes"])

    process!(scope, [
      Map.merge(shape, %{"outputs" => criteria, "gate" => gate}),
      Map.put(build, "inputs", criteria)
    ])
  end

  # The acceptance criteria that `run` writes: the texts of AC-1, AC-2 and so on.
  defp criteria!(run, texts, opts \\ []) do
    {:ok, version} =
      Stages.Artifacts.push_json(
        {:run, run},
        Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
        "acceptance-criteria",
        criteria(texts),
        [stage_id: run.stage_id] ++ opts
      )

    version
  end

  defp criteria(texts) do
    %{
      "summary" => "A member cancels a booking.",
      "criteria" =>
        for(
          {text, n} <- Enum.with_index(texts, 1),
          do: %{
            "id" => "ac-#{n}",
            "text" => text,
            "check" => "Tests"
          }
        )
    }
  end

  # A work item at Build's gate, with the criteria `texts`, whose run at Build does `fun`.
  defp at_build!(scope, texts, fun \\ fn _run -> :ok end) do
    criteria_process!(scope)

    work_item =
      scope
      |> taken_in_fixture()
      |> end_run!(fn run, _registered ->
        criteria!(run, texts)
        verdict_passed!(run)
      end)

    {:ok, work_item} = Stages.approve(scope, work_item, nil, expect_stage: @shape)
    passes!(work_item, fun)
  end

  defp passes!(work_item, fun) do
    end_run!(work_item, fn run, _registered ->
      fun.(run)
      verdict_passed!(run)
    end)
  end

  # The records of `run` of what it changed by itself, one for each criterion of `ids`.
  defp records!(run, ids, about \\ %{"type" => "acceptance-criteria", "name" => "main"}) do
    number = Repo.get_by!(Apiary.Runs.Run, dispatch_run_id: run.id).number
    made = %{"run" => number, "at" => "2026-01-05T10:00:00Z"}

    records =
      for {id, n} <- Enum.with_index(ids, 1) do
        shown = String.upcase(id)
        changed = "A person checks #{shown} by hand."

        %{
          "id" => "q#{n}",
          "question" => "What changed for #{shown}?",
          "about" => if(about["type"], do: Map.put(about, "item", id), else: about),
          "options" => [
            %{"title" => changed, "explanation" => "No test can."},
            %{"title" => "Undo this change", "explanation" => "The approved words come back."}
          ],
          "state" => "decided",
          "asked" => made,
          "decision" =>
            Map.merge(made, %{
              "option" => changed,
              "reason" => "No test can.",
              "changed" => "check"
            })
        }
      end

    {:ok, _version} =
      Artifacts.push(
        {:run, run},
        Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
        "questions",
        [Apiary.Explore.Questions.file(%{"questions" => records})],
        name: "main",
        stage_id: run.stage_id
      )
  end

  defp output(decision, type), do: Enum.find(decision["outputs"], &(&1["type"] == type))

  # A stage `name` that runs `workflows`, with a gate for any member.
  defp stage_of(id, name, workflows) do
    %{
      "id" => id,
      "name" => name,
      "inputs" => [],
      "sequence" => Enum.map(workflows, &%{"workflow" => &1}),
      "outputs" => [],
      "gate" => %{"kind" => "person", "approvers" => "members"}
    }
  end

  defp process!(scope, stages, more \\ %{}) do
    document = %{"schema" => "qory.process/v1", "machine" => "default", "stages" => stages}
    {:ok, _version} = Processes.save(scope, scope.workspace, Map.merge(document, more))
  end

  # The first stage of the default process, which runs Explore.
  defp first_stage, do: hd(Processes.default_document("software")["stages"])

  # A work item at Build's gate, linked to a change request on whose comments a member can
  # start a run.
  defp linked!(scope) do
    {connection, row} = change_request!(scope)
    process!(scope, [stage_of(build(), "Build", ["implement-changes"])])

    triage = %{
      "id" => "triage",
      "workflow" => "triage-review",
      "when" => %{"feedback" => "new"}
    }

    starts_fixture(scope.workspace, [triage])

    work_item =
      work_item_fixture(scope,
        connection_id: connection.id,
        target_collection_external_ref: "R_shop",
        external_ref: "example/shop#7"
      )

    :ok =
      place_row!(work_item.id,
        stage_id: build(),
        stage_state: :at_gate,
        stage_round: 1,
        stage_entry: 0
      )

    Repo.insert!(%Link{
      organisation_id: work_item.organisation_id,
      workspace_id: work_item.workspace_id,
      work_item_id: work_item.id,
      change_request_id: row.id,
      evidence: :member
    })

    {work_item, row}
  end

  # A work item at the gate of Build, the last stage, which hands over a change request for
  # each of `numbers`, that a run sent to an integration with the events `kinds`.
  defp sent!(scope, numbers, kinds) do
    {connection, _row} = change_request!(scope)

    Repo.update_all(from(n in Node, where: n.id == ^connection.adapter_id),
      set: [event_kinds: Enum.map(kinds, &%{"kind" => &1, "label" => &1})]
    )

    process!(scope, [first_stage(), Map.put(stage_of(build(), "Build", []), "hands_over", true)])
    work_item = scope |> taken_in_fixture() |> end_run!(understood_result())

    for number <- numbers do
      row =
        change_request_fixture(work_item,
          adapter_id: connection.adapter_id,
          collection: "R_shop",
          external_ref: "#" <> number,
          url: "https://example.com/pull/#{number}"
        )

      version_fixture(artifact_fixture(work_item, "pull-request", "fix-" <> number), 1,
        writer: :run,
        run_id: newest_run(work_item).id,
        delivery: :delivered,
        delivery_adapter_id: connection.adapter_id,
        delivery_collection_ref: "R_shop",
        change_request_id: row.id
      )
    end

    {:ok, _confirmed} = WorkItems.confirm(scope, work_item, 1)
    {work_item, connection}
  end

  # The integration's open record `kind` on the one change request of `work_item`.
  defp report!(work_item, connection, kind) do
    row = Repo.get_by!(ChangeRequest, work_item_id: work_item.id)

    Repo.insert!(%Fact{
      organisation_id: row.organisation_id,
      workspace_id: row.workspace_id,
      change_request_id: row.id,
      work_item_id: work_item.id,
      adapter_id: connection.adapter_id,
      kind: kind,
      key: kind,
      state: :open,
      summary: "The change request changed.",
      reported_at: DateTime.utc_now()
    })
  end

  # A change request that an integration saw in a collection of `scope`'s workspace.
  defp change_request!(scope) do
    connection = ticket_connection_fixture(scope)

    {1, _rows} =
      Repo.update_all(from(n in Node, where: n.id == ^connection.adapter_id),
        set: [
          targets: true,
          change_kinds: ["pull-request"],
          change_nouns: %{
            "pull-request" => %{"one" => "pull request", "other" => "pull requests"}
          }
        ]
      )

    source_collection_fixture(scope, connection, %{
      external_ref: "R_shop",
      title: "example/shop",
      target_collection_external_ref: "R_shop",
      target_system: "code.example.com",
      target_path: "example/shop"
    })

    row =
      seen_change_request_fixture(scope.organisation.id,
        adapter_id: connection.adapter_id,
        collection: "R_shop",
        path: "example/shop",
        external_ref: "#44",
        write_path: "fix",
        change_kind: "pull-request"
      )

    {connection, row}
  end

  ## Tests

  describe "on the page only" do
    # Every act here is one that the page offers this member, who may approve.
    test "Approve of Explore's proposal", ctx do
      work_item = explore_gate_fixture(ctx.owner)
      decision = decision(ctx, work_item)
      assert on_page(decision) == ["Approve"]
      page_only!(ctx, work_item, decision, ["approve", "Approve"])
      # What is on the page only is part of the mark.
      approvers!(ctx.owner, [ctx.owner], @explore)
      refute is_map_key(decision(ctx, work_item), "on_page")
      assert decision(ctx, work_item)["seen"] != decision["seen"]
    end

    test "Approve of a stage", ctx do
      work_item = shape_gate_fixture(ctx.owner)
      decision = decision(ctx, work_item)
      assert on_page(decision) == ["Approve"]
      page_only!(ctx, work_item, decision, ["approve"])
    end

    test "Approve with the recommended answers", ctx do
      work_item = recommended!(ctx.owner)
      decision = decision(ctx, work_item)

      assert [%{"options" => [%{"title" => "Both", "recommended" => true}, _]}, _] =
               decision["questions"]

      assert on_page(decision) == ["Approve"]
      page_only!(ctx, work_item, decision, ["approve"])

      # The same answers in a Send run the stage again.
      answers =
        for %{"id" => id, "options" => options} <- decision["questions"],
            %{"title" => title, "recommended" => true} <- options,
            do: %{"id" => id, "option" => title}

      ctx |> decide(work_item, decision, "Send", %{"answers" => answers}) |> done!()
      assert %{stage_id: @shape, stage_state: :running} = stage(work_item)
      assert %{state: :waiting} = newest_run(work_item)
    end

    test "Approve with a track, and Switch to another", ctx do
      explore = put_in(first_stage(), ["gate", "tracks"], ["standard", "fast-track"])

      process!(
        ctx.owner,
        [
          explore,
          stage_of(@shape, "Shape", ["shape-a-ticket"]) |> Map.put("tracks", ["standard"]),
          stage_of(build(), "Build", ["implement-changes"])
        ],
        %{
          "tracks" => [
            %{"id" => "standard", "name" => "Standard"},
            %{"id" => "fast-track", "name" => "Fast"}
          ]
        }
      )

      work_item = ctx.owner |> taken_in_fixture() |> end_run!(understood_result())
      decision = decision(ctx, work_item)
      assert on_page(decision) == ["Approve · Standard", "Approve · Fast"]
      assert labels(decision) == ["Send", "Close work item"]
      page_only!(ctx, work_item, decision, ["approve", "approve:standard", "approve:fast-track"])

      confirm!(ctx, work_item, track: "fast-track")
      end_run!(stage(work_item), nil)
      decision = decision(ctx, work_item)
      # A switch comes in place of an accept.
      assert on_page(decision) == ["Switch to Standard"]
      page_only!(ctx, work_item, decision, ["switch:standard", "switch:standard+", "accept"])
      assert Stages.track(stage(work_item)) == "fast-track"
    end

    test "Accept as it is", ctx do
      two_stages!(ctx.owner)

      work_item =
        ctx.owner
        |> taken_in_fixture()
        |> end_run!(fn run, _registered -> blocking_finding!(run, "The tax is wrong") end)

      decision = decision(ctx, work_item)
      assert on_page(decision) == ["Accept as it is"]
      assert labels(decision) == ["shape-a-ticket again", "Close work item"]
      page_only!(ctx, work_item, decision, ["accept", "accept+"])
    end

    test "Go on to the next workflow, where an accept does not end the stage", ctx do
      process!(ctx.owner, [stage_of(@shape, "Shape", ["shape-a-ticket", "capture-demo"])])

      work_item =
        ctx.owner
        |> taken_in_fixture()
        |> end_run!(fn run, _registered ->
          verdict!(run, %{"verdict" => "escalate", "points" => [again("Which basket?")]})
        end)

      decision = decision(ctx, work_item)
      assert on_page(decision) == ["Go on to capture-demo"]
      page_only!(ctx, work_item, decision, ["accept"])
    end

    test "every move out of a stage that was removed", ctx do
      two_stages!(ctx.owner)
      work_item = placed!(ctx.owner, build(), :at_gate)
      process!(ctx.owner, [first_stage(), stage_of(@shape, "Shape", ["shape-a-ticket"])])
      decision = decision(ctx, work_item)

      assert %{
               "kind" => "stopped",
               "reason" => "Its stage was removed. Move it to another stage."
             } = decision

      assert on_page(decision) == ["Move · Shape", "Move · Explore"]
      assert labels(decision) == ["Close work item"]
      page_only!(ctx, work_item, decision, ["move:" <> @shape, "move:" <> @explore])
    end
  end

  describe "every other act" do
    test "Move back of a stopped stage, to its first step", ctx do
      two_stages!(ctx.owner)
      passed = fn run, _registered -> verdict_passed!(run) end
      work_item = ctx.owner |> taken_in_fixture() |> end_run!(passed)
      approve!(ctx, work_item)
      work_item = end_run!(stage(work_item), nil)
      decision = decision(ctx, work_item)
      assert "Move back · Shape" in labels(decision)
      again = "Move back · Build, from its first step"
      assert %{"starts" => "Build"} = act(decision, again)
      ctx |> decide(work_item, decision, again, %{"comment" => "Shorter."}) |> done!()
      assert stage(work_item).stage_id == build()
      assert %{stage_state: :running} = stage(work_item)
    end

    # The member's run of Build on the harness shared with every workspace, its first
    # session with no verdict, ended with `outcome`.
    for {name, outcome} <- [
          {"succeeded with no verdict", %{"state" => "succeeded"}},
          {"stopped with the code of a fault in Qory",
           %{"state" => "failed", "reason" => "run_api_failed"}}
        ] do
      test "Move back and a note, after the member's run #{name}", ctx do
        later = [%{"id" => @shape, "name" => "Verify"}]
        %{work_item: work_item, runs: [run]} = in_targets!(ctx.owner, ["acme/shop"], %{}, later)
        assert %{"run" => _run} = ctx |> take(work_item) |> signed!(200)

        {1, _rows} =
          Repo.update_all(from(h in RunHarness, where: h.dispatch_run_id == ^run.id),
            set: [origin: :setting, stack_id: nil, document: %{"extends" => %{"stack" => "core"}}]
          )

        outcome = unquote(Macro.escape(outcome))
        assert %{"next" => "end"} = session_ends!(ctx, run.run_id, 1, nil, outcome)
        assert run_post(ctx, run.run_id, "/end", outcome).status == 204

        assert %{escalation: %{paused: false}} = Stages.status(work_item)
        decision = decision(ctx, work_item)
        assert "Move back · Explore" in labels(decision)
        assert %{"comment" => "optional"} = act(decision, "plan-the-build again")

        %{organisation: organisation, workspace: workspace, user: user} = ctx.scope
        page = "/#{organisation.slug}/#{workspace.slug}/work/#{work_item.number}"
        {:ok, view, _html} = live(log_in_user(build_conn(), user), page)
        refute has_element?(view, "#work-item-needs-paused")
        assert has_element?(view, "#work-item-stage-escalation-note")
        assert has_element?(view, "#work-item-stage-escalation-move-#{@explore}")
      end
    end

    test "Run Explore again", ctx do
      work_item = work_item_fixture(ctx.owner)
      explore_run_fixture(work_item, end_cause: :lost, settle: false)
      place = [stage_id: @explore, stage_state: :running, stage_round: 1, stage_entry: 0]
      :ok = place_row!(work_item.id, place)
      decision = decision(ctx, work_item)
      assert decision["reason"] =~ "stopped reporting before it ended, so Explore has no result."
      ctx |> decide(work_item, decision, "Run Explore again") |> done!()
      assert %{attempt: 2, state: :waiting} = newest_run(work_item)
    end

    test "Run again names the first stage as the process does", ctx do
      document =
        update_stage(
          Processes.current(ctx.owner.workspace).document,
          @explore,
          &Map.put(&1, "name", "Look")
        )

      {:ok, _version} = Processes.save(ctx.owner, ctx.owner.workspace, document)
      work_item = work_item_fixture(ctx.owner)
      explore_run_fixture(work_item, end_cause: :lost, settle: false)
      place = [stage_id: @explore, stage_state: :running, stage_round: 1, stage_entry: 0]
      :ok = place_row!(work_item.id, place)
      decision = decision(ctx, work_item)
      assert decision["reason"] =~ "stopped reporting before it ended, so Look has no result."
      assert labels(decision) == ["Run Look again", "Close work item"]
    end

    test "Start at the first stage on offer, once the run that picks one ended without", ctx do
      work_item = start_picked!(ctx.owner)
      decision = decision(ctx, work_item)
      assert %{"kind" => "stopped", "reason" => "The stage stopped reporting."} = decision
      assert labels(decision) == ["Start at · Shape", "Close work item"]

      # A start at a later stage passes over the stages before it.
      assert on_page(decision) == ["Start at · Build"]
      later = %{"act" => "start:" <> build()}
      ctx |> decide(work_item, decision, "Start at · Shape", later) |> refused!(409, "changed")
      assert stage(work_item).stage_id == nil

      assert %{"starts" => "Shape"} = act(decision, "Start at · Shape")
      ctx |> decide(work_item, decision, "Start at · Shape") |> done!()
      assert stage(work_item).stage_id == @shape
    end

    test "Start at the earliest stage on offer where the process's default is a later one", ctx do
      work_item = start_picked!(ctx.owner)
      version = Processes.current(ctx.owner.workspace)
      default = ["processes", Access.at(0), "start_stage", "default"]
      document = put_in(version.document, default, build())
      version |> Ecto.Changeset.change(document: document) |> Repo.update!()

      decision = decision(ctx, work_item)
      assert labels(decision) == ["Start at · Shape", "Close work item"]
      assert on_page(decision) == ["Start at · Build"]
      page_only!(ctx, work_item, decision, ["start:" <> build()])

      ctx |> decide(work_item, decision, "Start at · Shape") |> done!()
      assert stage(work_item).stage_id == @shape
    end

    test "a verdict of the member's start run starts at the first stage alone", ctx do
      for {stage_id, starts_at} <- [{build(), nil}, {@shape, @shape}] do
        work_item = start_waits!(ctx.owner)
        read!(newest_run(work_item), "triage-review")
        assert %{"run" => %{"run_id" => run_id}} = ctx |> take(work_item) |> signed!(200)

        verdict = %{"verdict" => "passed", "stage" => %{"id" => stage_id, "reason" => "Clear."}}
        assert %{"next" => "end"} = session_ends!(ctx, run_id, 1, verdict)
        assert run_post(ctx, run_id, "/end", %{"state" => "succeeded"}).status == 204
        assert stage(work_item).stage_id == starts_at

        unless starts_at do
          assert labels(decision(ctx, work_item)) == ["Start at · Shape", "Close work item"]
        end
      end
    end

    test "Start a run on a linked change request, from a comment on it", ctx do
      {work_item, row} = linked!(ctx.owner)
      comment!(%{work_item | id: nil}, %{row | workspace_id: nil}, "c1")
      decision = decision(ctx, work_item)
      assert %{"starts" => "triage-review"} = act(decision, "Start a run on #44")
      ctx |> decide(work_item, decision, "Start a run on #44") |> done!()
      assert %{workflow: "triage-review", state: :waiting} = newest_run(work_item)
    end
  end

  describe "an approval" do
    test "of Explore's proposal has the proposal, and a Send", ctx do
      work_item = explore_gate_fixture(ctx.owner)
      decision = decision(ctx, work_item)

      assert %{
               "kind" => "approval",
               "outputs" => [
                 %{"title" => "Proposal", "version_id" => _id, "files" => [%{"size" => _}]} =
                   output
               ]
             } = decision

      # Nothing was approved before.
      refute is_map_key(output, "change") or is_map_key(output, "earlier")

      assert %{"answers" => "none", "comment" => "required", "starts" => "Explore"} =
               act(decision, "Send")
    end

    test "given on the page starts the next stage's run, for which the next take waits", ctx do
      :ok = save_build!(ctx.owner)
      work_item = explore_gate_fixture(ctx.owner)
      assert %{"kind" => "approval"} = decision(ctx, work_item)
      confirm!(ctx, work_item)
      assert %{member_id: member} = stage(work_item)
      assert member == ctx.scope.user.id
      assert [%{state: :waiting}] = stage_runs(work_item, build())
      assert %{"waits_for" => "harness"} = ctx |> take(work_item) |> signed!(200)
    end

    test "a comment runs the stage again, and nothing goes on after it", ctx do
      work_item = explore_gate_fixture(ctx.owner)
      decision = decision(ctx, work_item)
      sent = %{"comment" => "Leave the basket as it is."}
      ctx |> decide(work_item, decision, "Send", sent) |> done!()
      assert %{stage_id: @explore, stage_state: :running} = stage(work_item)

      assert [%{text: "Leave the basket as it is."}] =
               WorkItems.explore(ctx.scope, stage(work_item)).review_comments
    end

    test "moves back to an earlier stage, with a note", ctx do
      work_item = shape_gate_fixture(ctx.owner)
      decision = decision(ctx, work_item)
      note = %{"comment" => "Two shops, not one."}
      ctx |> decide(work_item, decision, "Move back · Explore", note) |> done!()
      assert %{stage_id: @explore, stage_state: :running} = stage(work_item)
      assert [%{note: "Two shops, not one."} | _] = Stages.notes(stage(work_item))
    end

    test "the first of a stage has its outputs with nothing changed", ctx do
      type!(ctx.owner)
      work_item = shape_gate_fixture(ctx.owner)
      version = stage_version!(work_item, "spec", [markdown("One price.")])
      end_runs!(work_item)

      assert [%{"title" => title, "version_id" => id} = output] =
               decision(ctx, work_item)["outputs"]

      assert {title, id} == {"Spec", version.public_id}
      refute is_map_key(output, "change") or is_map_key(output, "earlier")
    end

    test "has what changed since a person approved, and what is missing", ctx do
      # Build, which runs nothing, writes the spec too, and a build report that it needs.
      type!(ctx.owner, "spec", [@shape, build()], false)
      type!(ctx.owner, "build-report", [build()], true)
      work_item = shape_gate_fixture(ctx.owner)
      before = stage_version!(work_item, "spec", [markdown("One price.")])
      end_runs!(work_item)
      approve!(ctx, work_item)

      decision = decision(ctx, work_item)
      assert [%{"kind" => "missing_output", "text" => missing}] = decision["notices"]
      assert missing =~ "Build needs"
      refute "Approve" in on_page(decision)

      version = stage_version!(work_item, "spec", [markdown("Two prices.")])
      stage_version!(work_item, "build-report", [markdown("Built.")])
      end_runs!(work_item)
      decision = decision(ctx, work_item)
      refute is_map_key(decision, "notices")
      outputs = Map.new(decision["outputs"], &{&1["type"], &1})
      assert %{"change" => "new"} = outputs["build-report"]
      assert %{"change" => "changed", "earlier" => earlier, "version_id" => id} = outputs["spec"]
      assert id == version.public_id
      assert %{"version_id" => earlier_id, "files" => [%{"filename" => name}]} = earlier
      assert earlier_id == before.public_id
      assert ctx |> file(work_item, earlier_id, name) |> response(200) == "One price."
    end

    test "a person who is no approver has who can approve, and only the close", ctx do
      approvers!(ctx.owner, [ctx.owner])
      work_item = shape_gate_fixture(ctx.owner)
      decision = decision(ctx, work_item)
      assert %{"kind" => "approval"} = decision
      assert labels(decision) == ["Close work item"]
      refute is_map_key(decision, "on_page")
      name = Apiary.Accounts.User.short_name(ctx.owner.user.email)

      assert notices(decision, "approval_blocked") == [
               "An approver of Shape decides: #{name}."
             ]

      # Who can approve is part of the mark.
      %{scope: other} = member_fixture(ctx.owner)
      approvers!(ctx.owner, [ctx.owner, other])
      assert decision(ctx, work_item)["seen"] != decision["seen"]
    end

    test "has the track that the run proposed, with its reason", ctx do
      explore = put_in(first_stage(), ["gate", "tracks"], ["standard", "fast-track"])

      process!(ctx.owner, [explore, stage_of(build(), "Build", ["implement-changes"])], %{
        "tracks" => [
          %{"id" => "standard", "name" => "Standard"},
          %{"id" => "fast-track", "name" => "Fast"}
        ]
      })

      propose = fn track ->
        ctx.owner
        |> taken_in_fixture()
        |> end_run!(fn run, registered ->
          push_result!(run, registered, understood_result())
          verdict!(run, %{"verdict" => "passed", "track" => track})
        end)
      end

      with_reason = propose.(%{"id" => "fast-track", "reason" => "It is **one** page."})
      decision = decision(ctx, with_reason)
      assert notices(decision, "proposed") == ["Proposed by Explore: Fast. It is one page."]
      assert on_page(decision) == ["Approve · Fast", "Approve · Standard"]
    end

    test "has each change request of the stage with its state; a merge is a change", ctx do
      {work_item, _connection} = sent!(ctx.owner, ["7", "8"], ["change.accepted"])
      decision = decision(ctx, work_item)
      refute "Approve" in on_page(decision)
      assert [_, _] = lines = notices(decision, "change_request")
      assert Enum.any?(lines, &String.ends_with?(&1, "#7: Open, not handed over for review yet"))

      Repo.update_all(from(c in ChangeRequest, where: c.external_ref == "#7"),
        set: [state: :accepted, ended_at: DateTime.utc_now()]
      )

      now = decision(ctx, work_item)
      assert Enum.any?(notices(now, "change_request"), &String.ends_with?(&1, "#7: Merged"))
      assert now["seen"] != decision["seen"]
    end

    test "that a person gives: checks that end, or a base that moves, are no change", ctx do
      # No integration here says when a change request is accepted.
      {work_item, connection} = sent!(ctx.owner, ["7"], [])
      before = decision(ctx, work_item)

      assert ["example/shop #7: Open, not handed over for review yet"] =
               notices(before, "change_request")

      report!(work_item, connection, "change.checks_failed")
      failing = decision(ctx, work_item)
      assert [line] = notices(failing, "change_request")
      assert line =~ "Checks are failing"
      assert failing["seen"] == before["seen"]
      ctx |> decide(work_item, before, "Close work item") |> done!()
    end

    test "has no Send at a gate that passes by itself once its outputs are there", ctx do
      type!(ctx.owner, "build-report")

      build =
        build()
        |> stage_of("Build", [])
        |> Map.merge(%{
          "gate" => %{"kind" => "none"},
          "outputs" => [%{"type" => "build-report", "required" => true}]
        })

      process!(ctx.owner, [first_stage(), build])
      work_item = explore_gate_fixture(ctx.owner)
      {:ok, _confirmed} = WorkItems.confirm(ctx.owner, work_item, 1)
      assert %{stage_state: :at_gate} = stage(work_item)
      decision = decision(ctx, work_item)
      assert [_missing] = notices(decision, "missing_output")
      refute "Send" in labels(decision)
      refute "Approve" in on_page(decision)
    end
  end

  describe "what to look at" do
    test "has the sensitive areas in one line, then each point", ctx do
      criteria = [%{"type" => "acceptance-criteria", "required" => false}]
      outputs = [%{"type" => "verification", "required" => false} | criteria]
      verify = @shape |> stage_of("Verify", ["verify-a-ticket"]) |> Map.put("outputs", outputs)
      build = stage_of(build(), "Build", ["implement-changes"])
      process!(ctx.owner, [first_stage(), verify, build])

      checked = fn points ->
        fn run, _registered ->
          criteria!(run, ["The mail names the refund."])

          {:ok, _version} =
            Stages.Artifacts.push_json(
              {:run, run},
              Stages.at_row(Repo.get!(WorkItem, run.work_item_id)),
              "verification",
              %{
                "target_version" => String.duplicate("a", 40),
                "criteria_version" => 1,
                "matrix" => [%{"criterion" => "ac-1", "state" => "met", "evidence" => "Read."}],
                "failed_scenarios" => [],
                "model_families" => ["one"],
                "sensitive_areas" => [
                  %{"area" => "payments", "files" => ["one"]},
                  %{"area" => "sign-in", "files" => ["two"]}
                ],
                "look_at" => points
              },
              stage_id: run.stage_id
            )

          verdict_passed!(run)
        end
      end

      points = ["Read the **text** of the <b>refund</b> mail.", "Open the page of a guest."]
      work_item = ctx.owner |> shape_gate_fixture() |> end_run!(checked.(points))
      decision = decision(ctx, work_item)

      assert notices(decision, "look_at") == [
               "Sensitive areas: payments, sign-in",
               "Read the text of the <b>refund</b> mail.",
               "Open the page of a guest."
             ]

      # They are part of the mark.
      ctx |> decide(work_item, decision, "Send", %{"comment" => "Shorter."}) |> done!()
      end_run!(stage(work_item), checked.(["Open the page of a guest."]))
      ctx |> decide(work_item, decision, "Close work item") |> refused!(409, "changed")
    end
  end

  describe "the questions of another process" do
    # A work item at Shape in `state`, whose first question, of two, another process asked
    # and waits on: with it, the row of that process.
    defp asked_beside!(scope, state) do
      two_stages!(scope)
      work_item = scope |> taken_in_fixture() |> end_run!(questions_result())
      taken_in = Repo.reload!(work_item).taken_in_work_item_process_id
      row = Repo.get!(Apiary.WorkItems.WorkItemProcess, taken_in)
      row = copy!(row, process_id: "pr_1s52kpm3y1", asked: ["q1"])
      :ok = place_row!(work_item.id, stage_state: state)
      {work_item, row}
    end

    test "are in an approval", ctx do
      {work_item, row} = asked_beside!(ctx.owner, :at_gate)
      decision = decision(ctx, work_item)

      assert %{"kind" => "approval", "questions" => [%{"id" => "q1"} = question]} = decision
      assert question["question"] == "Which basket?"

      # One more question is another state.
      row |> Ecto.Changeset.change(asked: ["q1", "q2"]) |> Repo.update!()
      ctx |> decide(work_item, decision, "Close work item") |> refused!(409, "changed")
      assert [_, _] = decision(ctx, work_item)["questions"]
    end

    test "are in a stopped stage, with an act for the answers alone", ctx do
      {work_item, _row} = asked_beside!(ctx.owner, :escalated)
      decision = decision(ctx, work_item)
      assert %{"kind" => "stopped", "questions" => [%{"id" => "q1"}]} = decision
      assert %{"answers" => "required", "comment" => "none"} = act(decision, "Send")
      note = %{"comment" => "The unit tests."}
      ctx |> decide(work_item, decision, "Send", note) |> refused!(400, "invalid_request")
    end
  end

  describe "what runs changed" do
    test "a criterion that the member's words asked to change shows in the next take", ctx do
      work_item = at_build!(ctx.owner, ["Cancel up to 24 hours before.", "Say it by email."])
      before = decision(ctx, work_item)

      note = "AC-1: let members cancel up to 12 hours before."
      ctx |> decide(work_item, before, "Send", %{"comment" => note}) |> done!()
      # The run gets the words, and links what it changes for them.
      assert [%{note: ^note, comment: true, id: asked} | _] = Stages.notes(stage(work_item))
      texts = ["Cancel up to 12 hours before.", "Say it by email."]
      work_item = passes!(stage(work_item), &criteria!(&1, texts, decision: asked))
      decision = decision(ctx, work_item)

      assert %{"change" => "changed", "earlier" => earlier} =
               output = output(decision, "acceptance-criteria")

      assert output["mark"] == "Changed after your comment: AC-1"
      assert notices(decision, "qory_changed") == []
      assert %{"version_id" => id, "files" => [%{"filename" => name}]} = earlier
      assert ctx |> file(work_item, id, name) |> response(200) =~ "24 hours"
      assert ctx |> file(work_item, output["version_id"], name) |> response(200) =~ "12 hours"
    end

    test "a criterion that changes between take and decide makes it changed", ctx do
      work_item = at_build!(ctx.owner, ["Cancel up to 24 hours before."])
      before = decision(ctx, work_item)

      stage_version!(work_item, "acceptance-criteria", [
        %{
          filename: "acceptance-criteria.json",
          content_type: "application/json",
          binary: Jason.encode!(criteria(["Cancel up to 12 hours before."]))
        }
      ])

      end_runs!(work_item)
      ctx |> decide(work_item, before, "Close work item") |> refused!(409, "changed")
      assert stage(work_item).stage_state == :at_gate
    end

    test "has the criterion of a run's record, and those with no record", ctx do
      work_item =
        at_build!(ctx.owner, ["Cancel.", "Say it."], fn run ->
          criteria!(run, ["Cancel it.", "Say so."])
          records!(run, ["ac-1"])
        end)

      decision = decision(ctx, work_item)

      assert notices(decision, "qory_changed") == [
               "A person checks AC-1 by hand. · AC-1",
               "Changed by Qory: AC-2"
             ]

      assert %{"change" => "changed"} = output = output(decision, "acceptance-criteria")
      refute is_map_key(output, "mark")
    end

    test "each change has its act to undo it, named by the change", ctx do
      work_item = at_build!(ctx.owner, ["Cancel.", "Say it."], &records!(&1, ~w(ac-1 ac-2)))
      decision = decision(ctx, work_item)

      assert notices(decision, "qory_changed") == [
               "A person checks AC-1 by hand.",
               "A person checks AC-2 by hand."
             ]

      undo = &"Answer AC-#{&1}: Undo this change"

      assert labels(decision) ==
               ["Send", undo.(1), undo.(2), "Move back · Shape", "Close work item"]

      assert %{"starts" => "Build", "answers" => "none", "comment" => "optional"} =
               act(decision, undo.(2))

      ctx
      |> decide(work_item, decision, undo.(2), %{"comment" => "A test can."})
      |> done!()

      assert %{stage_id: stage_id, stage_state: :running} = work_item = stage(work_item)
      assert stage_id == build()

      assert [%{state: :decided}, %{state: :answered, answer: answer}] =
               WorkItems.explore(ctx.scope, work_item).questions

      assert %{option: "Undo this change", note: "A test can."} = answer

      # What a person answered is no change of Qory's any more to undo.
      decision = decision(ctx, passes!(work_item, fn _run -> :ok end))
      assert undo.(1) in labels(decision)
      refute undo.(2) in labels(decision)
    end

    test "many changes are read with as many queries as two, and the first 20 have an act" do
      read = fn n ->
        %{scope: owner} = sign_up_fixture()
        ids = for at <- 1..n, do: "ac-#{at}"
        row = stage(at_build!(owner, Enum.map(ids, &"Text of #{&1}."), &records!(&1, ids)))
        queries = queries(fn -> send(self(), {:acts, Decision.read(owner, row).acts}) end)
        assert_received {:acts, acts}
        {for(%{id: "change:" <> id} <- acts, do: id), length(queries)}
      end

      {two, few} = read.(2)
      {many, more} = read.(25)
      assert two == ["q1:2", "q2:2"]
      assert many == for(n <- 1..20, do: "q#{n}:2")
      assert more == few
    end

    # What a Send of `answers` alone would do, but for how many answers it counts.
    defp alone(scope, work_item, answers) do
      row = stage(work_item)
      given = %{answers: answers, stored: false}
      attempt = newest_run(work_item).attempt
      {:ok, plan} = Feedback.plan(scope, row, attempt, given, expect_stage: row.stage_id)
      for({at, act, noted} <- plan.starts, do: {at.process_row_id, act, noted}) ++ [plan.possible]
    end

    test "the plan of all changes of a process is that of each, whatever its option", ctx do
      work_item =
        at_build!(ctx.owner, ["One.", "Two.", "Three."], &records!(&1, ~w(ac-1 ac-2 ac-3)))

      undo = &%{"id" => &1, "option" => "Undo this change", "note" => &2}
      all = Enum.map(~w(q1 q2 q3), &undo.(&1, nil))
      [run, :ok] = same = alone(ctx.scope, work_item, all)
      assert {_row, :next_run, false} = run

      for one <- all ++ Enum.map(~w(q1 q2 q3), &undo.(&1, "A test can.")),
          do: assert(alone(ctx.scope, work_item, [one]) == same)

      # The change of another process, which waits: its run, for its question alone.
      row = Repo.reload!(work_item).taken_in_work_item_process_id
      row = Repo.get!(Apiary.WorkItems.WorkItemProcess, row)

      beside =
        copy!(row, process_id: "pr_1s52kpm3y1", stage_state: :waiting_answers, asked: ["q2"])

      assert alone(ctx.scope, work_item, [undo.("q1", nil), undo.("q3", nil)]) == same
      assert [{id, :next_run, false}, :ok] = alone(ctx.scope, work_item, [undo.("q2", nil)])
      assert id == beside.id
    end

    test "the act of a change of no criterion has its question, after the word Answer", ctx do
      work_item =
        at_build!(ctx.owner, ["Cancel."], &records!(&1, ["x-1"], %{"work_item" => true}))

      assert "Answer: Undo this change · What changed for X-1?" in labels(
               decision(ctx, work_item)
             )
    end

    test "a change is told, with no act to undo it, to a person who may not approve the stage",
         ctx do
      work_item = at_build!(ctx.owner, ["Cancel."], &records!(&1, ["ac-1"]))
      decision = decision(ctx, work_item)
      assert %{"id" => "change:" <> _rest = id} = Enum.at(decision["acts"], 1)
      approvers!(ctx.owner, [ctx.owner], build())
      theirs = decision(ctx, work_item)
      assert notices(theirs, "qory_changed") == ["A person checks AC-1 by hand."]
      assert labels(theirs) == ["Close work item"]

      sent = %{"seen" => theirs["seen"], "act" => id}
      ctx |> decide(work_item, decision, "Close work item", sent) |> refused!(409, "changed")
    end

    test "a change that an earlier stage made is told, with no act", ctx do
      criteria_process!(ctx.owner, %{"kind" => "none"})

      work_item =
        ctx.owner
        |> taken_in_fixture()
        |> passes!(fn run ->
          criteria!(run, ["Cancel."])
          records!(run, ["ac-1"])
        end)
        |> passes!(fn _run -> :ok end)

      decision = decision(ctx, work_item)
      assert notices(decision, "qory_changed") == ["A person checks AC-1 by hand."]
      assert labels(decision) == ["Send", "Move back · Shape", "Close work item"]
    end

    test "is no part of the approval of Explore's proposal", ctx do
      work_item =
        ctx.owner
        |> taken_in_fixture()
        |> end_run!(fn run, registered ->
          push_result!(run, registered, understood_result())
          records!(run, ["ac-1"], %{"work_item" => true})
          verdict_passed!(run)
        end)

      decision = decision(ctx, work_item)
      assert "Approve" in on_page(decision)
      refute is_map_key(decision, "notices")
    end
  end

  describe "the findings" do
    setup ctx do
      {:ok, _version} = two_stages!(ctx.owner)
      :ok
    end

    test "of an approval are those left unfixed; Approve is not there while one blocks", ctx do
      process!(ctx.owner, [first_stage(), stage_of(@shape, "Shape", ["shape-a-ticket"])])
      at_shape = shape_gate_fixture(ctx.owner)

      work_item =
        end_run!(at_shape, fn run, registered ->
          finding!({run, registered}, "A name is too long", "non-blocking")
          verdict_passed!(run)
        end)

      before = decision(ctx, work_item)
      assert %{"kind" => "approval"} = before
      assert points(before) == ["A name is too long"]
      assert notices(before, "approval_blocked") == []
      assert "Approve" in on_page(before)

      another_finding!(work_item, "The total is wrong", "blocking")
      ctx |> decide(work_item, before, "Close work item") |> refused!(409, "changed")
      decision = decision(ctx, work_item)
      assert points(decision) == ["A name is too long", "The total is wrong"]
      assert "Send" in labels(decision)
      refute "Approve" in on_page(decision)

      assert notices(decision, "approval_blocked") == [
               "1 blocking finding is open. Shape passes only when none is open."
             ]
    end

    test "of an approval are those of the stages before too, after the stage's", ctx do
      work_item =
        ctx.owner
        |> taken_in_fixture()
        |> end_run!(fn run, registered -> finding!({run, registered}, "The tax is wrong") end)

      accept!(ctx, work_item)
      approve!(ctx, work_item)

      work_item =
        end_run!(stage(work_item), fn run, registered ->
          finding!({run, registered}, "A name is too long", "non-blocking")
          verdict_passed!(run)
        end)

      decision = decision(ctx, work_item)
      assert %{"kind" => "approval"} = decision
      assert points(decision) == ["A name is too long", "The tax is wrong"]
    end

    test "of a stopped stage are all that Accept closes; one more makes it changed", ctx do
      work_item =
        ctx.owner
        |> taken_in_fixture()
        |> end_run!(fn run, registered ->
          finding!({run, registered}, "The tax is wrong")
          finding!({run, registered}, "A name is too long", "non-blocking")
        end)

      before = decision(ctx, work_item)
      assert points(before) == ["The tax is wrong", "A name is too long"]

      another_finding!(work_item, "A comment is out of date", "non-blocking")
      ctx |> decide(work_item, before, "Close work item") |> refused!(409, "changed")
      decision = decision(ctx, work_item)
      accept!(ctx, work_item)

      accepted =
        Repo.all(
          from f in Finding,
            where: f.work_item_id == ^work_item.id and f.state == "accepted",
            order_by: f.number,
            select: f.point
        )

      assert accepted == points(decision)
      # The approval that follows has them too, as the page shows them before Approve.
      assert points(decision(ctx, work_item)) == accepted
    end

    test "of a stage that paused on a fault in Qory wait for its next run", ctx do
      process!(ctx.owner, [stage_of(@shape, "Shape", ["shape-a-ticket"])])

      work_item =
        ctx.owner
        |> taken_in_fixture()
        |> end_run!(
          fn run, registered -> finding!({run, registered}, "The tax is wrong") end,
          %{exit_fault_from: "qory"}
        )

      assert %{escalation: %{paused: true}} = Stages.status(work_item)
      decision = decision(ctx, work_item)
      assert %{"kind" => "stopped"} = decision
      refute is_map_key(decision, "findings")
      assert labels(decision) == ["shape-a-ticket again", "Close work item"]
      assert on_page(decision) == []
      assert %{"comment" => "none"} = act(decision, "shape-a-ticket again")

      ctx |> decide(work_item, decision, "shape-a-ticket again") |> done!()
      assert %{stage_state: :running} = stage(work_item)
      assert %DispatchRun{state: :waiting} = newest_run(work_item)
    end

    test "for which a later stage returned the work item are among them", ctx do
      returns = %{"workflow" => "verify-a-ticket", "return" => %{"stage" => @shape, "limit" => 2}}

      process!(ctx.owner, [
        @shape
        |> stage_of("Shape", ["shape-a-ticket"])
        |> Map.put("gate", %{"kind" => "none"}),
        build() |> stage_of("Build", []) |> Map.put("sequence", [returns])
      ])

      work_item =
        ctx.owner
        |> taken_in_fixture()
        |> end_run!(fn run, _registered -> verdict_passed!(run) end)
        |> end_run!(fn run, registered ->
          finding!({run, registered}, "The export has no PDF")
          finding!({run, registered}, "A line is too long", "non-blocking")
          verdict!(run, %{"verdict" => "changes-requested"})
        end)
        |> end_run!(fn run, registered ->
          finding!({run, registered}, "A name is too long", "non-blocking")
          verdict!(run, %{"verdict" => "escalate", "points" => [again("Which export?")]})
        end)

      assert %{stage_id: @shape, stage_state: :escalated} = work_item
      decision = decision(ctx, work_item)
      assert points(decision) == ["The export has no PDF", "A name is too long"]
      accept!(ctx, work_item)

      assert %{"The export has no PDF" => "accepted", "A line is too long" => "open"} =
               Repo.all(
                 from f in Finding,
                   where: f.work_item_id == ^work_item.id,
                   select: {f.point, f.state}
               )
               |> Map.new()
    end
  end

  describe "a process that stopped beside the stage's gate" do
    setup ctx do
      {work_item, change_request} = at_build_gate!(ctx.owner)
      %{work_item: work_item, change_request: change_request}
    end

    # The run of Resolve conflicts, which the event `key` started, ends with `end_as`.
    defp fails!(ctx, key, end_as) do
      change_event!(ctx.work_item, ctx.change_request, "change.conflicted", %{key: key})
      assert %DispatchRun{list_entry_id: id} = run = newest_run(ctx.work_item)
      assert id == start_id("resolve-conflicts")
      failed = %{state: "failed", exit_state: "failed", outcome_state: "failed"}
      end_run_of_queue!(run, nil, Map.merge(failed, end_as))
      run
    end

    defp clears!(ctx, key) do
      change = %{key: key, state: :cleared}
      change_event!(ctx.work_item, ctx.change_request, "change.conflicted", change)
    end

    for {name, end_as} <- [{"", %{}}, {", paused,", %{exit_fault_from: "qory"}}] do
      test "is the decision#{name} until it runs again; then the gate is", ctx do
        gate = decision(ctx, ctx.work_item)
        assert %{"kind" => "approval"} = gate
        failed = fails!(ctx, "1a2b3c4d5e6f", unquote(Macro.escape(end_as)))
        ctx |> decide(ctx.work_item, gate, "Close work item") |> refused!(409, "changed")

        stopped = decision(ctx, ctx.work_item)
        assert %{"kind" => "stopped"} = stopped
        refute is_map_key(stopped, "findings")
        assert labels(stopped) == ["resolve-conflicts again", "Close work item"]
        assert on_page(stopped) == []

        ctx |> decide(ctx.work_item, stopped, "resolve-conflicts again") |> done!()
        assert %{state: :waiting, list_entry_id: id} = again = newest_run(ctx.work_item)
        assert id == failed.list_entry_id and again.id != failed.id
        assert %{stage_state: :at_gate} = stage(ctx.work_item)
      end
    end

    test "gives another mark each time it stops", ctx do
      fails!(ctx, "1a2b3c4d5e6f", %{})
      first = decision(ctx, ctx.work_item)
      clears!(ctx, "1a2b3c4d5e6f")
      assert %{"kind" => "approval"} = decision(ctx, ctx.work_item)

      fails!(ctx, "2b3c4d5e6f7a", %{})
      second = decision(ctx, ctx.work_item)
      assert labels(second) == labels(first)
      ctx |> decide(ctx.work_item, first, "Close work item") |> refused!(409, "changed")
      ctx |> decide(ctx.work_item, second, "Close work item") |> done!()
    end
  end

  describe "answers" do
    test "each in the words of the questions; a question without one stays open", ctx do
      work_item = asked!(ctx.owner)
      decision = decision(ctx, work_item)

      assert %{"kind" => "answers", "questions" => [%{"id" => "q1"} = question, %{"id" => "q2"}]} =
               decision

      assert %{"question" => "Which basket?", "about" => %{"work_item" => true}, "options" => []} =
               question

      assert %{"answers" => "optional", "comment" => "optional"} = act(decision, "Send")

      answers = [%{"id" => "q1", "option" => nil, "note" => "The basket of a guest."}]
      ctx |> decide(work_item, decision, "Send", %{"answers" => answers}) |> done!()

      assert %{questions: [%{state: :answered, answer: %{note: "The basket of a guest."}}, open]} =
               WorkItems.explore(ctx.scope, stage(work_item))

      assert open.state == :open
      assert %{stage_state: :running} = stage(work_item)
    end

    test "are not on offer for a stop that only an approver resolves", ctx do
      approvers = %{"members" => [ctx.owner.user.id]}

      process!(ctx.owner, [
        @shape
        |> stage_of("Shape", ["shape-a-ticket"])
        |> put_in(["gate", "approvers"], approvers)
      ])

      work_item =
        ctx.owner
        |> taken_in_fixture()
        |> end_run!(fn run, registered ->
          push_output!(run, registered, questions_result(["Which basket?"]))
          verdict!(run, %{"verdict" => "escalate", "points" => [again("No sale page.")]})
        end)

      assert %{stage_state: :waiting_answers} = work_item
      decision = decision(ctx, work_item)
      assert %{"kind" => "answers", "questions" => [_]} = decision
      assert labels(decision) == ["Close work item"]
      name = Apiary.Accounts.User.short_name(ctx.owner.user.email)
      assert notices(decision, "approval_blocked") == ["An approver of Shape decides: #{name}."]

      with_member!(work_item, ctx.owner.user)
      approver = %{ctx | key: login(ctx.owner)}
      decision = decision(approver, work_item)
      refute is_map_key(decision, "notices")
      [%{"id" => id}] = decision["questions"]
      sent = %{"answers" => [%{"id" => id, "option" => nil, "note" => "The small one."}]}
      approver |> decide(work_item, decision, "Send", sent) |> done!()
      assert %{stage_state: :running} = stage(work_item)
    end

    test "with none and no comment, or one that fits no question, are refused", ctx do
      work_item = asked!(ctx.owner)
      decision = decision(ctx, work_item)

      for changes <- [
            %{},
            %{"answers" => []},
            %{"answers" => [%{"id" => "q1", "option" => nil}]},
            %{"answers" => [%{"id" => "q9", "option" => nil, "note" => "A guest's."}]},
            %{"answers" => [%{"id" => "q1", "option" => "Both"}]},
            %{"answers" => List.duplicate(%{"id" => "q1", "option" => nil, "note" => "A"}, 2)},
            %{"comment" => " "},
            %{"comment" => String.duplicate("a", 4001)}
          ] do
        ctx |> decide(work_item, decision, "Send", changes) |> refused!(400, "invalid_request")
      end

      assert %{stage_state: :waiting_answers} = stage(work_item)
    end
  end

  describe "an answer to a question that the decision does not have" do
    test "is refused, whatever the act takes", ctx do
      {work_item, _row} = asked_beside!(ctx.owner, :at_gate)
      %{"questions" => [%{"id" => "q1"}]} = decision = decision(ctx, work_item)

      given =
        &%{"answers" => for(id <- &1, do: %{"id" => id, "option" => nil, "note" => "Both."})}

      assert ["send" | _] = for(%{"id" => id} <- decision["acts"], do: id)

      # `q2` is open too, and the stage's: the page has no form for it at the gate.
      for {act, ids} <- [
            {"send", ["q2"]},
            {"send", ["q1", "q2"]},
            {"send", ["q9"]},
            {"close", ["q2"]}
          ] do
        changes = Map.put(given.(ids), "act", act)

        ctx
        |> decide(work_item, decision, "Close work item", changes)
        |> refused!(400, "invalid_request")
      end

      assert %{stage_id: @shape, stage_state: :at_gate} = stage(work_item)
      assert decision(ctx, work_item)["seen"] == decision["seen"]
    end

    test "is refused for a decision that a run took, which the page lets a person change", ctx do
      work_item = at_build!(ctx.owner, ["Cancel."], &records!(&1, ["ac-1"]))
      decision = decision(ctx, work_item)
      undo = %{"id" => "q1", "option" => "Undo this change", "note" => nil}
      sent = %{"answers" => [undo], "comment" => "Shorter."}
      ctx |> decide(work_item, decision, "Send", sent) |> refused!(400, "invalid_request")
    end
  end

  describe "a stopped stage" do
    test "says why, and runs again with a note", ctx do
      work_item = stopped!(ctx.owner)
      decision = decision(ctx, work_item)
      assert %{"kind" => "stopped", "reason" => reason} = decision
      assert reason =~ "stopped before it finished"
      assert ["Analyze request again", "Close work item"] = labels(decision)
      note = %{"comment" => "Start with the basket."}
      ctx |> decide(work_item, decision, "Analyze request again", note) |> done!()
      assert %{stage_state: :running} = stage(work_item)
      assert [%{note: "Start with the basket."} | _] = Stages.notes(stage(work_item))
    end

    test "Restart, where a move back has the stage itself alone to go to", ctx do
      returns = %{"workflow" => "explore-a-ticket", "return" => %{"stage" => @explore}}
      process!(ctx.owner, [Map.put(first_stage(), "sequence", [returns])])
      work_item = placed!(ctx.owner, @explore, :escalated)
      row = stage(work_item)

      Repo.insert!(%Escalation{
        organisation_id: row.organisation_id,
        workspace_id: row.workspace_id,
        work_item_id: row.id,
        process_version_id: Processes.version_for(row).id,
        stage_id: @explore,
        round: 1,
        cause: :return_limit,
        points: Apiary.Stages.Points.return_limit(2, 2, "Explore"),
        inserted_at: DateTime.utc_now()
      })

      decision = decision(ctx, work_item)
      assert "Restart Explore" in labels(decision)
      ctx |> decide(work_item, decision, "Restart Explore") |> done!()
      assert %{stage_id: @explore, stage_state: :running} = stage(work_item)
      assert %{state: :waiting} = newest_run(work_item)
    end

    test "that waits for inputs says which, and can be closed", ctx do
      type!(ctx.owner)

      build =
        build()
        |> stage_of("Build", ["implement-changes"])
        |> Map.put("inputs", [%{"type" => "spec", "required" => true}])

      process!(ctx.owner, [first_stage(), build])
      work_item = placed!(ctx.owner, build(), :waiting_inputs)
      decision = decision(ctx, work_item)
      assert %{"kind" => "stopped", "reason" => "Build needs the spec"} = decision
      ctx |> decide(work_item, decision, "Close work item") |> done!()
      assert %{state: :closed} = stored(work_item)
    end

    test "Explore's last run without a result says so", ctx do
      work_item = work_item_fixture(ctx.owner)
      for _run <- 1..3, do: explore_run_fixture(work_item, end_cause: :lost, settle: false)
      place = [stage_id: @explore, stage_state: :running, stage_round: 1, stage_entry: 0]
      :ok = place_row!(work_item.id, place)
      decision = decision(ctx, work_item)
      assert ["Close work item"] = labels(decision)
      assert decision["reason"] =~ "ended without a result. That was attempt 3 of 3"
    end

    test "a close: the same request again says that it is closed", ctx do
      work_item = stopped!(ctx.owner)
      decision = decision(ctx, work_item)
      ctx |> decide(work_item, decision, "Close work item") |> done!()
      assert %{state: :closed} = stored(work_item)
      ctx |> decide(work_item, decision, "Close work item") |> refused!(409, "work_item_closed")
    end
  end

  describe "a close" do
    for {name, make} <- [
          {"Explore's proposal", :explore_gate_fixture},
          {"a later gate", :shape_gate_fixture},
          {"questions", :asked!},
          {"the pick of its start", :start_picked!}
        ] do
      test "of a work item at #{name} is the last act, and done once", ctx do
        work_item = unquote(make)(ctx.owner)
        decision = decision(ctx, work_item)
        assert List.last(labels(decision)) == "Close work item"
        assert %{"answers" => "none", "comment" => "none"} = act(decision, "Close work item")
        ctx |> decide(work_item, decision, "Close work item") |> done!()
        assert %{state: :closed} = stored(work_item)
        again = decide(ctx, work_item, decision, "Close work item")
        refused!(again, 409, "work_item_closed")
      end

      test "of a work item at #{name} is not there without its right", ctx do
        work_item = unquote(make)(ctx.owner)
        decision = decision(ctx, work_item)
        :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.NoClose)
        refute "Close work item" in labels(decision(ctx, work_item))
        ctx |> decide(work_item, decision, "Close work item") |> refused!(409, "changed")
        assert %{state: :exploring} = stored(work_item)
      end
    end
  end

  describe "a stage that waits for a workflow" do
    setup ctx do
      previous = WorkflowFake.install()
      on_exit(fn -> WorkflowFake.uninstall(previous) end)
      process!(ctx.owner, [first_stage(), stage_of(build(), "Build", ["implement-changes"])])
      %{work_item: placed!(ctx.owner, build(), :waiting_workflow)}
    end

    test "checks the harness again, which starts the stage once it lists it", ctx do
      %{owner: %{workspace: workspace}, work_item: work_item} = ctx
      WorkflowFake.check_result(workspace, {:ok, ["review"]})
      decision = decision(ctx, work_item)
      check = "Check the harness again"
      ctx |> decide(work_item, decision, check) |> done!()
      assert %{stage_state: :waiting_workflow, state: :exploring} = stage(work_item)

      # What the harness lists is stored, as the page's check stores it.
      decision = decision(ctx, work_item)
      assert %{"kind" => "stopped", "reason" => reason} = decision
      assert reason =~ "implement-changes"

      WorkflowFake.check_result(workspace, {:error, :unreachable})
      ctx |> decide(work_item, decision, check) |> refused!(503, "unavailable")

      WorkflowFake.check_result(workspace, {:ok, ["implement-changes"]})
      made = queries(fn -> ctx |> decide(work_item, decision, check) |> done!() end)
      # The check stores what the harness lists in the workspace's row, locked first.
      assert [held | _] = places(made, ~s(FROM "work_items"), "FOR UPDATE")
      assert [first] = places(made, ~s(FROM "workspaces"), "FOR NO KEY UPDATE")
      assert first < held
      assert %{stage_state: :running} = stage(work_item)
      assert %{workflow: "implement-changes", state: :waiting} = newest_run(work_item)
      ctx |> decide(work_item, decision, check) |> refused!(409, "changed")
    end

    test "can be closed, with no lock of the workspace", ctx do
      decision = decision(ctx, ctx.work_item)

      made =
        queries(fn -> ctx |> decide(ctx.work_item, decision, "Close work item") |> done!() end)

      assert places(made, ~s(FROM "workspaces"), "FOR NO KEY UPDATE") == []
      assert %{state: :closed} = stored(ctx.work_item)
    end

    test "has no check for a person who may not decide, who reads no harness", ctx do
      decision = decision(ctx, ctx.work_item)
      approvers!(ctx.owner, [ctx.owner], build())
      refute "Check the harness again" in labels(decision(ctx, ctx.work_item))
      test = self()

      WorkflowFake.check_result(ctx.owner.workspace, fn ->
        send(test, :read)
        {:ok, []}
      end)

      ctx
      |> decide(ctx.work_item, decision, "Check the harness again")
      |> refused!(409, "changed")

      refute_received :read
    end
  end

  describe "comments from outside" do
    test "each has its act, told apart by its place", ctx do
      starts_fixture(ctx.owner.workspace, [
        %{"id" => "triage", "workflow" => "triage-review", "when" => %{"feedback" => "new"}}
      ])

      work_item = shape_gate_fixture(ctx.owner)
      change_request = change_request_fixture(work_item)
      comment!(work_item, change_request, "c1")
      decision = decision(ctx, work_item)

      assert [
               %{
                 "author_name" => "Riley Example",
                 "text" => "Show the order total, c1.",
                 "url" => "https://example.com/pull/7#comment-c1"
               }
             ] = decision["waiting_comments"]

      assert "Run Shape again" in labels(decision)

      second = comment!(work_item, change_request, "c2")
      ctx |> decide(work_item, decision, "Close work item") |> refused!(409, "changed")
      decision = decision(ctx, work_item)
      assert [_, %{"text" => "Show the order total, c2."}] = decision["waiting_comments"]
      assert "1. Run Shape again" in labels(decision)

      ctx |> decide(work_item, decision, "2. Run Shape again") |> done!()
      assert %{acted_by_id: by} = stored(second)
      assert by == ctx.scope.user.id
    end

    test "on one change request are read with as many queries as one", ctx do
      {work_item, row} = linked!(ctx.owner)
      on_change = fn key -> comment!(%{work_item | id: nil}, %{row | workspace_id: nil}, key) end
      row_of = &Stages.at_row(Repo.get!(WorkItem, &1.id))
      on_change.("c1")
      one = queries(fn -> assert %{} = Decision.read(ctx.scope, row_of.(work_item)) end)
      for n <- 2..6, do: on_change.("c#{n}")

      many =
        queries(fn ->
          assert %{waiting_comments: comments} = Decision.read(ctx.scope, row_of.(work_item))
          assert length(comments) == 6
        end)

      assert length(many) == length(one)
    end
  end

  describe "the mark" do
    test "stands for the state the person was shown: the second of two is changed", ctx do
      work_item = shape_gate_fixture(ctx.owner)
      decision = decision(ctx, work_item)
      assert decision(ctx, work_item)["seen"] == decision["seen"]
      ctx |> decide(work_item, decision, "Move back · Explore") |> done!()
      ctx |> decide(work_item, decision, "Move back · Explore") |> refused!(409, "changed")
      ctx |> decide(work_item, decision, "Close work item") |> refused!(409, "changed")
    end

    test "stays when the work item's row is written with nothing of the decision", ctx do
      work_item = shape_gate_fixture(ctx.owner)
      before = decision(ctx, work_item)

      {1, _rows} =
        Repo.update_all(from(w in WorkItem, where: w.id == ^work_item.id),
          set: [updated_at: DateTime.add(DateTime.utc_now(), 60)]
        )

      assert decision(ctx, work_item)["seen"] == before["seen"]
    end

    test "is another for another person, and for another work item", ctx do
      work_item = shape_gate_fixture(ctx.owner)
      mark = &Decision.read(&1, stage(&2)).seen
      seen = mark.(ctx.owner, work_item)
      assert mark.(ctx.owner, work_item) == seen
      %{scope: other} = member_fixture(ctx.owner)
      assert mark.(ctx.scope, work_item) != mark.(other, work_item)
      assert mark.(ctx.owner, shape_gate_fixture(ctx.owner)) != seen
    end

    test "is another after a new round of the same stage", ctx do
      work_item = explore_gate_fixture(ctx.owner)
      decision = decision(ctx, work_item)
      ctx |> decide(work_item, decision, "Send", %{"comment" => "Shorter."}) |> done!()
      end_run!(stage(work_item), understood_result())
      assert %{stage_id: @explore, stage_state: :at_gate} = stage(work_item)
      ctx |> decide(work_item, decision, "Close work item") |> refused!(409, "changed")
      assert decision(ctx, work_item)["seen"] != decision["seen"]
    end

    test "is another after a new version of an output", ctx do
      type!(ctx.owner)
      work_item = shape_gate_fixture(ctx.owner)
      stage_version!(work_item, "spec", [markdown("One price.")])
      end_runs!(work_item)
      decision = decision(ctx, work_item)
      stage_version!(work_item, "spec", [markdown("Two prices.")])
      end_runs!(work_item)
      ctx |> decide(work_item, decision, "Close work item") |> refused!(409, "changed")
    end

    test "an act that is not on offer, or whose right the person lost, is changed", ctx do
      work_item = shape_gate_fixture(ctx.owner)
      decision = decision(ctx, work_item)
      other = %{"act" => "accept"}
      ctx |> decide(work_item, decision, "Close work item", other) |> refused!(409, "changed")
      approvers!(ctx.owner, [ctx.owner])
      ctx |> decide(work_item, decision, "Close work item") |> refused!(409, "changed")
      assert %{stage_id: @shape, stage_state: :at_gate} = stage(work_item)
    end
  end

  describe "a refusal" do
    test "without the work item: nobody has it, another member does, no such work item", ctx do
      work_item = shape_gate_fixture(ctx.owner)
      decision = decision(ctx, work_item)

      body = %{"version" => 1, "time" => body_time()}
      member_post(ctx, "/v1/work-items/#{work_item.public_id}/hand-back", body)
      ctx |> decide(work_item, decision, "Close work item") |> refused!(409, "not_taken")

      with_member!(work_item, ctx.owner.user)
      name = Apiary.Accounts.User.short_name(ctx.owner.user.email)

      assert %{"error" => "work_item_taken", "member" => ^name, "since" => _since} =
               ctx |> decide(work_item, decision, "Close work item") |> signed!(409)

      gone = %{work_item | public_id: "wi_0000000000000000"}
      ctx |> decide(gone, decision, "Close work item") |> refused!(404, "not_found")
      assert %{stage_id: @shape, stage_state: :at_gate} = stage(work_item)
    end

    test "of an act that was on offer, in the same state, is no change", ctx do
      work_item = shape_gate_fixture(ctx.owner)
      %{seen: seen, acts: [%{id: id} | _]} = Decision.read(ctx.scope, stage(work_item))
      asked = %{seen: seen, act: id, answers: [], comment: nil}
      refuses = fn _before, _act -> {:error, {:refused, {:not_approver, "Riley Example"}}} end
      decide = &Decision.decide(ctx.scope, stage(work_item), refuses, &1)

      log = capture_log(fn -> assert decide.(asked) == {:error, :unavailable} end)
      assert log =~ "was on offer was refused: :not_approver"
      refute log =~ "Riley"

      log = capture_log(fn -> assert decide.(%{asked | seen: "1.x"}) == {:error, :changed} end)
      refute log =~ "refused"
    end

    test "of a body that is not one", ctx do
      work_item = shape_gate_fixture(ctx.owner)
      decision = decision(ctx, work_item)

      for changes <- [
            %{"version" => 2},
            %{"seen" => nil},
            %{"seen" => String.duplicate("a", 129)},
            %{"act" => "approve\n"},
            %{"act" => nil},
            %{"runtime" => "Claude Code"},
            %{"runtime" => nil},
            %{"answers" => "q1"}
          ] do
        ctx
        |> decide(work_item, decision, "Close work item", changes)
        |> refused!(400, "invalid_request")
      end

      # A member that the contract does not define is ignored.
      ctx |> decide(work_item, decision, "Close work item", %{"later" => true}) |> done!()
    end
  end

  test "what the person wrote in the browser and did not send stays there", ctx do
    work_item = explore_gate_fixture(ctx.owner)
    row = stage(work_item)
    {:ok, _draft} = Feedback.add(ctx.scope, row, %{text: "Not yet."}, expect_stage: @explore)
    decision = decision(ctx, work_item)

    assert [%{"kind" => "unread_comments", "text" => "Approve leaves 1 comment unread."}] =
             decision["notices"]

    ctx |> decide(work_item, decision, "Send", %{"comment" => "Shorter."}) |> done!()

    assert [%{text: "Not yet."}] = Feedback.list(ctx.scope, row)

    assert [%{text: "Shorter."}] =
             WorkItems.explore(ctx.scope, stage(work_item)).review_comments
  end

  describe "the files" do
    test "are those of the work item alone, for who may read it", ctx do
      work_item = explore_gate_fixture(ctx.owner)
      other = explore_gate_fixture(ctx.owner)

      [%{"version_id" => id, "files" => [%{"filename" => name}]}] =
        decision(ctx, work_item)["outputs"]

      conn = file(ctx, work_item, id, name)
      assert response(conn, 200) =~ "basket"
      assert signed_answer?(conn)
      assert ["attachment" <> _] = get_resp_header(conn, "content-disposition")

      ctx |> file(other, id, name) |> refused!(404, "not_found")
      ctx |> file(work_item, id, "other.md") |> refused!(404, "not_found")

      %{scope: outsider} = sign_up_fixture()
      %{ctx | key: login(outsider)} |> file(work_item, id, name) |> refused!(404, "not_found")
    end

    test "one whose read fails is unavailable", ctx do
      work_item = explore_gate_fixture(ctx.owner)

      [%{"version_id" => id, "files" => [%{"filename" => name}]}] =
        decision(ctx, work_item)["outputs"]

      store = Apiary.Artifacts.Store
      previous = Application.get_env(:apiary, store, [])
      on_exit(fn -> Application.put_env(:apiary, store, previous) end)
      # A store that raises.
      Application.put_env(:apiary, store, adapter: __MODULE__.NoStore)

      log =
        capture_log(fn ->
          ctx |> file(work_item, id, name) |> refused!(503, "unavailable")
        end)

      assert log =~ "a member's read of a file failed"
    end
  end

  describe "without the feature workflow_model" do
    @tag :feature_sets
    test "both calls are unknown", ctx do
      work_item = shape_gate_fixture(ctx.owner)
      decision = decision(ctx, work_item)

      previous = Application.get_env(:apiary, :features)
      on_exit(fn -> Application.put_env(:apiary, :features, previous) end)
      Application.put_env(:apiary, :features, Apiary.Features.enabled() -- [:workflow_model])

      unknown = member_post(ctx, "/v1/nothing", %{})
      assert unknown.status == 404

      for conn <- [
            decide(ctx, work_item, decision, "Close work item"),
            file(ctx, work_item, "av_0000000000000000", "a.md")
          ] do
        assert {conn.status, conn.resp_body} == {404, unknown.resp_body}
      end
    end
  end

  describe "Activity" do
    test "names the program of each entry, one that is unknown by what it calls itself", ctx do
      work_item = explore_gate_fixture(ctx.owner)
      decision = decision(ctx, work_item)
      before = length(entries(work_item))
      program = %{"runtime" => "other-tool"}
      ctx |> decide(work_item, decision, "Close work item", program) |> done!()
      assert [_ | _] = made = Enum.drop(entries(work_item), before)
      for entry <- made, do: assert(entry.details["program"] == "other-tool")
      assert activity(ctx, work_item) =~ "in other-tool"
    end

    test "a decision on the page has no program", ctx do
      work_item = explore_gate_fixture(ctx.owner)
      {:ok, _work_item} = WorkItems.confirm(ctx.owner, stage(work_item), 1)
      for entry <- entries(work_item), do: refute(is_map_key(entry.details || %{}, "program"))
    end
  end

  # The stages `ids` write the output `name`.
  defp type!(scope, name \\ "spec", ids \\ [@shape], required \\ false) do
    {:ok, _type} =
      Artifacts.create_type(scope, scope.workspace, %{"name" => name, "base_view" => "document"})

    output = %{"type" => name, "required" => required}

    document =
      for id <- ids, reduce: Processes.current(scope.workspace).document do
        document ->
          update_stage(document, id, &Map.update!(&1, "outputs", fn o -> o ++ [output] end))
      end

    {:ok, _version} = Processes.save(scope, scope.workspace, document)
  end

  defp markdown(text),
    do: %{filename: "spec.md", content_type: "text/markdown", binary: text}

  defp file(ctx, work_item, version_id, filename) do
    {key, seed} = ctx.key
    path = "/v1/work-items/#{work_item.public_id}/artifacts/#{version_id}/files/#{filename}"
    signed_get(build_conn(), key.key_id, seed, path)
  end

  defp entries(work_item) do
    Repo.all(
      from e in Entry,
        where: e.subject_id == ^work_item.id,
        order_by: [asc: e.inserted_at, asc: e.id]
    )
  end

  # The Who cell of the newest entry about `work_item`.
  defp activity(ctx, work_item) do
    %Scope{user: user, organisation: organisation} = ctx.owner
    {:ok, view, _html} = live(log_in_user(build_conn(), user), "/#{organisation.slug}/audit-log")
    render_async(view)
    entry = List.last(entries(work_item))

    view
    |> element("#entry-#{entry.id}-actor")
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.text()
    |> String.split()
    |> Enum.join(" ")
  end
end
