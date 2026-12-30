defmodule Apiary.Dispatches.HarnessReads do
  # The live reads a claim makes of the Qory harness (`Apiary.Harnesses.Qory.git/0`) and
  # of the built-in harness (`Apiary.Harnesses.Builtin`), and what a failed read does to
  # the run. A claim reads the commit the `ref` of a run's base is at now, so the run's
  # documents have that commit (`Apiary.Dispatches.Handover`).
  #
  # **Outside the claim's transaction.** `prefetch/3` reads, before the claim locks
  # anything, the walks of the waiting runs the claim may take, without a lock, and
  # resolves each distinct address and ref once, in one read session of at most 10
  # seconds and 32 requests (`Apiary.Harnesses.PublicGit.session/3`). Inside the
  # transaction, `at_claim/3` reads only that map: a claim makes no network call between
  # its first lock and its commit. A base at a full commit id needs no read.
  # A successful read is kept for that claim alone: the next claim reads again.
  #
  # **The newest commit.** The Qory harness, the built-in harness and a harness repository
  # on a branch are read live, the first two from their public repository, a harness
  # repository as a run's walk reads it (`Apiary.Harnesses.Walk.base_commit/3`). A base at a
  # tag or a commit is at the commit its pin records. A run of a harness repository whose
  # branch moved since its walk has its harness walked again
  # (`Apiary.Harnesses.WalkJob.queue_again/2`), and a later claim takes it. A run of a
  # trial saved from the harness is at the commit the trial came from (`trial_commit/2`).
  #
  # **The process first.** Before the transaction, `prefetch/3` also saves the harness's
  # process as a version of each workspace that keeps its process at the latest, where
  # the branch moved (`Apiary.Processes.HarnessUpdate.follow_head/3`), and renews each
  # run it may take that waits on a version that is past (`Apiary.Stages.renew_run/1`),
  # but a start run, which runs on the version it was queued on. So a run starts under the newest process, and a run of a process that fails its
  # checks starts at the newest commit under the version that passed. A run that waits
  # while a comment on its work item's change requests came or changed picks the first
  # entry of its stage again (`Apiary.Stages.pick_first/1`): where that is another entry,
  # its harness is walked again, and a later claim takes it.
  #
  # **A failed read.**
  #
  #   * a branch, a tag or a commit the repository does not have (`ref_missing`): the run
  #     ends at once;
  #   * a read that timed out, met the host's limit on reads, found no host, or met a
  #     server error (`unreachable`, `rate_limited`, `server_error`): the run stays
  #     queued, and later claims read it again. Its walk records the time of the first
  #     such failure (`read_failed_at`), and of the last one (`updated_at`); once the
  #     reads still fail 10 minutes after the first, the run ends. A successful read
  #     clears `read_failed_at`;
  #   * a read the session's budget left no time or no request for (`late`,
  #     `no_calls`): the claim's limit, not the host's. The run stays queued, with no
  #     failure recorded;
  #   * any other failure: the run ends at once;
  #   * a harness repository's read that failed: a run whose harness was walked in the last
  #     10 minutes starts at that walk's commit. An older walk is made again, after 10
  #     minutes of failures that may pass, and at once after any other: the run starts at
  #     its commit, or ends with the walk's own reason;
  #   * a run whose walk the claim did not read before its transaction, queued since:
  #     the run stays queued for the next claim, with no failure recorded.
  #
  # **No read again within 30 seconds.** `prefetch/3` leaves out an address and ref whose
  # walks all have a failed read, the last one less than 30 seconds before: their runs
  # stay queued, as runs the claim did not read.
  #
  # A run that ends is ended by the claim, as one whose read failed
  # (`Apiary.Dispatches.Handover`): `harness_unresolved`, with the code `ref_missing` or
  # `harness_unreadable`.
  #
  # A test sets `config :apiary, Apiary.Dispatches.HarnessReads, read_ms: ms` or
  # `read_requests: n` (`Application.put_env/3`, in a module that is not async), to see
  # the session's time or requests run out.
  @moduledoc false

  import Ecto.Query

  alias Apiary.ChangeRequests.ChangeRequest
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Facts.Fact
  alias Apiary.Harnesses.{PublicGit, Qory, RunHarness, Walk, WalkJob}
  alias Apiary.Organisations.{Organisation, Workspace}
  alias Apiary.Processes.{HarnessUpdate, Version}
  alias Apiary.Runs.Run
  alias Apiary.WorkItems.WorkItem
  alias Apiary.{Processes, Repo}

  require Logger

  @read_ms 10_000
  @read_requests 32
  @wait_seconds 600
  @again_seconds 30

  @typedoc """
  What `prefetch/3` read: the commit of each address and ref it resolved, and of each base
  of a harness repository, for its organisation; and, for a workspace, the record of its
  harness's newest commit (`Apiary.Processes.HarnessUpdate.head_record/3`), or `:late`.
  """
  @type reads :: %{
          optional({String.t(), Qory.ref()} | {:repository, Ecto.UUID.t(), map}) =>
            {:ok, String.t()} | {:error, term} | {:failed, map} | {:retry, map},
          optional({:record, Ecto.UUID.t()}) => map | :late
        }

  @typedoc """
  What a claim does with a run's harness: `:none`, no live read for its walk; `{:ok,
  commit}`, the commit its documents have; `{:error, failure}`, the run ends; `:wait`, the
  run stays queued.
  """
  @type read :: :none | {:ok, String.t()} | {:error, Qory.failure()} | :wait

  @doc false
  # prefetch/3 is the reads of the walks of the waiting runs of `query`, the claim's
  # query of the next waiting run (`Apiary.Dispatches.waiting_query/5`), at most `max` of
  # them, read without a lock and before the claim's transaction, at `now`.
  @spec prefetch(Ecto.Query.t(), pos_integer, DateTime.t()) :: reads
  def prefetch(query, max, now) do
    waiting = exclude(exclude(query, :lock), :limit)
    renew_stale(waiting, max)
    pick_first(waiting, max)

    walks =
      Repo.all(
        from [run: r] in waiting,
          join: h in RunHarness,
          on: h.dispatch_run_id == r.id,
          where: h.state == :resolved and h.origin in [:setting, :builtin],
          limit: ^max,
          select: {h, r}
      )

    pairs =
      for {walk, run} <- walks,
          {:read, pair} <- [read_of(walk, run)],
          do: {pair, walk, run.workspace_id}

    reads =
      pairs
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
      |> Enum.reject(fn {_pair, walks} -> Enum.all?(walks, &failed_lately?(&1, now)) end)
      |> Enum.map(&elem(&1, 0))
      |> read_all()

    Map.merge(reads, follow(pairs, reads))
  end

  # Each run the claim may take that waits on a version that is past or dropped.
  defp renew_stale(waiting, max) do
    stale =
      Repo.all(
        from [run: r] in waiting,
          join: v in Version,
          on: v.id == r.process_version_id,
          where: v.status in [:past, :dropped],
          limit: ^max,
          select: r.id
      )

    for id <- stale, do: logged("a run was not renewed run=#{id}", &Apiary.Stages.renew_run/1, id)
  end

  # Each run the claim may take whose work item has a comment from outside that came,
  # cleared or was read since the run was queued, or that is unread again, as the run that
  # read it counts no more (`Apiary.Facts.Comments`).
  defp pick_first(waiting, max) do
    changed =
      from f in Fact,
        as: :fact,
        join: c in ChangeRequest,
        on: c.id == f.change_request_id,
        where: f.kind == "change.review_commented",
        where:
          f.updated_at > parent_as(:run).inserted_at or
            (is_nil(f.acted_at) and
               exists(Run.not_counted_dispatch_run(:fact, :acted_dispatch_run_id))),
        where:
          c.work_item_id == parent_as(:run).work_item_id or
            c.id == parent_as(:item).source_change_request_id,
        select: 1

    ids =
      Repo.all(
        from [run: r] in waiting,
          join: w in WorkItem,
          as: :item,
          on: w.id == r.work_item_id,
          where: not is_nil(r.stage_entry) and exists(changed),
          limit: ^max,
          select: r.id
      )

    for id <- ids,
        do: logged("a run's entry was not picked run=#{id}", &Apiary.Stages.pick_first/1, id)
  end

  defp read_all([]), do: %{}

  defp read_all(pairs) do
    ms = read_env(:read_ms, @read_ms)
    deadline = System.monotonic_time(:millisecond) + ms

    {repositories, public} = Enum.split_with(pairs, &match?({:repository, _, _}, &1))

    public =
      PublicGit.session(Qory.budget(ms, read_env(:read_requests, @read_requests)), fn ->
        Map.new(public, fn {git, ref} = pair -> {pair, Qory.resolve(git, ref)} end)
      end)

    # A repository past the claim's time is not read: its runs wait for a later claim.
    # In any order, so a slow one does not take the time of the same others each time.
    for {:repository, organisation_id, base} = pair <- Enum.shuffle(repositories),
        left = deadline - System.monotonic_time(:millisecond),
        left > 0,
        into: public do
      read = &Walk.base_commit(%Organisation{id: &1}, base, time_limit: left)
      words = "a harness was not read organisation=#{organisation_id}"
      {pair, logged(words, read, organisation_id) || {:retry, %{}}}
    end
  end

  # Takes the workspaces of `pairs` to the commits `reads` has, once each. A failure is a
  # line in the log: the workspace's runs start under the version it has. The records of
  # the commits that the workspaces' versions did not come from then, by workspace. A
  # workspace past the time of one claim's reads is `:late`: its runs wait for a later claim.
  defp follow(pairs, reads) do
    deadline = System.monotonic_time(:millisecond) + read_env(:read_ms, @read_ms)

    heads =
      for {pair, walk, workspace_id} <- pairs,
          {:ok, commit} <- [Map.get(reads, pair)],
          uniq: true,
          do: {workspace_id, walk.document["extends"]["git"], commit}

    for {workspace_id, git, commit} <- heads,
        %Workspace{} = workspace <- [Repo.get(Workspace, workspace_id)],
        record = followed(workspace, git, commit, deadline),
        into: %{},
        do: {{:record, workspace_id}, record}
  end

  defp followed(workspace, git, commit, deadline) do
    if System.monotonic_time(:millisecond) < deadline do
      logged(
        "the harness was not read workspace=#{workspace.id}",
        fn workspace ->
          :ok = HarnessUpdate.follow_head(workspace, git, commit)
          HarnessUpdate.head_record(workspace, git, commit)
        end,
        workspace
      )
    else
      :late
    end
  end

  # `fun` of `arg`; nil where it raises, with one line in the log, `words` first.
  defp logged(words, fun, arg) do
    fun.(arg)
  rescue
    exception ->
      Logger.error(
        "#{words} error=#{inspect(exception.__struct__)} " <>
          "message=#{inspect(Exception.message(exception))}"
      )

      nil
  end

  @doc false
  # at_claim/3 is what the claim does with the harness of `run`, which it holds locked,
  # by the map `reads` from `prefetch/3` alone, at `now` (the moduledoc). A first read
  # that timed out, met the host's limit or a server error is recorded on the run's walk,
  # and a successful read clears it.
  @spec at_claim(DispatchRun.t(), reads, DateTime.t()) :: read
  def at_claim(%DispatchRun{id: id} = run, reads, now) do
    walk =
      Repo.one(from h in RunHarness, where: h.dispatch_run_id == ^id and h.state == :resolved)

    ready? = not stale?(run) and reads[{:record, run.workspace_id}] != :late

    case ready? && walk && read_of(walk, run) do
      false -> :wait
      {:read, {:repository, _, _} = pair} -> at_head(run, walk, Map.fetch(reads, pair), now)
      {:read, pair} -> decided(walk, Map.fetch(reads, pair), now)
      {:commit, commit} -> {:ok, commit}
      _none -> :none
    end
  end

  @doc false
  # with_record/3 is `run`, which the claim takes with `read` (`at_claim/3`), with the
  # record of the harness commit it composes kept on it, where its process version came
  # from another commit (`Apiary.Processes.run_record/1`).
  @spec with_record(DispatchRun.t(), read, reads) :: DispatchRun.t()
  def with_record(%DispatchRun{id: id, workspace_id: workspace_id} = run, read, reads) do
    record =
      with %{"commit" => commit} = record <- Map.get(reads, {:record, workspace_id}),
           true <- commit == composed(run, read),
           true <- Processes.harness_template(run.process_version_id)["commit"] != commit do
        record
      else
        _none -> nil
      end

    if record != run.harness_record do
      {1, _rows} =
        Repo.update_all(from(r in DispatchRun, where: r.id == ^id), set: [harness_record: record])
    end

    %{run | harness_record: record}
  end

  # The commit the run composes: the one read, else the one its walk's pin records.
  defp composed(_run, {:ok, commit}), do: commit

  defp composed(run, :none) do
    case Repo.one(from h in RunHarness, where: h.dispatch_run_id == ^run.id) do
      %RunHarness{document: %{"extends" => %{"git" => git} = base}, pins: pins} ->
        Enum.find_value(pins, &(&1["git"] == git and &1["ref"] == base["ref"] and &1["at"]))

      _none ->
        nil
    end
  end

  defp composed(_run, _failed), do: nil

  # Whether the run waits on a version that is past or dropped, which became so after
  # `prefetch/3` renewed the claim's runs. A start run is not renewed: it runs on the
  # version it was queued on.
  defp stale?(%DispatchRun{process_version_id: nil}), do: false

  defp stale?(%DispatchRun{process_version_id: id} = run) do
    not Apiary.Stages.start_run?(run) and
      Repo.exists?(from v in Version, where: v.id == ^id and v.status in [:past, :dropped])
  end

  # A run of a harness repository: its walk's pin, where that is the branch's newest
  # commit; else its harness is walked again.
  defp at_head(run, walk, read, now) do
    case read do
      {:ok, {:ok, commit}} ->
        base = walk.document["extends"]
        if walk.read_failed_at, do: failed_at!(walk, read_failed_at: nil, updated_at: now)

        if %{"git" => base["git"], "ref" => base["ref"], "at" => commit} in walk.pins,
          do: :none,
          else: walk_again(run)

      {:ok, {:retry, _failure}} ->
        unread(run, walk, now)

      {:ok, {:failed, %{failure: failure}}}
      when failure in [:rate_limited, :fetch_failed, :adapter_failed] ->
        unread(run, walk, now)

      {:ok, {:failed, _failure}} ->
        if walked_lately?(walk, now), do: :none, else: walk_again(run)

      :error ->
        :wait
    end
  end

  # A walk of the last 10 minutes read the repository: where the claim's read fails, the
  # run starts at the commit of the walk's pin, so a read that always fails holds no run.
  defp walked_lately?(walk, now), do: DateTime.diff(now, walk.inserted_at) < @wait_seconds

  # A read that a later one can pass. A run whose walk is older waits, and is walked again
  # once the reads still fail after 10 minutes.
  defp unread(run, walk, now) do
    failed = {:error, {:unreadable, {:unreachable, PublicGit.request_seconds()}, nil}}

    cond do
      walked_lately?(walk, now) -> :none
      decided(walk, {:ok, failed}, now) == :wait -> :wait
      true -> walk_again(run)
    end
  end

  defp walk_again(run) do
    {:ok, _row} = WalkJob.queue_again(run, Apiary.Runs.Target.dispatched(run.id))
    :wait
  end

  defp decided(walk, {:ok, {:ok, commit}}, now) do
    if walk.read_failed_at, do: failed_at!(walk, read_failed_at: nil, updated_at: now)
    {:ok, commit}
  end

  # The session's budget, not the host: as a run the claim did not read.
  defp decided(_walk, {:ok, {:error, {:unreadable, cause, _hop}}}, _now)
       when cause in [:late, :no_calls],
       do: :wait

  defp decided(walk, {:ok, {:error, {:unreadable, cause, _hop}} = failed}, now) do
    cond do
      not passing?(cause) ->
        failed

      is_nil(walk.read_failed_at) ->
        failed_at!(walk, read_failed_at: now, updated_at: now)
        :wait

      DateTime.diff(now, walk.read_failed_at) < @wait_seconds ->
        failed_at!(walk, updated_at: now)
        :wait

      true ->
        failed
    end
  end

  defp decided(_walk, {:ok, {:error, _failure} = failed}, _now), do: failed
  defp decided(_walk, :error, _now), do: :wait

  defp failed_at!(walk, changes) do
    {1, _rows} = Repo.update_all(from(h in RunHarness, where: h.id == ^walk.id), set: changes)
  end

  # A failure that a later read can pass.
  defp passing?({:unreachable, _seconds}), do: true
  defp passing?(cause), do: cause in [:rate_limited, :server_error]

  # Whether the last failed read of `walk` (the moduledoc) is less than 30 seconds
  # before `now`.
  defp failed_lately?(%RunHarness{read_failed_at: nil}, _now), do: false

  defp failed_lately?(%RunHarness{updated_at: at}, now),
    do: DateTime.diff(now, at) < @again_seconds

  # What a claim reads for `walk`, of `run`: `{:read, pair}`, with the key of its read in
  # `reads`, for a base of the built-in harness, of the Qory harness at a branch or a tag,
  # or of a harness repository on a branch; `{:commit, commit}` for one of the Qory harness
  # at a full commit id, and for a trial saved from the harness (`trial_commit/2`); `:none`
  # for any other walk, whose base is at the commit its pin records.
  # shortcut: a run composes the newest commit, which can be another one than the commit
  # whose schema of type settings the save of its process checked
  # (`Apiary.Processes.check_type_settings/2`), and qory checks no run's type settings
  # against a schema; replace when a run's type settings are checked against the schema of
  # the commit it composes.
  defp read_of(
         %RunHarness{origin: origin, document: %{"extends" => %{"git" => git} = base}} = walk,
         run
       )
       when origin in [:setting, :builtin] do
    ref = base["ref"] || Qory.default_branch()
    branch? = walk.ref_kind in [:branch, nil] and not Qory.commit?(ref)

    cond do
      commit = origin == :setting and branch? and trial_commit(run, git) ->
        {:commit, commit}

      origin == :setting and git != Qory.git() ->
        if branch?, do: {:read, {:repository, run.organisation_id, base}}, else: :none

      Qory.commit?(ref) ->
        {:commit, ref}

      origin == :builtin ->
        {:read, {git, {:branch, ref}}}

      walk.ref_kind in [:branch, :tag] ->
        {:read, {git, {walk.ref_kind, ref}}}

      true ->
        {:read, {git, {:branch, ref}}}
    end
  end

  defp read_of(_walk, _run), do: :none

  # The commit that the trial `run` is of was saved from, of the harness at `git`; nil for
  # a run of no trial, and for a trial of edits, which takes the newest commit.
  defp trial_commit(%DispatchRun{process_version_id: id}, git) when is_binary(id) do
    case Repo.get(Version, id) do
      %Version{status: :trial, template: %{"commit" => commit, "git" => ^git}} -> commit
      _none -> nil
    end
  end

  defp trial_commit(_run, _git), do: nil

  defp read_env(key, default) do
    :apiary
    |> Application.get_env(__MODULE__, [])
    |> Keyword.get(key, default)
  end
end
