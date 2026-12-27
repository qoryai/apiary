defmodule Apiary.Targets do
  @moduledoc """
  The workspace's targets as the console reads them: the index of them, one target's
  page, and the targets a person pinned.

  A target is what the workspace's runs change: one of an adapter's collections, with its
  address on a system or none (`Apiary.Runs.Target`), created the first time the
  workspace names it (`Apiary.Runs.Target.insert_new/3`), as an assign of its collection
  does, or the projector for the first run of the workspace's queue at it; nothing here
  creates one. Every function takes the caller's scope first and reads only
  the scope's workspace.

  **Pins.** A person pins the targets they work in, in a workspace whose runs they read
  (`run.read`), and the sidebar lists the first of them in the order they were pinned. A
  pin is the person's reading preference, not a change to what the organisation
  holds, so it leaves no audit entry; it goes with its target and with its workspace.

  **The notation.** A target is written as its path, with its system before it only where
  the same path is in more than one system of the workspace
  (`Apiary.Runs.shared_paths/2`), and on the target's page.

  **The index** (`page/3`) is read in one query, bounded by a window of fourteen days:
  the runs of the window grouped by target and day, which a range of the runs list's
  index yields, and each target's last run, one probe of the index of a target's runs by
  when they started (`runs_workspace_id_target_id_started_index`). Days are the reader's,
  in the scope's time zone, as every count per day is (`docs/lingo.md`). The views' counts (`view_counts/2`) are the
  workspace's, whatever the query.
  """

  # With the `factory` feature:
  #
  # **What its runs also read.** A target's further repositories (`further_repositories/1`)
  # are the paths in its system its runs read after it, in the order a person put them:
  # owner/name each, no segment starting with a dash, of the target's owner, each once, the
  # target's path and the list, joined with commas, at most 256 bytes, each the path of a
  # live collection of the target's adapter at the target's system.
  # `set_further_repositories/3` writes the whole list at once
  # (`target.set_further_repositories`, owners and admins, asked of the target's
  # workspace, an action of the feature), and refuses a list that breaks a rule, so a
  # saved list never does; nothing else writes it.

  use Gettext, backend: ApiaryWeb.Gettext

  import Ecto.Query, warn: false
  import Apiary.Days, only: [sql_day: 2]
  import Apiary.Runs.Place, only: [shown_host: 1]

  alias Apiary.{Access, Audit, PublicId}
  alias Apiary.Accounts.{Scope, User}
  alias Apiary.Adapters.Collection
  alias Apiary.Lingo.Domain
  alias Apiary.Organisations.{Organisation, Workspace}
  alias Apiary.Repo
  alias Apiary.Runs.{Connection, Run, RunApi, Target}
  alias Apiary.Targets.Pin

  @page_size 50
  @window_days 14
  @views ~w(all active never)a
  @sorts ~w(last_run name runs denials)a
  @modes ~w(follows observes enforces)a
  @activities ~w(quiet_30 quiet_90)a

  @typedoc "A pinned target as the sidebar lists it."
  @type pinned :: %{
          id: Ecto.UUID.t(),
          public_id: String.t(),
          system: String.t(),
          path: String.t(),
          shared: boolean
        }

  @typedoc """
  What the index asks for (`page/3`): the view (`:all`, `:active`, ran in the last seven
  days, `:never`, no run at all), `text` found anywhere in `system/path`, the `systems`
  and the policy `modes` (`:follows`, `:observes`, `:enforces`, by the target's override) to keep,
  `activity` (`:quiet_30`, `:quiet_90`: ran, but not in that many days), `pinned` (the
  person's pins only), the `sort` (`:last_run`, `:name`, `:runs`, most runs in fourteen
  days, `:denials`, most denied attempts in fourteen) and the `page`.
  """
  @type query :: %{
          optional(:view) => :all | :active | :never,
          optional(:text) => String.t() | nil,
          optional(:systems) => [String.t()],
          optional(:modes) => [:follows | :observes | :enforces],
          optional(:activity) => :quiet_30 | :quiet_90 | nil,
          optional(:pinned) => boolean,
          optional(:sort) => :last_run | :name | :runs | :denials,
          optional(:page) => pos_integer
        }

  @typedoc """
  A row of the index: the target, its last run (`state`, `at`, `public_id`,
  `cancelling`: whether a member cancelled it and it has not ended, and `qory_paused`:
  whether it stopped on a fault in Qory) or nil, its runs
  a day over fourteen days (oldest first, today last), how many of those ended well, were
  cancelled and ended badly, its denied attempts in those fourteen days, and whether its
  path is in another system too.
  """
  @type row :: %{
          target: Target.t(),
          last:
            %{
              state: String.t(),
              qory_paused: boolean,
              at: DateTime.t(),
              public_id: String.t(),
              cancelling: boolean
            }
            | nil,
          days: [non_neg_integer],
          runs: non_neg_integer,
          ended_well: non_neg_integer,
          cancelled: non_neg_integer,
          ended_badly: non_neg_integer,
          denied: non_neg_integer,
          shared: boolean
        }

  @doc "How many targets a page of the index holds."
  def page_size, do: @page_size

  @doc "The views, sorts, policy modes and activities `page/3` takes, in the order shown."
  def views, do: @views
  def sorts, do: @sorts
  def modes, do: @modes
  def activities, do: @activities

  ## One target

  @doc """
  get/3 is the one target of the scope's workspace with this system and path
  (`Apiary.Runs.Target.id_at/3`), or nil: nil also where two targets of two collections
  have that address.
  """
  @spec get(Scope.t(), String.t(), String.t()) :: Target.t() | nil
  def get(%Scope{workspace: %Workspace{id: workspace_id}} = scope, system, path)
      when is_binary(system) and is_binary(path) do
    case Target.id_at(workspace_id, system, path) do
      nil -> nil
      id -> Repo.one(from t in in_scope(scope), where: t.id == ^id)
    end
  end

  def get(%Scope{}, _system, _path), do: nil

  @doc "get_by_id/2 is the target of the scope's workspace with this row id, or nil."
  @spec get_by_id(Scope.t(), String.t()) :: Target.t() | nil
  def get_by_id(%Scope{} = scope, id) do
    case Ecto.UUID.cast(id) do
      {:ok, id} -> Repo.one(from t in in_scope(scope), where: t.id == ^id)
      :error -> nil
    end
  end

  @doc """
  get_by_public_id/2 is the target of the scope's workspace with this public id (`tg_…`,
  `Apiary.PublicId`), or nil: one indexed read, none for anything not of that shape.
  """
  @spec get_by_public_id(Scope.t(), term) :: Target.t() | nil
  def get_by_public_id(%Scope{} = scope, public_id) do
    if PublicId.valid?("tg", public_id),
      do: Repo.one(from t in in_scope(scope), where: t.public_id == ^public_id)
  end

  @doc """
  get_by_public_ids/2 is the targets of the scope's workspace with these public ids, in
  one read; ids of another shape are left out.
  """
  @spec get_by_public_ids(Scope.t(), [term]) :: [Target.t()]
  def get_by_public_ids(%Scope{} = scope, public_ids) do
    case Enum.filter(public_ids, &PublicId.valid?("tg", &1)) do
      [] -> []
      ids -> Repo.all(from t in in_scope(scope), where: t.public_id in ^ids)
    end
  end

  @doc "shared?/2 says whether the target's path is also a path in another system of its workspace."
  @spec shared?(Scope.t(), String.t()) :: boolean
  def shared?(%Scope{} = scope, path) when is_binary(path),
    do: MapSet.member?(Apiary.Runs.shared_paths(scope, [path]), path)

  def shared?(%Scope{}, _path), do: false

  ## The index

  @doc """
  page/3 is a page of the workspace's targets under `query` (`t:query/0`), each a
  `t:row/0`: `%{rows:, page:, pages:, total:}`. A page past the end is the last one.
  """
  @spec page(Scope.t(), query, DateTime.t()) :: %{
          rows: [row],
          page: pos_integer,
          pages: pos_integer,
          total: non_neg_integer
        }
  def page(%Scope{} = scope, query, now \\ DateTime.utc_now()) do
    query = normalise(query)
    zone = Scope.time_zone(scope)
    {from, day0} = window(now, zone)
    week = DateTime.add(now, -7 * 86_400, :second)
    pinned = if query.pinned, do: MapSet.to_list(pinned_ids(scope)), else: []

    base =
      from t in in_scope(scope),
        as: :target,
        left_join: s in subquery(window_stats(scope, from, day0, zone)),
        as: :stats,
        on: s.target_id == t.id,
        left_lateral_join: l in subquery(last_run()),
        as: :last,
        on: true,
        where: ^filters(query, now, week, pinned)

    read = fn page ->
      Repo.all(
        from [target: t, stats: s, last: l] in base,
          order_by: ^order(query.sort),
          limit: @page_size,
          offset: ^((page - 1) * @page_size),
          select: %{
            target: t,
            last_state: l.state,
            last_qory_paused: l.qory_paused,
            last_at: l.at,
            last_public_id: l.public_id,
            last_cancel: %{
              state: l.state,
              cancel_requested_at: l.cancel_requested_at,
              exit_state: l.exit_state,
              exited_at: l.exited_at,
              silenced_at: l.silenced_at,
              backstop_at: l.backstop_at,
              attached_at: l.attached_at,
              attach_by: l.attach_by,
              events_pruned_at: l.events_pruned_at
            },
            runs: s.runs,
            ended_well: s.ended_well,
            cancelled: s.cancelled,
            ended_badly: s.ended_badly,
            denied: s.denied,
            days: s.days,
            total: over(count()),
            shared:
              fragment(
                "EXISTS (SELECT 1 FROM targets o WHERE o.workspace_id = ? AND o.path = ? AND o.id <> ?)",
                t.workspace_id,
                t.path,
                t.id
              )
          }
      )
    end

    {page, found} =
      case {query.page, read.(query.page)} do
        {page, [_ | _] = found} ->
          {page, found}

        {1, []} ->
          {1, []}

        # A page past the end says nothing of how many there are: count, and read the last.
        {_beyond, []} ->
          total = Repo.one(from t in subquery(base), select: count())
          last = max(ceil(total / @page_size), 1)
          {last, read.(last)}
      end

    total =
      case found do
        [%{total: total} | _] -> total
        [] -> 0
      end

    %{
      rows: Enum.map(found, &row(&1, day0)),
      page: page,
      pages: max(ceil(total / @page_size), 1),
      total: total
    }
  end

  @doc """
  view_counts/2 is how many targets the workspace has in each view, whatever the query:
  `%{all:, active:, never:}`, active being those that ran in the last seven days.
  """
  @spec view_counts(Scope.t(), DateTime.t()) :: %{
          all: non_neg_integer,
          active: non_neg_integer,
          never: non_neg_integer
        }
  def view_counts(%Scope{} = scope, now \\ DateTime.utc_now()) do
    week = DateTime.add(now, -7 * 86_400, :second)

    Repo.one(
      from t in in_scope(scope),
        as: :target,
        left_lateral_join: l in subquery(last_run()),
        on: true,
        select: %{
          all: count(t.id),
          active: filter(count(t.id), l.at >= ^week),
          never: filter(count(t.id), is_nil(l.public_id))
        }
    )
  end

  @doc """
  systems/1 is the systems the workspace's targets are in, with how many targets each
  holds, the most first: what the index filters by.
  """
  @spec systems(Scope.t()) :: [{String.t(), pos_integer}]
  def systems(%Scope{} = scope) do
    Repo.all(
      from t in in_scope(scope),
        group_by: t.system,
        order_by: [desc: count(t.id), asc: t.system],
        select: {t.system, count(t.id)}
    )
  end

  defp normalise(query) do
    query = Map.new(query)

    %{
      view: if(query[:view] in @views, do: query[:view], else: :all),
      text: Apiary.Runs.like(query[:text] || ""),
      systems: for(system <- List.wrap(query[:systems]), is_binary(system), do: system),
      modes: for(mode <- List.wrap(query[:modes]), mode in @modes, do: mode),
      activity: if(query[:activity] in @activities, do: query[:activity]),
      pinned: query[:pinned] == true,
      sort: if(query[:sort] in @sorts, do: query[:sort], else: :last_run),
      page: if(is_integer(query[:page]) and query[:page] > 0, do: query[:page], else: 1)
    }
  end

  # The window: from the start of the day thirteen days before `now`'s in `zone`, so that
  # its fourteen days end with today there.
  defp window(now, zone) do
    {[day0 | _days], {from, _to}} = Apiary.Days.window(@window_days, zone, now)
    {from, day0}
  end

  # The window's runs of each target: in all, ended well, cancelled and ended badly, their
  # denied attempts (over the same fourteen days, so the columns count one window), and the
  # runs of each day as `[day, runs]` pairs, day 0 the window's first. Two levels, by target
  # and day and then by target, over the range of the runs list's index the window is. A
  # run that stopped on a fault in Qory reads Stopped and does not count as ended badly, as
  # in the overview (`Apiary.Runs.day_facts/3`).
  defp window_stats(scope, from, day0, zone) do
    each =
      from(r in Run,
        as: :run,
        where: r.organisation_id == ^scope.organisation.id,
        where: r.workspace_id == ^scope.workspace.id,
        where: coalesce(r.started_at, r.inserted_at) >= ^from,
        where: not is_nil(r.target_id),
        select: %{
          target_id: r.target_id,
          day: sql_day(coalesce(r.started_at, r.inserted_at), ^zone),
          id: r.id,
          state: r.state,
          denied_count: r.denied_count
        }
      )
      |> with_qory_paused()

    by_day =
      from r in subquery(each),
        group_by: [r.target_id, r.day],
        select: %{
          target_id: r.target_id,
          day: r.day,
          runs: count(r.id),
          ended_well: filter(count(r.id), r.state in ^Run.ended_well_states()),
          cancelled: filter(count(r.id), r.state in ^Run.cancelled_states()),
          ended_badly:
            filter(count(r.id), r.state in ^Run.ended_badly_states() and not r.qory_paused),
          denied: sum(r.denied_count)
        }

    from d in subquery(by_day),
      group_by: d.target_id,
      select: %{
        target_id: d.target_id,
        runs: type(sum(d.runs), :integer),
        ended_well: type(sum(d.ended_well), :integer),
        cancelled: type(sum(d.cancelled), :integer),
        ended_badly: type(sum(d.ended_badly), :integer),
        denied: type(coalesce(sum(d.denied), 0), :integer),
        days:
          fragment(
            "array_agg(ARRAY[(? - ?::date), ?::integer])",
            d.day,
            type(^day0, :date),
            d.runs
          )
      }
  end

  # A target's last run, for a lateral join on `:target`: one probe of the index of a
  # target's runs by when they started. With the fields `Apiary.Runs.Cancel.cancelling?/1`
  # reads, and `qory_paused`, whether it stopped on a fault in Qory
  # (`Apiary.Stages.StopCause.paused_condition/0`).
  defp last_run do
    from(r in Run,
      as: :run,
      where: r.workspace_id == parent_as(:target).workspace_id,
      where: r.target_id == parent_as(:target).id,
      order_by: [desc: coalesce(r.started_at, r.inserted_at), desc: r.id],
      limit: 1,
      select: %{
        state: r.state,
        at: type(coalesce(r.started_at, r.inserted_at), :utc_datetime_usec),
        public_id: r.public_id,
        cancel_requested_at: r.cancel_requested_at,
        exit_state: r.exit_state,
        exited_at: r.exited_at,
        silenced_at: r.silenced_at,
        backstop_at: r.backstop_at,
        attached_at: r.attached_at,
        attach_by: r.attach_by,
        events_pruned_at: r.events_pruned_at
      }
    )
    |> with_qory_paused()
  end

  # Each run of `query`, a query on `:run`, with `qory_paused`: whether it stopped on a
  # fault in Qory (`Apiary.Stages.StopCause.paused_condition/0`). The counts read it in the
  # query around it, as a condition is grouped by there.
  defp with_qory_paused(query),
    do: select_merge(query, ^%{qory_paused: Apiary.Stages.StopCause.paused_condition()})

  defp filters(query, now, week, pinned) do
    [
      view_filter(query.view, week),
      text_filter(query.text),
      query.systems != [] && dynamic([target: t], t.system in ^query.systems),
      mode_filter(query.modes),
      activity_filter(query.activity, now),
      query.pinned && dynamic([target: t], t.id in type(^pinned, {:array, :binary_id}))
    ]
    |> Enum.filter(& &1)
    |> Enum.reduce(dynamic(true), &dynamic(^&2 and ^&1))
  end

  defp view_filter(:all, _week), do: nil
  defp view_filter(:active, week), do: dynamic([last: l], l.at >= ^week)
  defp view_filter(:never, _week), do: dynamic([last: l], is_nil(l.public_id))

  defp text_filter(nil), do: nil

  defp text_filter(pattern),
    do: dynamic([target: t], ilike(fragment("? || '/' || ?", t.system, t.path), ^pattern))

  defp mode_filter([]), do: nil

  defp mode_filter(modes) do
    modes
    |> Enum.map(fn
      :follows -> dynamic([target: t], is_nil(t.egress_mode))
      :observes -> dynamic([target: t], t.egress_mode == "observe")
      :enforces -> dynamic([target: t], t.egress_mode == "enforce")
    end)
    |> Enum.reduce(&dynamic(^&2 or ^&1))
  end

  defp activity_filter(nil, _now), do: nil

  defp activity_filter(activity, now) do
    days = if activity == :quiet_30, do: 30, else: 90
    cut = DateTime.add(now, -days * 86_400, :second)
    dynamic([last: l], l.at < ^cut)
  end

  # Every order ends on the path and the system, so a page holds still between reads.
  defp order(:last_run),
    do: [desc_nulls_last: dynamic([last: l], l.at)] ++ by_name()

  defp order(:name), do: by_name()

  defp order(:runs),
    do:
      [desc: dynamic([stats: s], coalesce(s.runs, 0)), desc_nulls_last: dynamic([last: l], l.at)] ++
        by_name()

  defp order(:denials),
    do:
      [
        desc: dynamic([stats: s], coalesce(s.denied, 0)),
        desc_nulls_last: dynamic([last: l], l.at)
      ] ++ by_name()

  defp by_name,
    do: [asc: dynamic([target: t], t.path), asc: dynamic([target: t], t.system)]

  defp row(found, _day0) do
    %{
      target: found.target,
      last:
        found.last_public_id &&
          %{
            state: found.last_state,
            qory_paused: found.last_qory_paused,
            at: found.last_at,
            public_id: found.last_public_id,
            cancelling: Apiary.Runs.Cancel.cancelling?(found.last_cancel)
          },
      days: days(found.days),
      runs: found.runs || 0,
      ended_well: found.ended_well || 0,
      cancelled: found.cancelled || 0,
      ended_badly: found.ended_badly || 0,
      denied: found.denied || 0,
      shared: found.shared
    }
  end

  # `[day, runs]` pairs as the runs of each of the window's days, oldest first.
  defp days(nil), do: List.duplicate(0, @window_days)

  defp days(pairs) do
    counts = Map.new(pairs, fn [day, runs] -> {day, runs} end)
    for day <- 0..(@window_days - 1), do: Map.get(counts, day, 0)
  end

  ## A target's page

  @doc """
  summary/3 is what a target's header and its About say of it: how many runs it has
  (`runs`), its first and its last run (`first`, `last`: `%{state:, qory_paused:, at:,
  public_id:, number:}` or nil, `qory_paused` whether it stopped on a fault in Qory, which
  reads Stopped), and the fourteen days of the window as `page/3` counts them (`days`, `window`:
  runs, ended well, cancelled and ended badly, denied attempts, over the fourteen days).
  """
  @spec summary(Scope.t(), Target.t(), DateTime.t()) :: map
  def summary(%Scope{} = scope, %Target{} = target, now \\ DateTime.utc_now()) do
    zone = Scope.time_zone(scope)
    {from, day0} = window(now, zone)
    runs = target_runs(scope, target)

    edge = fn direction ->
      Repo.one(
        from(r in runs,
          order_by: [
            {^direction, coalesce(r.started_at, r.inserted_at)},
            {^direction, r.id}
          ],
          limit: 1,
          select: %{
            state: r.state,
            at: type(coalesce(r.started_at, r.inserted_at), :utc_datetime_usec),
            public_id: r.public_id,
            number: r.number
          }
        )
        |> with_qory_paused()
      )
    end

    each =
      from(r in runs,
        where: coalesce(r.started_at, r.inserted_at) >= ^from,
        select: %{
          day: sql_day(coalesce(r.started_at, r.inserted_at), ^zone),
          id: r.id,
          state: r.state,
          denied_count: r.denied_count
        }
      )
      |> with_qory_paused()

    by_day =
      Repo.all(
        from r in subquery(each),
          group_by: r.day,
          select: %{
            day: r.day,
            runs: count(r.id),
            ended_well: filter(count(r.id), r.state in ^Run.ended_well_states()),
            cancelled: filter(count(r.id), r.state in ^Run.cancelled_states()),
            ended_badly:
              filter(count(r.id), r.state in ^Run.ended_badly_states() and not r.qory_paused),
            denied: coalesce(sum(r.denied_count), 0)
          }
      )

    counts = Map.new(by_day, &{Date.diff(&1.day, day0), &1.runs})

    %{
      runs: Repo.aggregate(runs, :count),
      first: edge.(:asc),
      last: edge.(:desc),
      days: for(day <- 0..(@window_days - 1), do: Map.get(counts, day, 0)),
      window: %{
        runs: Enum.sum_by(by_day, & &1.runs),
        ended_well: Enum.sum_by(by_day, & &1.ended_well),
        cancelled: Enum.sum_by(by_day, & &1.cancelled),
        ended_badly: Enum.sum_by(by_day, & &1.ended_badly),
        denied: Enum.sum_by(by_day, &to_integer(&1.denied))
      }
    }
  end

  @doc """
  recent_runs/3 is the target's runs, newest first by when they started, at most
  `limit`, each with its node, read in the same query: one range of the index of a
  target's runs. Each has `qory_paused`: whether it stopped on a fault in Qory, which
  reads Stopped.
  """
  @spec recent_runs(Scope.t(), Target.t(), pos_integer) :: [Run.t()]
  def recent_runs(%Scope{} = scope, %Target{} = target, limit \\ 5) do
    Repo.all(
      from(r in target_runs(scope, target),
        left_join: n in assoc(r, :node),
        order_by: [desc: coalesce(r.started_at, r.inserted_at), desc: r.id],
        limit: ^min(max(limit, 1), 200),
        preload: [node: n]
      )
      |> with_qory_paused()
    )
  end

  @doc """
  denied_destinations/4 is the hosts the target's runs were denied since `since`, one per
  host as Network access counts them, the requests to the run API one host
  (`Apiary.Runs.RunApi`), the most attempts first, at most `limit`: `%{host:, attempts:,
  runs:, last_at:, run_api:}`, and in all, `%{hosts:, attempts:}`, the numbers the target's
  Network access tab shows under Denied for the same window. Read from the session's
  connections last seen in that time, so the window bounds it.
  """
  @spec denied_destinations(Scope.t(), Target.t(), DateTime.t(), pos_integer) :: %{
          rows: [map],
          hosts: non_neg_integer,
          attempts: non_neg_integer
        }
  def denied_destinations(%Scope{} = scope, %Target{} = target, since, limit \\ 6) do
    connections =
      from(c in Connection,
        join: r in Run,
        on: r.id == c.run_id and r.workspace_id == c.workspace_id
      )

    grouped =
      from [c, r] in connections,
        where: c.organisation_id == ^scope.organisation.id,
        where: c.workspace_id == ^scope.workspace.id,
        where: c.last_seen_at >= ^since and c.denied > 0,
        where: r.target_id == ^target.id,
        # A harness fetch is none of Network access's (`Apiary.Runs.Connection`).
        where: c.channel == "session",
        group_by: c.host,
        select: %{
          host: c.host,
          attempts: type(sum(c.denied), :integer),
          runs: count(c.run_id, :distinct),
          last_at: max(c.last_seen_at),
          run_api: fragment("coalesce(bool_or(? = ?), false)", c.last_rule, ^RunApi.rule())
        }

    rows =
      Repo.all(
        from d in subquery(grouped),
          order_by: [desc: d.attempts, desc: d.last_at, asc: d.host],
          limit: ^limit,
          select: %{
            host: d.host,
            attempts: d.attempts,
            runs: d.runs,
            last_at: d.last_at,
            run_api: d.run_api,
            hosts: over(count()),
            all_attempts: type(over(sum(d.attempts)), :integer)
          }
      )

    case rows do
      [first | _] ->
        %{
          rows: Enum.map(rows, &Map.drop(&1, [:hosts, :all_attempts])),
          hosts: first.hosts,
          attempts: first.all_attempts
        }

      [] ->
        %{rows: [], hosts: 0, attempts: 0}
    end
  end

  @doc """
  machines/2 is the hosts the target's runs ran on, with how many runs each, the most
  first, at most 8, a pool's runs under the pool's name (`Apiary.Runs.Place`); runtimes/2
  the same of the runtimes, with their versions.
  """
  @spec machines(Scope.t(), Target.t()) :: [{String.t(), pos_integer}]
  def machines(%Scope{} = scope, %Target{} = target) do
    hosts = from r in target_runs(scope, target), select: %{id: r.id, host: shown_host(r)}

    Repo.all(
      from h in subquery(hosts),
        where: not is_nil(h.host),
        group_by: h.host,
        order_by: [desc: count(h.id), asc: h.host],
        limit: 8,
        select: {h.host, count(h.id)}
    )
  end

  @spec runtimes(Scope.t(), Target.t()) :: [{String.t(), pos_integer}]
  def runtimes(%Scope{} = scope, %Target{} = target) do
    Repo.all(
      from r in target_runs(scope, target),
        where: not is_nil(r.runtime),
        group_by: [r.runtime, r.runtime_version],
        order_by: [desc: count(r.id), asc: r.runtime, asc: r.runtime_version],
        limit: 8,
        select: {r.runtime, r.runtime_version, count(r.id)}
    )
    |> Enum.map(fn
      {runtime, nil, n} -> {runtime, n}
      {runtime, version, n} -> {"#{runtime} #{version}", n}
    end)
  end

  @doc """
  elsewhere/2 is the other targets of the workspace with the target's path, in other
  systems, with how many runs each has: `[{target, runs}]`, by system.
  """
  @spec elsewhere(Scope.t(), Target.t()) :: [{Target.t(), non_neg_integer}]
  def elsewhere(%Scope{} = scope, %Target{} = target) do
    Repo.all(
      from t in in_scope(scope),
        as: :target,
        where: t.path == ^target.path and t.id != ^target.id,
        order_by: [asc: t.system],
        select:
          {t,
           fragment(
             "(SELECT count(*) FROM runs r WHERE r.workspace_id = ? AND r.target_id = ?)",
             t.workspace_id,
             t.id
           )}
    )
  end

  @doc """
  count_by_workspace/1 is how many targets each workspace of the scope's organisation has,
  by the workspace's id, for a reader who may list the organisation's workspaces
  (`Apiary.Organisations.lists_workspaces?/1`): the Workspaces section of its settings.
  A workspace with none is absent; anyone else gets an empty map.
  """
  @spec count_by_workspace(Scope.t()) :: %{Ecto.UUID.t() => non_neg_integer}
  def count_by_workspace(%Scope{organisation: %Organisation{id: organisation_id}} = scope) do
    if Apiary.Organisations.lists_workspaces?(scope) do
      from(t in Target,
        where: t.organisation_id == ^organisation_id,
        group_by: t.workspace_id,
        select: {t.workspace_id, count(t.id)}
      )
      |> Repo.all()
      |> Map.new()
    else
      %{}
    end
  end

  @doc false
  # by_ids/2 is the targets of the scope's workspace among `ids`, by id: for the names on a
  # page the reader may read already, so it asks no access.
  @spec by_ids(Scope.t(), [Ecto.UUID.t()]) :: %{Ecto.UUID.t() => Target.t()}
  def by_ids(%Scope{} = scope, ids) when is_list(ids) do
    from(t in Target,
      where: t.organisation_id == ^scope.organisation.id,
      where: t.workspace_id == ^scope.workspace.id and t.id in ^ids
    )
    |> Repo.all()
    |> Map.new(&{&1.id, &1})
  end

  @doc "count_runs/2 is how many runs the target has."
  @spec count_runs(Scope.t(), Target.t()) :: non_neg_integer
  def count_runs(%Scope{} = scope, %Target{} = target),
    do: Repo.aggregate(target_runs(scope, target), :count)

  defp target_runs(scope, %Target{id: id}) do
    from r in Run,
      as: :run,
      where: r.organisation_id == ^scope.organisation.id,
      where: r.workspace_id == ^scope.workspace.id,
      where: r.target_id == ^id
  end

  defp to_integer(%Decimal{} = n), do: Decimal.to_integer(n)
  defp to_integer(n) when is_integer(n), do: n
  defp to_integer(nil), do: 0

  ## The places a run reads

  # destinations/1 is each live destination of the workspace `workspace_id`, as a run's
  # explore inputs list it (`Apiary.Dispatches.Inputs`): the target of each live collection
  # assigned to the workspace that has a target, `%{id: public_id, target: document}`,
  # with the target as `Apiary.Runs.Target.document/1` writes it, by path, then collection
  # ref, then id. It takes the workspace's id, not a scope: a run's claim reads it, with no
  # person. Of the `factory` feature, and left out of the module reference.
  @doc false
  @spec destinations(Ecto.UUID.t()) :: [%{id: String.t(), target: Jason.OrderedObject.t()}]
  def destinations(workspace_id) do
    Repo.all(
      from(t in Target,
        as: :target,
        where: t.workspace_id == ^workspace_id,
        where:
          exists(
            from c in Collection,
              where: c.workspace_id == parent_as(:target).workspace_id,
              where: c.adapter_id == parent_as(:target).adapter_id,
              where:
                c.target_collection_external_ref ==
                  parent_as(:target).collection_external_ref,
              where: is_nil(c.ended_at)
          ),
        order_by: [asc: t.path, asc: t.collection_external_ref, asc: t.id]
      ),
      log: false
    )
    |> Enum.map(&%{id: &1.public_id, target: Target.document(&1)})
  end

  ## What its runs also read

  # further_repositories/1 is the further repositories of `target`: the paths in its system
  # that its runs also read after it, in the order they were saved, `[]` for none. It reads
  # the target as it was loaded; `set_further_repositories/3` checked every one of them.
  # Of the `factory` feature, and left out of the module reference.
  @doc false
  @spec further_repositories(Target.t()) :: [String.t()]
  def further_repositories(%Target{further_repositories: paths}) when is_list(paths), do: paths
  def further_repositories(%Target{}), do: []

  # set_further_repositories/3 replaces the further repositories of `target`, a target of
  # the scope's workspace, with `paths`: a text of one path a line, or a list, in order,
  # each trimmed, blank ones left out. It asks `Apiary.Access`
  # (`target.set_further_repositories`, of the target's workspace) before anything is read,
  # holds the target's row, and writes the whole list in one update, with its entry in the
  # audit trail, the list before and after, both in one transaction; a list the same as the
  # saved one writes nothing. The answers:
  #
  #   * `{:ok, target}`, the target as saved;
  #   * `{:error, changeset}` for a list that breaks a rule, the first of them on
  #     `further_repositories`, naming its line, and nothing written. The rules of the
  #     workspace's domain come first (`Apiary.Lingo.Domain.check_further/3`), in the
  #     software domain those a run's QORY_RUN_REPOSITORIES keeps: owner/name, two
  #     segments of letters, digits, `.`, `_` and `-`, neither starting with `-`, neither
  #     `.` nor `..`, and neither `.git` in any case; at most 200 characters; of the
  #     target's owner, and neither the target's path nor a line before it, all compared
  #     without case; the target's path and the list, joined with commas, at most 256
  #     bytes. In every domain the table's limits hold (`stored_further/2`), and each path
  #     is one of the collections of the target's adapter (`further_collections/2`);
  #   * `Apiary.Access`'s refusal, `{:error, :forbidden}` or `{:error, :not_found}`, and
  #     `{:error, :not_found}` for a target that is gone.
  #
  # Of the `factory` feature, and left out of the module reference.
  @doc false
  @spec set_further_repositories(Scope.t(), Target.t(), String.t() | [String.t()] | nil) ::
          {:ok, Target.t()} | {:error, Ecto.Changeset.t() | Access.reason()}
  def set_further_repositories(%Scope{} = scope, %Target{} = target, paths) do
    lines = lines(paths)

    Repo.transact(fn ->
      with :ok <- Access.authorize(scope, :"target.set_further_repositories", target),
           %Target{} = held <- hold(target) || {:error, :not_found},
           :ok <- check_further(scope.workspace, held, lines) do
        write_further(scope, held, Enum.map(lines, &elem(&1, 0)))
      end
    end)
  end

  # The paths, each with its line, counted from 1, blank lines among the count, so a
  # refusal names the line the person sees.
  defp lines(nil), do: []

  defp lines(text) when is_binary(text),
    do: text |> String.split(["\r\n", "\n", "\r"]) |> lines()

  defp lines(paths) when is_list(paths) do
    for {path, line} <- Enum.with_index(paths, 1),
        path = if(is_binary(path), do: String.trim(path), else: path),
        path != "",
        do: {path, line}
  end

  defp hold(%Target{id: id, organisation_id: organisation_id, workspace_id: workspace_id}) do
    Repo.one(
      from t in Target,
        where: t.id == ^id,
        where: t.organisation_id == ^organisation_id and t.workspace_id == ^workspace_id,
        lock: "FOR UPDATE"
    )
  end

  # The rules of the workspace's domain (`Apiary.Lingo.Domain.check_further/3`), then those
  # of every domain, `stored_further/2` and `further_collections/2`.
  defp check_further(_workspace, %Target{}, []), do: :ok

  # A target without an address is no repository, so it has no further ones.
  defp check_further(_workspace, %Target{path: nil} = target, lines),
    do: {:error, further_error(target, lines, :not_a_collection, 1)}

  defp check_further(workspace, %Target{} = target, lines) do
    paths = Enum.map(lines, &elem(&1, 0))

    with :ok <- Domain.check_further(workspace, target.path, paths),
         :ok <- stored_further(target.path, paths),
         :ok <- further_collections(target, paths) do
      :ok
    else
      {:error, {reason, n}} -> {:error, further_error(target, lines, reason, n)}
    end
  end

  # What the table holds of every domain's list (`targets_further_repositories_check`,
  # `targets_further_repositories_shape_check`): no segment that starts with a dash, and at
  # most 256 bytes with the target's path, joined with commas.
  defp stored_further(path, paths) do
    cond do
      index = Enum.find_index(paths, &String.match?(&1, ~r{(\A|/)-})) ->
        {:error, {:not_a_path, index + 1}}

      byte_size(Enum.join([path | paths], ",")) > 256 ->
        {:error, {:too_long_together, length(paths)}}

      true ->
        :ok
    end
  end

  # further_collections/2 checks that each of `paths` is a live collection of the
  # target's adapter at the target's system and that path, compared without case: a
  # collection of the target's organisation, on a connection that is connected and not
  # ended. `:ok` where each one is. `{:error, {:not_a_collection, n}}` for the first path
  # that is not one, at place `n`, from 1; a target without an address has no such
  # collection. `{:error, {:itself, n}}` for the first path whose collection ref is the
  # target's, so no collection is read twice. The claim checks a run's further
  # repositories here too (`Apiary.Dispatches.Handover`).
  # Of the `factory` feature, and left out of the module reference.
  @doc false
  @spec further_collections(Target.t(), [String.t()]) ::
          :ok | {:error, {:not_a_collection | :itself, pos_integer}}
  def further_collections(%Target{}, []), do: :ok
  def further_collections(%Target{system: nil}, _paths), do: {:error, {:not_a_collection, 1}}

  def further_collections(%Target{} = target, paths) do
    refs = further_refs(target, paths)

    cond do
      index = Enum.find_index(refs, &is_nil/1) ->
        {:error, {:not_a_collection, index + 1}}

      index = Enum.find_index(refs, &(&1 == target.collection_external_ref)) ->
        {:error, {:itself, index + 1}}

      true ->
        :ok
    end
  end

  # further_targets/2 is the target of each of `paths`, further repositories of `target`
  # that `further_collections/2` checked, in order: the collection ref of the live
  # collection of the target's adapter at the target's system and that path, the system
  # and the path. A path with no such collection has none.
  # Of the `factory` feature, and left out of the module reference.
  @doc false
  @spec further_targets(Target.t(), [String.t()]) :: [Apiary.Lingo.Domain.target()]
  def further_targets(%Target{}, []), do: []

  def further_targets(%Target{} = target, paths) do
    for {path, ref} <- Enum.zip(paths, further_refs(target, paths)), ref != nil do
      %{
        adapter_id: target.adapter_id,
        collection_external_ref: ref,
        system: target.system,
        path: path
      }
    end
  end

  # The collection ref of each of `paths`, in order, as `further_collections/2` reads it;
  # nil for a path with none.
  defp further_refs(%Target{} = target, paths) do
    lowered = Enum.map(paths, &String.downcase/1)

    found =
      Repo.all(
        from c in Collection,
          join: k in Apiary.Adapters.Connection,
          on: k.id == c.connection_id and k.organisation_id == c.organisation_id,
          where: c.organisation_id == ^target.organisation_id,
          where: c.adapter_id == ^target.adapter_id and c.target_system == ^target.system,
          where: fragment("lower(?)", c.target_path) in ^lowered,
          where: is_nil(c.ended_at) and not is_nil(c.target_collection_external_ref),
          where: k.state == :connected and is_nil(k.ended_at),
          group_by: fragment("lower(?)", c.target_path),
          select: {fragment("lower(?)", c.target_path), min(c.target_collection_external_ref)}
      )
      |> Map.new()

    Enum.map(lowered, &Map.get(found, &1))
  end

  defp write_further(_scope, %Target{further_repositories: paths} = target, paths),
    do: {:ok, target}

  defp write_further(scope, %Target{} = target, paths) do
    {:ok, saved} = target |> Ecto.Changeset.change(further_repositories: paths) |> Repo.update()

    {:ok, _entry} =
      Audit.record(Repo, scope, :"target.set_further_repositories", saved, %{
        before: %{further_repositories: target.further_repositories},
        after: %{further_repositories: paths}
      })

    {:ok, saved}
  end

  # The target's owner, the first segment of its path, as the refusals name it.
  defp owner(path), do: path |> String.split("/") |> hd()

  # The changeset of a refused list: the reason of the path at place `n` of `lines`, in
  # the words of a page, on `further_repositories`.
  defp further_error(%Target{path: path} = target, lines, reason, n) do
    {entry, line} = Enum.at(lines, n - 1)
    owner = path && owner(path)

    {message, keys} =
      case reason do
        :not_a_path ->
          {dgettext_noop("errors", "Line %{line} is not a path such as %{owner}/docs."),
           line: line, owner: owner}

        :too_long ->
          {dgettext_noop("errors", "Line %{line} is longer than 200 characters."), line: line}

        :other_owner ->
          {dgettext_noop(
             "errors",
             "Line %{line} is not a target of %{owner}; runs of %{target} read only targets of %{owner}."
           ), line: line, owner: owner, target: path}

        :itself ->
          {dgettext_noop("errors", "Line %{line} is %{target} itself."),
           line: line, target: entry}

        :not_a_collection ->
          {dgettext_noop(
             "errors",
             "Line %{line}: choose a target this integration lists. %{path} is not one of them."
           ), line: line, path: entry}

        :repeats ->
          first = first_line(lines, entry)

          {dgettext_noop("errors", "Line %{line} repeats line %{first}."),
           line: line, first: first}

        :too_long_together ->
          # Not `count:`, which `translate_error/1` takes for a plural.
          bytes = byte_size(Enum.join([path | Enum.map(lines, &elem(&1, 0))], ","))

          {dgettext_noop(
             "errors",
             "Together with %{target}, these come to %{bytes} characters; the most is 256."
           ), target: path, bytes: bytes}
      end

    target
    |> Ecto.Changeset.change()
    |> Ecto.Changeset.add_error(:further_repositories, message, keys)
    |> Map.put(:action, :update)
  end

  # The line of the first path of `lines` that is `entry`, compared without case.
  defp first_line(lines, entry) do
    lowered = String.downcase(entry)
    Enum.find_value(lines, fn {path, line} -> if String.downcase(path) == lowered, do: line end)
  end

  ## Pins

  @doc """
  pin/2 pins `target` for the scope's person, after the ones pinned before. Pinning one
  already pinned changes nothing. `{:error, :not_found}` for a target of another
  workspace, one the person does not read and a scope without a person.
  """
  @spec pin(Scope.t(), Target.t()) :: :ok | {:error, :not_found | :forbidden}
  def pin(%Scope{user: %User{id: user_id}} = scope, %Target{} = target) do
    with :ok <- Access.authorize(scope, :"run.read", target) do
      Repo.insert_all(
        Pin,
        [
          %{
            id: Ecto.UUID.generate(),
            organisation_id: target.organisation_id,
            workspace_id: target.workspace_id,
            user_id: user_id,
            target_id: target.id,
            inserted_at: DateTime.utc_now()
          }
        ],
        on_conflict: :nothing,
        conflict_target: [:organisation_id, :user_id, :target_id]
      )

      :ok
    end
  end

  def pin(%Scope{}, _target), do: {:error, :not_found}

  @doc """
  unpin/2 takes `target` out of the scope's person's pins; unpinning one that is not
  pinned changes nothing. Refused as `pin/2` is.
  """
  @spec unpin(Scope.t(), Target.t()) :: :ok | {:error, :not_found | :forbidden}
  def unpin(%Scope{user: %User{id: user_id}} = scope, %Target{} = target) do
    with :ok <- Access.authorize(scope, :"run.read", target) do
      Repo.delete_all(
        from p in Pin,
          where: p.organisation_id == ^target.organisation_id,
          where: p.user_id == ^user_id and p.target_id == ^target.id
      )

      :ok
    end
  end

  def unpin(%Scope{}, _target), do: {:error, :not_found}

  @doc """
  list_pins/2 is the targets the scope's person pinned in its workspace, in the order they
  were pinned, at most `limit`, each with whether its path is also in another system
  (`shared`). None for a scope without a person or a workspace.
  """
  @spec list_pins(Scope.t(), pos_integer) :: [pinned]
  def list_pins(scope, limit \\ 7)

  def list_pins(
        %Scope{
          user: %User{id: user_id},
          organisation: %Organisation{id: organisation_id},
          workspace: %Workspace{id: workspace_id}
        },
        limit
      ) do
    pins =
      Repo.all(
        from p in Pin,
          join: t in Target,
          on: t.id == p.target_id and t.workspace_id == p.workspace_id,
          where: p.organisation_id == ^organisation_id and p.workspace_id == ^workspace_id,
          where: p.user_id == ^user_id,
          order_by: [asc: p.inserted_at, asc: p.id],
          limit: ^limit,
          select: %{
            id: t.id,
            public_id: t.public_id,
            system: t.system,
            path: t.path,
            shared:
              fragment(
                "EXISTS (SELECT 1 FROM targets o WHERE o.workspace_id = ? AND o.path = ? AND o.id <> ?)",
                t.workspace_id,
                t.path,
                t.id
              )
          }
      )

    pins
  end

  def list_pins(%Scope{}, _limit), do: []

  @doc "pinned_ids/1 is the ids of the targets the scope's person pinned in its workspace."
  @spec pinned_ids(Scope.t()) :: MapSet.t(Ecto.UUID.t())
  def pinned_ids(%Scope{user: %User{id: user_id}} = scope) do
    from(p in pins_in_scope(scope), where: p.user_id == ^user_id, select: p.target_id)
    |> Repo.all()
    |> MapSet.new()
  end

  def pinned_ids(%Scope{}), do: MapSet.new()

  @doc "pinned?/2 says whether the scope's person pinned `target`."
  @spec pinned?(Scope.t(), Target.t()) :: boolean
  def pinned?(%Scope{user: %User{id: user_id}} = scope, %Target{id: id}) do
    Repo.exists?(
      from p in pins_in_scope(scope), where: p.user_id == ^user_id, where: p.target_id == ^id
    )
  end

  def pinned?(%Scope{}, _target), do: false

  ## Helpers

  defp in_scope(%Scope{
         organisation: %Organisation{id: organisation_id},
         workspace: %Workspace{id: workspace_id}
       }) do
    from t in Target,
      where: t.organisation_id == ^organisation_id and t.workspace_id == ^workspace_id
  end

  defp pins_in_scope(%Scope{
         organisation: %Organisation{id: organisation_id},
         workspace: %Workspace{id: workspace_id}
       }) do
    from p in Pin,
      where: p.organisation_id == ^organisation_id and p.workspace_id == ^workspace_id
  end
end
