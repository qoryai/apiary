defmodule Apiary.Variables.Agent do
  @moduledoc """
  The prefix that marks a variable for the agent: `AGENT_`, in upper case. In a walled
  run, Forager gives the agent's session only the variables whose names begin with it,
  with the prefix removed once: the agent reads `AGENT_TEST_USER` as `TEST_USER`, and
  `AGENT_AGENT_X` as `AGENT_X`. The match is exact: `agent_x` and `Agent_X` are ordinary
  names. The setup container receives every variable, with `AGENT_` removed from the names
  that begin with it; where a variable without the prefix has the same name, that
  variable's value wins there. `QORY_RUN_SYSTEM` and `QORY_RUN_REPOSITORIES` are not
  subject to the prefix. A run without a wall receives none of these variables, unless its
  machine accepts them; then it receives every variable under the name as typed. The rule
  is written in the Forager contract, in the description of `variables` in
  `priv/contract/run-configuration.schema.json`, copied at the commit in
  `.forager-contract-ref`.

  Qory Apiary sends every variable under the name as typed, in the run configuration's
  `variables`, and each variable under its `AGENT_` name too (`copy/1`), so the agent
  reads every variable under its name, whichever level set it; Forager splits them and removes the prefix on the machine. Qory Apiary
  checks the name on save (`refusal/1`), at every level, and leaves out of a run a name
  whose name without the prefix is on Forager's deny list (`left_out?/1`).

  An `AGENT_` name is also judged as typed: `Apiary.Variables.for_run/2` and the page
  check `Apiary.Variables.Denied.left_out?/1` on the typed name too. A walled run compares
  only the name without the prefix, but a run without a wall, on a machine that accepts
  the variables, gives the typed name to the agent, so both are left out. For example,
  `AGENT_PROXY` matches the pattern `*_PROXY` and no run receives it, though a walled run
  would give the agent `PROXY`.
  """

  alias Apiary.Variables.{Denied, Variable}

  @prefix "AGENT_"

  @typedoc """
  Why a name with the prefix is refused: nothing after it (`:no_name`), a digit after it
  (`:not_a_name`), or a name after it that is reserved for Forager (`:reserved`).
  """
  @type refusal :: :no_name | :not_a_name | :reserved

  @doc """
  name/1 is the name the agent reads for `name`: the name without `AGENT_`, or nil for a
  name without the prefix and for one that `refusal/1` refuses.
  """
  @spec name(String.t()) :: String.t() | nil
  def name(@prefix <> rest = name) do
    if Regex.match?(Variable.name_format(), rest) and is_nil(refusal(name)), do: rest
  end

  def name(name) when is_binary(name), do: nil

  @doc """
  copy/1 is the name a variable `name` is sent under again for the agent:
  `name` with `AGENT_` before it, so that a walled run gives the agent `name` too
  (`Apiary.Variables.for_run/2`). nil for a name that has the prefix, which the agent
  reads already.
  """
  @spec copy(String.t()) :: String.t() | nil
  def copy(@prefix <> _rest), do: nil
  def copy(name) when is_binary(name), do: @prefix <> name

  @doc """
  refusal/1 is why a save of `name` is refused for its prefix, or nil: `:no_name` for
  `AGENT_` alone, `:not_a_name` for `AGENT_` followed by a digit, and `:reserved` for
  `AGENT_` followed by a name that `Apiary.Variables.Denied.refused?/1` refuses, such as
  `AGENT_QORY_X`. Only the upper-case prefix is checked.
  """
  @spec refusal(String.t()) :: refusal | nil
  def refusal(@prefix), do: :no_name
  def refusal(@prefix <> <<digit, _rest::binary>>) when digit in ?0..?9, do: :not_a_name
  def refusal(@prefix <> rest), do: if(Denied.refused?(rest), do: :reserved)
  def refusal(name) when is_binary(name), do: nil

  @doc """
  left_out?/1 says whether `name` has the prefix and the name the agent reads for it is
  one that Forager leaves out of a run (`Apiary.Variables.Denied.left_out?/1`), such as
  `AGENT_GITHUB_TOKEN`. Such a name is saved, and a run is given no variable of it.
  """
  @spec left_out?(String.t()) :: boolean
  def left_out?(name) when is_binary(name) do
    case name(name) do
      nil -> false
      stripped -> Denied.left_out?(stripped)
    end
  end
end
