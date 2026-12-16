defmodule Apiary.WorkflowEndToEnd do
  @moduledoc """
  The gateway, the run API and the readers of the end-to-end tests of the workflow model
  (`Apiary.WorkflowEndToEndTest`, `Apiary.ProcessesEndToEndTest`): a gateway claims,
  attaches and ends each run of a work item and signs every run API request through the
  whole endpoint. Each function takes the test's context: `place`, the handover place
  (`Apiary.DispatchedRunsFixtures.handover_place_fixture/2`), and `work_item`.
  """

  import ExUnit.Assertions
  import Ecto.Query, only: [from: 2]
  import Phoenix.ConnTest, only: [build_conn: 0, json_response: 2, response: 2]
  import Apiary.ContractFixtures

  alias Apiary.{Dispatches, Repo}
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Harnesses.RunHarness
  alias Apiary.Runs.{Projector, Run}
  alias Apiary.Stages.GateDecision
  alias Apiary.WorkItems.WorkItem

  @doc "Sets the application's setting `key` to `value` until the test ends."
  def put_env(key, value) do
    previous = Application.fetch_env(:apiary, key)
    Application.put_env(:apiary, key, value)

    ExUnit.Callbacks.on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:apiary, key, value)
        :error -> Application.delete_env(:apiary, key)
      end
    end)
  end

  ## The process

  @doc """
  Creates the workspace's type `pull-request`, and sets the template of the process
  version `version` to deliver it after the gate, as the software factory's template has
  it.
  """
  def delivers!(scope, version) do
    {:ok, _type} =
      Apiary.Artifacts.create_type(scope, scope.workspace, %{
        "name" => "pull-request",
        "base_view" => "structured",
        "json_schema" => %{"type" => "object"}
      })

    delivered = %{
      "name" => "pull-request",
      "base_view" => "structured",
      "deliver" => %{"send" => "after_gate"},
      "json_schema" => %{"type" => "object"}
    }

    template = %{"commit" => String.duplicate("a", 40), "artifact_types" => [delivered]}
    version |> Ecto.Changeset.change(template: template) |> Repo.update!()
  end

  ## The gateway

  @doc """
  The pool claims the oldest waiting run, the machine redeems its run code, the gateway
  attaches the run and posts its start, as `ApiaryWeb.Contract.ClosedWorkItemRunTest`
  does. Returns the run id the run API path uses, the registered run and its run of the
  queue.

  A run of a stage's workflow other than explore-a-ticket waits for its harness walk
  (`Apiary.Harnesses.WalkJob`), which reads the harness through the adapters and which
  the suite does not run. Its row is written resolved (`walk!/2`), with `walk` the
  changes to the row, so the claim takes the run. The walk itself is not under test.
  """
  def claim!(ctx, walk \\ []) do
    {key, seed} = ctx.place.gateway_key
    walk!(ctx, walk)

    assert {:ok, %{run_code: _code} = claimed} =
             Apiary.DispatchedRunsFixtures.walked_claim(ctx.place.key, Dispatches.now())

    run_key = Apiary.DispatchedRunsFixtures.redeemed_run_key!(claimed.run_code)
    run_id = claimed.registered.node_run_id

    attach = Jason.encode!(attach_body(run_key))
    assert signed_attach(build_conn(), key.key_id, seed, run_id, attach).status == 200
    :ok = Dispatches.dispatched(ctx.place.key, claimed.dispatch.public_id, %{external: nil})

    {_subject, started} = first_events(run_id)
    assert response(signed_post(build_conn(), key.key_id, seed, started), 202) == ""
    project!(claimed.registered.id)

    %{
      run_id: run_id,
      id: claimed.registered.id,
      number: Repo.get!(Run, claimed.registered.id).number,
      dispatch_run_id: claimed.registered.dispatch_run_id
    }
  end

  @doc """
  Writes the pending harness walk of each waiting run of the work item resolved, with the
  origin `:none` and `changes` (`Apiary.DispatchedRunsFixtures.walk_resolved!/2`).
  """
  def walk!(ctx, changes \\ []) do
    for %DispatchRun{state: :waiting} = run <- runs(ctx.work_item),
        Repo.get_by!(RunHarness, dispatch_run_id: run.id).state == :pending,
        do: Apiary.DispatchedRunsFixtures.walk_resolved!(run, changes)

    :ok
  end

  @doc """
  The gateway posts the run's exit, `succeeded` unless `state:` is set.
  """
  def end_run!(ctx, run, opts \\ []) do
    {key, seed} = ctx.place.gateway_key
    state = Keyword.get(opts, :state, "succeeded")
    exit_code = if state == "succeeded", do: 0, else: 1

    exited =
      wire_event(run.run_id, 4, "run.exited", %{"state" => state, "exit_code" => exit_code})

    assert response(signed_post(build_conn(), key.key_id, seed, [exited]), 202) == ""
    project!(run.id)

    assert %DispatchRun{state: :ended} = Repo.get!(DispatchRun, run.dispatch_run_id)
  end

  @doc "The documents that the claim gave the run, decoded."
  def documents(run), do: Jason.decode!(Repo.get!(Run, run.id).run_documents)

  @doc "Projects the events of the registered run `run_id`."
  def project!(run_id) do
    assert {:ok, %Run{}} = Projector.project(Repo.get!(Run, run_id))
  end

  ## The run API, signed under the gateway's key through the whole endpoint

  @doc "A signed GET of the run's `path` under `/v1/runs/<run_id>`."
  def read!(ctx, run, path) do
    {key, seed} = ctx.place.gateway_key
    conn = signed_get(build_conn(), key.key_id, seed, "/v1/runs/#{run.run_id}" <> path)
    assert signed_answer?(conn)
    conn
  end

  @doc "A signed POST of `body`, as JSON, to the run's `path` under `/v1/runs/<run_id>`."
  def write!(ctx, run, path, body) do
    {key, seed} = ctx.place.gateway_key

    conn =
      signed_post(build_conn(), key.key_id, seed, Jason.encode!(body),
        target: "/v1/runs/#{run.run_id}" <> path,
        content_type: "application/json",
        delivery: nil
      )

    assert signed_answer?(conn)
    conn
  end

  @doc "The body of a push of one file, `content` encoded as JSON unless it is a binary."
  def push_body(type, filename, content) do
    content = if is_binary(content), do: content, else: Jason.encode!(content)

    %{
      "type" => type,
      "files" => [
        %{
          "filename" => filename,
          "content_type" => content_type(filename),
          "content_base64" => Base.encode64(content)
        }
      ]
    }
  end

  defp content_type(filename) do
    if String.ends_with?(filename, ".md"), do: "text/markdown", else: "application/json"
  end

  @doc "qory's request after a session, or before the first one; returns the answer."
  def next!(ctx, run, body), do: json_response(write!(ctx, run, "/next-session", body), 200)

  @doc "The request after the session `session`, which succeeded, on a base that is current."
  def ended(session),
    do: %{"session" => session, "state" => "succeeded", "reason" => nil, "base" => "current"}

  @doc "The run stores the verdict `body`."
  def verdict!(ctx, run, body) do
    stored = json_response(write!(ctx, run, "/verdict", body), 201)
    assert %{"type" => "verdict", "name" => "main"} = stored["artifact"]
    stored
  end

  ## Reading

  @doc "The work item, read again."
  def reload(work_item), do: Apiary.Stages.at_row(Repo.get!(WorkItem, work_item.id))

  @doc "Asserts the work item's stage, its state and its round."
  def assert_place(work_item, stage_id, state, round) do
    assert {work_item.stage_id, work_item.stage_state, work_item.stage_round} ==
             {stage_id, state, round}
  end

  @doc "The runs of the work item's queue, in order."
  def runs(work_item),
    do:
      Repo.all(
        from r in DispatchRun,
          where: r.work_item_id == ^work_item.id,
          order_by: [r.take_in, r.attempt]
      )

  @doc "The newest run of the work item's queue."
  def newest_run(work_item), do: work_item |> runs() |> List.last()

  @doc "The newest run of the work item of the test's context, waiting."
  def waiting(ctx) do
    assert %DispatchRun{state: :waiting} = run = newest_run(ctx.work_item)
    run
  end

  @doc "The gate decisions of the work item at `stage_id`, oldest first."
  def decisions(work_item, stage_id),
    do:
      Repo.all(
        from d in GateDecision,
          where: d.work_item_id == ^work_item.id and d.stage_id == ^stage_id,
          order_by: d.inserted_at
      )
end
