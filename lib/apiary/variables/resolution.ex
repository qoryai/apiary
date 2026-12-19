defmodule Apiary.Variables.Resolution do
  @moduledoc """
  The variables in force for a holder's runs, resolved down its chain of levels: the level
  above the workspace, when the edition keeps one (`Apiary.Policy.Above`, its
  `variables`), then the workspace, then, for a repository, the repository. The holder is
  the workspace, whose chain is the first two, or a repository (a target), whose chain is
  all three.

  `resolve/1` takes the levels from the top down and gives, for each name:

    * the **value** in force: the lowest level's that sets the name, unless a level above
      it **locked** the name, and then the locking level's;
    * its **provenance**, for the pages: the level that set the value in force
      (`set_by`), the level that locked it (`locked_by`, or nil), and the levels below a
      lock whose own value was set aside (`ignored`).

  Names are compared without case: `NODE_ENV` and `node_env` are one name, and it keeps
  the spelling of the highest level that sets it. A level locks a name only against the
  levels below it; a lock of the lowest level holds nothing. A lock holds against the
  `AGENT_` name of the name too: the levels below set it aside (`ignored`), so the agent
  reads the locked name's value, and an `AGENT_` name that only levels below the lock set
  has an entry with no value and no `set_by`. A name Forager keeps for
  itself (`Apiary.Variables.Denied.refused?/1`), an `AGENT_` name that a save refuses
  (`Apiary.Variables.Agent.refusal/1`), or a name that breaks the name rule is left out,
  from whichever level it comes, so a level above that sets one does not pass it on.

  A level may set a name as a stored secret too (`Apiary.Secrets`): a secret and a
  variable are one name, and the same rules hold for both, whichever kind each level
  sets. A secret's entry (`kind: :secret`) has no value, and a run receives no secret of
  the resolution here: `values/1`, `copies/1`, `pairs/1` and `size/1` read only the
  variables in force. A variable that a lower level's secret overrides, or a level above
  locks as a secret, is in none of them. A save refuses a name that one level sets as both
  kinds; where rows hold both anyway, the variable is in force.

  `values/1` maps each name to its value, `%{NAME => value}`. A run receives its
  workspace's and its repository's resolution, less the names Forager leaves out of a run
  (`Apiary.Variables.for_run/2`), in its run configuration's `variables`, and each name a
  second time, under its `AGENT_` name (`copies/1`). A holder's resolution sets at most
  63 variables and secrets, each counted once whatever its copies, and its
  variables, with those copies, take at most #{65_536} bytes of names and values (`size/1`,
  `check_limits/1`). The run configuration's `variables` take 128 names and 64 KiB
  (`priv/contract/run-configuration.schema.json`), and 2 of the names are the run's own,
  `QORY_RUN_SYSTEM` and `QORY_RUN_REPOSITORIES`: a variable and its copy are two names, so
  63 of them are at most 126.
  `Apiary.Variables` refuses a save that would take any holder over them, and the claim
  that registers a run refuses a run whose levels together pass them.
  """

  alias Apiary.Variables.{Agent, Denied, Variable}

  # What a person sets: half the 126 names the run configuration leaves a holder, as each
  # variable goes with its `AGENT_` copy.
  @max_names 63
  @max_bytes 65_536

  @typedoc "A level of the chain."
  @type level :: :above | :workspace | :target

  @typedoc "A name as resolved, with its provenance: a variable's, or a secret's, without a value."
  @type entry :: %{
          name: String.t(),
          kind: :variable | :secret,
          value: String.t() | nil,
          set_by: level | nil,
          locked_by: level | nil,
          ignored: [level]
        }

  @typedoc "A holder's resolution: its entries, by name without case."
  @type t :: %__MODULE__{entries: [entry]}

  defstruct entries: []

  @doc "The most variables and secrets a holder's resolution sets, and a run takes: 63."
  @spec max_names() :: pos_integer
  def max_names, do: @max_names

  @doc "The most bytes of names and values a holder's resolution has."
  @spec max_bytes() :: pos_integer
  def max_bytes, do: @max_bytes

  @doc """
  resolve/1 resolves `levels`, from the top down: each `{level, items}`, the items
  `Apiary.Variables.Variable` structs, of which only `name`, `value` and `locked` are
  read, and a level's secrets, maps of `name`, `locked` and `secret: true`, before its
  variables.
  """
  @spec resolve([{level, [Variable.t() | map]}]) :: t
  def resolve(levels) when is_list(levels) do
    resolved =
      Enum.reduce(levels, %{}, fn {level, variables}, acc ->
        Enum.reduce(variables, acc, &take(level, &1, &2))
      end)

    %__MODULE__{
      entries: resolved |> Enum.sort_by(fn {key, _entry} -> key end) |> Enum.map(&elem(&1, 1))
    }
  end

  defp take(level, %{name: name} = item, acc) when is_binary(name) do
    {kind, value} =
      if Map.get(item, :secret) == true,
        do: {:secret, nil},
        else: {:variable, Map.get(item, :value)}

    if (kind == :secret or is_binary(value)) and valid_name?(name) do
      key = String.downcase(name)
      locks = if Map.get(item, :locked) == true, do: level

      case acc do
        # A lock holds against the levels below the one that set it.
        %{^key => %{locked_by: locked_by} = entry}
        when not is_nil(locked_by) and locked_by != level ->
          Map.put(acc, key, %{entry | ignored: entry.ignored ++ [level]})

        # And against their `AGENT_` name of it, which would give the agent another value.
        _other ->
          if agent_held?(acc, name, level),
            do: set_aside(acc, key, name, kind, level),
            else: put(acc, key, name, kind, value, level, locks)
      end
    else
      acc
    end
  end

  defp take(_level, _item, acc), do: acc

  # Whether `name` is the `AGENT_` name of a name locked at a level above `level`.
  defp agent_held?(acc, name, level) do
    case Agent.name(name) do
      nil ->
        false

      held ->
        case Map.get(acc, String.downcase(held)) do
          %{locked_by: locked_by} when not is_nil(locked_by) ->
            depth(locked_by) < depth(level)

          _none ->
            false
        end
    end
  end

  # An `AGENT_` name set aside: its entry keeps the value in force, if a level at or above
  # the lock set one; else an entry with no value, set by no level, says it was.
  defp set_aside(acc, key, name, kind, level) do
    Map.update(
      acc,
      key,
      %{name: name, kind: kind, value: nil, set_by: nil, locked_by: nil, ignored: [level]},
      &%{&1 | ignored: &1.ignored ++ [level]}
    )
  end

  defp put(acc, key, name, kind, value, level, locks) do
    case acc do
      # A lower level's value, or the other kind at the same level: a lock of either at
      # this level holds.
      %{^key => entry} ->
        Map.put(acc, key, %{
          entry
          | kind: kind,
            value: value,
            set_by: level,
            locked_by: locks || if(entry.locked_by == level, do: level)
        })

      _none ->
        Map.put(acc, key, %{
          name: name,
          kind: kind,
          value: value,
          set_by: level,
          locked_by: locks,
          ignored: []
        })
    end
  end

  defp valid_name?(name),
    do:
      Regex.match?(Variable.name_format(), name) and not Denied.refused?(name) and
        is_nil(Agent.refusal(name))

  @doc """
  values/1 is the resolution's variables in force as a map of each name to its value,
  `%{NAME => value}`.
  """
  @spec values(t) :: %{String.t() => String.t()}
  def values(%__MODULE__{entries: entries}),
    do:
      for(
        %{kind: :variable, set_by: set_by} = entry when not is_nil(set_by) <- entries,
        into: %{},
        do: {entry.name, entry.value}
      )

  @doc "entry/2 is the entry of `name`, compared without case, or nil."
  @spec entry(t, String.t()) :: entry | nil
  def entry(%__MODULE__{entries: entries}, name) when is_binary(name) do
    key = String.downcase(name)
    Enum.find(entries, &(String.downcase(&1.name) == key))
  end

  @doc """
  copies/1 is the `AGENT_` copy of each name, with its value in force, `{"AGENT_NAME",
  value}`, so that a walled run gives the agent the name too (`Apiary.Variables.Agent.copy/1`),
  whichever level set it. A name that has the prefix has none. A copy gives way to the
  level's `AGENT_` name where a level locks that name, or where it is set at the same level
  as the name or below it: that value is the one the agent reads. Otherwise the copy wins,
  as a lower level's value wins over a higher one's (`pairs/1`).
  """
  @spec copies(t) :: [{String.t(), String.t()}]
  def copies(%__MODULE__{entries: entries} = resolution) do
    for %{kind: :variable, name: name, value: value, set_by: set_by} when not is_nil(set_by) <-
          entries,
        copy = Agent.copy(name),
        copy_wins?(entry(resolution, copy), set_by),
        do: {copy, value}
  end

  defp copy_wins?(nil, _set_by), do: true
  defp copy_wins?(%{set_by: nil}, _set_by), do: true
  defp copy_wins?(%{locked_by: locked_by}, _set_by) when not is_nil(locked_by), do: false
  defp copy_wins?(%{set_by: agent_set_by}, set_by), do: depth(agent_set_by) < depth(set_by)

  # How far down the chain a level is.
  defp depth(:above), do: 0
  defp depth(:workspace), do: 1
  defp depth(:target), do: 2

  @doc """
  pairs/1 is each name and value a run receives of the resolution, `{name, value}`: its
  variables' entries, but those a copy wins over, and the copies (`copies/1`).
  """
  @spec pairs(t) :: [{String.t(), String.t()}]
  def pairs(%__MODULE__{entries: entries} = resolution) do
    copies = copies(resolution)
    over = MapSet.new(copies, fn {copy, _value} -> String.downcase(copy) end)

    for(
      %{kind: :variable, name: name, value: value, set_by: set_by} when not is_nil(set_by) <-
        entries,
      String.downcase(name) not in over,
      do: {name, value}
    ) ++ copies
  end

  @doc """
  size/1 is how many names the resolution sets, its variables and secrets in force, each
  once whatever its copies, and how many bytes of names and values a run takes of it
  (`pairs/1`).
  """
  @spec size(t) :: %{names: non_neg_integer, bytes: non_neg_integer}
  def size(%__MODULE__{entries: entries} = resolution) do
    pairs = pairs(resolution)

    %{
      names: Enum.count(entries, &(not is_nil(&1.set_by))),
      bytes: Enum.reduce(pairs, 0, fn {name, value}, sum -> sum + byte_size(name <> value) end)
    }
  end

  @doc """
  check_limits/1 is `:ok` for a resolution within the contract's limits, else
  `{:error, :too_many_names}` past #{@max_names} names, or `{:error, :too_large}` past
  #{@max_bytes} bytes of names and values.
  """
  @spec check_limits(t) :: :ok | {:error, :too_many_names | :too_large}
  def check_limits(%__MODULE__{} = resolution), do: check_size(size(resolution))

  @doc "check_size/1 is `check_limits/1` of a size as `size/1` gives it."
  @spec check_size(%{names: non_neg_integer, bytes: non_neg_integer}) ::
          :ok | {:error, :too_many_names | :too_large}
  def check_size(%{names: names, bytes: bytes}) do
    cond do
      names > @max_names -> {:error, :too_many_names}
      bytes > @max_bytes -> {:error, :too_large}
      true -> :ok
    end
  end
end
