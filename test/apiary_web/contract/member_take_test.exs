defmodule ApiaryWeb.Contract.MemberTakeTest do
  # `POST /v1/work-items/take`: a member takes a work item into a program on their computer
  # (`Apiary.MemberSessions.take/3`, `Apiary.Dispatches.MemberRun`), signed with the key of a
  # log-in from the terminal, through the whole endpoint. Not async: the stubs of the run
  # API are the whole node's (`ApiaryWeb.RunApiStubs`).
  use ApiaryWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Apiary.AccessKeysFixtures
  import Apiary.MemberRunsFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.StagesFixtures
  import ApiaryWeb.MemberCalls

  alias Apiary.Accounts.User
  alias Apiary.Dispatches.{Dispatch, DispatchRun}
  alias Apiary.Harnesses.RunHarness
  alias Apiary.{Policy, Repo}
  alias Apiary.Stages.Session
  alias Apiary.WorkItems.WorkItem
  alias ApiaryWeb.Contract.RawBody
  alias ApiaryWeb.RunApiStubs

  @moduletag needs: [:workflow_model, :factory, :secrets]

  setup {Apiary.DataCase, :without_registry}

  setup do
    :ok = RunApiStubs.install()
    %{scope: owner} = sign_up_fixture()
    %{scope: scope} = member_fixture(owner)
    %{owner: owner, scope: scope, key: login(scope)}
  end

  defp taken!(conn), do: signed!(conn, 200)
  defp refused!(conn, status, body), do: assert(signed!(conn, status) == body)
  defp post_take(ctx, body), do: member_post(ctx, "/v1/work-items/take", body)

  describe "a run that waits" do
    test "builds no image as the member's, whatever an earlier claim of it built", ctx do
      work_item = waiting!(ctx.owner)
      queued = newest_run(work_item)

      Repo.update_all(from(d in DispatchRun, where: d.id == ^queued.id),
        set: [
          environment_ref: "env",
          environment_ref_at: DateTime.utc_now(),
          environment_arch: "arm64",
          pool_id: Apiary.NodesFixtures.pool_fixture(ctx.owner).id,
          source_collection_id: Repo.one!(from c in Apiary.Adapters.Collection, select: c.id)
        ]
      )

      ctx |> take(work_item) |> taken!()
      run = stored(queued)
      assert %{state: :handed_over, environment_ref: nil, environment_arch: nil} = run
      refute DispatchRun.builds?(run)
    end

    test "is the member's, with the documents of a claim and nothing of a machine", ctx do
      work_item = waiting!(ctx.owner)
      queued = newest_run(work_item)
      body = ctx |> take(work_item) |> taken!()

      assert %{member_id: member_id, member_since: since} = stored(work_item)
      assert member_id == ctx.scope.user.id
      %{organisation: organisation, workspace: workspace} = ctx.scope

      assert %{
               "version" => 1,
               "work_item" => %{"id" => id, "number" => number, "url" => url},
               "stage" => %{
                 "id" => stage_id,
                 "name" => "Explore",
                 "slug" => "explore",
                 "round" => 1,
                 "state" => "running",
                 "criteria_locked" => false
               },
               "run" => run
             } = body

      assert stage_id == explore()
      assert body["workspace"] == "#{organisation.slug}/#{workspace.slug}"
      assert {id, number} == {work_item.public_id, work_item.number}
      assert url == Apiary.WorkItems.stable_url(work_item)
      assert body["since"] == since |> DateTime.truncate(:second) |> DateTime.to_iso8601()
      refute Map.has_key?(body, "waits_for")

      assert %{"documents" => documents, "session" => 1, "pushed_commits" => []} = run
      refute Map.has_key?(run, "next_session")
      assert run["run_id"] == queued.run_id
      assert documents["run_settings"] == %{"runtime" => "claude"}
      assert documents["access"] == "write"
      assert documents["subject"]["id"] == work_item.public_id
      assert documents["inputs"]["work_item"]["number"] == work_item.number
      refute Map.has_key?(documents, "time_limit_minutes")
      refute Map.has_key?(documents, "build")

      # The run of the queue is handed over, with no dispatch, and its record runs.
      {key, _seed} = ctx.key
      assert %{state: :handed_over} = stored(queued)
      refute Repo.exists?(from d in Dispatch, where: d.dispatch_run_id == ^queued.id)

      assert %{
               state: "running",
               member_program: "claude",
               runtime: "claude",
               node_id: nil,
               gateway_id: nil,
               registered_at: nil,
               attach_by: nil,
               backstop_at: nil
             } = record = record(queued)

      assert record.member_id == ctx.scope.user.id
      assert record.access_key_id == key.id
      assert record.member_since == record.started_at
      assert record.target_id == queued.target_id
      assert Jason.decode!(record.run_documents) == documents
    end

    test "is the same again, with what the run did since", ctx do
      %{work_item: work_item, targets: [target]} = in_targets!(ctx.owner, ["acme/shop"])
      first = ctx |> take(work_item) |> taken!()
      assert first["run"]["documents"]["shared_run"] == true
      assert first["run"]["documents"]["workflow"] == "plan-the-build"
      run_id = first["run"]["run_id"]

      # The claim's row of a session with no time limit and no model choice.
      [run] = stage_runs(work_item, build())
      assert [%Session{sequence: 1} | _rest] = Repo.all_by(Session, dispatch_run_id: run.id)

      commit = String.duplicate("a", 40)

      place = run_id |> write_place() |> Map.merge(address(target))
      push = %{"repositories" => [Map.put(place, "commit", commit)]}

      assert run_post(ctx, run_id, "/pushed-commits", push).status in [200, 201, 204]
      sent = session_ends!(ctx, run_id, 1, %{"verdict" => "passed"})

      again = ctx |> take(work_item, %{"runtime" => "codex"}) |> taken!()
      assert again["since"] == first["since"]
      assert again["run"]["documents"] == first["run"]["documents"]
      assert again["run"]["run_id"] == run_id
      assert again["run"]["session"] == 2

      assert %{"next" => "session", "workflow" => "implement-changes", "session" => 2} =
               next = again["run"]["next_session"]

      assert next == sent

      refute Map.has_key?(next, "time_limit_minutes")
      refute Map.has_key?(next, "model_choice")

      assert [%{"commit" => ^commit, "run_id" => ^run_id, "cancelled" => false}] =
               again["run"]["pushed_commits"]

      assert record(run).member_program == "claude"
    end

    test "reports a commit at each place that its documents list, also of its group", ctx do
      %{work_item: work_item, targets: [target]} = in_targets!(ctx.owner, ["acme/shop"])
      connection = Repo.get_by!(Apiary.Adapters.Connection, adapter_id: target.adapter_id)

      grouped =
        Apiary.WorkItemsFixtures.work_item_fixture(ctx.owner,
          connection_id: connection.id,
          target_collection_external_ref: target.collection_external_ref
        )

      {:ok, _member} = Apiary.WorkItems.Group.add(ctx.owner, stored(work_item), grouped.number)

      row =
        Apiary.DeliveryFixtures.seen_change_request_fixture(ctx.owner.organisation.id,
          adapter_id: target.adapter_id,
          collection: target.collection_external_ref,
          write_path: "fix-total"
        )

      {1, _rows} =
        Repo.update_all(from(w in WorkItem, where: w.id == ^work_item.id),
          set: [source_change_request_id: row.id, item_id: nil, external_ref: nil]
        )

      %{"run" => %{"run_id" => run_id, "documents" => documents}} =
        ctx |> take(work_item) |> taken!()

      assert ["source", "grouped"] = Enum.map(documents["change_requests"], & &1["why"])

      places =
        for place <- [write_place(run_id) | documents["change_requests"]] do
          place
          |> Map.take(["collection", "write_path"])
          |> Map.merge(address(target))
          |> Map.put("commit", String.duplicate("a", 40))
        end

      for _again <- 1..2 do
        conn = run_post(ctx, run_id, "/pushed-commits", %{"repositories" => places})
        assert conn.status == 204, conn.resp_body
      end
    end

    test "is the one of the target that the member works in, else the first", ctx do
      %{work_item: work_item, targets: [web, api], runs: [web_run, api_run]} =
        in_targets!(ctx.owner, ["acme/shop-web", "acme/shop-api"])

      body = ctx |> take(work_item, %{"address" => address(api)}) |> taken!()
      assert body["run"]["run_id"] == api_run.run_id
      assert body["run"]["documents"]["target"]["address"] == address(api)
      assert stored(web_run).state == :waiting

      # One live run at a time, whatever the address.
      again = ctx |> take(work_item, %{"address" => address(web)}) |> taken!()
      assert again["run"]["run_id"] == api_run.run_id
    end

    test "is the first of the queue where the address is no target's", ctx do
      %{work_item: work_item, runs: [web_run, _api_run]} =
        in_targets!(ctx.owner, ["acme/shop-web", "acme/shop-api"])

      elsewhere = %{"system" => "code.example.com", "path" => "acme/other"}
      body = ctx |> take(work_item, %{"address" => elsewhere}) |> taken!()
      assert body["run"]["run_id"] == web_run.run_id
    end
  end

  test "a run of the process that starts on a conflict goes first", ctx do
    %{work_item: work_item, runs: [_web_run, api_run]} =
      in_targets!(ctx.owner, ["acme/shop-web", "acme/shop-api"])

    starts_fixture(ctx.owner.workspace, [
      %{
        "id" => "resolve-conflicts",
        "workflow" => "resolve-conflicts",
        "when" => %{"event" => "change.conflicted"}
      }
    ])

    {1, _rows} =
      Repo.update_all(from(r in DispatchRun, where: r.id == ^api_run.id),
        set: [
          list_entry_id: start_id("resolve-conflicts"),
          stage_entry: nil,
          loop_entry: nil,
          workflow: "resolve-conflicts"
        ]
      )

    body = ctx |> take(work_item) |> taken!()
    assert body["run"]["run_id"] == api_run.run_id
  end

  describe "a run that cannot start" do
    test "waits for its harness, and the member has the work item since the first take", ctx do
      work_item = taken_in_fixture(ctx.owner)
      queued = newest_run(work_item)

      body = ctx |> take(work_item) |> taken!()
      assert body["waits_for"] == "harness"
      refute Map.has_key?(body, "run")
      assert stored(queued).state == :waiting
      assert %{member_since: since} = stored(work_item)

      read!(queued, "explore-a-ticket")
      assert %{"run" => %{"run_id" => run_id}} = ctx |> take(work_item) |> taken!()
      assert run_id == queued.run_id
      assert stored(work_item).member_since == since
    end

    test "waits for the place that a run of another work item holds", ctx do
      other = waiting!(ctx.owner)
      assert %{"run" => _run} = ctx |> take(other) |> taken!()
      work_item = waiting!(ctx.owner)

      change =
        Apiary.DeliveryFixtures.seen_change_request_fixture(ctx.owner.organisation.id,
          write_path: "sale-price"
        )

      {2, _rows} =
        Repo.update_all(
          from(r in DispatchRun, where: r.work_item_id in ^[other.id, work_item.id]),
          set: [named_change_request_id: change.id]
        )

      assert {:ok, :ok} =
               Repo.transact(fn ->
                 {:ok, Apiary.Dispatches.WritePlace.take(stored(newest_run(other)))}
               end)

      assert %{"waits_for" => "write_place"} = ctx |> take(work_item) |> taken!()
      assert stored(work_item).member_id == ctx.scope.user.id
    end

    test "whose input cannot be formed ends as at a claim, and the stage says so", ctx do
      work_item = waiting!(ctx.owner)
      queued = newest_run(work_item)

      {1, _rows} =
        Repo.update_all(from(w in WorkItem, where: w.id == ^work_item.id), set: [item_id: nil])

      body = ctx |> take(work_item) |> taken!()
      refute Map.has_key?(body, "run")
      refute Map.has_key?(body, "waits_for")
      assert body["stage"]["state"] == "escalated"
      assert %{state: :ended, end_cause: :ticket_gone} = stored(queued)
      assert stored(work_item).member_id == ctx.scope.user.id
    end

    test "whose documents pass the claim's limit is 503, and changes nothing", ctx do
      work_item = waiting!(ctx.owner)
      on_exit(fn -> Application.delete_env(:apiary, Apiary.Dispatches.Handover) end)
      Application.put_env(:apiary, Apiary.Dispatches.Handover, answer_limit: 200)
      ctx |> take(work_item) |> refused!(503, %{"error" => "unavailable"})
      assert stored(work_item).member_id == nil
      assert stored(newest_run(work_item)).state == :waiting
    end

    test "is none at a gate, and the member has the work item", ctx do
      work_item = explore_gate_fixture(ctx.owner)
      body = ctx |> take(work_item) |> taken!()
      assert body["stage"]["state"] == "at_gate"
      refute Map.has_key?(body, "run")
      refute Map.has_key?(body, "waits_for")
      assert stored(work_item).member_id == ctx.scope.user.id
    end
  end

  describe "a refusal gives the member nothing" do
    test "of a work item that they do not reach, or that is not there", ctx do
      %{scope: stranger} = sign_up_fixture()
      theirs = waiting!(stranger)
      number = theirs.number + 1000

      for body <- [%{}, %{"work_item_number" => number}] do
        ctx |> take(theirs, body) |> refused!(404, %{"error" => "not_found"})
      end

      assert stored(theirs).member_id == nil
    end

    test "of a work item that another member has", ctx do
      work_item = waiting!(ctx.owner)
      with_member!(work_item, ctx.owner.user, ~U[2026-12-01 10:00:00.123456Z])

      ctx
      |> take(work_item)
      |> refused!(409, %{
        "error" => "work_item_taken",
        "member" => User.short_name(ctx.owner.user.email),
        "since" => "2026-12-01T10:00:00Z"
      })

      assert stored(newest_run(work_item)).state == :waiting
    end

    test "of a closed work item", ctx do
      work_item = waiting!(ctx.owner)
      {:ok, _closed} = Apiary.WorkItems.close(ctx.owner, stored(work_item))
      ctx |> take(work_item) |> refused!(409, %{"error" => "work_item_closed"})
      assert stored(work_item).member_id == nil
    end

    test "in a workspace, or in a target, set to Enforce", ctx do
      %{work_item: work_item, targets: [web, api], runs: [web_run, api_run]} =
        in_targets!(ctx.owner, ["acme/shop-web", "acme/shop-api"])

      {:ok, _mode} = Policy.set_mode(ctx.owner, web, "enforce")

      ctx
      |> take(work_item)
      |> refused!(409, %{"error" => "enforced", "scope" => "target", "target" => "acme/shop-web"})

      {:ok, "enforce"} = Policy.set_mode(ctx.owner, "enforce")

      for address <- [address(web), address(api)] do
        ctx
        |> take(work_item, %{"address" => address})
        |> refused!(409, %{"error" => "enforced", "scope" => "workspace"})
      end

      assert stored(work_item).member_id == nil
      assert Enum.map([web_run, api_run], &stored(&1).state) == [:waiting, :waiting]

      # The other target observes.
      {:ok, "observe"} = Policy.set_mode(ctx.owner, "observe")

      assert %{"run" => %{"run_id" => run_id}} =
               ctx |> take(work_item, %{"address" => address(api)}) |> taken!()

      assert run_id == api_run.run_id
    end

    test "in a target set to Enforce, where the first target's run cannot start yet", ctx do
      %{work_item: work_item, targets: [_web, api], runs: [web_run, api_run]} =
        in_targets!(ctx.owner, ["acme/shop-web", "acme/shop-api"])

      {:ok, _mode} = Policy.set_mode(ctx.owner, api, "enforce")

      {1, _rows} =
        Repo.update_all(from(h in RunHarness, where: h.dispatch_run_id == ^web_run.id),
          set: [state: :pending, origin: nil]
        )

      # The run in the target that observes is waited for; the other is never the person's.
      body = ctx |> take(work_item) |> taken!()
      assert body["waits_for"] == "harness"
      refute Map.has_key?(body, "run")
      assert Enum.map([web_run, api_run], &stored(&1).state) == [:waiting, :waiting]

      read!(web_run, "plan-the-build")
      assert %{"run" => %{"run_id" => run_id}} = ctx |> take(work_item) |> taken!()
      assert run_id == web_run.run_id
      assert stored(api_run).state == :waiting
    end

    @tag needs: [:workflow_model, :factory, :secrets, :organisation_policy]
    test "in an organisation that requires Enforce, for a run with no target too", ctx do
      work_item = waiting!(ctx.owner)
      queued = newest_run(work_item)

      {1, _rows} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^queued.id), set: [target_id: nil])

      {1, _rows} =
        Repo.update_all(from(w in WorkItem, where: w.id == ^work_item.id),
          set: [target_collection_external_ref: nil, target_system: nil, target_path: nil]
        )

      {:ok, _policy} = ApiaryPro.OrganisationPolicy.set_floor(ctx.owner, true)
      assert Policy.get_mode(ctx.owner) == "observe"

      ctx
      |> take(work_item)
      |> refused!(409, %{"error" => "enforced", "scope" => "workspace"})

      assert stored(work_item).member_id == nil
      assert stored(queued).state == :waiting
    end

    test "while a machine has a run of the work item", ctx do
      work_item = waiting!(ctx.owner)
      queued = newest_run(work_item)

      for state <- [:claimed, :handed_over] do
        {1, _rows} =
          Repo.update_all(from(r in DispatchRun, where: r.id == ^queued.id), set: [state: state])

        ctx
        |> take(work_item)
        |> refused!(409, %{
          "error" => "run_active",
          "run_id" => queued.run_id,
          "workspace" => "#{ctx.owner.organisation.slug}/#{ctx.owner.workspace.slug}"
        })
      end

      assert stored(work_item).member_id == nil
    end

    test "where the number is of several workspaces, until the member says which", ctx do
      %{scope: other} = sign_up_fixture()
      %{token: token} = invitation_fixture(other, %{"email" => ctx.scope.user.email})
      {:ok, _membership} = Apiary.Organisations.accept_invitation(ctx.scope.user, token)

      here = waiting!(ctx.owner)
      there = waiting!(other)

      {_count, _rows} =
        Repo.update_all(from(w in WorkItem, where: w.id in ^[here.id, there.id]),
          set: [number: 4321]
        )

      number = %{"work_item_number" => 4321}
      names = for s <- [ctx.owner, other], do: "#{s.organisation.slug}/#{s.workspace.slug}"

      ctx
      |> take(here, number)
      |> refused!(409, %{"error" => "several_workspaces", "workspaces" => Enum.sort(names)})

      body =
        ctx |> take(here, Map.put(number, "workspace", List.last(names))) |> taken!()

      assert body["work_item"]["id"] == there.public_id

      ctx
      |> take(here, Map.put(number, "workspace", "acme/nowhere"))
      |> refused!(404, %{"error" => "not_found"})
    end
  end

  describe "the request" do
    test "of another form is 400, and changes nothing", ctx do
      work_item = waiting!(ctx.owner)

      for changes <- [
            %{"time" => nil},
            %{"version" => 2},
            %{"runtime" => nil},
            %{"runtime" => "Claude"},
            %{"work_item_number" => 0},
            %{"work_item_number" => nil},
            %{"ticket" => "SHOP-12"},
            %{"workspace" => "acme"},
            %{"address" => %{"path" => "acme/shop"}}
          ] do
        ctx |> take(work_item, changes) |> refused!(400, %{"error" => "invalid_request"})
      end

      assert stored(work_item).member_id == nil
    end

    test "is accepted once, within 300 seconds of its time", ctx do
      work_item = waiting!(ctx.owner)

      body = %{
        "version" => 1,
        "time" => body_time(),
        "work_item_number" => work_item.number,
        "runtime" => "claude"
      }

      assert %{"run" => _run} = ctx |> post_take(body) |> taken!()

      for sent <- [body, %{body | "time" => body_time(-301)}, %{body | "time" => body_time(301)}] do
        conn = post_take(ctx, sent)
        assert json_response(conn, 401) == %{"error" => "unauthorized"}
        assert get_resp_header(conn, "x-qory-signature-ed25519") == []
      end
    end

    test "over its limit is 413, and with a member key of no log-in 401", ctx do
      over = String.duplicate(" ", RawBody.max_bytes(:member) + 1)
      assert json_response(post_take(ctx, over), 413) == %{"error" => "payload_too_large"}

      %{access_key: key, secret: seed} = old_member_key_fixture(ctx.scope)
      conn = take(%{ctx | key: {key, seed}}, waiting!(ctx.owner))
      assert json_response(conn, 401) == %{"error" => "unauthorized"}
    end
  end
end
