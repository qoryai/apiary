defmodule ApiaryWeb.Contract.RunApi.FindingsTest do
  # `GET` and `POST /v1/runs/<run_id>/findings`, a run's reads and writes of the findings of
  # its work item (`Apiary.Findings`). Not async: the stubs of the run API are the whole
  # node's (`ApiaryWeb.RunApiStubs`).
  use ApiaryWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Apiary.ContractFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.SealedRunsFixtures

  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Findings
  alias Apiary.Findings.Base, as: StoredBase
  alias Apiary.Findings.Finding
  alias Apiary.Repo
  alias Apiary.Runs.{Run, RunCredentials, Target}
  alias Apiary.WorkItems.WorkItem
  alias ApiaryWeb.Contract.RunApi.FindingsBody
  alias ApiaryWeb.RunApiStubs

  @moduletag needs: [:workflow_model, :factory, :secrets]

  @fixtures Path.expand("../../../fixtures/contract/run/v1/fixtures", __DIR__)
  @roots [Path.expand("../../../fixtures/contract", __DIR__)]
  @base String.duplicate("a", 40)
  @folder "r-1001-34-5d41402a"
  # The ids of Build and Verify in the seeded process.
  @build "st_6ns22c4pav"
  @verify "st_m1mqbeywdg"

  setup {Apiary.DataCase, :without_registry}

  setup do
    :ok = RunApiStubs.install()
    %{scope: scope} = sign_up_fixture()
    fixture = sealed_run_fixture(scope)
    dispatch_run = Repo.get!(DispatchRun, fixture.run.dispatch_run_id)

    work_item =
      WorkItem
      |> Repo.get!(dispatch_run.work_item_id)
      |> Repo.preload(:workspace)
      |> Apiary.Stages.at_row()

    target = Target.dispatched(dispatch_run.id)

    %{
      scope: scope,
      run: Repo.get!(Run, fixture.run.id),
      key: fixture.secrets_key,
      dispatch_run: dispatch_run,
      work_item: work_item,
      target: Jason.decode!(Jason.encode!(Target.document(target)))
    }
  end

  defp read(ctx, opts \\ []) do
    {key, seed} = Keyword.get(opts, :key, ctx.key)
    run_id = Keyword.get(opts, :run_id, ctx.run.node_run_id)
    signed_get(build_conn(), key.key_id, seed, "/v1/runs/#{run_id}/findings")
  end

  defp write(ctx, body, opts \\ []) do
    {key, seed} = ctx.key
    body = if is_binary(body), do: body, else: Jason.encode!(body)
    target = "/v1/runs/#{Keyword.get(opts, :run_id, ctx.run.node_run_id)}/findings"

    # `ApiaryWeb.Contract.RawBody` reads the body: nothing is assigned by hand.
    signed_post(build_conn(), key.key_id, seed, body,
      target: target,
      content_type: "application/json",
      delivery: nil
    )
  end

  defp raise_event(ctx, ref, attrs \\ %{}) do
    Map.merge(
      %{
        "kind" => "raise",
        "by" => "code-reviewer",
        "ref" => ref,
        "target" => ctx.target,
        "stage" => @build,
        "source" => %{"kind" => "reviewer", "name" => "code-reviewer"},
        "severity" => "blocking",
        "place" => %{"quote" => "total = price + tax", "file" => "src/cart.go", "line" => 4},
        "point" => "The discount is applied after the tax",
        "problem" => "The tax is charged on the full price.",
        "fix" => "Subtract the discount first.",
        "proof" => "An order of 100.00 totals 110.00."
      },
      attrs
    )
  end

  defp event(kind, id, attrs \\ %{}),
    do:
      Map.merge(
        %{"kind" => kind, "by" => "suite", "id" => id, "reason" => "Why."},
        attrs
      )

  defp valid!(schema, document) do
    root =
      JSV.build!(%{"$ref" => "https://qory.dev/contracts/run/v1/#{schema}.schema.json"},
        resolver: {Apiary.ExploreInputsSchema, @roots},
        formats: true
      )

    assert {:ok, _document} = JSV.validate(document, root)
    document
  end

  # A body with the base of the run's target and no events.
  defp bases_only(ctx, base),
    do: %{"bases" => [%{"target" => ctx.target, "base" => base}], "events" => []}

  defp stored_bases(ctx),
    do: Repo.all(from b in StoredBase, where: b.work_item_id == ^ctx.work_item.id, select: b.base)

  # The run as one that a member named a change request of `collection` for, by default
  # its target's: its documents list it, and `folder` is the name qory gives its folder.
  defp named!(ctx, collection \\ nil) do
    change_request =
      Apiary.DeliveryFixtures.seen_change_request_fixture(ctx.work_item.organisation_id,
        collection: collection || ctx.target["collection"],
        adapter_id: ctx.work_item.adapter_id
      )

    {1, _} =
      Repo.update_all(from(d in DispatchRun, where: d.id == ^ctx.dispatch_run.id),
        set: [named_change_request_id: change_request.id]
      )

    listed!(ctx, change_request, "named")
    Map.put(ctx, :folder, folder(change_request))
  end

  # The name qory gives the folder of `change_request`.
  defp folder(change_request),
    do:
      RunCredentials.folder_name(%{
        collection: change_request.collection,
        ref: change_request.external_ref
      })

  # The run's documents, as its claim stored them, with `change_request` in their
  # `change_requests`, for the reason `why`.
  defp listed!(ctx, change_request, why) do
    documents =
      (Repo.get!(Run, ctx.run.id).run_documents || "{}")
      |> Jason.decode!()
      |> Map.put("change_requests", [
        %{
          "collection" => change_request.collection,
          "ref" => change_request.external_ref,
          "why" => why
        }
      ])

    {1, _} =
      Repo.update_all(from(r in Run, where: r.id == ^ctx.run.id),
        set: [run_documents: Jason.encode!(documents)]
      )
  end

  # A body with the base of the working folder and the base of the folder `name`, by
  # default the folder of the run's change request.
  defp named_bases(ctx, named, name \\ nil),
    do: %{
      "bases" => [
        %{"target" => ctx.target, "base" => @base},
        %{"target" => ctx.target, "name" => name || ctx[:folder] || @folder, "base" => named}
      ],
      "events" => []
    }

  defp end_run!(ctx) do
    {1, _rows} =
      Repo.update_all(from(d in DispatchRun, where: d.id == ^ctx.dispatch_run.id),
        set: [state: :ended, end_cause: :run_ended]
      )
  end

  # The run as a run of Build, the stage that the raises of `raise_event/3` are for.
  defp at_build!(ctx) do
    {1, _} =
      Repo.update_all(from(d in DispatchRun, where: d.id == ^ctx.dispatch_run.id),
        set: [stage_id: "st_6ns22c4pav"]
      )

    :ok
  end

  # A blocking finding that Verify owns, written as a run of Verify writes it: its id.
  defp verify_finding!(ctx) do
    events = [
      %{
        kind: "raise",
        by: "verifier",
        ref: "v1",
        target_id: Target.dispatched_id(ctx.work_item.workspace_id, ctx.dispatch_run.id),
        stage_id: "st_m1mqbeywdg",
        source_kind: "reviewer",
        source_name: "verifier",
        severity: "blocking",
        place: %{"quote" => "total = price + tax", "file" => "src/cart.go", "line" => 4},
        point: "The total is not shown",
        problem: "The cart page has no total.",
        fix: "Show the total under the items.",
        proof: "The cart page of an order of two items shows no total.",
        version: nil,
        reason: nil
      }
    ]

    {:ok, %{created: [{"v1", id}]}} =
      Findings.post(
        Apiary.Stages.at_row(Repo.get!(WorkItem, ctx.work_item.id)),
        %{run_id: ctx.run.id, dispatch_run_id: ctx.dispatch_run.id},
        %{bases: [], events: events}
      )

    id
  end

  # The 400 of an event for a stage other than the run's: the contract's refusal
  # `invalid_request`, with the member and the message that the refusal allows.
  defp other_stage!(conn, member, message) do
    assert json_response(conn, 400) ==
             Map.merge(refusal_fixture("invalid-request"), %{
               "names" => [member],
               "message" => message
             })
  end

  @raise_other_stage "Raise the finding for the run's stage. " <>
                       "A run raises findings only for the stage that started it."
  @finding_other_stage "Close or repeat only a finding of the run's stage. " <>
                         "Another stage owns this finding, and its re-check closes it."

  describe "POST findings" do
    setup :at_build!

    test "writes the raises and the base, and answers with the ids and the counts", ctx do
      conn =
        write(ctx, %{
          "bases" => [%{"target" => ctx.target, "base" => @base}],
          "events" => [
            raise_event(ctx, "r1"),
            raise_event(ctx, "r2", %{"severity" => "non-blocking"})
          ]
        })

      assert %{
               "created" => [%{"ref" => "r1", "id" => "f1"}, %{"ref" => "r2", "id" => "f2"}],
               "open_blocking" => [%{"stage" => @build, "count" => 1}]
             } = valid!("findings-post-answer", json_response(conn, 200))

      conn = write(ctx, %{"events" => [event("close_fixed", "f1")]})

      assert %{"created" => [], "open_blocking" => [%{"stage" => @build, "count" => 0} | _]} =
               json_response(conn, 200)

      finding = Repo.get_by!(Finding, number: 1)
      assert finding.state == "fixed"
      assert finding.work_item_id == ctx.work_item.id
      [raised, _closed] = Repo.preload(finding, :events).events
      assert raised.run_id == ctx.run.id and raised.actor_name == "code-reviewer"
    end

    test "writes a finding that needs approval, which no stage counts as blocking", ctx do
      conn =
        write(ctx, %{"events" => [raise_event(ctx, "r1", %{"severity" => "needs-approval"})]})

      assert %{
               "created" => [%{"ref" => "r1", "id" => "f1"}],
               "open_blocking" => [%{"count" => 0}]
             } =
               valid!("findings-post-answer", json_response(conn, 200))

      assert %Finding{severity: "needs-approval", state: "open"} =
               Repo.get_by!(Finding, number: 1)

      # A run cannot close it: the batch is refused whole, and a person's approval closes it.
      for kind <- ["close_fixed", "close_dismissed"] do
        conn = write(ctx, %{"events" => [raise_event(ctx, "r2"), event(kind, "f1")]})

        assert json_response(conn, 400) ==
                 Map.put(refusal_fixture("invalid-request"), "names", ["events[1].kind"])
      end

      assert %Finding{state: "open"} = Repo.get_by!(Finding, number: 1)
      refute Repo.get_by(Finding, number: 2)
    end

    test "a second base of the target is refused", ctx do
      body = %{"events" => [raise_event(ctx, "r1")]}
      base = &Map.put(body, "bases", [%{"target" => ctx.target, "base" => &1}])

      assert json_response(write(ctx, base.(@base)), 200)
      conn = write(ctx, base.(String.duplicate("b", 40)))

      assert json_response(conn, 409) == refusal_fixture("base-changed")
    end

    test "a body with a base and no events stores the base and creates nothing", ctx do
      conn = write(ctx, bases_only(ctx, @base))

      assert %{"created" => []} = valid!("findings-post-answer", json_response(conn, 200))
      assert stored_bases(ctx) == [@base]
      assert Repo.aggregate(Finding, :count) == 0
    end

    test "events stay required, and no events need a base", ctx do
      refused = &Map.put(refusal_fixture("invalid-request"), "names", [&1])
      base = %{"target" => ctx.target, "base" => @base}

      for body <- [%{"events" => []}, %{"bases" => [], "events" => []}] do
        assert json_response(write(ctx, body), 400) == refused.("bases"), inspect(body)
      end

      assert json_response(write(ctx, %{"bases" => [base]}), 400) == refused.("events")

      assert stored_bases(ctx) == []

      # The same body with one base is the smallest one taken.
      assert json_response(write(ctx, %{"bases" => [base], "events" => []}), 200)
      assert stored_bases(ctx) == [@base]
    end

    test "the same base again is accepted and changes nothing", ctx do
      assert json_response(write(ctx, bases_only(ctx, @base)), 200)
      stored = Repo.all(StoredBase)

      assert %{"created" => []} = json_response(write(ctx, bases_only(ctx, @base)), 200)
      assert Repo.all(StoredBase) == stored
    end

    test "another base in one take in is refused, and the stored base stays", ctx do
      assert json_response(write(ctx, bases_only(ctx, @base)), 200)
      conn = write(ctx, bases_only(ctx, String.duplicate("b", 40)))

      assert json_response(conn, 409) == refusal_fixture("base-changed")
      assert stored_bases(ctx) == [@base]
    end

    test "a run that lists a change request stores a base for each folder, each once", ctx do
      ctx = named!(ctx)
      other = String.duplicate("b", 40)

      assert json_response(write(ctx, named_bases(ctx, other)), 200)
      assert Enum.sort(stored_bases(ctx)) == [@base, other]

      # The same bases again write nothing; another base of the folder is refused.
      assert json_response(write(ctx, named_bases(ctx, other)), 200)

      assert json_response(write(ctx, named_bases(ctx, @base)), 409) ==
               refusal_fixture("base-changed")

      assert Enum.sort(stored_bases(ctx)) == [@base, other]
    end

    test "a base with a name is refused for a run that lists no change request", ctx do
      conn = write(ctx, named_bases(ctx, @base))

      assert json_response(conn, 400) ==
               Map.put(refusal_fixture("invalid-request"), "names", ["bases[1].name"])

      assert stored_bases(ctx) == []
    end

    test "a base of the folder of a source that the run's documents list is stored", ctx do
      source =
        Apiary.DeliveryFixtures.seen_change_request_fixture(ctx.work_item.organisation_id,
          collection: ctx.target["collection"],
          adapter_id: ctx.work_item.adapter_id
        )

      {1, _} =
        Repo.update_all(from(w in WorkItem, where: w.id == ^ctx.work_item.id),
          set: [source_change_request_id: source.id, external_ref: nil, item_id: nil]
        )

      other = String.duplicate("b", 40)
      body = named_bases(ctx, other, folder(source))

      # Listed for another reason, its collection and ref are another change request's.
      listed!(ctx, source, "named")

      assert json_response(write(ctx, body), 400) ==
               Map.put(refusal_fixture("invalid-request"), "names", ["bases[1].name"])

      listed!(ctx, source, "source")
      assert json_response(write(ctx, body), 200)
      assert Enum.sort(stored_bases(ctx)) == [@base, other]
    end

    test "a base of the folder of a source that the run's documents leave out is refused",
         ctx do
      # The work item's source is a change request that a run opened, which the documents
      # leave out (`Apiary.Dispatches.WritableChanges`).
      source =
        Apiary.DeliveryFixtures.change_request_fixture(ctx.work_item,
          collection: ctx.target["collection"],
          adapter_id: ctx.work_item.adapter_id,
          external_ref: "#9"
        )

      {1, _} =
        Repo.update_all(from(w in WorkItem, where: w.id == ^ctx.work_item.id),
          set: [source_change_request_id: source.id, external_ref: nil, item_id: nil]
        )

      conn = write(ctx, named_bases(ctx, @base, folder(source)))

      assert json_response(conn, 400) ==
               Map.put(refusal_fixture("invalid-request"), "names", ["bases[1].name"])

      assert stored_bases(ctx) == []
    end

    test "a name other than the folder of the run's change request is refused", ctx do
      ctx = named!(ctx)
      conn = write(ctx, named_bases(ctx, @base, @folder))

      assert json_response(conn, 400) ==
               Map.put(refusal_fixture("invalid-request"), "names", ["bases[1].name"])

      assert stored_bases(ctx) == []
    end

    test "a named base of a change request in another collection is of that collection's target",
         ctx do
      %{organisation_id: organisation_id, workspace_id: workspace_id} = ctx.work_item

      :ok =
        Target.insert_new(organisation_id, workspace_id, [
          %{
            adapter_id: ctx.work_item.adapter_id,
            collection_external_ref: "R_web",
            system: "forge.example.com",
            path: "acme/web"
          }
        ])

      ctx = named!(ctx, "R_web")
      web = %{"collection" => "R_web"}

      base =
        &%{"bases" => [%{"target" => &1, "name" => ctx.folder, "base" => @base}], "events" => []}

      # Not of the run's target.
      assert json_response(write(ctx, base.(ctx.target)), 400) ==
               Map.put(refusal_fixture("invalid-request"), "names", ["bases[0].target"])

      assert json_response(write(ctx, base.(web)), 200)

      assert [%StoredBase{name: name, target_id: target_id}] = Repo.all(StoredBase)
      assert name == ctx.folder

      assert Repo.get!(Target, target_id).collection_external_ref == "R_web"
    end

    test "a named base of a collection that the workspace has no target of is refused", ctx do
      ctx = named!(ctx, "R_gone")

      body = %{
        "bases" => [
          %{"target" => %{"collection" => "R_gone"}, "name" => ctx.folder, "base" => @base}
        ],
        "events" => []
      }

      assert json_response(write(ctx, body), 400) ==
               Map.put(refusal_fixture("invalid-request"), "names", ["bases[0].target"])

      assert stored_bases(ctx) == []
    end

    test "must_understand may list the name of a base", ctx do
      ctx = named!(ctx)
      body = Map.put(named_bases(ctx, @base), "must_understand", ["/bases/1/name"])
      assert json_response(write(ctx, valid!("findings-post", body)), 200)
    end

    test "an unknown id and a finding of another take in are not found", ctx do
      assert json_response(write(ctx, %{"events" => [raise_event(ctx, "r1")]}), 200)

      assert json_response(write(ctx, %{"events" => [event("repeat", "f7")]}), 404) ==
               refusal_fixture("not-found")

      {1, _} = Repo.update_all(Finding, set: [take_in: 0])
      assert json_response(write(ctx, %{"events" => [event("repeat", "f1")]}), 404)

      assert json_response(
               write(ctx, %{"events" => [event("repeat", "f1")]}, run_id: uuid()),
               404
             )
    end

    test "a target other than the run's, and a stage the process has none of, are refused",
         ctx do
      other = %{"collection" => "another-collection"}

      for {body, member} <- [
            {%{"events" => [raise_event(ctx, "r1", %{"target" => other})]}, "events[0].target"},
            {%{"events" => [raise_event(ctx, "r1", %{"stage" => "st_0000000000"})]},
             "events[0].stage"},
            {%{
               "bases" => [%{"target" => other, "base" => @base}],
               "events" => [raise_event(ctx, "r1")]
             }, "bases[0].target"}
          ] do
        assert json_response(write(ctx, body), 400) == %{
                 "error" => "invalid_request",
                 "names" => [member]
               }
      end

      assert Repo.aggregate(Finding, :count) == 0
    end

    test "in a v2 file, a raise for the run's stage is written", ctx do
      Apiary.StagesFixtures.fix_process_fixture(ctx.work_item.workspace)

      conn = write(ctx, %{"events" => [raise_event(ctx, "r1")]})

      assert %{"created" => [%{"ref" => "r1", "id" => "f1"}]} = json_response(conn, 200)
    end

    test "a run that ended writes nothing", ctx do
      end_run!(ctx)

      assert json_response(write(ctx, %{"events" => [raise_event(ctx, "r1")]}), 404) ==
               refusal_fixture("not-found")

      assert Repo.aggregate(Finding, :count) == 0
    end

    test "a cancel that a member requested does not refuse the batch", ctx do
      {1, _} =
        Repo.update_all(from(r in Run, where: r.id == ^ctx.run.id),
          set: [cancel_requested_at: DateTime.utc_now()]
        )

      assert json_response(write(ctx, %{"events" => [raise_event(ctx, "r1")]}), 200)
    end

    test "a body over 8 MiB is refused before it is read", ctx do
      body =
        Jason.encode!(%{"events" => [], "pad" => String.duplicate("a", FindingsBody.max_bytes())})

      assert json_response(write(ctx, body), 413)["error"] == "payload_too_large"
    end

    test "a raise for a stage other than the run's is refused", ctx do
      conn = write(ctx, %{"events" => [raise_event(ctx, "r1", %{"stage" => @verify})]})
      other_stage!(conn, "events[0].stage", @raise_other_stage)
      assert Repo.aggregate(Finding, :count) == 0
    end

    test "a close of a finding that another stage owns is refused, the batch with it", ctx do
      id = verify_finding!(ctx)

      for kind <- ["close_fixed", "close_dismissed"] do
        conn = write(ctx, %{"events" => [raise_event(ctx, "r1"), event(kind, id)]})
        other_stage!(conn, "events[1].id", @finding_other_stage)
      end

      assert [%Finding{state: "open", stage_id: "st_m1mqbeywdg"}] = Repo.all(Finding)
    end

    test "a repeat of a finding that another stage owns is refused", ctx do
      id = verify_finding!(ctx)
      conn = write(ctx, %{"events" => [event("repeat", id)]})
      other_stage!(conn, "events[0].id", @finding_other_stage)
      assert [%Finding{events: [_raised]}] = Finding |> Repo.all() |> Repo.preload(:events)
    end

    test "a reply to a finding that another stage owns is kept", ctx do
      id = verify_finding!(ctx)

      assert json_response(write(ctx, %{"events" => [event("reply_disputed", id)]}), 200)
      assert [%Finding{disputed: true, state: "open"}] = Repo.all(Finding)
    end

    test "a batch is written whole or not at all", ctx do
      assert json_response(
               write(ctx, %{"events" => [raise_event(ctx, "r1"), event("repeat", "f9")]}),
               404
             )

      assert Repo.aggregate(Finding, :count) == 0
    end
  end

  describe "GET findings" do
    setup :at_build!

    test "an empty work item has no findings and no base", ctx do
      assert valid!("findings", json_response(read(ctx), 200)) == %{
               "bases" => [],
               "findings" => []
             }
    end

    test "shows a finding that needs approval, open and then accepted by a member", ctx do
      body =
        valid!("findings-post", %{
          "events" => [raise_event(ctx, "r1", %{"severity" => "needs-approval"})]
        })

      assert json_response(write(ctx, body), 200)

      assert %{"findings" => [%{"id" => "f1", "severity" => "needs-approval", "state" => "open"}]} =
               valid!("findings", json_response(read(ctx), 200))

      work_item = Apiary.Stages.at_row(Repo.get!(WorkItem, ctx.work_item.id))
      :ok = Findings.accept_approval(work_item, "st_6ns22c4pav", ctx.scope.user.id)

      assert %{"findings" => [%{"severity" => "needs-approval", "state" => "accepted"} = f1]} =
               valid!("findings", json_response(read(ctx), 200))

      assert Enum.map(f1["events"], & &1["kind"]) == ~w(raised accepted)
    end

    test "shows the findings with their events, open ones first, and the base", ctx do
      write(ctx, %{
        "bases" => [%{"target" => ctx.target, "base" => @base}],
        "events" => [raise_event(ctx, "r1"), raise_event(ctx, "r2")]
      })

      assert verify_finding!(ctx) == "f3"

      write(ctx, %{
        "events" => [
          event("reply_fixed", "f1", %{"by" => "implement-changes", "version" => @base}),
          event("close_fixed", "f1")
        ]
      })

      work_item = Apiary.Stages.at_row(Repo.get!(WorkItem, ctx.work_item.id))
      :ok = Findings.accept_open(work_item, "st_m1mqbeywdg", ctx.scope.user.id)

      assert %{"bases" => [base], "findings" => [f2, f1, f3]} =
               valid!("findings", json_response(read(ctx), 200))

      assert base == %{"target" => ctx.target, "base" => @base}
      assert {f2["id"], f2["state"]} == {"f2", "open"}
      assert {f1["id"], f1["state"]} == {"f1", "fixed"}
      assert {f3["id"], f3["state"]} == {"f3", "accepted"}
      assert Enum.map(f1["events"], & &1["kind"]) == ~w(raised replied_fixed closed_fixed)
      assert Enum.at(f1["events"], 1)["version"] == @base
      assert f1["stage"] == @build
      assert List.last(f3["events"])["actor"] == %{"kind" => "person"}

      assert f3["place"] == %{
               "quote" => "total = price + tax",
               "file" => "src/cart.go",
               "line" => 4
             }
    end

    test "shows the name of a named base, which must_understand lists, and none for \".\"",
         ctx do
      ctx = named!(ctx)
      other = String.duplicate("b", 40)
      assert json_response(write(ctx, named_bases(ctx, other)), 200)

      assert valid!("findings", json_response(read(ctx), 200)) == %{
               "bases" => [
                 %{"target" => ctx.target, "base" => @base},
                 %{"target" => ctx.target, "name" => ctx.folder, "base" => other}
               ],
               "findings" => [],
               "must_understand" => ["/bases/1/name"]
             }
    end

    test "lists the base of a listed change request in another collection, and no base of a folder the run does not list",
         ctx do
      %{organisation_id: organisation_id, workspace_id: workspace_id} = ctx.work_item

      :ok =
        Target.insert_new(organisation_id, workspace_id, [
          %{
            adapter_id: ctx.work_item.adapter_id,
            collection_external_ref: "R_web",
            system: "forge.example.com",
            path: "acme/web"
          }
        ])

      ctx = named!(ctx, "R_web")
      other = String.duplicate("b", 40)

      body = %{
        "bases" => [
          %{"target" => ctx.target, "base" => @base},
          %{"target" => %{"collection" => "R_web"}, "name" => ctx.folder, "base" => other}
        ],
        "events" => []
      }

      assert json_response(write(ctx, body), 200)

      # A base that an earlier run stored for a change request this run does not list.
      target_id = Target.dispatched_id(workspace_id, ctx.dispatch_run.id)

      {:ok, _posted} =
        Findings.post(
          Apiary.Stages.at_row(Repo.get!(WorkItem, ctx.work_item.id)),
          %{run_id: ctx.run.id, dispatch_run_id: ctx.dispatch_run.id},
          %{bases: [%{target_id: target_id, name: @folder, base: other}], events: []}
        )

      assert %{"bases" => [working, folder], "must_understand" => ["/bases/1/name"]} =
               valid!("findings", json_response(read(ctx), 200))

      assert working == %{"target" => ctx.target, "base" => @base}
      assert %{"name" => name, "base" => ^other, "target" => %{"collection" => "R_web"}} = folder
      assert name == ctx.folder
    end

    test "a run of another gateway and an unknown run get not found", ctx do
      assert json_response(read(ctx, run_id: uuid()), 404) == refusal_fixture("not-found")
    end
  end

  describe "the body" do
    # The contract's fixtures: the bodies the schema takes, and those it refuses.
    test "every findings-post fixture is read", _ctx do
      for path <- Path.wildcard(Path.join([@fixtures, "findings-post", "*.json"])) do
        assert {:ok, %{bases: bases, events: events}} = FindingsBody.post(File.read!(path)), path
        assert events != [] or bases != [], path
      end

      assert {:ok, %{bases: [%{name: "."}, %{name: @folder}]}} =
               FindingsBody.post(
                 File.read!(Path.join([@fixtures, "findings-post", "bases-named.json"]))
               )
    end

    test "an empty events list is read only beside a base", _ctx do
      base = %{"target" => %{"collection" => "R_1"}, "base" => @base}

      assert {:ok, %{bases: [%{base: @base}], events: []}} =
               FindingsBody.post(Jason.encode!(%{"bases" => [base], "events" => []}))

      for body <- [%{"events" => []}, %{"bases" => [], "events" => []}] do
        assert FindingsBody.post(Jason.encode!(body)) == {:error, :invalid_request, "bases"},
               inspect(body)
      end

      for body <- [%{"bases" => [base]}, %{"bases" => [base], "events" => nil}] do
        assert FindingsBody.post(Jason.encode!(body)) == {:error, :invalid_request, "events"},
               inspect(body)
      end
    end

    test "every invalid fixture, and every one that only the check refuses, is refused", _ctx do
      refused =
        Path.wildcard(Path.join([@fixtures, "invalid", "findings-post-*.json"]))
        |> Enum.reject(&(Path.basename(&1) =~ ~r/findings-post-answer/))

      checked =
        Enum.map(
          ~w(findings-post-ref-twice findings-post-bases-target-twice findings-post-bases-name-twice),
          &Path.join([@fixtures, "check", &1 <> ".json"])
        )

      assert length(refused) > 15

      for path <- refused ++ checked do
        assert {:error, :invalid_request, member} = FindingsBody.post(File.read!(path)), path
        assert is_binary(member)
      end

      for name <- ~w(65-characters empty leading-dash slash upper-case) do
        path = Path.join([@fixtures, "invalid", "findings-post-base-name-#{name}.json"])

        assert FindingsBody.post(File.read!(path)) == {:error, :invalid_request, "bases[0].name"},
               name
      end

      path = Path.join([@fixtures, "check", "findings-post-bases-name-twice.json"])
      assert FindingsBody.post(File.read!(path)) == {:error, :invalid_request, "bases[1].name"}
    end

    test "an undefined member is ignored unless must_understand lists it", _ctx do
      for path <- Path.wildcard(Path.join([@fixtures, "closed", "findings-post-event*.json"])) do
        assert {:ok, _body} = FindingsBody.post(File.read!(path))
      end

      body = fn pointers ->
        Jason.encode!(%{
          "must_understand" => pointers,
          "events" => [%{"kind" => "repeat", "by" => "suite", "id" => "f1", "later" => 1}]
        })
      end

      assert {:ok, _body} = FindingsBody.post(body.(["/events"]))

      assert {:error, :invalid_request, "must_understand"} =
               FindingsBody.post(body.(["/events/0/later"]))
    end

    test "the first member that fails is named by its path", _ctx do
      base = %{
        "kind" => "raise",
        "by" => "code-reviewer",
        "ref" => "r1",
        "target" => %{"collection" => "R_1"},
        "stage" => @build,
        "source" => %{"kind" => "reviewer", "name" => "code-reviewer"},
        "severity" => "blocking",
        "place" => %{"quote" => "a"},
        "point" => "P",
        "problem" => "P",
        "fix" => "F",
        "proof" => "P"
      }

      refused = fn event ->
        {:error, :invalid_request, member} =
          FindingsBody.post(Jason.encode!(%{"events" => [event]}))

        member
      end

      assert refused.(Map.put(base, "point", "two\nlines")) == "events[0].point"
      assert refused.(put_in(base, ["place", "version"], "a b")) == "events[0].place.version"
      assert refused.(put_in(base, ["place", "line"], 3)) == "events[0].place.file"
      assert refused.(Map.put(base, "stage", "build")) == "events[0].stage"
      assert refused.(Map.put(base, "stage", "st_6ns22c4paV")) == "events[0].stage"

      assert refused.(put_in(base, ["target", "address"], %{"system" => "forge"})) ==
               "events[0].target"

      assert FindingsBody.post("[]") == {:error, :invalid_request, "body"}
      assert {:ok, _body} = FindingsBody.post(Jason.encode!(%{"events" => [base]}))

      # A finding that a member approves; an unknown severity is still refused.
      approval = Map.put(base, "severity", "needs-approval")

      assert {:ok, %{events: [%{severity: "needs-approval"}]}} =
               FindingsBody.post(Jason.encode!(%{"events" => [approval]}))

      assert refused.(Map.put(base, "severity", "minor")) == "events[0].severity"
    end

    test "two bases of one collection are refused, whatever their addresses", _ctx do
      event = %{"kind" => "repeat", "by" => "suite", "id" => "f1"}

      body = fn second ->
        Jason.encode!(%{
          "bases" => [
            %{"target" => %{"collection" => "R_1"}, "base" => @base},
            %{"target" => second, "base" => @base}
          ],
          "events" => [event]
        })
      end

      address = %{"system" => "code.example.com", "path" => "acme/shop"}

      assert FindingsBody.post(body.(%{"collection" => "R_1", "address" => address})) ==
               {:error, :invalid_request, "bases[1].target"}

      assert {:ok, %{bases: [_, _]}} = FindingsBody.post(body.(%{"collection" => "R_2"}))
    end
  end

  describe "POST verdict" do
    # The run and its work item at Build.
    setup ctx do
      {1, _} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^ctx.dispatch_run.id),
          set: [stage_id: @build]
        )

      Apiary.StagesFixtures.place_row!(ctx.work_item.id, stage_id: @build, stage_state: :running)

      :ok
    end

    defp verdict(ctx, verdict) do
      {key, seed} = ctx.key
      target = "/v1/runs/#{ctx.run.node_run_id}/verdict"

      signed_post(build_conn(), key.key_id, seed, Jason.encode!(%{"verdict" => verdict}),
        target: target,
        content_type: "application/json",
        delivery: nil
      )
    end

    test "passed is refused while the stage owns an open blocking finding", ctx do
      assert json_response(write(ctx, %{"events" => [raise_event(ctx, "r1")]}), 200)
      assert verify_finding!(ctx) == "f2"

      # For one open blocking finding, then for two; the finding Verify owns is in neither.
      conn = verdict(ctx, "passed")
      assert json_response(conn, 409) == refusal_fixture("open-blocking-findings-one")

      assert json_response(write(ctx, %{"events" => [raise_event(ctx, "r2")]}), 200)

      refusal = refusal_fixture("open-blocking-findings")
      swap = &String.replace(&1, "f2", "f3")

      assert json_response(verdict(ctx, "passed"), 409) == %{
               refusal
               | "findings" => Enum.map(refusal["findings"], swap),
                 "message" => swap.(refusal["message"])
             }

      assert verdicts(ctx) == []
    end

    test "passed is refused for a push of the artifact verdict too", ctx do
      assert json_response(write(ctx, %{"events" => [raise_event(ctx, "r1")]}), 200)
      {key, seed} = ctx.key

      body = %{
        "type" => "verdict",
        "files" => [
          %{
            "filename" => "verdict.json",
            "content_type" => "application/json",
            "content_base64" => Base.encode64(Jason.encode!(%{"verdict" => "passed"}))
          }
        ]
      }

      conn =
        signed_post(build_conn(), key.key_id, seed, Jason.encode!(body),
          target: "/v1/runs/#{ctx.run.node_run_id}/artifacts",
          content_type: "application/json",
          delivery: nil
        )

      assert json_response(conn, 409) == refusal_fixture("open-blocking-findings-one")
    end

    test "a verdict other than passed is stored, and passed once none is open", ctx do
      assert json_response(write(ctx, %{"events" => [raise_event(ctx, "r1")]}), 200)
      # With no points.
      assert json_response(verdict(ctx, "changes-requested"), 201)
      assert json_response(write(ctx, %{"events" => [event("close_fixed", "f1")]}), 200)
      assert json_response(verdict(ctx, "passed"), 201)
      assert length(verdicts(ctx)) == 2
    end

    defp verdicts(ctx) do
      for artifact <- Apiary.Artifacts.list(ctx.work_item),
          artifact.type == "verdict",
          version <- artifact.versions,
          do: version.number
    end
  end

  # A refusal as the contract's fixture has it, without `from`, which the gateway adds,
  # and with Build of the seeded process in place of the fixture's stage.
  defp refusal_fixture(name) do
    refusal =
      [@fixtures, "findings-refusal", name <> ".json"]
      |> Path.join()
      |> File.read!()
      |> Jason.decode!()
      |> Map.delete("from")

    case refusal do
      %{"stage" => "st_8w3k0q9t2v", "message" => message} ->
        %{
          refusal
          | "stage" => @build,
            "message" => String.replace(message, "st_8w3k0q9t2v (build)", "#{@build} (Build)")
        }

      other ->
        other
    end
  end

  defp uuid, do: Ecto.UUID.generate()
end
