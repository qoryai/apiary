defmodule Apiary.Runs.Diagnostics do
  @moduledoc """
  A run's diagnostics: one JSON document about one run, the document of the diagnostics
  contract (`priv/contract/diagnostics/v1/diagnostics.schema.json`, vendored from the
  integrations at the commit in `test/fixtures/contract/diagnostics/v1/.contract-ref`),
  `version` 1. The run page's Copy diagnostics copies it, and
  `GET /v1/runs/<run id>/diagnostics`, signed with a diagnostics key, answers with it. The
  same key lists the instance's runs, one page at a time, with `GET /v1/runs`, to find
  the run id (`Apiary.Runs.RunList`, the run list of the same contract).

  **The earlier events.** `GET /v1/runs/<run id>/diagnostics?events_before=<sequence>`
  answers with a page in place of the document (`encode_events/3`, the contract's
  `events.schema.json`): `version`, `events`, the latest events below that sequence, and
  `events_omitted`, the number of earlier ones left out. The events are those of the
  document, with the same limits, and the page has no other member. A run that a member has
  and a run whose events the retention removed have an empty page with 0 omitted. The run
  page's Copy diagnostics has no such page.

  **What it contains.** `instance`, the product's name in the edition and the version;
  `run`, the run's id, state, reason, exit, times, organisation, workspace, step,
  workflow, work item, target (its row's in the queue while the run has none, with
  `scope`, the target as the scope of `GET /v1/variables`, and `change_kinds`, the kinds of
  change its adapter lists, an empty list where it lists none), gateway, machine type, model keys, the names of its variables,
  and the versions of qory and Forager it ran (`qory_version`, `forager_version`, as
  stored, absent when the run's events named none); `queue`, the state and end cause of
  the run's row in its workspace's queue, the names a waiting row still waits for
  (`waits_for_variables`, as the run page reads them, Apiary.Runs.Waiting), and the run
  it continues (`continues`, Apiary.Dispatches.Pause);
  `dispatches`, the dispatch whose claim registered the run, at most one, with the
  starter's release reason; `preparation`, the run's steps from the machine's start on
  (`Apiary.Runs.Preparation`), each with its whole output, and why it stopped; `events`,
  the run's last events, at most `max_events/0`, with `events_omitted`; `log`, the run's
  output that belongs to no step, its last `max_log_bytes/0` bytes, with `truncated`;
  `machine_logs`; and `leaked_secrets`, the secrets found in the run's text when it was
  stored, with `leaked_secrets_omitted` (`Apiary.Runs.LeakedSecrets`); and `outputs`, the
  versions the run stored, oldest first, without the withdrawn ones, each with its id,
  its artifact's type, its `delivery` once Qory Apiary tried to send it, and a failed
  delivery's `reason`, with its `detail` where one is stored. A secret of a
  machine log is listed only in a document with `machine_logs`. Each member is written
  from the run's columns one by one, so a column marked `redact: true` on the run (the run
  key, the run code's hash, the registry credential's hash) is never in it, and the
  variables appear by name alone. A value outside its pattern in the contract is left
  out, as a member the run has not got is.

  **A run that a member has** in a program on their computer has no machine, no gateway and
  no events. Its `run` has `member_session`, when the member took it and the program, and
  neither the member nor the computer. The document has no machine type, no model keys, no
  log, no machine logs, no events and no dispatch, also when a machine claimed the run's row
  before.

  **The model keys.** `run.model_keys` lists the keys the run was given
  (`Apiary.Runs.ModelKey`), in their order, an empty list for a run given none. It does
  not show which key a session used. Each item has `credential`, the name the run's
  events use for the key, and `default`, true on the run's default model provider
  credential. An item may have `provider`, the provider's name, and `name`, the label a
  person gave the key (`label` of `Apiary.Secrets.Value`), for a key that has one. Both
  are read when the document is built. `provider` is left out once the provider is
  deleted, and `name` once the key or the provider is deleted. `credential` contains the
  provider's public id, as the run's events do. No part of a key's value, no hint, no
  email of a sign-in and no id of a key or an account is written into an item;
  `provider` and `name` are text a person typed.

  **Who reads what.** The reader is a person who reads the run and its log (`run.read`
  and `run.read_log`; the caller checks both), or a diagnostics key, which reads as the
  instance (`Apiary.AccessKeys.diagnostics_scope/1`). Either reads the log and the steps'
  output. A person, an instance admin too, reads no `provider` and no `name` of a model
  key whose provider belongs to another organisation than the run's, as the run's pages
  show neither; a diagnostics key reads both. `machine_logs` is there for an instance
  admin, who may read the instance (`instance.read`, asked in the instance's
  organisation, `Apiary.Access.in_instance/1`), and for a diagnostics key. The events are
  read as the run page reads them; the `dev.qory.run.log` events are left out, as their
  output is in `log` and in the steps' output already, and so are the
  `dev.qory.session.transcript` events, the chunks of a runtime session's transcript.
  `log` and `events` are also left out once the retention removed them
  (`runs.log_pruned_at`, `runs.events_pruned_at`).

  **Text.** Every text member is the stored text as it is: valid UTF-8, each byte that
  is not part of it replaced by U+FFFD, and no U+0000, also replaced by U+FFFD; keys of
  an event's data and strings at any depth in it too. A secret printed into the run's
  output stays in the document, so that the reader sees it, and is listed in
  `leaked_secrets`.

  **Its size.** The encoded document is at most `max_bytes/0` bytes. The members other
  than the events are written first. While they are larger than that, the log loses its
  first part (`truncated` true), then each machine log, then each step's output, the
  first step first, each keeping its last part (`truncated` true). A step's output is
  whole otherwise. `outputs` is never cut: it counts in the size, so the texts are cut to
  make room for it. The events then take what is left, the latest first, so the oldest are
  the ones left out, counted in `events_omitted`. Reading the events costs at most what the document can
  hold: their sizes are read first, and only the events that fit are read whole.
  """

  import Ecto.Query, only: [from: 2, dynamic: 1, dynamic: 2]

  alias Apiary.{Access, AccessKeys, Repo}
  alias Apiary.AccessKeys.AccessKey
  alias Apiary.Accounts.Scope
  alias Apiary.Artifacts.Version
  alias Apiary.Connections.Connection
  alias Apiary.Contract.Query
  alias Apiary.Dispatches.{Dispatch, DispatchRun, MachineLogs}
  alias Apiary.Harnesses.RunHarness
  alias Apiary.Nodes.Node
  alias Apiary.Organisations.{Organisation, Workspace}
  alias Apiary.Runs.{Event, LeakedSecrets, LogChunk, ModelKey, Preparation, Record, Run, Target}
  alias Apiary.Secrets.Value
  alias Apiary.WorkItems.WorkItem

  @max_bytes 8 * 1024 * 1024
  @max_events 5_000
  @max_log_bytes 4 * 1024 * 1024
  # The log is read from its end in pages of this many chunks.
  @log_page 500
  # The events' sizes are read in pages of this many.
  @event_page 1_000
  # What an event's members other than its data take, at most, encoded, beside its data.
  @event_frame 200
  # What the document's `events` and `events_omitted` members and the commas between the
  # events may add to the size measured without them.
  @slack 64

  @log_event "dev.qory.run.log"
  # The chunks of a runtime session's transcript, which a continuation reads and the
  # document never has (`Apiary.Runs.Transcript`).
  @transcript_event "dev.qory.session.transcript"

  @code ~r/\A[a-z][a-z0-9_]{0,63}\z/
  @step ~r/\A[a-z][a-z_]{0,39}\z/
  @workflow ~r/\A[a-z][a-z0-9-]{0,54}\z/
  @variable ~r/\A[A-Za-z_][A-Za-z0-9_]{0,127}\z/
  # A target as the scope of `GET /v1/variables`: two slugs and the target's id.
  @scope ~r/\A[a-z0-9](?:[a-z0-9-]{0,38}[a-z0-9])?\/[a-z0-9](?:[a-z0-9-]{0,38}[a-z0-9])?\/tg_[0-9a-hjkmnp-tv-z]{16}\z/
  # A target's collection ref, and its address: a host name and a path.
  @collection_ref ~r/\A[^\x00]{1,200}\z/u
  @host_name ~r/\A[a-z0-9.-]{1,253}\z/
  @address_path ~r/\A[^\x00-\x1f\x7f]{1,200}\z/u
  @machine_name ~r/\A[^\x00-\x1f\x7f]{1,100}\z/u
  @int32 -2_147_483_648..2_147_483_647

  @typedoc "The document: a map with string keys, as JSON has it."
  @type document :: %{String.t() => term}

  @typedoc """
  Who reads the document: a person's scope, in the run's workspace, or `:instance`, a
  diagnostics key, which reads as the instance.
  """
  @type reader :: Scope.t() | :instance

  @doc "max_bytes/0 is the most bytes the encoded document holds: 8 MiB."
  @spec max_bytes() :: pos_integer
  def max_bytes, do: @max_bytes

  @doc "max_events/0 is the most events the document holds: 5,000."
  @spec max_events() :: pos_integer
  def max_events, do: @max_events

  @doc "max_log_bytes/0 is the most bytes of the log the document holds: 4 MiB."
  @spec max_log_bytes() :: pos_integer
  def max_log_bytes, do: @max_log_bytes

  @doc """
  encode/3 is the document about `run` for `scope`, encoded as JSON, at most
  `max_bytes/0` bytes: for the person of `scope`, or, for the scope of a diagnostics key,
  as the instance. The caller has read `run` under the scope, and checked that a person
  reads its log.

  `opts`: `now`, the document's time (the current time).
  """
  @spec encode(Run.t(), Scope.t(), keyword) :: String.t()
  def encode(%Run{} = run, %Scope{} = scope, opts \\ []) do
    run
    |> document(reader(scope), opts)
    |> Jason.encode!()
  end

  defp reader(%Scope{access_key: %AccessKey{} = key} = scope) do
    if AccessKeys.diagnostics_scope(key) == :instance, do: :instance, else: scope
  end

  defp reader(%Scope{} = scope), do: scope

  @doc """
  events_before/1 is the value of `events_before` in `query`, the raw query string:
  `{:ok, sequence}`, `{:ok, nil}` for a query without it, or `{:error, "events_before"}` for
  a value outside `Apiary.Contract.Query.number/1` and for the parameter given twice. Any
  other parameter is ignored.
  """
  @spec events_before(String.t()) :: {:ok, pos_integer | nil} | {:error, String.t()}
  def events_before(query) when is_binary(query) do
    # The raw query is read, since Plug keeps only the last value of a name given twice.
    values =
      for pair <- String.split(query, "&"),
          {"events_before", value} <- [Query.pair(pair)],
          do: value

    with [value] <- values,
         {:ok, sequence} <- Query.number(value) do
      {:ok, sequence}
    else
      [] -> {:ok, nil}
      _refused -> {:error, "events_before"}
    end
  end

  @doc """
  encode_events/3 is the page of the events of `run` below the sequence `before`, encoded as
  JSON, at most `max_bytes/0` bytes (`:max_bytes` in `opts` sets another bound, for a test
  of the cut). Every reader of the document reads the same events, so it takes no reader.
  """
  @spec encode_events(Run.t(), pos_integer, keyword) :: String.t()
  def encode_events(%Run{} = run, before, opts \\ []) when is_integer(before) do
    max_bytes = Keyword.get(opts, :max_bytes, @max_bytes)
    page = %{"version" => 1}

    if events?(run) do
      events = from e in events_query(run), where: e.sequence < ^before
      put_events(page, events, max_bytes)
    else
      Map.merge(page, %{"events" => [], "events_omitted" => 0})
    end
    |> Jason.encode!()
  end

  @doc """
  document/3 is the document about `run` for `reader`, as a map, whose encoding is at
  most `max_bytes/0` bytes (`:max_bytes` in `opts` sets another bound, for a test of the
  cut). `opts`: `now`, the document's time (the current time).
  """
  @spec document(Run.t(), reader, keyword) :: document
  def document(%Run{} = run, reader, opts \\ []) do
    now = Keyword.get_lazy(opts, :now, &DateTime.utc_now/0)
    max_bytes = Keyword.get(opts, :max_bytes, @max_bytes)

    run =
      run
      |> Repo.preload([:organisation, :workspace, :gateway, :dispatch_run, target: :adapter],
        force: true
      )
      |> with_row_target()

    dispatch = dispatch(run)

    {scope, machine_logs?} =
      case reader do
        :instance -> {Scope.for_instance(run.organisation, run.workspace), true}
        %Scope{} = scope -> {scope, reads_instance?(scope)}
      end

    machine_log = if(machine_logs? and dispatch, do: machine_log(dispatch))

    {leaked, leaked_omitted} =
      LeakedSecrets.read(run, dispatch,
        machine_logs: machine_logs?,
        machine_log: machine_log && machine_log.text,
        events: events_query(run)
      )

    member? = Run.member?(run)

    base =
      %{
        "version" => 1,
        "time" => time(now),
        "instance" => instance(),
        "run" => run_member(run, dispatch, reader),
        "dispatches" => if(dispatch, do: [dispatch_member(dispatch)], else: []),
        "preparation" => preparation(scope, run, max_bytes),
        "leaked_secrets" => Enum.map(leaked, &leaked_member/1),
        "leaked_secrets_omitted" => leaked_omitted,
        "outputs" => outputs(run)
      }
      |> put("queue", queue(run.dispatch_run, run))
      |> put("log", if(is_nil(run.log_pruned_at) and not member?, do: log(run)))
      |> put("machine_logs", if(machine_logs? and not member?, do: machine_logs(machine_log)))
      # The events and `events_omitted` are added after the fit, in `@slack` and what is
      # left.
      |> fit(max_bytes - @slack)

    if events?(run), do: put_events(base, events_query(run), max_bytes), else: base
  end

  # Whether the person of `scope` may read the instance (`instance.read`), asked in the
  # instance's organisation, as the database has it now: an instance admin.
  defp reads_instance?(scope) do
    Access.authorize(Access.in_instance(scope), :"instance.read", Access.instance_organisation()) ==
      :ok
  end

  ## The members

  defp instance do
    version =
      case Application.spec(:apiary, :vsn) do
        nil -> "unknown"
        vsn -> to_string(vsn)
      end

    %{"edition" => text(Apiary.ProductName.edition_name()), "version" => text(version)}
  end

  defp run_member(%Run{} = run, dispatch, reader) do
    %{
      "id" => run.public_id,
      "state" => run.state,
      "created_at" => time(run.inserted_at),
      "organisation" => %{"slug" => organisation_slug(run.organisation)},
      "workspace" => %{"id" => workspace_id(run.workspace)}
    }
    |> put("reason", code(run.reason))
    |> put("exit_state", if(run.exit_state in Run.states(), do: run.exit_state))
    |> put("exit_reason", code(run.exit_reason))
    |> put("exit_code", exit_code(run.exit_code))
    |> put("started_at", time(run.started_at))
    |> put("exited_at", time(run.exited_at))
    |> put("step", run.dispatch_run && matching(run.dispatch_run.step, @step))
    |> put("workflow", workflow(run.dispatch_run))
    |> put("work_item", work_item(run.dispatch_run))
    |> put("target", target(run))
    |> put("gateway", run.gateway && run.gateway.public_id)
    |> put_place(run, dispatch, reader)
    |> put("variables", variables(run.registration_variables))
    |> put("qory_version", nonempty(run.qory_version))
    |> put("forager_version", nonempty(run.forager_version))
  end

  # Where the run ran: the machine type and the model keys, or, for a run that a member has
  # in a program on their computer, the member's session, which does not show the member.
  defp put_place(member, %Run{member_since: %DateTime{} = since} = run, _dispatch, _reader),
    do:
      Map.put(member, "member_session", %{"since" => time(since), "runtime" => run.member_program})

  defp put_place(member, run, dispatch, reader) do
    member
    |> Map.put("model_keys", model_keys(run, reader))
    |> put("machine", machine(dispatch, run.dispatch_run))
  end

  # The machine type the run used, as `type`: the type of its dispatch's claim answer,
  # else the type its queued run has, with the name of the machine type whose key is that
  # value today. Nil where neither has a type, or the run has the type `default` of a run
  # queued before machine types.
  defp machine(dispatch, dispatch_run) do
    keys = [dispatch && dispatch.machine_type, dispatch_run && dispatch_run.machine_type]

    with key when is_binary(key) <- Enum.find(keys, &Apiary.MachineTypes.MachineType.key?/1) do
      put(%{"type" => key}, "name", Apiary.MachineTypes.get(key) |> type_name())
    end
  end

  defp type_name(%Apiary.MachineTypes.MachineType{name: name}),
    do: name |> text() |> matching(@machine_name)

  defp type_name(nil), do: nil

  # The model keys the run was given, in their order. `provider` is the provider's name
  # and `name` the key's label, as they are when the document is built. `provider` is left
  # out once the provider is deleted, and `name` once the key or the provider is deleted:
  # the key's row is read only as a value of the provider's secret. A value's organisation
  # is its secret's (`secret_values_secret_organisation_fkey`), and so is the provider's
  # (`organisation_connections_secret_id_fkey`), so the join compares no organisation. A
  # person reads neither for a provider of another organisation than the run's, as on the
  # run's pages (`Apiary.Runs.Waiting`). The query reads the label alone from a key's row,
  # never its value, its hint or its sign-in, so the key's identity line
  # (`Apiary.ModelKeys.Identity`) is not used here.
  defp model_keys(%Run{id: run_id, organisation_id: organisation_id}, reader) do
    Repo.all(
      from k in ModelKey,
        left_join: c in Connection,
        on: c.id == k.connection_id,
        left_join: v in Value,
        on: v.id == k.secret_value_id and v.secret_id == c.secret_id,
        where: k.run_id == ^run_id,
        order_by: [asc: k.position],
        select: %{
          credential: k.name,
          default: k.default_credential,
          provider: c.name,
          organisation_id: c.organisation_id,
          label: v.label
        }
    )
    |> Enum.map(fn key ->
      named? = reader == :instance or key.organisation_id == organisation_id

      %{"credential" => text(key.credential), "default" => key.default}
      |> put("provider", if(named?, do: nonempty(key.provider)))
      |> put("name", if(named?, do: label(key.label)))
    end)
  end

  # A key's label as stored; nil for a key with none, or with a blank one.
  defp label(label) when is_binary(label) do
    shown = text(label)
    if not Apiary.Names.blank?(shown), do: shown
  end

  defp label(nil), do: nil

  defp organisation_slug(%Organisation{slug: slug}), do: slug
  defp workspace_id(%Workspace{public_id: public_id}), do: public_id

  defp workflow(%DispatchRun{id: id}) do
    Repo.one(
      from h in RunHarness,
        where: h.dispatch_run_id == ^id and h.state == :resolved,
        select: h.workflow
    )
    |> matching(@workflow)
  end

  defp workflow(nil), do: nil

  defp work_item(%DispatchRun{work_item_id: id}) when is_binary(id),
    do: Repo.one(from w in WorkItem, where: w.id == ^id, select: w.public_id)

  defp work_item(_dispatch_run), do: nil

  # A run with no target yet, such as a run that waits in the queue, has its row's
  # target, which it runs in (`Apiary.Dispatches.DispatchRun`).
  defp with_row_target(%Run{target: nil, dispatch_run: %DispatchRun{target_id: id}} = run)
       when is_binary(id),
       do: %{run | target: Target |> Repo.get(id) |> Repo.preload(:adapter)}

  defp with_row_target(%Run{} = run), do: run

  # The run's target: the ref of its collection, from the run's target row, else its
  # row's (`with_row_target/1`), and the address the run's labels named, where both match
  # their patterns. A run with neither target row has no target.
  defp target(%Run{target: %Target{collection_external_ref: ref} = target} = run) do
    with collection when is_binary(collection) <- matching(ref, @collection_ref) do
      %{"collection" => collection}
      |> put("address", address(run))
      |> put("scope", scope(run, target))
      |> put("change_kinds", change_kinds(target))
    end
  end

  defp target(%Run{}), do: nil

  # The kinds of change the target's adapter lists (`Apiary.Nodes.Node`), an empty list
  # where it lists none. Nil where the target has no adapter row.
  defp change_kinds(%Target{adapter: %Node{change_kinds: kinds}}), do: kinds || []
  defp change_kinds(%Target{}), do: nil

  # The target as the scope of `GET /v1/variables` (`Apiary.VariablesApi`): the
  # organisation's slug, the workspace's slug and the target's id.
  defp scope(%Run{organisation: organisation, workspace: workspace}, %Target{} = target),
    do: matching("#{organisation.slug}/#{workspace.slug}/#{target.public_id}", @scope)

  defp address(%Run{target_system: system, target_path: path}) do
    with system when is_binary(system) <- matching(system, @host_name),
         path when is_binary(path) <- matching(path, @address_path) do
      %{"system" => system, "path" => path}
    end
  end

  defp variables(variables) when is_map(variables) do
    variables |> Map.keys() |> Enum.filter(&matching(&1, @variable)) |> Enum.sort()
  end

  defp variables(_none), do: nil

  defp queue(%DispatchRun{state: state, end_cause: cause} = dispatch_run, %Run{} = run) do
    %{"state" => Atom.to_string(state)}
    |> put("end_cause", cause && code(Atom.to_string(cause)))
    |> put("waits_for_variables", waits_for_variables(dispatch_run, run))
    |> put("continues", continues(dispatch_run))
  end

  defp queue(nil, _run), do: nil

  # The names a waiting run still waits for, sorted, as the run page reads them
  # (`Apiary.Runs.Waiting`): those of its row's `waits_for_variables` that its agent does
  # not receive yet in its row's target (`Apiary.Variables.not_for_agent/3`). Nil for a
  # row that does not wait, or waits for none of them now.
  defp waits_for_variables(
         %DispatchRun{state: :waiting, waits_for_variables: [_ | _] = names} = dispatch_run,
         %Run{} = run
       ) do
    with %Target{} = target <- queued_target(dispatch_run, run) do
      run.workspace
      |> Apiary.Variables.not_for_agent(target, names)
      |> Enum.filter(&matching(&1, @variable))
      |> Enum.uniq()
      |> Enum.sort()
      |> nonempty_list()
    end
  end

  defp waits_for_variables(_dispatch_run, _run), do: nil

  # The row's target: the run's, already read, where it is the same row.
  defp queued_target(%DispatchRun{target_id: nil}, _run), do: nil

  defp queued_target(%DispatchRun{target_id: id}, %Run{target: %Target{id: id} = target}),
    do: target

  defp queued_target(%DispatchRun{target_id: id}, _run), do: Repo.get(Target, id)

  defp nonempty_list([_ | _] = list), do: list
  defp nonempty_list([]), do: nil

  # The id of the run this run continues (`Apiary.Dispatches.Pause`): the run of the row
  # its row continues, whatever made it wait. Nil for a row that continues none.
  defp continues(%DispatchRun{continues_id: id}) when is_binary(id),
    do: Repo.one(from r in Run, where: r.dispatch_run_id == ^id, select: r.public_id)

  defp continues(%DispatchRun{}), do: nil

  # The versions the run stored, oldest first, without the withdrawn ones, as
  # `Apiary.Artifacts.Delivery.approved/2` leaves them out: each with its id, its
  # artifact's type, and how far its delivery went, once Qory Apiary tried to send it. A
  # failed delivery has its reason. The detail is there where one is stored.
  defp outputs(%Run{dispatch_run_id: nil}), do: []

  defp outputs(%Run{dispatch_run_id: id}) do
    Repo.all(
      from v in Version,
        join: a in assoc(v, :artifact),
        where: v.run_id == ^id and not v.withdrawn,
        order_by: [asc: v.inserted_at, asc: v.id],
        select: %{
          id: v.public_id,
          type: a.type,
          delivery: v.delivery,
          failure: v.delivery_failure,
          detail: v.delivery_detail
        }
    )
    |> Enum.map(&output_member/1)
  end

  defp output_member(%{delivery: delivery} = version) do
    %{"id" => version.id, "type" => version.type}
    |> put("delivery", delivery && Atom.to_string(delivery))
    |> put(
      "reason",
      if(delivery == :failed, do: version.failure && Atom.to_string(version.failure))
    )
    |> put("detail", nonempty(version.detail))
  end

  # The dispatch whose claim registered the run. A run whose start failed keeps it in
  # `dispatch_id`. Any other run a claim registered: of the run's row in the queue, the
  # one claimed last at or before the claim registered the run. A claim writes its run in the transaction that
  # writes the dispatch, at the claim's time, and a dispatch released or lapsed before
  # its handover takes its run with it, so no later dispatch of the row is the run's. Nil
  # for a run registered without a claim, and for a run that a member has: an earlier claim
  # of its row registered another run.
  defp dispatch(%Run{dispatch_id: id}) when is_binary(id),
    do:
      Repo.one(
        from d in Dispatch, join: p in assoc(d, :pool), where: d.id == ^id, preload: [pool: p]
      )

  defp dispatch(%Run{dispatch_run_id: nil}), do: nil

  defp dispatch(%Run{dispatch_run_id: id} = run) do
    # A claim registers a run on the record written when it was queued: the registration
    # is when the claim wrote it, not the record's `inserted_at`. A queued run's record,
    # which no claim registered, has no dispatch.
    registered = run.registered_at || run.inserted_at

    if Run.registered?(run) and not Run.member?(run), do: claimed_by(id, registered)
  end

  defp claimed_by(id, registered) do
    Repo.one(
      from d in Dispatch,
        join: p in assoc(d, :pool),
        where: d.dispatch_run_id == ^id and d.claimed_at <= ^registered,
        order_by: [desc: d.claimed_at, desc: d.id],
        limit: 1,
        preload: [pool: p]
    )
  end

  defp dispatch_member(%Dispatch{} = dispatch) do
    %{
      "id" => dispatch.public_id,
      "pool" => dispatch.pool.public_id,
      "claimed_at" => time(dispatch.claimed_at)
    }
    |> put("lease_until", time(dispatch.lease_until))
    |> put("dispatched_at", time(dispatch.dispatched_at))
    |> put("handed_over_at", time(dispatch.handed_over_at))
    |> put("stale_at", time(dispatch.stale_at))
    |> put("ended_at", time(dispatch.ended_at))
    |> put("end_cause", dispatch.end_cause && code(Atom.to_string(dispatch.end_cause)))
    |> put("release_reason", nonempty(dispatch.release_reason))
  end

  # The preparation (`Apiary.Runs.Preparation`), read under `scope`, with each step's
  # output read here (`step_output/4`). Its `steps` have every step of the run in number
  # order, push steps too. `session_started_at` is the time of the run's first
  # `dev.qory.session.started`, as the contract has it, bare or not, and also when that
  # session's wall failed.
  defp preparation(%Scope{} = scope, %Run{} = run, max_bytes) do
    preparation =
      Preparation.read(scope, run, log: false, release_reason: :as_stored, steps: :as_stored)

    steps = Enum.sort_by(preparation.steps ++ preparation.after_session, & &1.number)

    %{"steps" => Enum.map(steps, &step_member(&1, step_output(scope, run, &1.number, max_bytes)))}
    |> put("session_started_at", time(Record.session_started_at(scope, run)))
    |> put("stopped", stopped_member(preparation.stopped))
  end

  defp step_member(step, output) do
    %{
      "number" => step.number,
      "state" => step.state,
      "output" => output
    }
    |> put("name", step_name(step))
    |> put("kind", step.kind && code(step.kind))
    |> put("exit_code", exit_code(step.exit_code))
    |> put("started_at", time(step.started_at))
    |> put("exited_at", time(step.exited_at))
    |> put(
      "duration_ms",
      if(is_integer(step.duration_ms) and step.duration_ms >= 0, do: step.duration_ms)
    )
  end

  # A step's name as recorded, with its first letter in upper case; an image step's is the
  # run page's, Pull the images, in place of the image's reference. Absent when only the
  # step's exit is recorded.
  defp step_name(%{name: nil}), do: nil
  defp step_name(%{kind: "image"} = step), do: Preparation.row_name(step)
  defp step_name(step), do: nonempty(step.name)

  # -1 is no exit status (the Forager contract's `dev.qory.run.exited` and
  # `dev.qory.run.step_exited`), as for a run with no session or a step that runs no
  # process: the run or the step has no exit code.
  defp exit_code(-1), do: nil
  defp exit_code(code) when code in @int32, do: code
  defp exit_code(_code), do: nil

  # The step's whole output, as the run page shows its lines (`Record.plain_line/1`), joined
  # by line feeds, without the empty lines at its end; empty once retention deleted the
  # run's log lines. A step's output larger than the whole document is read from its end,
  # at most `max_bytes` bytes, without the line the cut fell in: the fit would cut its
  # start anyway.
  # shortcut: each step is read up to `max_bytes` before the fit, so a run with many
  # steps that large holds that many times `max_bytes`; read the steps from the last back
  # within one budget when a run has them.
  defp step_output(_scope, %Run{log_pruned_at: %DateTime{}}, _number, _max_bytes),
    do: %{"text" => "", "truncated" => false}

  defp step_output(scope, run, number, max_bytes) do
    %{chunks: chunks, total: total} = Record.step_tail(scope, run, number, max_bytes)
    cut? = total > Enum.sum_by(chunks, &byte_size(&1.bytes))
    lines = chunks |> Enum.map(& &1.bytes) |> IO.iodata_to_binary() |> Record.plain_lines()
    lines = if cut? and length(lines) > 1, do: tl(lines), else: lines
    %{"text" => text(Enum.join(lines, "\n")), "truncated" => cut?}
  end

  defp stopped_member(nil), do: nil

  defp stopped_member(%{cause: cause, step: step, fixer: fixer, text: line}) do
    %{
      "cause" => Atom.to_string(cause),
      "fixer" => fixer_role(fixer),
      "text" => nonempty(line) || "\u{FFFD}"
    }
    |> put("step", if(cause == :step_failed, do: step))
  end

  # The contract's word for support (`priv/contract/diagnostics/v1/`), vendored from the
  # integrations repository.
  defp fixer_role(:support), do: "instance_admin"
  defp fixer_role(fixer), do: Atom.to_string(fixer)

  # The machine log of the run's dispatch, where it has one that can be read.
  defp machine_log(%Dispatch{public_id: public_id}) do
    case MachineLogs.read(public_id) do
      {:ok, log} -> log
      {:error, _none} -> nil
    end
  end

  defp machine_logs(nil), do: []

  defp machine_logs(log) do
    [
      %{
        "dispatch" => log.dispatch_id,
        "uploaded_at" => time(log.uploaded_at),
        "truncated" => log.truncated,
        "text" => text(log.text)
      }
    ]
  end

  # A secret found in the run's text (`Apiary.Runs.LeakedSecrets`).
  defp leaked_member(secret) do
    %{
      "kind" => secret.kind,
      "place" => secret.place,
      "time" => time(secret.at),
      "message" => secret.message
    }
    |> put("step", secret.step)
    |> put("sequence", secret.sequence)
    |> put("dispatch", secret.dispatch)
    |> put("id", secret.id)
    |> put("value", secret.value && text(secret.value))
  end

  ## The log

  # The run's output that belongs to no step, every stream, in sequence order: its last
  # `@max_log_bytes` bytes once it is text, read from its end.
  defp log(%Run{id: run_id}) do
    chunks = from l in LogChunk, where: l.run_id == ^run_id and is_nil(l.step)

    total =
      Repo.one(from l in chunks, select: coalesce(sum(fragment("octet_length(?)", l.bytes)), 0))
      |> to_integer()

    {bytes, whole?} = read_log_tail(chunks, @max_log_bytes, total)
    {kept, cut?} = bytes |> text() |> last_bytes(@max_log_bytes)
    %{"text" => kept, "truncated" => cut? or not whole?}
  end

  # The last chunks whose bytes come to `wanted` or more, in sequence order, and whether
  # they are the whole log.
  defp read_log_tail(chunks, wanted, total) do
    {parts, size} = read_log_pages(chunks, wanted, nil, [], 0)
    {IO.iodata_to_binary(parts), size >= total}
  end

  defp read_log_pages(chunks, wanted, before, acc, size) do
    page =
      Repo.all(
        from l in chunks,
          where: ^before_sequence(before),
          order_by: [desc: l.sequence],
          limit: @log_page,
          select: {l.sequence, l.bytes}
      )

    {acc, size, last} =
      Enum.reduce_while(page, {acc, size, before}, fn {sequence, bytes}, {acc, size, _last} ->
        acc = [bytes | acc]
        size = size + byte_size(bytes)
        if size >= wanted, do: {:halt, {acc, size, :done}}, else: {:cont, {acc, size, sequence}}
      end)

    cond do
      last == :done -> {acc, size}
      length(page) < @log_page -> {acc, size}
      true -> read_log_pages(chunks, wanted, last, acc, size)
    end
  end

  defp before_sequence(nil), do: dynamic(true)
  defp before_sequence(sequence), do: dynamic([l], l.sequence < ^sequence)

  ## The events

  # Whether the run has events to read: not a run that a member has, nor one whose events
  # the retention removed.
  defp events?(%Run{} = run), do: is_nil(run.events_pruned_at) and not Run.member?(run)

  # `document` with the events of the query `events`, the latest first, as many as fit in
  # what `document` leaves of `max_bytes`, at most `@max_events`, put back in sequence
  # order; and how many earlier ones are left out, counted below the oldest kept, so that
  # an event stored since is not counted.
  defp put_events(document, events, max_bytes) do
    budget = max_bytes - byte_size(Jason.encode!(document)) - @slack
    sizes = event_sizes(events, budget)

    kept =
      case sizes do
        [] -> []
        _sizes -> read_events(events, sizes, budget)
      end

    omitted =
      case kept do
        [] ->
          Repo.one(from e in events, select: count(e.id))

        [%{"sequence" => oldest} | _] ->
          Repo.one(from e in events, where: e.sequence < ^oldest, select: count(e.id))
      end

    document
    |> Map.put("events", kept)
    |> Map.put("events_omitted", max(omitted, 0))
  end

  # The run's events as the run page reads them (`Apiary.Runs.Record`), without the
  # `dev.qory.run.log` and `dev.qory.session.transcript` events.
  defp events_query(%Run{id: id} = run) do
    from e in Event,
      where: e.organisation_id == ^run.organisation_id and e.workspace_id == ^run.workspace_id,
      where: e.run_id == ^id and e.type not in [@log_event, @transcript_event]
  end

  # The sequences and the estimated sizes of the latest events whose estimates fit in
  # `budget`, the latest first: the size of an event's data as the database writes it,
  # and its other members' at most.
  defp event_sizes(events, budget), do: event_sizes(events, budget, nil, [], 0)

  defp event_sizes(events, budget, before, acc, count) do
    page =
      Repo.all(
        from e in events,
          where: ^before_event(before),
          order_by: [desc: e.sequence],
          limit: @event_page,
          select:
            {e.sequence, fragment("octet_length(?::text) + octet_length(?)", e.data, e.type)}
      )
      |> Enum.map(fn {sequence, size} -> {sequence, size + @event_frame} end)

    {acc, count, budget, done?} =
      Enum.reduce_while(page, {acc, count, budget, false}, fn {sequence, size},
                                                              {acc, count, left, _done} ->
        cond do
          count >= @max_events -> {:halt, {acc, count, left, true}}
          size > left -> {:halt, {acc, count, left, true}}
          true -> {:cont, {[{sequence, size} | acc], count + 1, left - size, false}}
        end
      end)

    if done? or length(page) < @event_page do
      Enum.reverse(acc)
    else
      {last, _size} = hd(acc)
      event_sizes(events, budget, last, acc, count)
    end
  end

  defp before_event(nil), do: dynamic(true)
  defp before_event(sequence), do: dynamic([e], e.sequence < ^sequence)

  # The events of `sizes`, read whole and encoded, the latest first, as many as fit in
  # `budget` once encoded; in sequence order.
  defp read_events(events, [{latest, _size} | _] = sizes, budget) do
    {oldest, _size} = List.last(sizes)

    Repo.all(
      from e in events,
        where: e.sequence >= ^oldest and e.sequence <= ^latest,
        order_by: [desc: e.sequence],
        select: %{sequence: e.sequence, type: e.type, time: e.time, data: e.data}
    )
    |> Enum.reduce_while({[], budget}, fn event, {kept, left} ->
      member = event_member(event)
      size = byte_size(Jason.encode!(member)) + 1

      if size > left,
        do: {:halt, {kept, left}},
        else: {:cont, {[member | kept], left - size}}
    end)
    |> elem(0)
  end

  defp event_member(%{sequence: sequence, type: type, time: time, data: data}) do
    %{
      "sequence" => sequence,
      "type" => text(type),
      "time" => DateTime.to_iso8601(time),
      "data" => if(is_map(data), do: data(data), else: %{})
    }
  end

  # An event's data with every key and every string at any depth as `text/1` makes it.
  defp data(map) when is_map(map),
    do: Map.new(map, fn {key, value} -> {text(key), data(value)} end)

  defp data(list) when is_list(list), do: Enum.map(list, &data/1)
  defp data(string) when is_binary(string), do: text(string)
  defp data(other), do: other

  ## The size

  # The document cut to `max_bytes` once encoded, the events aside: the log's first part,
  # then each machine log's, then each step's output, as long as it is larger. Each byte
  # cut from a text takes at least that byte from the encoding.
  defp fit(document, max_bytes) do
    over = byte_size(Jason.encode!(document)) - max_bytes

    with true <- over > 0,
         %{} = cut <- cut_once(document, over) do
      fit(cut, max_bytes)
    else
      _fits_or_nothing_to_cut -> document
    end
  end

  defp cut_once(%{"log" => %{"text" => text} = log} = document, over) when text != "" do
    {kept, _cut} = last_bytes(text, max(byte_size(text) - over, 0))
    %{document | "log" => %{log | "text" => kept, "truncated" => true}}
  end

  defp cut_once(%{"machine_logs" => logs} = document, over) when is_list(logs) do
    case Enum.find_index(logs, &(&1["text"] != "")) do
      nil ->
        cut_steps(document, over)

      index ->
        logs =
          List.update_at(logs, index, fn %{"text" => text} = log ->
            {kept, _cut} = last_bytes(text, max(byte_size(text) - over, 0))
            %{log | "text" => kept, "truncated" => true}
          end)

        %{document | "machine_logs" => logs}
    end
  end

  defp cut_once(document, over), do: cut_steps(document, over)

  defp cut_steps(%{"preparation" => %{"steps" => steps} = preparation} = document, over) do
    case Enum.find_index(steps, &(get_in(&1, ["output", "text"]) not in [nil, ""])) do
      nil ->
        nil

      index ->
        steps =
          List.update_at(steps, index, fn %{"output" => %{"text" => text} = output} = step ->
            {kept, _cut} = last_bytes(text, max(byte_size(text) - over, 0))
            %{step | "output" => %{output | "text" => kept, "truncated" => true}}
          end)

        %{document | "preparation" => %{preparation | "steps" => steps}}
    end
  end

  ## Values

  # Text as the document holds it: valid UTF-8, each byte outside it replaced by U+FFFD,
  # U+0000 replaced by U+FFFD.
  defp text(value) when is_binary(value) do
    value
    |> String.replace_invalid("\u{FFFD}")
    |> String.replace(<<0>>, "\u{FFFD}")
  end

  # The last `limit` bytes of `text`, valid UTF-8, starting at a character, and whether
  # anything was cut.
  defp last_bytes(text, limit) when byte_size(text) <= limit, do: {text, false}

  defp last_bytes(text, limit) do
    tail = binary_part(text, byte_size(text) - limit, limit)
    {drop_continuation(tail), true}
  end

  # A UTF-8 continuation byte, 0b10xxxxxx, starts no character.
  defp drop_continuation(<<byte, rest::binary>>) when byte in 0x80..0xBF,
    do: drop_continuation(rest)

  defp drop_continuation(text), do: text

  defp code(value), do: matching(value, @code)

  # A value of the contract's pattern; nil for one outside it.
  defp matching(value, regex) when is_binary(value) do
    if Regex.match?(regex, value), do: value
  end

  defp matching(_value, _regex), do: nil

  # A text member of 1 character or more, nil for nothing or an empty text.
  defp nonempty(nil), do: nil

  defp nonempty(value) when is_binary(value) do
    shown = text(value)
    if shown != "", do: shown
  end

  defp time(nil), do: nil
  defp time(%DateTime{} = at), do: at |> DateTime.truncate(:second) |> DateTime.to_iso8601()

  defp put(map, _key, nil), do: map
  defp put(map, key, value), do: Map.put(map, key, value)

  defp to_integer(%Decimal{} = value), do: Decimal.to_integer(value)
  defp to_integer(value) when is_integer(value), do: value
end
