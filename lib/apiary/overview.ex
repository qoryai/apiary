defmodule Apiary.Overview do
  # The figures of a workspace's Overview: its lists of work items (`lists/2`), what each of
  # the last fourteen days did (`days/3`) and where the work was (`work/3`). Each is raw: a
  # time is a `DateTime`, a duration whole seconds, a cost a `Decimal`, nil where nothing
  # reported one, and every word is the page's.
  #
  # Everything is of the scope's workspace alone. The lists have the test work items too; the
  # figures leave them out, with their runs. The number of reads does not grow with the
  # number of rows, runs or work items, but for the shortcut of
  # `Apiary.Stages.stopped_beside/1`. `lists/2` asks `work_item.read`; the others check no
  # access: the page does.
  #
  # The module reference leaves out this module of the `factory` feature.
  @moduledoc false

  import Ecto.Query, warn: false

  alias Apiary.Accounts.Scope
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Nodes.Node
  alias Apiary.Overview.{Figures, Lists}
  alias Apiary.Repo
  alias Apiary.Runs.Run
  alias Apiary.WorkItems.{Standing, State, WorkItem}

  @typedoc "A work item as a row names it: `id` is its public id."
  @type work_item :: %{
          id: String.t(),
          number: pos_integer,
          title: String.t(),
          test: boolean
        }

  @typedoc """
  The one thing a work item waits for: to approve a stage, to answer `n` questions, nil
  where their file cannot be read, to decide on a stage that stopped, or to add what a stage
  misses. The name is nil where the workspace has no process.
  """
  @type ask ::
          {:approve | :decide | :add, String.t() | nil} | {:answer, pos_integer | nil}

  @typedoc """
  Why something stopped: a fault in Qory, no machine for a stage, `n` work items that wait
  for a silent machine, or a provider that needs a new sign-in or a new key.
  """
  @type why ::
          :paused
          | {:no_machine, String.t() | nil}
          | {:waits, pos_integer}
          | :sign_in
          | :new_key

  @typedoc """
  What a finished work item made, or what one at a gate waits for: a change request in
  another system, with its `url`, its ref as `label` and what the system calls it as `noun`,
  nil for the default; or an `artifact`, with its type's name as `label`.
  """
  @type result :: %{
          label: String.t() | nil,
          noun: %{one: String.t(), other: String.t()} | nil,
          url: String.t() | nil,
          artifact:
            %{
              id: String.t(),
              version_id: String.t(),
              type: String.t(),
              name: String.t(),
              number: pos_integer
            }
            | nil
        }

  @type lists :: %{
          waiting: %{
            count: non_neg_integer,
            rows: [%{work_item: work_item, ask: ask, since: DateTime.t()}]
          },
          progress: %{
            count: non_neg_integer,
            rows: [
              %{
                work_item: work_item,
                stage: String.t() | nil,
                doing:
                  {:workflow, String.t()}
                  | :queued
                  | {:member, Apiary.Accounts.User.t()}
                  | {:result, result}
                  | nil,
                since: DateTime.t()
              }
            ]
          },
          stopped: [
            %{
              subject:
                {:work_item, work_item}
                | {:node, Node.t()}
                | {:provider, Apiary.Connections.Connection.t()},
              why: why,
              since: DateTime.t() | nil
            }
          ],
          done: %{
            rows: [%{work_item: work_item, result: result | nil, at: DateTime.t()}],
            more?: boolean
          }
        }

  @type day :: %{
          date: Date.t(),
          cost: Decimal.t() | nil,
          runs: non_neg_integer,
          failed: non_neg_integer,
          done: non_neg_integer,
          agents: non_neg_integer | nil,
          waiting: non_neg_integer | nil
        }

  @type days :: %{
          days: [day],
          cost: Decimal.t() | nil,
          runs: non_neg_integer,
          failed: non_neg_integer,
          done: non_neg_integer,
          cost_per_done: Decimal.t() | nil,
          to_done: non_neg_integer | nil,
          agents: non_neg_integer | nil,
          waiting: non_neg_integer | nil,
          without_cost: [%{program: String.t(), runs: pos_integer}]
        }

  @type bar :: %{
          key: String.t(),
          name: String.t(),
          kind: :stage | :process | :removed,
          seconds: non_neg_integer,
          runs: non_neg_integer,
          cost: Decimal.t() | nil,
          workflows: [
            %{
              id: String.t(),
              name: String.t(),
              seconds: non_neg_integer,
              runs: pos_integer,
              cost: Decimal.t() | nil
            }
          ]
        }

  @doc """
  lists/2 is the four lists at `now`: what waits for the scope's person, the oldest first;
  what is in progress, the newest start first; what stopped, the longest first; and what is
  done, the newest first. Every live work item stands in one list
  (`Apiary.WorkItems.Standing`), but a test one whose latest run passed, which stands in
  none, done or not. One at a gate that waits for another system is in progress with what it
  waits for (`{:result, _}`), one that waits for another person with its stage alone, each
  since it waits. One that waits for a silent machine or a provider's key is counted in the
  row of that machine or provider.
  """
  @spec lists(Scope.t(), DateTime.t()) :: lists
  def lists(%Scope{} = scope, %DateTime{} = now), do: Lists.read(scope, now)

  @doc """
  days/3 is what each of the fourteen days to `today` did, the oldest first, in the time
  zone `zone`, with the sums over them. A run counts on the day it started, or was queued
  while it has not started, and as `failed` where it failed or was lost, not where a fault in
  Qory stopped it. A finished work item, every stage done, counts on the day it closed: the
  averages `agents` and `waiting` share the time from its take in to its end, `to_done`, into
  that in which a run worked on it and the rest, and `cost_per_done` is the average cost of
  all its runs. `without_cost` is the programs whose runs of these days report no cost.
  """
  @spec days(Scope.t(), Date.t(), String.t()) :: days
  def days(%Scope{} = scope, %Date{} = today, zone) when is_binary(zone),
    do: Figures.days(scope, today, zone)

  @doc """
  work/3 is where the runs of the days of `days/3` worked, in the order to show: every stage
  of the process that starts at take in, by today's name; each other process that ran, as one
  row; then what ran and the process no longer has, by the last name it had. A stage or a
  process that only a trial has, and that ran, stands after those of its kind. The workflows of
  each are the longest first. A run counts once in a row and once in each workflow that it
  ran, and a run of no queue in none.
  """
  @spec work(Scope.t(), Date.t(), String.t()) :: [bar]
  def work(%Scope{} = scope, %Date{} = today, zone) when is_binary(zone),
    do: Figures.work(scope, today, zone)

  @doc """
  empty?/1 is whether the workspace has no work yet: no work item but test ones that ended or
  whose latest run passed, such as its set-up's, and no run but those of test work items.
  """
  @spec empty?(Scope.t()) :: boolean
  def empty?(%Scope{workspace: workspace}) do
    work_items =
      from w in WorkItem,
        where: w.workspace_id == ^workspace.id,
        where:
          not w.test or
            (w.state not in ^State.ended_states() and
               w.id not in subquery(Standing.passed_tests(workspace)))

    runs =
      from r in Run,
        left_join: d in DispatchRun,
        on: d.id == r.dispatch_run_id,
        left_join: w in WorkItem,
        on: w.id == d.work_item_id,
        where: r.workspace_id == ^workspace.id and (is_nil(w.id) or not w.test)

    not Repo.exists?(work_items) and not Repo.exists?(runs)
  end
end
