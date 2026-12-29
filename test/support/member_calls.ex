defmodule ApiaryWeb.MemberCalls do
  @moduledoc """
  Test helpers for the work items and runs that a member has in a program on their
  computer: the member's calls as qory sends them, signed with the key of a log-in from
  the terminal, through the whole endpoint, and work items whose runs wait for a take.
  """

  import ExUnit.Assertions
  import Ecto.Query, only: [from: 2]
  import Phoenix.ConnTest, only: [build_conn: 0, json_response: 2]

  import Apiary.ContractFixtures
  import Apiary.DispatchedRunsFixtures, only: [walk_resolved!: 2]
  import Apiary.StagesFixtures
  import Apiary.WorkItemsFixtures, only: [destination_fixture: 2]

  alias Apiary.AccessKeys.AccessKey
  alias Apiary.Accounts.Scope
  alias Apiary.Adapters.Collection
  alias Apiary.ChangeRequests.ChangeRequest
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Nodes.Node
  alias Apiary.{Processes, Repo, Stages}
  alias Apiary.Runs.{Run, Target}
  alias Apiary.WorkItems.{WorkItem, WorkItemTarget}
  alias ApiaryWeb.Contract.SignedRequest

  @explore "st_r79kph11eg"
  @build "st_6ns22c4pav"

  @doc "The id of the stage Build of `save_build!/3`."
  def build, do: @build

  @doc "The id of the stage Explore."
  def explore, do: @explore

  @doc "The key of a log-in from the terminal of the scope's person, with its seed."
  def login(scope) do
    %{access_key: key, secret: seed} = Apiary.AccessKeysFixtures.login_key_fixture(scope)
    {key, seed}
  end

  @doc """
  The time of a request in Unix seconds: a second that no request of the test had, as a
  request sent again needs a new time.
  """
  def request_time do
    # The second before the last one sent, whatever the clock did in between.
    time = Process.get({__MODULE__, :next}) || SignedRequest.now()
    Process.put({__MODULE__, :next}, time - 1)
    time
  end

  @doc "`request_time/0`, or the time `offset` seconds from now, as a body has it."
  def body_time(offset \\ nil) do
    time = if offset, do: SignedRequest.now() + offset, else: request_time()
    time |> DateTime.from_unix!() |> DateTime.to_iso8601()
  end

  @doc "A take of `work_item`; `changes` change the body, nil removes a member."
  def take(ctx, work_item, changes \\ %{}) do
    %{
      "version" => 1,
      "time" => body_time(),
      "work_item_number" => work_item && work_item.number,
      "runtime" => "claude"
    }
    |> Map.merge(changes)
    |> Map.reject(fn {_name, value} -> is_nil(value) end)
    |> then(&member_post(ctx, "/v1/work-items/take", &1))
  end

  @doc "A POST of `body` to `target`, signed with the member's key of `ctx`."
  def member_post(ctx, target, body) do
    {key, seed} = ctx.key
    body = if is_binary(body), do: body, else: Jason.encode!(body)

    signed_post(build_conn(), key.key_id, seed, body,
      target: target,
      content_type: "application/json",
      delivery: nil
    )
  end

  @doc "A POST to the run API for the run `run_id`, in `session`, with a time that is new."
  def run_post(ctx, run_id, path, body, session \\ 1) do
    member_post(ctx, "/v1/runs/#{run_id}#{path}?session=#{session}&time=#{request_time()}", body)
  end

  @doc "A GET of the run API for the run `run_id`, in the session 0."
  def run_get(ctx, run_id, path) do
    {key, seed} = ctx.key
    signed_get(build_conn(), key.key_id, seed, "/v1/runs/#{run_id}#{path}?session=0")
  end

  @doc "The signed answer with `status`, decoded."
  def signed!(conn, status) do
    body = json_response(conn, status)
    assert signed_answer?(conn)
    body
  end

  @doc "The run's push of `verdict` in `session`, then the request after it, decoded."
  def session_ends!(ctx, run_id, session, verdict, report \\ %{}) do
    if verdict do
      conn = run_post(ctx, run_id, "/verdict", verdict, session)
      assert conn.status in [200, 201], conn.resp_body
    end

    report =
      Map.merge(%{"session" => session, "state" => "succeeded", "reason" => nil}, report)

    ctx |> run_post(run_id, "/next-session", report, session) |> signed!(200)
  end

  @doc "A work item taken in, whose run waits, its harness read."
  def waiting!(scope) do
    work_item = taken_in_fixture(scope)
    read!(newest_run(work_item), "explore-a-ticket")
    work_item
  end

  @doc "The harness of `run`, read as the file of its target, with the workflow `workflow`."
  def read!(run, workflow) do
    walk_resolved!(run,
      origin: :file,
      workflow: workflow,
      access_level: :write,
      target_version: String.duplicate("b", 40)
    )
  end

  @doc "The row as stored."
  def stored(%struct{id: id}), do: Repo.get!(struct, id)

  @doc "The place that the documents of the run `run_id` let it write, as a report has it."
  def write_place(run_id) do
    %{"write_place" => %{"collection" => collection, "ref" => ref}} =
      Repo.get_by!(Run, node_run_id: run_id).run_documents |> Jason.decode!()

    %{"collection" => collection, "write_path" => ref}
  end

  @doc "The run record of a run of the queue."
  def record(%DispatchRun{id: id}), do: Repo.get_by!(Run, dispatch_run_id: id)

  @doc "The runs of the queue of `work_item` at the stage `stage_id`, oldest first."
  def stage_runs(work_item, stage_id),
    do:
      Repo.all(
        from r in DispatchRun,
          where: r.work_item_id == ^work_item.id and r.stage_id == ^stage_id,
          order_by: r.attempt
      )

  @doc """
  Saves the process of the scope's workspace: Explore, then Build, with the workflows
  plan-the-build and implement-changes and a person's gate, which run as sessions of one
  run, or as runs apart with `shared_run: false` in `build`; then the stages of `later`,
  at a person's gate each.
  """
  def save_build!(scope, build \\ %{}, later \\ []) do
    stage = fn id, name, workflows, extra ->
      Map.merge(
        %{
          "id" => id,
          "name" => name,
          "inputs" => [],
          "sequence" => Enum.map(workflows, &%{"workflow" => &1}),
          "outputs" => [],
          "gate" => %{"kind" => "person", "approvers" => "members"}
        },
        extra
      )
    end

    saved =
      Processes.save(scope, scope.workspace, %{
        "schema" => "qory.process/v1",
        "machine" => "default",
        "stages" => [
          stage.(@explore, "Explore", ["explore-a-ticket"], %{
            "outputs" => [%{"type" => "proposal", "required" => true}]
          }),
          stage.(
            @build,
            "Build",
            ["plan-the-build", "implement-changes"],
            Map.merge(%{"shared_run" => true}, build)
          )
          | Enum.map(later, &Map.merge(stage.(&1["id"], &1["name"], [], %{}), &1))
        ]
      })

    assert match?({:ok, _version}, saved) or match?({:error, [%{error: :unchanged}]}, saved)
    :ok
  end

  @doc """
  A work item of `scope` in Build (`save_build!/3`), in the targets with `paths`, one run
  each that waits with its harness read, the first queued first.
  """
  def in_targets!(scope, paths, build \\ %{}, later \\ []) do
    :ok = save_build!(scope, build, later)
    work_item = explore_gate_fixture(scope)
    targets = for path <- paths, do: destination_fixture(scope, %{path: path})

    {:ok, _work_item} =
      WorkItemTarget.set(
        Repo.get!(WorkItem, work_item.id),
        Enum.map(targets, &{&1, "The part of #{&1.path}."})
      )

    {:ok, work_item} = Stages.approve(scope, work_item, nil, expect_stage: @explore)
    runs = stage_runs(work_item, @build)
    assert Enum.map(runs, & &1.target_id) == Enum.map(targets, & &1.id)
    for run <- runs, do: read!(run, "plan-the-build")
    %{work_item: work_item, targets: targets, runs: runs}
  end

  @starts [
    %{"id" => "resolve-conflicts", "when" => %{"event" => "change.conflicted"}},
    %{"id" => "fix-checks", "when" => %{"event" => "change.checks_failed"}},
    %{"id" => "triage-review", "when" => %{"feedback" => "new"}}
  ]
  @event_kinds ~w(change.conflicted change.checks_failed change.review_commented)

  @doc """
  A work item of `scope` at the gate of Build (`save_build!/3`), with an open change
  request that a run opened, in a collection of an adapter that reports events
  (`change_event!/4`). Three processes start besides: resolve-conflicts on a conflict,
  fix-checks on failed checks and triage-review on feedback, each running the workflow of
  its name (`Apiary.StagesFixtures.start_id/1`). Returns the work item and the change
  request.
  """
  def at_build_gate!(scope, build \\ %{}) do
    :ok = save_build!(scope, build)
    starts_fixture(scope.workspace, Enum.map(@starts, &Map.put(&1, "workflow", &1["id"])))
    work_item = taken_in_fixture(scope)
    end_runs!(work_item)
    place_row!(work_item.id, stage_id: @build, stage_state: :at_gate)

    kinds = Enum.map(@event_kinds, &%{"kind" => &1, "label" => &1})
    adapter = from(n in Node, where: n.id == ^work_item.adapter_id)
    {1, _rows} = Repo.update_all(adapter, set: [event_kinds: kinds])
    %{external_ref: ref} = Repo.get_by!(Collection, adapter_id: work_item.adapter_id)

    change_request =
      Apiary.DeliveryFixtures.change_request_fixture(work_item,
        adapter_id: work_item.adapter_id,
        collection: ref,
        external_ref: "34"
      )

    {work_item, change_request}
  end

  @doc "The adapter's event of `kind` on `change_request`; `changes` change it."
  def change_event!(work_item, %ChangeRequest{} = change_request, kind, changes \\ %{}) do
    node = Repo.get!(Node, work_item.adapter_id)
    key_scope = %Scope{access_key: %AccessKey{node_id: node.id, node: node}}

    event = %{
      time: DateTime.utc_now(),
      kind: kind,
      key: "9a8b7c6d5e4f",
      state: :open,
      summary: "The change needs work.",
      subject: {:change_ref, change_request.collection, change_request.external_ref},
      comment: nil,
      url: nil
    }

    {:ok, :accepted} = Apiary.Facts.report(key_scope, Map.merge(event, changes))
    :ok
  end

  @doc "The address of a target, as a take has it."
  def address(%Target{system: system, path: path}), do: %{"system" => system, "path" => path}
end
