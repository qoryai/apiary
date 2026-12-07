defmodule Apiary.Dispatches.Built do
  @moduledoc false

  # The image a run that builds its target's environment image built, as the run reports
  # it in its record: the event
  # `dev.qory.run.built` (Forager's `events/run.built.schema.json`), with `image`, pinned
  # by its digest, its `size`, the `commit` it was built from and the `environment_ref`
  # the build read. `record/1` stores it, once a projection folded the event
  # (`Apiary.Runs.Projector`), in a separate transaction after the projection's passes
  # committed.
  #
  # ## Which run's image is stored
  #
  # Only a run registered for a run of the queue that builds
  # (`Apiary.Dispatches.DispatchRun.builds?/1`) and was handed over: `handed_over` or
  # `ended`, whatever its end cause. So an event that comes after the run's exit ended its
  # run of the queue, or after the lost-run check ended it, is stored as one that comes
  # before. The event of any other run, a run a node registered itself or a run of the
  # queue that builds nothing, is stored with the run's other events and records nothing.
  #
  # Of the run's events of that type, the one with the lowest sequence counts: the
  # contract has one at most. Its data is read as untrusted, as every event's is
  # (`Apiary.Runs.Fold`): `image` as the provisioner contract's `$defs/image`, a
  # lower-case name of at most 255 characters, `@sha256:` and 64 lower-case hexadecimal
  # digits; `size` an integer from 1 to 2^53 - 1; `commit` 40 or 64 lower-case
  # hexadecimal characters; `environment_ref` 1 to 200 characters with no U+0000; and
  # `environment_image`, when the event has it, of the form of `image`. An event that
  # breaks one of them records nothing.
  #
  # ## Where the image is
  #
  # The claim sent the run its destinations in the registry, in the `build` member of the
  # run's documents, which the registered run keeps as they were sent
  # (`runs.run_documents`, `Apiary.Dispatches.Handover`). The image's place, its name
  # before `@sha256:`, must be exactly the build's `image_destination`. An
  # `environment_image` the event has must be at exactly the build's
  # `environment_destination`, or be exactly the build's `environment_image`, the one the
  # build started from. An image elsewhere, another
  # organisation's, another instance's, another registry's or a path that only starts
  # with the destination, records nothing, and is logged as a warning with the run's
  # public id and the member, never the image. So is a report of a run whose documents
  # have no destination: one registered before the claim sent them. The destinations are
  # read from the documents (`sent/1`) and never made again, as the run's registry tokens
  # and path rules read them (`Apiary.Registry.RunAccess`): whether the claim sent an
  # `environment_destination` or an `environment_image` depends on whether a record of
  # the workspace had that environment image then, which another build's report or
  # end can change before this report.
  #
  # ## What is stored
  #
  # The build is recorded on the environment record of the run's collection and of the
  # CPU architecture its claim wrote (`environment_arch`), one record for every pool of
  # that architecture, as the provisioner's report of the image stored it before that
  # report left the provisioner contract (`Apiary.Environments.record_build/4`): the
  # image, its size, its commit, the `environment_ref` reported, as it is, the
  # `environment_image` reported, or none, `built_at`, the target it was built
  # for, the registered run's target, read from its registration labels by its
  # workspace's domain (`Apiary.Lingo.Domain.target/2`), the `environment_ref` its claim
  # gave the run to build (`built_ref`), and when (`built_queued_at`). The stored
  # `environment_image` is what a later build of the workspace with the same
  # environment image name is sent to start from (`Apiary.Registry.RunAccess`). A build
  # sent that name's destination may report another image under it than other records
  # have, as two builds that ran at once or a Rebuild do: each record keeps the one its
  # build reported, and a claim sends the one built last. The last failure and
  # `lost_ref` are cleared, and nothing is queued. Once the transaction commits, the
  # workspace's queue is told (`Apiary.Dispatches.broadcast/1`): a claim that listens
  # there takes a run that waited for that image (`Apiary.Environments.held/1`). The run
  # that built it is not given the image here: its gateway switches it to the image it
  # built, and its run configuration names none.
  #
  # A build whose run took its `environment_ref` before the run that made the record's
  # image took its (`Apiary.Environments.newer_build?/2`) leaves the record as it is, and
  # so does the build already on the record: the same image, made by the same run
  # (`Apiary.Environments.built_by?/2`). So a second call writes nothing again.
  # A projection calls it only in the pass that folds the report that counts, and a
  # rebuild of the run's projection never does (`Apiary.Runs.Projector`): an image
  # cleared because the registry lost it (`Apiary.Environments.forget_image/3`) is not
  # stored again.
  #
  # ## The build is over
  #
  # The same transaction sets `build_over_at` on the run of the queue that builds, where
  # it is not set yet and the run has not ended: when the record is written, when the
  # record is kept, and when the report is refused. From its commit, the runs held on the
  # build are let go (`Apiary.Environments.held/1`), and the next claim gives them the
  # stored image, or the build where no image serves them. Once the transaction commits,
  # the workspace's queue is told when it set `build_over_at`, as when it wrote the
  # record. An ended run keeps a nil `build_over_at`, so the line of its failed build
  # stays on the runs held on it (`Apiary.Stages.StopCause`).
  #
  # The receiver does not set it for a stored report (`Apiary.Runs.Ingest`): a claim
  # between the two commits would find no image and no live build, and build the image
  # again. Nor does it at the start of the run's first session while the run has a stored
  # report: so a building run that has a stored report and a nil `build_over_at` has a
  # report that is not recorded yet. The lost-run check records such a report once it was
  # received more than 10 seconds before (`sweep/2`), and the run's end records it in the
  # end's transaction (`record_locked/3`, `Apiary.Dispatches.RunEnd`), or, where the
  # record raises, sets `build_over_at` alone.
  #
  # **Locks.** The environment record of the run's workspace, collection and
  # architecture, `FOR UPDATE` (`Apiary.Environments.lock_record/3`), from the run of the
  # queue read without a lock, for its build's columns, which no write changes while it
  # is handed over or ended, as the end of a building run holds it last
  # (`Apiary.Dispatches.RunEnd`): so the store and the end of the same run take turns at
  # the record. Then the run of the queue, by the write of its `build_over_at`, after the
  # record, as the end takes them. A refused report locks the run of the queue alone.
  # `record_locked/3` locks nothing: the end holds the record and the run of the queue
  # already, in that order, and its upsert's conflict target is the record held. The end
  # runs it under a savepoint.

  import Ecto.Query, only: [from: 2]

  require Logger

  alias Apiary.{Environments, Repo}
  alias Apiary.Adapters.Wire, as: AdapterWire
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Environments.Record
  alias Apiary.Lingo.Domain
  alias Apiary.Organisations.Workspace
  alias Apiary.Runs.{Event, Run}

  @built "dev.qory.run.built"
  @prebuild DispatchRun.prebuild()
  @build "build"
  @max_size 9_007_199_254_740_991
  @max_ref 200
  # The reports one lost-run check records at most (`sweep/2`); the rest wait for the next.
  @sweep_limit 100
  # The provisioner contract's `$defs/image`, whose name is at most 255 characters: with
  # the digest's 72 after it, at most 327 in all, held before the pattern is matched.
  @image ~r/\A(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]*[a-z0-9])?)*(?::[0-9]{1,5})?\/)?[a-z0-9]+(?:(?:[._]|__|-+)[a-z0-9]+)*(?:\/[a-z0-9]+(?:(?:[._]|__|-+)[a-z0-9]+)*)*@sha256:[0-9a-f]{64}\z/
  @max_image_bytes 327
  @commit ~r/\A(?:[0-9a-f]{40}|[0-9a-f]{64})\z/

  # type/0 is the event's type.
  @doc false
  @spec type() :: String.t()
  def type, do: @built

  # record/1 stores the image the building `run` reported (the moduledoc): `:recorded`
  # when the record was written, `:kept` when the record already had that build or a
  # newer one, `:refused` for a report that fails its check (`check/2`), and `:none`
  # when the run has no such event. Each but `:none` ends the build of a run that has not
  # ended, in the same transaction (the moduledoc, The build is over).
  @doc false
  @spec record(Run.t()) :: :recorded | :kept | :refused | :none
  def record(%Run{id: run_id, dispatch_run_id: dispatch_run_id} = run)
      when is_binary(dispatch_run_id) do
    {:ok, {recorded, told}} =
      Repo.transact(fn ->
        {:ok,
         record_with(
           run,
           fn -> Repo.get!(Run, run_id) end,
           &lock_held/1,
           Apiary.Dispatches.now()
         )}
      end)

    Apiary.Dispatches.broadcast(told)
    recorded
  end

  def record(%Run{id: run_id}) do
    case reported(run_id) do
      {:ok, _data} -> :refused
      :none -> :none
    end
  end

  # record_locked/3 is `record/1` inside the transaction of the end of `run`
  # (`Apiary.Dispatches.RunEnd`), which locked `held`, the environment record of the run's
  # collection and architecture, then the run of the queue, then `run`: it locks nothing
  # more, sets `build_over_at` to `now`, and tells no workspace, as the end tells the
  # run's workspace once it commits.
  @doc false
  @spec record_locked(Run.t(), Record.t(), DateTime.t()) :: :recorded | :kept | :refused | :none
  def record_locked(%Run{dispatch_run_id: id} = run, %Record{} = held, %DateTime{} = now)
      when is_binary(id) do
    unless Repo.in_transaction?(),
      do: raise(ArgumentError, "a build's report is recorded inside the end's transaction")

    {recorded, _told} = record_with(run, fn -> run end, fn _dispatch_run -> held end, now)
    recorded
  end

  # sweep/2 records the reports of the building runs still handed over whose build is not
  # over and whose report was received before `before`, as no projection recorded them
  # (the moduledoc, The build is over), at most `limit`, each by `record/1`. One that
  # raises is logged by its run and `error_words/2`, and the rest are still recorded. The
  # lost-run check calls it (`Apiary.Runs.Liveness`).
  @doc false
  @spec sweep(DateTime.t(), pos_integer()) :: :ok
  def sweep(%DateTime{} = before, limit \\ @sweep_limit) do
    from(r in Run,
      as: :run,
      join: d in DispatchRun,
      on: d.id == r.dispatch_run_id,
      where: fragment("? = 'handed_over'", d.state),
      where: d.step != ^@prebuild and not is_nil(d.environment_ref),
      where: is_nil(d.build_over_at),
      where:
        exists(
          from e in Event,
            where: e.run_id == parent_as(:run).id and e.type == @built,
            where: e.received_at < ^before
        ),
      order_by: d.id,
      limit: ^limit
    )
    |> Repo.all()
    |> Enum.each(&sweep_one/1)
  end

  defp sweep_one(%Run{id: id} = run) do
    _recorded = record(run)
    :ok
  rescue
    error ->
      Logger.error(
        "a build's report was not recorded run=#{id} #{error_words(error, __STACKTRACE__)}"
      )
  end

  @doc false
  # error_words/2 is what a log line says of `error`, an exception the record of a report
  # raised with `stacktrace`: its module, then the SQLSTATE of a database error, or else
  # the top frame of `stacktrace` with the arity in place of the arguments, so that an
  # error in the code shows in the log. Neither has a value of the row, which a message or
  # an argument can have.
  @spec error_words(Exception.t(), Exception.stacktrace()) :: String.t()
  def error_words(%Postgrex.Error{postgres: %{code: code, pg_code: sqlstate}}, _stacktrace),
    do: "error=Postgrex.Error sqlstate=#{sqlstate} code=#{code}"

  def error_words(error, stacktrace),
    do: "error=#{inspect(error.__struct__)} at=#{inspect(top_frame(stacktrace))}"

  defp top_frame([{module, function, args, location} | _rest]) when is_list(args),
    do: Exception.format_stacktrace_entry({module, function, length(args), location})

  defp top_frame([{function, args, location} | _rest]) when is_list(args),
    do: Exception.format_stacktrace_entry({function, length(args), location})

  defp top_frame([entry | _rest]), do: Exception.format_stacktrace_entry(entry)
  defp top_frame([]), do: "unknown"

  # The record of the report of `run`, read by `read_run`, on the record `held` answers
  # for its run of the queue: what `record/1` answers, and the workspaces to tell, those
  # whose queue changed.
  defp record_with(
         %Run{id: run_id, public_id: public_id, dispatch_run_id: id},
         read_run,
         held,
         now
       ) do
    with {:ok, data} <- reported(run_id),
         run = read_run.(),
         {:ok, dispatch_run, build} <- checked(run, data) do
      stored = store(held.(dispatch_run), dispatch_run, run, build)
      over = build_over(id, now)

      {stored,
       if(stored == :recorded, do: Enum.uniq([dispatch_run.workspace_id | over]), else: over)}
    else
      :none ->
        {:none, []}

      {:refused, why} ->
        warn(public_id, why)
        {:refused, build_over(id, now)}
    end
  end

  defp lock_held(%DispatchRun{} = dispatch_run),
    do:
      Environments.lock_record(
        dispatch_run.workspace_id,
        dispatch_run.source_collection_id,
        dispatch_run.environment_arch
      )

  @typedoc """
  Why a report fails its check, with the values a reader needs to see why:

    * `:not_build`: the run is not a run that builds, handed over, with a pool and a
      collection.
    * `{:form, member}`: the event's `member` breaks its rules, the first of `image`,
      `size`, `commit`, `environment_ref` and `environment_image` that does.
    * `{:image_place, reported, expected}`: the image's place, its name before
      `@sha256:`, is `reported`, not the run's `image_destination`, `expected`.
    * `{:environment_image, reported, {:destination, place}}`: the environment image's
      place is `reported`, not the run's `environment_destination`, `place`.
    * `{:environment_image, reported, {:image, image}}`: the environment image is
      `reported`, not the run's `environment_image`, `image`, the one the build started
      from.
    * `:no_destination`: the run's documents have no `build` with a destination.

  A reported value passed the event's rules, so it is an image or a place of the form of
  the provisioner contract's `$defs/image`.
  """
  @type refusal ::
          :not_build
          | {:form, String.t()}
          | {:image_place, String.t(), String.t()}
          | {:environment_image, String.t(), {:destination | :image, String.t()}}
          | :no_destination

  # check/2 is the check of `data`, the data of the report of `run`, that `record/1`
  # makes before it stores the image (the moduledoc), the one check both use: `:ok`, or
  # `{:refused, why}`. It reads the run's run of the queue, without a lock, the data and
  # the run's documents, and logs nothing. A run's page also checks the report of a run
  # of the step `prebuild` from before with it, whose documents have the destinations at
  # their top level: `record/1` stores nothing of such a run.
  @doc false
  @spec check(Run.t(), map) :: :ok | {:refused, refusal}
  def check(%Run{} = run, data) do
    case checked(run, data, &shown/1) do
      {:ok, _dispatch_run, _build} -> :ok
      {:refused, _why} = refused -> refused
    end
  end

  # The run's run of the queue, read by `read`, and the build, or why the report is
  # refused.
  defp checked(%Run{dispatch_run_id: id} = run, data, read \\ &building/1) do
    with %DispatchRun{} = dispatch_run <- is_binary(id) && read.(id),
         {:ok, build} <- build(data),
         :ok <- placed(run, build) do
      {:ok, dispatch_run, build}
    else
      falsy when falsy in [nil, false] -> {:refused, :not_build}
      {:error, member} -> {:refused, {:form, member}}
      {:refused, _why} = refused -> refused
    end
  end

  # The data of the run's event of this type with the lowest sequence, or :none.
  defp reported(run_id) do
    case Repo.one(
           from e in Event,
             where: e.run_id == ^run_id and e.type == @built,
             order_by: [asc: e.sequence],
             limit: 1,
             select: e.data
         ) do
      nil -> :none
      data -> {:ok, data}
    end
  end

  # The run of the queue `id` when it builds and was handed over, read without a lock; nil
  # otherwise.
  defp building(id) do
    Repo.one(
      from d in DispatchRun,
        where: d.id == ^id and d.step != ^@prebuild and not is_nil(d.environment_ref),
        where: fragment("? IN ('handed_over', 'ended')", d.state),
        where: not is_nil(d.pool_id) and not is_nil(d.source_collection_id)
    )
  end

  # `building/1`, or a run of the step `prebuild` from before, for a run's page.
  defp shown(id) do
    Repo.one(
      from d in DispatchRun,
        where: d.id == ^id and (d.step == ^@prebuild or not is_nil(d.environment_ref)),
        where: fragment("? IN ('handed_over', 'ended')", d.state),
        where: not is_nil(d.pool_id) and not is_nil(d.source_collection_id)
    )
  end

  # The event's data held to its rules (the moduledoc): `{:ok, build}`, or
  # `{:error, member}` for the first member that breaks them. The build's
  # `environment_image` is nil where the event has none.
  defp build(%{} = data) do
    with {:ok, image} <- member(data, "image", &image?/1),
         {:ok, size} <- member(data, "size", &(is_integer(&1) and &1 in 1..@max_size//1)),
         {:ok, commit} <- member(data, "commit", &(is_binary(&1) and Regex.match?(@commit, &1))),
         {:ok, ref} <-
           member(
             data,
             "environment_ref",
             &(is_binary(&1) and AdapterWire.text?(&1, 1, @max_ref))
           ),
         {:ok, environment_image} <- environment_image(data) do
      {:ok,
       %{
         image: image,
         size: size,
         commit: commit,
         environment_ref: ref,
         environment_image: environment_image
       }}
    end
  end

  # Data that is no object has none of the members, so its first, `image`, breaks them.
  defp build(_data), do: {:error, "image"}

  defp member(data, member, valid?) do
    value = data[member]
    if valid?.(value), do: {:ok, value}, else: {:error, member}
  end

  defp environment_image(%{"environment_image" => _image} = data),
    do: member(data, "environment_image", &image?/1)

  defp environment_image(_data), do: {:ok, nil}

  defp image?(image),
    do:
      is_binary(image) and byte_size(image) <= @max_image_bytes and
        Regex.match?(@image, image)

  # :ok when the build's images are where the run's documents sent them (the moduledoc),
  # `{:refused, why}` otherwise.
  defp placed(%Run{} = run, build) do
    case sent(run) do
      {:ok, image_destination, environment} ->
        cond do
          place(build.image) != image_destination ->
            {:refused, {:image_place, place(build.image), image_destination}}

          not environment_placed?(build.environment_image, environment) ->
            {:refused,
             {:environment_image, reported(build.environment_image, environment), environment}}

          true ->
            :ok
        end

      :error ->
        {:refused, :no_destination}
    end
  end

  # sent/1 is the destinations in the `build` of the documents the claim sent `run`
  # (`runs.run_documents`): `{:ok, image_destination, environment}`, with
  # `{:destination, place}` or `{:image, image}`, or :error for a run whose documents
  # have none. A run of the step `prebuild` from before had them at the top level of its
  # documents. The registry tokens and path rules of a build read them too
  # (`Apiary.Registry.RunAccess`).
  @doc false
  @spec sent(map) ::
          {:ok, String.t(), {:destination | :image, String.t()}} | :error
  def sent(%{run_documents: documents}) when is_binary(documents) do
    case Jason.decode(documents) do
      {:ok, decoded} when is_map(decoded) -> build_sent(Map.get(decoded, @build, decoded))
      _no_documents -> :error
    end
  end

  def sent(_run), do: :error

  defp build_sent(%{"image_destination" => image_destination} = decoded)
       when is_binary(image_destination) do
    case decoded do
      %{"environment_destination" => place} when is_binary(place) ->
        {:ok, image_destination, {:destination, place}}

      %{"environment_image" => image} when is_binary(image) ->
        {:ok, image_destination, {:image, image}}

      _neither ->
        :error
    end
  end

  defp build_sent(_no_destination), do: :error

  # What the run reported of its environment image, as the documents set it: its place
  # for a destination, the image itself for the image the build started from.
  defp reported(image, {:destination, _place}), do: place(image)
  defp reported(image, {:image, _sent}), do: image

  defp environment_placed?(nil, _environment), do: true
  defp environment_placed?(image, {:destination, place}), do: place(image) == place
  defp environment_placed?(image, {:image, sent}), do: image == sent

  # An image's place: its name before `@sha256:`. The image matched `@image`, so its name
  # has no `@`.
  defp place(image), do: image |> String.split("@", parts: 2) |> hd()

  # A report refused for where its images are is logged with the run's public id and the
  # member, never the image.
  defp warn(public_id, {:image_place, _reported, _expected}),
    do: warn(public_id, "image", "is not at the run's image_destination")

  defp warn(public_id, {:environment_image, _reported, _expected}),
    do: warn(public_id, "environment_image", "is not the environment image the run was sent")

  defp warn(public_id, :no_destination),
    do:
      warn(public_id, "image", "cannot be checked: the run's documents have no image_destination")

  defp warn(_public_id, :not_build), do: :ok
  defp warn(_public_id, {:form, _member}), do: :ok

  defp warn(public_id, member, why) do
    Logger.warning("a build's report was not recorded: its #{member} #{why} (run #{public_id})")
  end

  # The build recorded on `held`, the record locked first, unless the record has a newer
  # build or this one already.
  defp store(held, dispatch_run, run, build) do
    if Environments.newer_build?(held, dispatch_run) or
         (Environments.built_by?(held, dispatch_run) and held.image == build.image) do
      :kept
    else
      :ok =
        Environments.record_build(dispatch_run, build, built_target(run), Apiary.Dispatches.now())

      :recorded
    end
  end

  # The build of the run of the queue `id` is over at `now` (the moduledoc), where it
  # builds, has not ended and its build is not over yet: the ids of the workspaces whose
  # queue changed, none or its one. A run that builds nothing, a run whose first session
  # started first, and an ended run are left as they are.
  defp build_over(id, now) do
    {_count, workspace_ids} =
      Repo.update_all(
        from(d in DispatchRun,
          where: d.id == ^id and d.step != ^@prebuild and not is_nil(d.environment_ref),
          where: is_nil(d.build_over_at) and fragment("? <> 'ended'", d.state),
          select: d.workspace_id
        ),
        set: [build_over_at: now]
      )

    workspace_ids
  end

  # The registered run's target, read from its registration labels by its workspace's
  # domain: the target of its handover.
  defp built_target(%Run{workspace_id: workspace_id, registration_labels: labels}) do
    case Domain.target(Repo.get!(Workspace, workspace_id), labels) do
      {:ok, target} -> target
      :none -> nil
    end
  end
end
