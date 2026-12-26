defmodule Apiary.Lingo.Domain.Software do
  @moduledoc """
  The software domain: a target is a repository, its system a forge. Its labelling rule is
  the one `qory run` follows when it takes the labels from the origin remote: the
  `forge` label is the system and the `repository` label the path. Both must be labels
  that can name a target (`Apiary.Runs.Target.label/1`), or the run names none. Any
  other label, sent by Forager beside them, names nothing here. The `repositories` label,
  which Qory may add to a run (`paths_label/0`), names nothing here either.

  A work item needs a target, its repository, which has an address: a target without
  one breaks the domain's rules. The address's rules are those of the run variables
  `QORY_RUN_SYSTEM` and `QORY_RUN_REPOSITORIES`: the system a host name, the path
  `owner/name` with no segment that starts with a dash. Take in checks them, and a
  claim checks them again with the further repositories. A collection's environment
  is prebuilt, and a target may have a harness file at its root.

  Its workspace type is Qory's `qory.software` (`definition/0`). The type settings of a
  session of a stage's run have `full_suite`, whether the full test suite runs after the
  session (`type_settings/1`). A change request's states show Lucide's git icons
  (`change_icons/0`).
  """
  # Qory adds the `repositories` label to a run a claim registers, with the `factory` feature.
  @behaviour Apiary.Lingo.Domain

  use Gettext, backend: ApiaryWeb.Gettext

  alias Apiary.Lingo.Domain.Definition
  alias Apiary.Runs.{RunVariables, Target}

  @system_label "forge"
  @path_label "repository"
  @paths_label "repositories"

  @impl true
  def target(%{} = labels) do
    with system when is_binary(system) <- Target.label(labels[@system_label]),
         path when is_binary(path) <- Target.label(labels[@path_label]) do
      {:ok, %{system: system, path: path}}
    else
      _ -> :none
    end
  end

  @impl true
  def target_labels, do: [@system_label, @path_label]

  @impl true
  def paths_label, do: @paths_label

  # The rules of QORY_RUN_REPOSITORIES, which `run_variables/2` checks again at a claim.
  @impl true
  def check_further(path, picked), do: RunVariables.check_repositories(path, picked)

  @impl true
  def name, do: "software"

  @impl true
  def label, do: gettext("Software workspace")

  # A person reads the line where they pick a type, in any locale, so it says repository in
  # every domain: the `workspace type` context lets it keep the software words.
  @impl true
  def description,
    do:
      pgettext(
        "workspace type",
        "For work on code. Each ticket needs a repository, and Qory reads the repository's code."
      )

  @impl true
  def type_name, do: pgettext("workspace type", "Software factory")

  @impl true
  def type_line,
    do: pgettext("workspace type", "For work on code. Each ticket needs a repository.")

  # A pull request's icons; checks failing keeps the general set's x.
  @impl true
  def change_icons,
    do: %{
      open: "lucide-git-pull-request-draft",
      handed_over: "lucide-git-pull-request",
      conflicts: "lucide-git-merge-conflict",
      failing: "hero-x-mark-micro",
      behind: "lucide-git-compare-arrows",
      accepted: "lucide-git-merge",
      closed: "lucide-git-pull-request-closed"
    }

  @impl true
  def target_required?, do: true

  @impl true
  def check_target(%{system: system, path: path}) when is_binary(system) and is_binary(path) do
    case RunVariables.for_target(%{system: system, path: path}) do
      {:ok, _variables} -> :ok
      {:error, _rule} -> {:error, :target_invalid}
    end
  end

  # A repository has an address: a target without one is no repository.
  def check_target(_no_address), do: {:error, :target_invalid}

  @impl true
  def run_variables(target, picked), do: RunVariables.for_target(target, picked)

  @impl true
  def prebuilds?, do: true

  @impl true
  def harness_file?, do: true

  @impl true
  def pushes?, do: true

  # A full commit id: 40 or 64 lowercase hex characters. Qory Apiary reads no git, so it
  # checks only that form.
  @commit ~r/\A(?:[0-9a-f]{40}|[0-9a-f]{64})\z/

  @impl true
  def result_ref?(ref), do: Regex.match?(@commit, ref)

  # A run writes the branch `qory/` and the name of the work item's place, such as
  # `qory/6-show-the-opening-hours`, and pushes it as a branch of the repository.
  @impl true
  def write_place(name), do: %{kind: "work_branch", ref: "qory/" <> name}

  @impl true
  def write_paths(ref), do: ["refs/heads/" <> ref]

  # A change request that a run may not push to gets the branch of the run's place, a
  # dash and the change request's folder name.
  @impl true
  def fallback_place(ref, name), do: ref <> "-" <> name

  @impl true
  def write_place_prefix, do: "qory/"

  @impl true
  def target_noun, do: "repository"

  @impl true
  def copy_noun, do: "checkout"

  @impl true
  def definition, do: Definition.qory("qory.software", "software-factory")

  # `full_suite` is true for a run with a workflow that writes, for an entry of a loop's body
  # (`loop_entry` an index), a loop, or an entry with `first_attempt: true`. A run whose
  # workflows read or do not push runs none, and neither does an entry with `full_suite: false`,
  # in a loop's body too. A run of Explore follows the same rule.
  @impl true
  def type_settings(%{level: level, entry: entry, loop_entry: loop_entry}),
    do: %{"full_suite" => full_suite?(level, entry, loop_entry)}

  @impl true
  def type_settings_values, do: [%{"full_suite" => true}, %{"full_suite" => false}]

  defp full_suite?(level, _entry, _loop_entry) when level != :write, do: false
  defp full_suite?(_level, %{"full_suite" => false}, _loop_entry), do: false
  defp full_suite?(_level, _entry, loop_entry) when is_integer(loop_entry), do: true
  defp full_suite?(_level, %{"loop" => _loop}, nil), do: true
  defp full_suite?(_level, %{"first_attempt" => true}, nil), do: true
  defp full_suite?(_level, _entry, nil), do: false
end
