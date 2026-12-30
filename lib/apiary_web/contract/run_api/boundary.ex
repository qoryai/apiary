defmodule ApiaryWeb.Contract.RunApi.Boundary do
  @moduledoc false

  # The one place the run API calls the workflow model's modules: `Apiary.Artifacts`,
  # `Apiary.Stages` and the feature `workflow_model` of `Apiary.Features`.
  # `Apiary.Artifacts` and `Apiary.Features` are read from the application's configuration
  # at the call, so a test sets stubs:
  #
  #     config :apiary, ApiaryWeb.Contract.RunApi.Boundary,
  #       artifacts: Apiary.Artifacts,
  #       features: Apiary.Features
  #
  # `Apiary.Stages` is called directly, and it calls `Apiary.Artifacts` with no stub.
  #
  # The names and the return shapes are those of the workflow model's shared API. The
  # columns `workflow`, `stage_id` and `round` of `dispatch_runs` are nil for a run of the
  # queue outside the workflow model.

  alias Apiary.Artifacts.{Filename, Type}
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.WorkItems.WorkItem

  @feature :workflow_model

  defp module(name, default) do
    :apiary
    |> Application.get_env(__MODULE__, [])
    |> Keyword.get(name, default)
  end

  defp artifacts, do: module(:artifacts, Apiary.Artifacts)
  defp features, do: module(:features, Apiary.Features)

  ## The feature

  # on?/0 is whether the instance has the feature `workflow_model`. False where the
  # features module does not list it.
  @spec on?() :: boolean
  def on? do
    features = features()
    @feature in features.all() and features.on?(@feature)
  end

  # route_feature/0 is the feature the run API's routes belong to, as
  # `ApiaryWeb.Features.Routes` reads it: `workflow_model`.
  @spec route_feature() :: atom
  def route_feature, do: @feature

  ## The run's columns of the workflow model

  # workflow/1 and round/1 are the run's workflow and round now: for a run with sessions,
  # the workflow of its newest one (`Apiary.Stages.session_workflow/1`) and the round of
  # its newest one of the stage (`Apiary.Stages.newest_stage_session/1`), as the run's
  # columns keep only its first session's.
  @spec workflow(DispatchRun.t()) :: String.t() | nil
  def workflow(%DispatchRun{} = run), do: Apiary.Stages.session_workflow(run)

  @spec stage_id(DispatchRun.t()) :: String.t() | nil
  def stage_id(%DispatchRun{stage_id: stage_id}), do: stage_id

  # push_stage_id/2 is the stage a version the run pushes is made in
  # (`Apiary.Stages.run_stage_id/2`): the run's stage, or Explore's for a run of Explore
  # with none.
  @spec push_stage_id(DispatchRun.t(), WorkItem.t()) :: String.t() | nil
  def push_stage_id(%DispatchRun{} = run, %WorkItem{} = work_item),
    do: Apiary.Stages.run_stage_id(run, work_item)

  # verdict_stages/1 is the stage of the process of each run of a process's start among the
  # runs of the queue `ids` (`Apiary.Stages.start_run_stages/1`).
  @spec verdict_stages([Ecto.UUID.t()]) :: %{Ecto.UUID.t() => String.t() | nil}
  def verdict_stages([]), do: %{}
  def verdict_stages(ids), do: Apiary.Stages.start_run_stages(ids)

  @spec round(DispatchRun.t()) :: pos_integer | nil
  def round(%DispatchRun{} = run) do
    case Apiary.Stages.newest_stage_session(run) do
      nil -> run.round
      session -> session.round
    end
  end

  # can_return?/2 is whether a `changes-requested` verdict with no points returns the work
  # item from the run's current workflow entry, or stops it at the limit
  # (`Apiary.Stages.can_return?/2`).
  @spec can_return?(WorkItem.t(), DispatchRun.t()) :: boolean
  def can_return?(%WorkItem{} = work_item, %DispatchRun{} = run),
    do: Apiary.Stages.can_return?(work_item, run)

  ## Artifacts

  # name?/1 is whether `name` follows the rule of an artifact's type and name
  # (`Apiary.Artifacts.Type.name?/1`).
  @spec name?(term) :: boolean
  def name?(name), do: Type.name?(name)

  # standard?/1 is whether `name` is the name of a standard artifact type
  # (`Apiary.Artifacts.Type.standard_names/0`).
  @spec standard?(term) :: boolean
  def standard?(name), do: name in Type.standard_names()

  # filename?/1 is whether `name` is a filename an artifact's file may have
  # (`Apiary.Artifacts.Filename.valid?/1`).
  @spec filename?(term) :: boolean
  def filename?(name), do: Filename.valid?(name)

  @spec type(struct, String.t()) :: map | nil
  def type(workspace, name), do: artifacts().type(workspace, name)

  @spec push(term, struct, String.t(), [map], keyword) :: {:ok, map} | {:error, term}
  def push(actor, work_item, type, files, opts),
    do: artifacts().push(actor, work_item, type, files, opts)

  # withdrawable_type/1 is `:ok` where a run may withdraw a name of `type`, else the
  # refusal (`Apiary.Artifacts.withdrawable_type/1`).
  @spec withdrawable_type(map) :: :ok | {:error, {:withdraw, :type | :type_off}}
  def withdrawable_type(type), do: Apiary.Artifacts.withdrawable_type(type)

  # withdrawable_type/3 is `withdrawable_type/1`, and the refusal for a type that the run's
  # process version or the work item's marks `deliver`
  # (`Apiary.Artifacts.withdrawable_type/3`).
  @spec withdrawable_type(map, struct, struct) ::
          :ok | {:error, {:withdraw, :type | :type_off | :delivered}}
  def withdrawable_type(type, dispatch_run, work_item),
    do: Apiary.Artifacts.withdrawable_type(type, dispatch_run, work_item)

  @spec withdraw(term, struct, String.t(), keyword) :: {:ok, map} | {:error, term}
  def withdraw(actor, work_item, type, opts),
    do: artifacts().withdraw(actor, work_item, type, opts)

  @spec get_version!(String.t()) :: map
  def get_version!(id), do: artifacts().get_version!(id)

  @spec open_file(map) :: {:ok, Path.t() | Enumerable.t()} | {:error, term}
  def open_file(file), do: artifacts().open_file(file)

  ## Stages

  # The stage of `work_item` as its run `dispatch_run` reads it, in the run's process
  # version and its target (`Apiary.Runs.Target.dispatched/1`).
  @spec status(WorkItem.t(), DispatchRun.t()) :: map | nil
  def status(work_item, dispatch_run),
    do:
      Apiary.Stages.status(
        work_item,
        nil,
        dispatch_run.process_version_id,
        Apiary.Runs.Target.dispatched(dispatch_run.id)
      )

  # counted_verdicts/1 is each workflow's newest verdict of the work item that counts, with
  # its files, the newest first (`Apiary.Stages.counted_verdict_versions/1`).
  @spec counted_verdicts(WorkItem.t()) :: [map]
  def counted_verdicts(work_item), do: Apiary.Stages.counted_verdict_versions(work_item)

  # The document of the process version of `dispatch_run`, a run of `work_item`: the
  # workspace's current one for a run with none.
  @spec process_document(WorkItem.t(), DispatchRun.t()) :: map
  def process_document(_work_item, %DispatchRun{process_version_id: id}) when is_binary(id),
    do: Apiary.Processes.get_version!(id).document

  def process_document(work_item, _dispatch_run),
    do: Apiary.Processes.version_for(work_item).document

  # Whether the acceptance criteria are locked at the stage `stage_id` of `document`, the
  # work item's process document (`process_document/1`), as the work item page reads it
  # (`Apiary.Stages.NoteCriteria.locked?/2`); false for a work item in no stage.
  @spec criteria_locked?(map | nil, String.t() | nil) :: boolean
  def criteria_locked?(document, stage_id),
    do: Apiary.Stages.NoteCriteria.locked?(document, stage_id)

  # The inputs of `work_item` as its run `dispatch_run` reads them, as `status/2` reads
  # the stage.
  @spec inputs(WorkItem.t(), DispatchRun.t()) :: [map]
  def inputs(work_item, dispatch_run),
    do:
      Apiary.Stages.inputs(
        work_item,
        dispatch_run.process_version_id,
        Apiary.Runs.Target.dispatched(dispatch_run.id)
      )

  @spec artifact_index(WorkItem.t()) :: [map]
  def artifact_index(work_item), do: Apiary.Stages.artifact_index(work_item)

  # The notes of the work item as the run of the queue `dispatch_run` reads them, nil for
  # any run (`Apiary.Stages.run_notes/2`).
  @spec notes(WorkItem.t(), Apiary.Dispatches.DispatchRun.t() | nil) :: [map]
  def notes(work_item, dispatch_run \\ nil),
    do: Apiary.Stages.run_notes(work_item, dispatch_run)

  # The open records of the work item's open change requests, and of the one that the run
  # of the queue `dispatch_run` names (`Apiary.Facts.Reader.open/2`), oldest first.
  @spec open_facts(WorkItem.t(), Apiary.Dispatches.DispatchRun.t()) :: [map]
  def open_facts(work_item, dispatch_run),
    do: Apiary.Facts.Reader.open(work_item, run: dispatch_run)

  # The id of the process that the run of the queue `dispatch_run` is a run of, nil for none
  # (`Apiary.Stages.run_process/1`).
  @spec run_process(Apiary.Dispatches.DispatchRun.t()) :: String.t() | nil
  def run_process(dispatch_run), do: Apiary.Stages.run_process(dispatch_run)

  # The failed checks of each of the open records `ids`, by the record's id
  # (`Apiary.Facts.Reader.failed_checks/1`).
  @spec failed_checks([Ecto.UUID.t()]) :: %{Ecto.UUID.t() => [map]}
  def failed_checks(ids), do: Apiary.Facts.Reader.failed_checks(ids)

  # The open change requests of the work item, and the one that the run of the queue
  # `dispatch_run` names, with their checks (`Apiary.Facts.Reader.change_requests/2`).
  @spec change_requests(WorkItem.t(), DispatchRun.t()) :: [map]
  def change_requests(work_item, dispatch_run),
    do: Apiary.Facts.Reader.change_requests(work_item, dispatch_run)

  # The commits the work item's earlier runs reported pushing (`Apiary.Runs.PushedCommit`).
  @spec pushed_commits(WorkItem.t(), Apiary.Runs.Run.t()) :: [map]
  def pushed_commits(work_item, run), do: Apiary.Runs.PushedCommit.for_run(work_item, run)
end
