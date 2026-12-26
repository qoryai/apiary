defmodule Apiary.Artifacts.ChangeOutcomeTest do
  # The outcome of a change request's verification (`Apiary.Artifacts.ChangeOutcome`):
  # which verification it comes from, and each member. The process has the stages Explore,
  # Check, which verifies in each target and returns to Explore, and Ship.
  # Not async: the store's root is the application's setting.
  use Apiary.DataCase, async: false

  import Apiary.OrganisationsFixtures
  import Apiary.StagesFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.{Artifacts, Processes, Stages, WorkItems}
  alias Apiary.Adapters.ChangeRequest
  alias Apiary.Artifacts.ChangeOutcome
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Runs.Run
  alias Apiary.WorkItems.{WorkItem, WorkItemTarget}

  @moduletag :tmp_dir
  @moduletag needs: [:workflow_model, :factory]

  @explore "st_r79kph11eg"
  @check "st_m1mqbeywdg"
  @ship "st_k9kpv17xmy"

  @person_gate %{"kind" => "person", "approvers" => "members"}

  @commit String.duplicate("a1", 20)
  @png <<0x89, "PNG", 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13, "IHDR">>
  @mp4 <<0, 0, 0, 24, "ftypisom", 0, 0, 2, 0, "isomiso2">>

  @card "The checkout takes a gift card code."
  @left "The basket shows what the gift card leaves to pay."

  setup %{tmp_dir: tmp_dir} = ctx do
    previous = Application.get_env(:apiary, :artifacts_dir)
    Application.put_env(:apiary, :artifacts_dir, Path.join(tmp_dir, "store"))
    on_exit(fn -> Application.put_env(:apiary, :artifacts_dir, previous) end)

    %{scope: scope} = sign_up_fixture()
    {:ok, _version} = Processes.save(scope, scope.workspace, document(ctx[:gate] || @person_gate))
    work_item = explore_gate_fixture(scope)

    targets =
      for path <- ctx[:targets] || ["acme/shop-web"],
          do: destination_fixture(scope, %{path: path})

    {:ok, _work_item} =
      WorkItemTarget.set(Repo.get!(WorkItem, work_item.id), for(t <- targets, do: {t, "Pay."}))

    {:ok, work_item} = Stages.approve(scope, work_item, nil, expect_stage: @explore)
    %{scope: scope, work_item: work_item, targets: targets, target: hd(targets)}
  end

  # `gate` is Check's.
  defp document(gate) do
    stage = fn id, name, sequence, outputs, gate ->
      %{
        "id" => id,
        "name" => name,
        "inputs" => [],
        "sequence" => sequence,
        "outputs" =>
          for({type, required} <- outputs, do: %{"type" => type, "required" => required}),
        "gate" => gate
      }
    end

    %{
      "schema" => "qory.process/v1",
      "machine" => "default",
      "stages" => [
        stage.(
          @explore,
          "Explore",
          [%{"workflow" => "explore-a-ticket"}],
          [{"proposal", true}],
          @person_gate
        ),
        stage.(
          @check,
          "Check",
          [
            %{
              "workflow" => "verify-a-ticket",
              "return" => %{"stage" => @explore, "limit" => 2}
            }
          ],
          [{"verification", true}],
          gate
        ),
        stage.(@ship, "Ship", [], [], @person_gate)
      ]
    }
  end

  defp reload(work_item), do: Stages.at_row(Repo.get!(WorkItem, work_item.id))

  defp outcome(ctx, target \\ nil),
    do: ChangeOutcome.current(reload(ctx.work_item), target || ctx.target)

  # The newest run of Check in `target`.
  defp check_run(ctx, target) do
    Repo.one!(
      from r in DispatchRun,
        where: r.work_item_id == ^ctx.work_item.id and r.target_id == ^target.id,
        where: r.stage_id == @check,
        order_by: [desc: r.attempt],
        limit: 1
    )
  end

  defp push!(run, type, name, files) do
    {:ok, version} =
      Artifacts.push(
        {:run, run},
        reload(%{id: run.work_item_id}),
        type,
        for(
          {filename, binary} <- files,
          do: %{filename: filename, content_type: "application/octet-stream", binary: binary}
        ),
        name: name,
        stage_id: run.stage_id
      )

    version
  end

  defp criteria!(run, document \\ criteria_document()),
    do:
      push!(run, "acceptance-criteria", "main", [
        {"acceptance-criteria.json", Jason.encode!(document)}
      ])

  defp verification!(run, overrides \\ %{}) do
    document = overrides |> verification_document() |> Jason.encode!()
    push!(run, "verification", "main", [{"verification.json", document}])
  end

  defp verdict!(run, verdict) do
    {:ok, _version} =
      Stages.Artifacts.push_json(
        {:run, run},
        reload(%{id: run.work_item_id}),
        "verdict",
        verdict,
        stage_id: run.stage_id
      )
  end

  # The end of Check's run in `target`, which makes what `push` pushes and passes, else has
  # `verdict`.
  defp checked!(ctx, target, push, verdict \\ %{"verdict" => "passed"}) do
    end_run_of_queue!(check_run(ctx, target), fn run, _registered ->
      push.(run)
      verdict!(run, verdict)
    end)
  end

  defp approve!(ctx) do
    {:ok, work_item} = Stages.approve(ctx.scope, reload(ctx.work_item), nil, expect_stage: @check)
    work_item
  end

  # Check's run in the target pushes the criteria and a verification of `overrides`, and a
  # member approves the gate. The verification's version.
  defp approved!(ctx, overrides \\ %{}, criteria \\ criteria_document()) do
    checked!(ctx, ctx.target, fn run ->
      criteria!(run, criteria)
      send(self(), {:verification, verification!(run, overrides)})
    end)

    approve!(ctx)
    assert_received {:verification, version}
    version
  end

  # The address of the criterion on Check's tab, for a work item with one target.
  defp page(%{scope: scope} = ctx, criterion) do
    "#{Apiary.Setup.public_url()}/#{scope.organisation.slug}/#{scope.workspace.slug}/work/" <>
      "#{reload(ctx.work_item).number}/stages/#{@check}?criterion=#{criterion}"
  end

  # The outcome fits the contract's entry.
  defp valid!(outcome) do
    entry = %{
      "kind" => "change_request",
      "change_request_id" => "av_7k2m9q4v1x8z3c5d",
      "change_kind" => "pull-request",
      "target" => %{"collection" => "R_1"},
      "title" => "Take a gift card",
      "text" => "",
      "handed_over" => false,
      "verification" => outcome,
      "data" => %{}
    }

    assert ChangeRequest.validate(entry) == :ok
    outcome
  end

  test "has the checked version, the work item's address, and each criterion met or not met",
       ctx do
    approved!(ctx)

    assert valid!(outcome(ctx)) == %{
             "version" => @commit,
             "url" => WorkItems.stable_url(reload(ctx.work_item)),
             "criteria" => [
               %{"text" => @card, "state" => "met", "proof" => []},
               %{"text" => @left, "state" => "not_met", "proof" => []}
             ],
             "look_at" => []
           }
  end

  test "has each criterion in the matrix's order, from the criteria that the verification names",
       ctx do
    later =
      criteria_document(%{
        "criteria" => [
          %{"id" => "ac-1", "text" => "A later text.", "check" => "Tests"},
          %{"id" => "ac-3", "text" => "Another later text.", "check" => "Tests"}
        ]
      })

    row = &%{"criterion" => &1, "state" => "met", "evidence" => "Seen."}

    checked!(ctx, ctx.target, fn run ->
      criteria!(run)
      criteria!(run, later)
      # ac-2 is removed.
      verification!(run, %{"matrix" => Enum.map(~w(ac-3 ac-2 ac-1), row)})
    end)

    approve!(ctx)
    assert for(c <- outcome(ctx)["criteria"], do: c["text"]) == [@left, @card]
  end

  @person %{
    "matrix" => [
      %{"criterion" => "ac-1", "state" => "person", "evidence" => "Read the texts."},
      %{"criterion" => "ac-3", "state" => "not_met", "evidence" => "The total stays."}
    ]
  }

  test "has a criterion for a person met once a member approved", ctx do
    approved!(ctx, @person)
    assert for(c <- outcome(ctx)["criteria"], do: c["state"]) == ~w(met not_met)
  end

  @tag gate: %{"kind" => "none"}
  test "has a criterion for a person not met where the gate passed with no member", ctx do
    checked!(ctx, ctx.target, fn run ->
      criteria!(run)
      verification!(run, @person)
    end)

    assert reload(ctx.work_item).stage_id == @ship
    assert for(c <- outcome(ctx)["criteria"], do: c["state"]) == ~w(not_met not_met)
  end

  for {gate, name} <- [{"person", "and approved the gate"}, {"none", "of a gate with no person"}] do
    @tag gate: if(gate == "none", do: %{"kind" => "none"}, else: @person_gate)
    test "keeps a criterion not met where a member accepted the escalation #{name}", ctx do
      checked!(
        ctx,
        ctx.target,
        fn run ->
          criteria!(run)
          verification!(run, @person)
        end,
        %{
          "verdict" => "escalate",
          "points" => [%{"text" => "The total stays.", "action" => "run_again"}]
        }
      )

      assert reload(ctx.work_item).stage_state == :escalated
      assert outcome(ctx) == nil

      {:ok, _work_item} =
        Stages.resolve_escalation(ctx.scope, reload(ctx.work_item), :accept, nil,
          expect_stage: @check
        )

      if unquote(gate) == "person" do
        assert outcome(ctx) == nil
        approve!(ctx)
      end

      assert reload(ctx.work_item).stage_id == @ship
      assert for(c <- outcome(ctx)["criteria"], do: c["state"]) == ~w(met not_met)
    end
  end

  describe "the proof" do
    # The outcome after Check's run pushed the film with its captions, two pictures, and a
    # verification of `matrix`, and a member approved.
    defp proved(ctx, matrix) do
      checked!(ctx, ctx.target, fn run ->
        criteria!(run)

        push!(run, "demo-video", "scenario-1", [
          {"scenario-1.mp4", @mp4},
          {"scenario-1.vtt", "WEBVTT\n\n00:00:00.000 --> 00:00:01.000\nOpen\n"}
        ])

        push!(run, "screenshot", "scenario-1", [{"step-1.png", @png}, {"step-2.png", @png}])
        verification!(run, %{"matrix" => matrix})
      end)

      approve!(ctx)
      outcome(ctx)
    end

    defp row(criterion, files, evidence \\ nil) do
      proof = for {type, file} <- files, do: %{"type" => type, "file" => file}

      %{"criterion" => criterion, "state" => "met"}
      |> Map.merge(if proof == [], do: %{}, else: %{"proof" => proof})
      |> Map.merge(if evidence, do: %{"evidence" => evidence}, else: %{})
    end

    @film {"demo-video", "scenario-1.mp4"}
    @captions {"demo-video", "scenario-1.vtt"}
    @picture {"screenshot", "step-1.png"}

    for {name, files, kind} <- [
          {"a film with pictures", [@captions, @picture, @film], "film"},
          {"pictures", [@captions, @picture, {"screenshot", "step-2.png"}], "picture"},
          {"another file", [@captions], "record"}
        ] do
      test "is one link to the criterion on the stage's page, of the kind #{kind}, for #{name}",
           ctx do
        outcome =
          proved(ctx, [row("ac-1", unquote(files)), row("ac-3", unquote(files), "Seen.")])

        assert for(c <- valid!(outcome)["criteria"], do: c["proof"]) == [
                 [%{"url" => page(ctx, "ac-1"), "kind" => unquote(kind)}],
                 [%{"url" => page(ctx, "ac-3"), "kind" => unquote(kind)}]
               ]
      end
    end

    test "is empty for an evidence line alone, also where no version has the named file", ctx do
      outcome =
        proved(ctx, [
          row("ac-1", [], "Compared on nine pages."),
          row("ac-3", [{"screenshot", "gone.png"}], "Seen.")
        ])

      assert for(c <- valid!(outcome)["criteria"], do: c["proof"]) == [
               [],
               []
             ]
    end

    test "is empty with no evidence line where no version has the named file", ctx do
      outcome = proved(ctx, [row("ac-1", [@picture]), row("ac-3", [{"screenshot", "gone.png"}])])

      assert for(c <- valid!(outcome)["criteria"], do: c["proof"]) == [
               [%{"url" => page(ctx, "ac-1"), "kind" => "picture"}],
               []
             ]
    end
  end

  @tag targets: ["acme/shop-web", "acme/shop-api"]
  test "is the target's, with its proof, where one approval covers two targets", ctx do
    [web, api] = ctx.targets
    commits = %{web.id => String.duplicate("b2", 20), api.id => String.duplicate("c3", 20)}

    # Both runs name two moments of a film and a picture: the web's made the film, the API's
    # the picture.
    proof = [
      %{"type" => "demo-video", "file" => "scenario-1.mp4", "at" => 4.5},
      %{"type" => "demo-video", "file" => "scenario-1.mp4", "at" => 9},
      %{"type" => "screenshot", "file" => "step-1.png"}
    ]

    for {target, state, type, file} <- [
          {web, "met", "demo-video", {"scenario-1.mp4", @mp4}},
          {api, "not_met", "screenshot", {"step-1.png", @png}}
        ] do
      checked!(ctx, target, fn run ->
        criteria!(run)
        push!(run, type, "scenario-1", [file])

        verification!(run, %{
          "target_version" => commits[target.id],
          "matrix" => [%{"criterion" => "ac-1", "state" => state, "proof" => proof}]
        })
      end)
    end

    approve!(ctx)

    for {%{id: id} = target, state, kind} <- [{web, "met", "film"}, {api, "not_met", "picture"}] do
      outcome = outcome(ctx, target)
      assert outcome["version"] == commits[id]
      # The address names the target, as the page has a list for each.
      url = "#{page(ctx, "ac-1")}&target=#{target.public_id}"

      assert [%{"state" => ^state, "proof" => [%{"kind" => ^kind, "url" => ^url}]}] =
               valid!(outcome)["criteria"]
    end

    # A target of the workspace that the work item does not run in.
    assert outcome(ctx, destination_fixture(ctx.scope)) == nil
  end

  test "is of the newest approved verification: a newer one that nobody approved changes nothing",
       ctx do
    approved!(ctx)
    before = outcome(ctx)

    run = live_stage_run!(reload(ctx.work_item), @check)
    assert run.target_id == ctx.target.id
    verification!(run, %{"target_version" => String.duplicate("d4", 20)})

    assert outcome(ctx) == before
  end

  test "is of the approved verification after a newer one of a run that a member cancelled",
       ctx do
    approved = approved!(ctx)
    before = outcome(ctx)

    run = live_stage_run!(reload(ctx.work_item), @check)
    cancelled = verification!(run, %{"target_version" => String.duplicate("d4", 20)})

    {1, _rows} =
      Repo.update_all(from(r in Run, where: r.dispatch_run_id == ^run.id),
        set: [cancel_requested_at: DateTime.utc_now()]
      )

    work_item = reload(ctx.work_item)
    artifacts = Artifacts.list(work_item)
    assert [version] = ChangeOutcome.to_approve(artifacts, @check, work_item.take_in)
    assert version.public_id == approved.public_id
    assert cancelled.number > approved.number
    assert outcome(ctx) == before
  end

  test "is of the second verification where one run stored two", ctx do
    checked!(ctx, ctx.target, fn run ->
      criteria!(run)
      verification!(run)
      verification!(run, %{"look_at" => ["Read the text of the mail."]})
    end)

    # The gate is ready: the first version asks for nothing.
    work_item = reload(ctx.work_item)
    assert %WorkItem{stage_id: @check, stage_state: :at_gate} = work_item
    assert outcome(ctx) == nil

    approve!(ctx)
    assert valid!(outcome(ctx))["look_at"] == ["Read the text of the mail."]
  end

  test "is of the second verification after a round that asked for changes stored two", ctx do
    checked!(
      ctx,
      ctx.target,
      fn run ->
        criteria!(run)
        verification!(run, %{"target_version" => String.duplicate("d4", 20)})
        verification!(run, %{"target_version" => String.duplicate("e5", 20)})
      end,
      %{
        "verdict" => "changes-requested",
        "points" => [%{"text" => "The total stays.", "action" => "run_again"}]
      }
    )

    assert %WorkItem{stage_id: @explore, stage_state: :running} =
             work_item = reload(ctx.work_item)

    # The run after the return reads the second version.
    assert [2] =
             for(
               %{type: "verification", version: %{number: n}} <- Stages.inputs(work_item),
               do: n
             )

    end_run!(work_item, understood_result())
    {:ok, _work_item} = Stages.approve(ctx.scope, reload(work_item), nil, expect_stage: @explore)

    checked!(ctx, ctx.target, fn run ->
      verification!(run, %{"target_version" => String.duplicate("f6", 20)})
      verification!(run)
    end)

    assert outcome(ctx) == nil
    approve!(ctx)
    assert outcome(ctx)["version"] == @commit
  end

  describe "look_at" do
    test "has the sensitive areas on one line, then the verification's lines, at most five",
         ctx do
      areas = [
        %{"area" => "sign-in and permissions", "files" => ["lib/auth.ex"]},
        %{"area" => "dependencies", "files" => ["mix.exs"]}
      ]

      version = approved!(ctx, %{"sensitive_areas" => areas})
      line = "Sensitive areas: sign-in and permissions, dependencies"
      assert valid!(outcome(ctx))["look_at"] == [line]

      lines = for n <- 1..6, do: "Read the text #{n}."

      stored_document!(
        version,
        Jason.encode!(
          verification_document(%{"sensitive_areas" => areas, "look_at" => ["", 7 | lines]})
        )
      )

      assert valid!(outcome(ctx))["look_at"] == [line | Enum.take(lines, 5)]
    end

    test "has the verification's lines alone where no area is sensitive, and none of another shape",
         ctx do
      version = approved!(ctx)

      for {look_at, expected} <- [{["Read the prices."], ["Read the prices."]}, {"Read.", []}] do
        stored_document!(version, Jason.encode!(verification_document(%{"look_at" => look_at})))
        assert outcome(ctx)["look_at"] == expected
      end
    end
  end

  describe "to_approve/3" do
    # The lines of the versions that an approval would cover, as the gate card shows them.
    defp to_approve(ctx) do
      work_item = reload(ctx.work_item)

      for version <-
            ChangeOutcome.to_approve(Artifacts.list(work_item), @check, work_item.take_in),
          line <- version |> Stages.Artifacts.read_json() |> ChangeOutcome.look_at(),
          do: line
    end

    @tag targets: ["acme/shop-web", "acme/shop-api"]
    test "has before the approval the lines that each target's outcome has after it", ctx do
      assert to_approve(ctx) == []

      for {target, area} <- Enum.zip(ctx.targets, ["sign-in", "payments"]) do
        checked!(ctx, target, fn run ->
          criteria!(run)
          verification!(run, %{"sensitive_areas" => [%{"area" => "old", "files" => ["a.ex"]}]})
          verification!(run, %{"sensitive_areas" => [%{"area" => area, "files" => ["a.ex"]}]})
        end)
      end

      lines = to_approve(ctx)
      assert Enum.sort(lines) == ["Sensitive areas: payments", "Sensitive areas: sign-in"]

      approve!(ctx)

      assert Enum.sort(Enum.flat_map(ctx.targets, &outcome(ctx, &1)["look_at"])) ==
               Enum.sort(lines)
    end
  end

  describe "there is no outcome" do
    test "before an approval, and after a move back that ends it", ctx do
      checked!(ctx, ctx.target, fn run ->
        criteria!(run)
        verification!(run)
      end)

      assert outcome(ctx) == nil
      work_item = approve!(ctx)
      assert %{} = outcome(ctx)

      {:ok, _work_item} =
        Stages.move(ctx.scope, reload(work_item), @explore, nil, expect_stage: @ship)

      assert outcome(ctx) == nil
    end

    test "for a verification that is no JSON, or names no commit", ctx do
      version = approved!(ctx)
      assert %{} = outcome(ctx)

      for document <- ["no JSON", ~s({"matrix":[]})] do
        stored_document!(version, document)
        assert outcome(ctx) == nil
      end
    end

    test "with no criterion to list, or one that the criteria do not have", ctx do
      version = approved!(ctx)
      row = %{"criterion" => "ac-9", "state" => "met", "evidence" => "Seen."}

      for overrides <- [
            %{"matrix" => []},
            %{"matrix" => [%{row | "criterion" => "ac-2"}]},
            %{"matrix" => [row]},
            %{"criteria_version" => 9},
            %{"criteria_version" => nil}
          ] do
        stored_document!(version, Jason.encode!(verification_document(overrides)))
        assert outcome(ctx) == nil, inspect(overrides)
      end
    end

    test "where it does not fit the contract, which would refuse the change request", ctx do
      version = approved!(ctx)
      assert %{} = outcome(ctx)

      document = verification_document(%{"target_version" => "two words"})
      stored_document!(version, Jason.encode!(document))
      assert outcome(ctx) == nil
    end

    test "after a take in again: the approval and the verification of the old one do not count",
         ctx do
      approved!(ctx)
      assert %{} = outcome(ctx)

      {:ok, _closed} = WorkItems.close(ctx.scope, reload(ctx.work_item))
      ticket = Repo.get!(Apiary.Sources.Item, ctx.work_item.item_id)
      {:ok, _again} = WorkItems.take_in_again(ctx.scope, ticket.public_id)

      work_item = reload(ctx.work_item)
      assert work_item.take_in == ctx.work_item.take_in + 1
      assert outcome(ctx) == nil
      assert ChangeOutcome.to_approve(Artifacts.list(work_item), @check, work_item.take_in) == []
    end

    test "for a target with no adapter", ctx do
      approved!(ctx)

      assert outcome(ctx, %{adapter_id: nil, collection_external_ref: "R_1"}) == nil
    end
  end
end
