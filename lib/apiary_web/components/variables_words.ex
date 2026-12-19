defmodule ApiaryWeb.VariablesWords do
  @moduledoc false

  # The line that asks a person to add variables to a target, in rich text
  # (`ApiaryWeb.RichText`): "Add SITE_URL to example/site's variables.", the
  # names in code, the target's name a link to its Secrets and variables tab where there is
  # a path.
  # A run's end reads it where its verdict asks for variables
  # (`Apiary.Stages.escalate_variables/1`), and so does the run that waits for them
  # (`Apiary.Runs.Waiting`).

  use Gettext, backend: ApiaryWeb.Gettext

  import ApiaryWeb.RichText, only: [rich_gettext: 2]

  alias ApiaryWeb.TargetComponents

  @doc """
  line/3 is the line for `names`, at least one, and `target`, anything with its `system`
  and `path`; the target's name is a link to `path`, plain where `path` is nil.
  """
  @spec line([String.t(), ...], map, String.t() | nil) :: list
  def line(names, target, path) do
    label = TargetComponents.target_label(target.system, target.path, false)
    target = if path, do: {:link, path, label}, else: label

    case Enum.map(names, &{:code, &1}) do
      [name] ->
        rich_gettext("Add %{name} to %{target}'s variables.", name: name, target: target)

      [first, second] ->
        rich_gettext("Add %{first} and %{second} to %{target}'s variables.",
          first: first,
          second: second,
          target: target
        )

      parts ->
        {init, [last]} = Enum.split(parts, -1)

        rich_gettext("Add %{names} and %{last} to %{target}'s variables.",
          names: Enum.intersperse(init, ", "),
          last: last,
          target: target
        )
    end
  end

  @doc """
  path/3 is the path of `target`'s Secrets and variables tab,
  `…/targets/tg_…/variables`, in the organisation and the workspace given.
  """
  @spec path(term, term, TargetComponents.addressed()) :: String.t()
  def path(organisation, workspace, target),
    do: TargetComponents.target_path(organisation, workspace, target, ["variables"])
end
