defmodule Apiary.Lingo.Domain do
  @moduledoc """
  What makes the engine one kind of work. The engine speaks of a **target** in a
  **system**; a domain names them for one kind of work and says which of a run's labels
  identify the target (its labelling rule). The software domain
  (`Apiary.Lingo.Domain.Software`) calls a target a repository and its system a forge.

  A workspace has its domain, stored by name in `workspaces.domain` and chosen when it is
  created; every member of the workspace reads the same words. `domains/0` is the registry
  of the domains there are, by name; `for_workspace/1` reads a workspace's through it.
  There is one: the software domain, the default, which a render outside any workspace
  reads. Nothing changes a workspace's domain. Code that reads a run's labels for its
  target asks here and never names a label itself.

  A domain also sets the rules of a work item's target: whether a work item needs one
  (`c:target_required?/0`), what a target's path may be (`c:check_target/1`), the run
  variables a run of the target gets (`c:run_variables/2`), whether its collections'
  environments are prebuilt (`c:prebuilds?/0`), and whether a target may have a harness
  file (`c:harness_file?/0`). Code that applies one of these rules asks here, through the
  workspace (`check_target/2`, `run_variables/3`, `prebuilds?/1`, `harness_file?/1`).
  A domain also sets the type settings of each session of a stage's run
  (`c:type_settings/1`, `type_settings/2`), and lists every value they can have
  (`c:type_settings_values/0`).

  A domain may name the icons of a change request's states (`c:change_icons/0`), as the
  software domain names git icons; `change_icon/2` gives a state's icon and colour in a
  workspace, from the general set where its domain names none.

  A domain is a workspace type, with a definition (`c:definition/0`,
  `Apiary.Lingo.Domain.Definition`). A workspace stores the key of its type's definition
  in `workspaces.type`, set when it is created, beside its domain.
  """

  alias Apiary.Lingo.Domain.Definition
  alias Apiary.Organisations.Workspace

  # Every domain there is, by the name a workspace stores. A new domain is a module here
  # and a catalogue per language (`docs/lingo.md`), never a migration. The tests register
  # one more of their own (`config/test.exs`), so they see a workspace's domain read
  # through the registry and not assumed.
  @domains Map.merge(
             %{"software" => Apiary.Lingo.Domain.Software},
             Application.compile_env(:apiary, [__MODULE__, :test_domains], %{})
           )
  @default Apiary.Lingo.Domain.Software

  # The tests' domains are test support, which a build that runs the core's tests from a
  # project depending on the core compiles after the core: not there to check a call
  # against yet.
  @compile {:no_warn_undefined, Map.values(@domains)}

  # A change request's state: its icon where the domain names none (`c:change_icons/0`),
  # and its colour in every domain, with the colour of the dot while its checks run. Each
  # class is written whole, so Tailwind finds it here (`assets/css/app.css` reads
  # `lib/apiary/lingo`). Conflicts and running checks are amber in `caution`: `warning`
  # is under 3:1 on the light theme's page.
  @change_icons %{
    open: "hero-ellipsis-horizontal-circle-micro",
    handed_over: "hero-paper-airplane-micro",
    conflicts: "hero-exclamation-triangle-micro",
    failing: "hero-x-mark-micro",
    behind: "hero-backward-micro",
    accepted: "hero-check-circle-micro",
    closed: "hero-x-circle-micro"
  }
  @change_colours %{
    open: "text-faint",
    handed_over: "text-success",
    conflicts: "text-caution",
    failing: "text-error",
    behind: "text-muted",
    accepted: "text-accepted",
    closed: "text-error",
    running: "text-caution"
  }

  @typedoc "An address as a run's labels name it: its system and its path in that system."
  @type address :: %{system: String.t(), path: String.t()}

  @typedoc """
  A target: one of an adapter's collections, by the adapter and the adapter's ref of it,
  and its address, `system` and `path`, both nil for a place with no address.
  """
  @type target :: %{
          adapter_id: Ecto.UUID.t(),
          collection_external_ref: String.t(),
          system: String.t() | nil,
          path: String.t() | nil
        }

  @typedoc """
  A state of a change request, as its icon shows it: `open`, not handed over for review
  yet; `handed_over`, open and handed over for review; `conflicts`, it has conflicts with
  its base; `failing`, its checks fail; `behind`, it is behind its base; `accepted`; or
  `closed` without being accepted.
  """
  @type change_state ::
          :open | :handed_over | :conflicts | :failing | :behind | :accepted | :closed

  @typedoc "Run variables: each variable's name, with its value."
  @type variables :: %{required(String.t()) => String.t()}

  @typedoc """
  A session of a stage's run, as `c:type_settings/1` reads it: `level`, the highest access
  level of the workflows that the run runs, which can be lower than the run's; `entry`, the
  stage's entry of the session, a workflow entry or a loop; and `loop_entry`, the index of
  the session's entry in its loop's body, nil outside a loop.
  """
  @type session_facts :: %{
          level: :read | :write_no_push | :write,
          entry: map,
          loop_entry: non_neg_integer | nil
        }

  @doc """
  The address of the target a run's labels name, by the domain's labelling rule:
  `{:ok, %{system:, path:}}`, or `:none` when the labels name none, or name one that
  cannot be a target's (`Apiary.Runs.Target.label/1`). `labels` is untrusted: any map, of
  any values.
  """
  @callback target(labels :: map) :: {:ok, address} | :none

  @doc """
  The labels that name a target by the domain's labelling rule, the system's first and
  then the path's: what a page shows first among a run's labels, and links to the target.
  """
  @callback target_labels() :: [String.t()]

  @doc """
  The label, the plural of the path's, that Qory may add beside `target_labels/0` to a
  run: its value is the run's path first, then the other paths in its system that the run
  also reads, joined with commas. It names no target. A domain without it gives a run no
  such label.
  """
  # Qory adds it to a run a claim registers, with the `factory` feature: the other paths
  # are those its target's runs also read (`Apiary.Targets.further_repositories/1`).
  @callback paths_label() :: String.t()

  @typedoc """
  The rule that a further path breaks. The target's page has a line for each of them, so a
  domain's `c:check_further/2` returns only these.
  """
  @type further_reason ::
          :not_a_path | :too_long | :other_owner | :itself | :repeats | :too_long_together

  @doc """
  Whether `picked`, the further paths that the runs of the target at `path` also read, in
  order, keep the domain's rules: `:ok`, or `{:error, {reason, n}}` for the first they
  break, at place `n` of `picked`, from 1. A save of the list asks it. A domain without it
  has no rules for them.
  """
  @callback check_further(path :: String.t(), picked :: [String.t()]) ::
              :ok | {:error, {further_reason, pos_integer}}

  @doc """
  The icon of each state of a change request (`t:change_state/0`), every state named: a
  name `<.icon>` draws, such as `lucide-git-merge`. A domain without it shows the general
  set (`change_icon/2`).
  """
  @callback change_icons() :: %{change_state => String.t()}

  @optional_callbacks paths_label: 0, check_further: 2, change_icons: 0

  @doc """
  The domain's name: what a workspace of the domain stores, and the GNU `@modifier` of its
  locales (`software` of `en@software`).
  """
  @callback name() :: String.t()

  @doc """
  The domain's label: "Software workspace". No core page shows it: the workspace's
  settings show the type's name (`c:type_name/0`), as its kind card does. Translated in
  the locale of the caller's process.
  """
  @callback label() :: String.t()

  @doc """
  One line under `c:label/0` that says what work a workspace of the domain is for and what
  Qory reads there. Translated in the locale of the caller's process.
  """
  @callback description() :: String.t()

  @doc """
  The domain's name as a type of workspace: the title of its kind card, on the empty
  organisation overview `/:org` and on `/:org/workspaces/new`, the name a workspace
  created from that card gets, and of its line where a person picks a new workspace's
  type from a list (`ApiaryWeb.WorkspaceComponents.type_field/1`), and the type the
  workspace's settings and its Name step show: "Software factory".
  Translated in the locale of the caller's process.
  """
  @callback type_name() :: String.t()

  @doc """
  The line beside `c:type_name/0` in that list: what work a workspace of the domain is
  for. Translated in the locale of the caller's process.
  """
  @callback type_line() :: String.t()

  @doc """
  Whether a work item of the domain needs a target: true where Take in refuses a ticket
  that has no target, neither the ticket's nor its collection's.
  """
  @callback target_required?() :: boolean

  @doc """
  Whether a target, its address or its lack of one, keeps the domain's rules: `:ok`, or
  `{:error, :target_invalid}`. Take in asks it of a ticket's target before a work item
  is made of it.
  """
  @callback check_target(target) :: :ok | {:error, :target_invalid}

  @doc """
  The run variables of a run whose target has the address `address`, with `picked` the
  further paths in its system that the run also reads, in order: `{:ok, variables}`,
  `{:ok, nil}` for a domain that gives a run none, or `{:error, reason}` for an address
  or a list that breaks the domain's rules. A claim asks it again of the target of the
  run it registers. A run whose target has no address gets none
  (`run_variables/3`).
  """
  @callback run_variables(address, picked :: [String.t()]) ::
              {:ok, variables | nil} | {:error, atom}

  @doc """
  Whether the environment of a collection of the domain is built into an image: only in
  a workspace whose domain has such images does a run build its target's environment
  image, where no image serves the target yet.
  """
  @callback prebuilds?() :: boolean

  @doc """
  Whether a target of the domain may have a harness file, a `qory.yaml` or `harness.yaml`
  of qory's format at its root. False means that a target of the domain has no harness
  file, so a run of the domain takes its harness document from the workspace's settings
  alone.
  """
  @callback harness_file?() :: boolean

  @doc """
  Whether a run of the domain that writes pushes its changes when it ends, as a
  repository's run does: the line of a cancel of such a run lists what it pushed.
  """
  @callback pushes?() :: boolean

  @doc """
  Whether `ref`, the reference that a run gives a result it pushed, has the domain's form:
  in the software domain a full commit id. `ref` is 1 to 256 bytes with no control
  character, which the run API checks for every domain before it asks.
  """
  @callback result_ref?(ref :: String.t()) :: boolean

  @doc """
  The place that a run of the subject whose place has the name `name`, the `place_name` of
  a work item, writes, in a collection: `kind`, what sort of place it is, and `ref`, the
  place inside the collection, which Qory Apiary passes on and never reads. The run
  documents have it as `write_place`.
  """
  @callback write_place(name :: String.t()) :: %{kind: String.t(), ref: String.t()}

  @doc """
  The paths that a run may write to write the place `ref`: what the run's push credential
  allows. The paths a run may write come from here alone.
  """
  @callback write_paths(ref :: String.t()) :: [String.t()]

  @doc """
  The place that a run whose `write_place` has the ref `ref` writes for a change request
  of its list with the folder name `name`, where it does not write the change request's
  write path: a place that `c:write_paths/1` gives the paths of.
  """
  @callback fallback_place(ref :: String.t(), name :: String.t()) :: String.t()

  @doc """
  The start of every place that `c:write_place/1` gives. A change request whose write path
  starts with it is never pushed: a run's place is not a change request's.
  """
  @callback write_place_prefix() :: String.t()

  @doc """
  The word for a target in the English texts that a stage stores about why a run stopped:
  "repository" in the software domain.
  """
  @callback target_noun() :: String.t()

  @doc """
  The word for the copy of the target that a run writes to, in the English texts that a
  stage stores about why a run stopped: "checkout" in the software domain.
  """
  @callback copy_noun() :: String.t()

  @doc """
  The definition of the workspace type the domain is (`Apiary.Lingo.Domain.Definition`):
  its key, which a workspace of the domain stores in `workspaces.type`, who provides it,
  and the harness a workspace of the type starts with.
  """
  @callback definition() :: Definition.t()

  @doc """
  The type settings of a session of a stage's run (`t:session_facts/0`): the
  `type_settings` of the run documents and of the next-session answer, or nil for a
  domain whose runs have none, so `type_settings` is absent from the documents and the
  answer.
  """
  @callback type_settings(session_facts) :: %{String.t() => term} | nil

  @doc """
  Every value `c:type_settings/1` can return but nil: what a save of a process checks
  against the schema of type settings that the process registers. Empty for a domain
  whose runs have none.
  """
  @callback type_settings_values() :: [%{String.t() => term}]

  @doc "The domains there are, by name."
  @spec domains() :: %{String.t() => module}
  def domains, do: @domains

  @doc "The names of the domains there are, sorted: what a workspace's domain may be."
  @spec names() :: [String.t()]
  def names, do: @domains |> Map.keys() |> Enum.sort()

  @doc """
  The default domain, `Apiary.Lingo.Domain.Software`: a new workspace's, and the one read
  outside any workspace.
  """
  @spec default() :: module
  def default, do: @default

  @doc """
  The domains a person picks a new workspace's type from, in the order a form offers them:
  the default first, then the others by name.
  """
  @spec choices() :: [module]
  def choices,
    do: [@default | for(name <- names(), (domain = @domains[name]) != @default, do: domain)]

  @doc """
  The domain of a workspace, through `domains/0`, by the name its struct carries: the
  caller loads the workspace, and nothing here reads the database. Without a workspace,
  or for one whose stored name no domain has any more, it is `default/0`.
  """
  @spec for_workspace(%Workspace{} | nil) :: module
  def for_workspace(%Workspace{domain: name}), do: Map.get(@domains, name, @default)
  def for_workspace(nil), do: @default

  @doc """
  The name of a workspace's domain: `c:name/0` of the domain `for_workspace/1` reads, so a
  stored name no domain has any more reads as the default's.
  """
  @spec name(%Workspace{} | nil) :: String.t()
  def name(workspace), do: for_workspace(workspace).name()

  @doc """
  The definition of the workspace type `domain` is, one of the modules of `domains/0`:
  its `c:definition/0`.
  """
  @spec definition(module) :: Definition.t()
  def definition(domain) when is_atom(domain), do: domain.definition()

  @doc """
  Whether `key` is the key of a workspace type (`c:definition/0`) of a domain of
  `domains/0`, such as `qory.software`.
  """
  @spec known_type?(String.t()) :: boolean
  def known_type?(key),
    do: Enum.any?(@domains, fn {_name, domain} -> definition(domain).key == key end)

  @doc """
  The domain of `domains/0` whose workspace type (`c:definition/0`) has the key `key`, such
  as `qory.software`; nil for a key no domain has.
  """
  @spec for_type(String.t()) :: module | nil
  def for_type(key), do: Enum.find(choices(), &(definition(&1).key == key))

  @doc """
  The address of the target a run's labels name in the workspace: `target/1` of the
  workspace's domain.
  """
  @spec target(%Workspace{} | nil, term) :: {:ok, address} | :none
  def target(workspace, %{} = labels), do: for_workspace(workspace).target(labels)
  def target(_workspace, _labels), do: :none

  @doc "The labels that name a target in the workspace: `target_labels/0` of its domain."
  @spec target_labels(%Workspace{} | nil) :: [String.t()]
  def target_labels(workspace), do: for_workspace(workspace).target_labels()

  @doc """
  The label of a run's paths in the workspace: `paths_label/0` of its domain, or nil for a
  domain without one.
  """
  @spec paths_label(%Workspace{} | nil) :: String.t() | nil
  def paths_label(workspace), do: optional(workspace, :paths_label, [], nil)

  @doc """
  Whether `picked`, further paths that the runs of the target at `path` also read, keep
  the rules of the workspace's domain: its `c:check_further/2`, `:ok` for a domain without
  it.
  """
  @spec check_further(%Workspace{} | nil, String.t(), [String.t()]) ::
          :ok | {:error, {further_reason, pos_integer}}
  def check_further(workspace, path, picked) when is_binary(path) and is_list(picked),
    do: optional(workspace, :check_further, [path, picked], :ok)

  # What the optional callback `name` of the workspace's domain returns, `default` for a
  # domain without it.
  defp optional(workspace, name, args, default) do
    domain = for_workspace(workspace)

    if Code.ensure_loaded?(domain) and function_exported?(domain, name, length(args)),
      do: apply(domain, name, args),
      else: default
  end

  @doc """
  The icon and the colour class of a change request's state in the workspace: the icon
  that `c:change_icons/0` of its domain names, or the general set's for a domain without
  it, with the state's colour, which is the same in every domain. `:running`, while its
  checks run, has no icon: the page draws a dot in its colour, in every domain.
  """
  @spec change_icon(%Workspace{} | nil, change_state | :running) ::
          {String.t() | nil, String.t()}
  def change_icon(_workspace, :running), do: {nil, @change_colours.running}

  def change_icon(workspace, state) when is_map_key(@change_icons, state) do
    icons = optional(workspace, :change_icons, [], @change_icons)
    {Map.fetch!(icons, state), Map.fetch!(@change_colours, state)}
  end

  @doc "Whether a work item of the workspace needs a target: `c:target_required?/0` of its domain."
  @spec target_required?(%Workspace{} | nil) :: boolean
  def target_required?(workspace), do: for_workspace(workspace).target_required?()

  @doc """
  Whether a work item of the workspace may have `target`, a target or nil for none:
  `:ok`; `{:error, :no_target}` for none where the workspace's domain needs one
  (`c:target_required?/0`); or `{:error, :target_invalid}` for a target that breaks its
  domain's rules (`c:check_target/1`), with or without an address.
  """
  @spec check_target(%Workspace{} | nil, target | nil) ::
          :ok | {:error, :no_target | :target_invalid}
  def check_target(workspace, nil), do: check_no_target(for_workspace(workspace))

  def check_target(workspace, %{collection_external_ref: ref} = target) when is_binary(ref),
    do: for_workspace(workspace).check_target(target)

  # The `else` branch runs for a domain that needs no target, such as the tests' example
  # domain. The helper takes any domain module: through `for_workspace/1`, with Software
  # the only domain outside the tests, the compile warns that the `else` branch never runs.
  defp check_no_target(domain),
    do: if(domain.target_required?(), do: {:error, :no_target}, else: :ok)

  @doc """
  The run variables of a run of the workspace whose target is `target`, nil for none, with
  `picked` the further paths it also reads: `{:ok, nil}` without a target or for a target
  without an address, so such a run gets no `QORY_RUN_SYSTEM`; else `c:run_variables/2`
  of the workspace's domain, of the target's address.
  """
  @spec run_variables(%Workspace{} | nil, target | nil, [String.t()]) ::
          {:ok, variables | nil} | {:error, atom}
  def run_variables(_workspace, nil, _picked), do: {:ok, nil}
  def run_variables(_workspace, %{system: nil, path: nil}, _picked), do: {:ok, nil}

  def run_variables(workspace, %{system: system, path: path}, picked) when is_list(picked),
    do: for_workspace(workspace).run_variables(%{system: system, path: path}, picked)

  @doc "Whether the workspace's collections are prebuilt: `c:prebuilds?/0` of its domain."
  @spec prebuilds?(%Workspace{} | nil) :: boolean
  def prebuilds?(workspace), do: for_workspace(workspace).prebuilds?()

  @doc "Whether the workspace's targets may have a harness file: `c:harness_file?/0` of its domain."
  @spec harness_file?(%Workspace{} | nil) :: boolean
  def harness_file?(workspace), do: for_workspace(workspace).harness_file?()

  @doc "Whether a run of the workspace that writes pushes: `c:pushes?/0` of its domain."
  @spec pushes?(%Workspace{} | nil) :: boolean
  def pushes?(workspace), do: for_workspace(workspace).pushes?()

  @doc """
  Whether `ref` has the form of a reference to a result that a run of the workspace pushed:
  `c:result_ref?/1` of its domain.
  """
  @spec result_ref?(%Workspace{} | nil, String.t()) :: boolean
  def result_ref?(workspace, ref) when is_binary(ref),
    do: for_workspace(workspace).result_ref?(ref)

  @doc """
  The place named `name` that a run in the workspace writes in the collection
  `collection`: `c:write_place/1` of its domain, with the collection.
  """
  @spec write_place(%Workspace{} | nil, String.t(), String.t()) ::
          %{collection: String.t(), kind: String.t(), ref: String.t()}
  def write_place(workspace, name, collection)
      when is_binary(name) and is_binary(collection),
      do: Map.put(for_workspace(workspace).write_place(name), :collection, collection)

  @doc "The paths a run of the workspace may write for the place `ref`: `c:write_paths/1`."
  @spec write_paths(%Workspace{} | nil, String.t()) :: [String.t()]
  def write_paths(workspace, ref) when is_binary(ref),
    do: for_workspace(workspace).write_paths(ref)

  @doc """
  The place for a change request `name` of a run whose place has the ref `ref` in the
  workspace: `c:fallback_place/2` of its domain.
  """
  @spec fallback_place(%Workspace{} | nil, String.t(), String.t()) :: String.t()
  def fallback_place(workspace, ref, name) when is_binary(ref) and is_binary(name),
    do: for_workspace(workspace).fallback_place(ref, name)

  @doc "The start of every run's place in the workspace: `c:write_place_prefix/0`."
  @spec write_place_prefix(%Workspace{} | nil) :: String.t()
  def write_place_prefix(workspace), do: for_workspace(workspace).write_place_prefix()

  @doc "The word for a target in the workspace: `c:target_noun/0` of its domain."
  @spec target_noun(%Workspace{} | nil) :: String.t()
  def target_noun(workspace), do: for_workspace(workspace).target_noun()

  @doc "The word for a target's copy in the workspace: `c:copy_noun/0` of its domain."
  @spec copy_noun(%Workspace{} | nil) :: String.t()
  def copy_noun(workspace), do: for_workspace(workspace).copy_noun()

  @doc """
  The type settings of a session of a stage's run in the workspace: `c:type_settings/1`
  of its domain, nil for a domain whose runs have none.
  """
  @spec type_settings(%Workspace{} | nil, session_facts) :: %{String.t() => term} | nil
  def type_settings(workspace, %{level: _, entry: _, loop_entry: _} = facts),
    do: for_workspace(workspace).type_settings(facts)

  @doc """
  Every type settings value a run of `domain`, one of the modules of `domains/0`, can
  have: its `c:type_settings_values/0`.
  """
  @spec type_settings_values(module) :: [%{String.t() => term}]
  def type_settings_values(domain) when is_atom(domain), do: domain.type_settings_values()

  @doc """
  Whether an adapter that lists `domains` in its description, nil for none, serves the
  workspace: one that lists none serves every domain, and one that lists some serves a
  workspace whose domain is among them. A person who assigns a collection to a workspace
  picks only among the adapters that serve it.
  """
  @spec serves?([String.t()] | nil, %Workspace{} | nil) :: boolean
  def serves?(nil, _workspace), do: true

  def serves?(domains, workspace) when is_list(domains),
    do: for_workspace(workspace).name() in domains

  @doc """
  Whether `system` is a host name, as a target's system is in every domain: 1 to 253 of
  a-z, 0-9, dot and dash, with no empty label: no dot first or last, and no two dots
  together. The database holds every work item's target to the same.
  """
  @spec host?(term) :: boolean
  def host?(system) when is_binary(system),
    do:
      Regex.match?(~r/\A[a-z0-9.-]{1,253}\z/, system) and not String.starts_with?(system, ".") and
        not String.ends_with?(system, ".") and not String.contains?(system, "..")

  def host?(_system), do: false
end
