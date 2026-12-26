defmodule Apiary.Lingo.Domain.Example do
  @moduledoc """
  A domain for the tests only, registered beside the software domain in `config/test.exs`:
  its target is named by the `account` label in the system the `platform` label names. It
  has no catalogue, so its locales fall back to the language's. A work item needs no
  target. A target it has may have no address; an address it has is a host name
  (`Apiary.Lingo.Domain.host?/1`) and a path of 1 to 200 characters that can be a label.
  A run gets no run variables; an address that is no host name, or the path `closed`,
  breaks its rules for them. No environment is prebuilt, and no target has a harness
  file. It has no label for a run's paths until a test gives it one
  (`put_paths_label/1`). A run that writes pushes, as in the software domain; the
  reference of what it pushed starts with `reply-`. In the texts about why a run
  stopped, a target is an "account" and the copy a run writes to is a "copy". Its
  workspace type is `qory.example` (`definition/0`), with the software domain's template,
  or the one a test sets for its process (`put_template/1`). A session of a stage's run
  has no type settings.
  """
  @behaviour Apiary.Lingo.Domain

  alias Apiary.Lingo.Domain
  alias Apiary.Lingo.Domain.Definition
  alias Apiary.Runs.Target

  @impl true
  def target(%{} = labels) do
    with system when is_binary(system) <- Target.label(labels["platform"]),
         path when is_binary(path) <- Target.label(labels["account"]) do
      {:ok, %{system: system, path: path}}
    else
      _ -> :none
    end
  end

  @impl true
  def target_labels, do: ["platform", "account"]

  @impl true
  def paths_label, do: Process.get({__MODULE__, :paths_label})

  @doc "The label of a run's paths in the example domain, in the calling process."
  def put_paths_label(label), do: Process.put({__MODULE__, :paths_label}, label)

  @impl true
  def name, do: "example"

  @impl true
  def label, do: "Example workspace"

  @impl true
  def description, do: "For the tests only."

  @impl true
  def type_name, do: "Example"

  @impl true
  def type_line, do: "For the tests only."

  @impl true
  def target_required?, do: false

  @impl true
  def check_target(%{system: nil, path: nil}), do: :ok

  def check_target(%{system: system, path: path}) do
    if Domain.host?(system) and is_binary(Target.label(path)) and String.length(path) <= 200,
      do: :ok,
      else: {:error, :target_invalid}
  end

  @impl true
  def run_variables(%{system: system, path: path}, picked) when is_list(picked) do
    cond do
      not Domain.host?(system) -> {:error, :system_invalid}
      path == "closed" -> {:error, :account_closed}
      true -> {:ok, nil}
    end
  end

  @impl true
  def prebuilds?, do: false

  @impl true
  def harness_file?, do: false

  @impl true
  def pushes?, do: true

  @impl true
  def result_ref?(ref), do: String.starts_with?(ref, "reply-")

  @impl true
  def write_place(name), do: %{kind: "draft_reply", ref: "drafts/" <> name}

  @impl true
  def write_paths(ref), do: ["refs/heads/" <> ref]

  @impl true
  def fallback_place(ref, name), do: ref <> "." <> name

  @impl true
  def write_place_prefix, do: "drafts/"

  @impl true
  def target_noun, do: "account"

  @impl true
  def copy_noun, do: "copy"

  @impl true
  def definition,
    do: Definition.qory("qory.example", Process.get({__MODULE__, :template}, "software-factory"))

  @doc """
  put_template/1 sets the module of the Qory harness with the type's template, for the
  calling process.
  """
  @spec put_template(String.t()) :: :ok
  def put_template(module) when is_binary(module) do
    Process.put({__MODULE__, :template}, module)
    :ok
  end

  @impl true
  def type_settings(%{}), do: nil

  @impl true
  def type_settings_values, do: []
end
