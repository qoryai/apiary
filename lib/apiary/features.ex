defmodule Apiary.Features do
  @moduledoc """
  What this instance offers: its **features**, set by `QORY_FEATURES` or turned on and off
  by an instance admin in Instance settings › Features (`Apiary.Features.Saved`).

  | Feature | Covers | Needs |
  |---|---|---|
  | `observability` | runs, the terminal log, the session timeline, the connections, retention | nothing |
  | `security` | the security policy and the run configuration served to the gateway | `observability` |
  | `secrets` | stored secrets and variables, and the organisation's integrations | `security` |
  | `factory` | the work items of a workspace and what they are taken in from | `observability`, `security` and `secrets` |
  | `workflow_model` | changes to the process of each workspace, its stages in order: new versions, and trial versions that chosen work items are assigned to | `observability`, `security`, `secrets` and `factory` |

  An edition adds more features after the core's (`c:Apiary.Edition.features/0`), each
  with the features it needs, whether it is built, whether it is opt-in, and its parts.
  The list is read once, checked (`registry/1`), and kept for the life of the node: a
  name listed twice, or a feature that needs one the list does not have, stops the boot.

  A **part** is a named piece of the console that an edition may hide from a person apart
  from the rest (`parts/0`). A part of a feature is named `:"<feature>.<part>"`: the core's
  one is the run's Terminal, `:"observability.terminal"`, the run's log, which
  `run.read_log` reads (`Apiary.Access`). A part may belong to no feature: the core's one
  is `:nodes`, the nodes, the node pools, their access keys and the gateways, to which the
  `node.*` and `access_key.*` actions belong. A part is never switched on or off: a part of a
  feature is on with its feature (`feature_of/1`), and a part of none on every instance.

  `QORY_FEATURES` lists the features the instance has, of the whole list: `all`; `all-`
  and the features left out, separated by commas (`all-workflow_model`); or the features
  on, separated by commas (`observability,security`). `parse/1` reads unset or blank as
  `all`, the defaults; where the variable is unset or blank, the saved list applies
  (below). A list keeps off every feature it does not name, one an upgrade adds included;
  `all` and `all-…` take that one on with the upgrade. `observability` is on whatever the
  value is: a
  list or an `all-…` that leaves it out keeps it on. A feature of another edition is
  unknown here. `instance_mail`, a name the list once took, is accepted and ignored:
  Instance settings › Mail, which it switched on, is on every instance.
  `config/runtime.exs` keeps the value as it is (a release reads that file before the
  application's modules can be relied on), and `boot!/0` checks it with `parse/1` when
  the application starts: an unknown name or a feature without the features it needs
  stops the boot. Where the variable is not set, or is blank, the list an instance admin
  saved in Instance settings › Features applies, and may change while the instance runs
  (`Apiary.Features.Saved`); each node keeps a copy, which `enabled/0` reads. A run keeps
  the features it was claimed with (`recorded/0`), and its requests are checked against
  those (`on?/2`).

  An **opt-in** feature, marked `default: false` (`opt_in/0`), is on where a list of
  `QORY_FEATURES` contains it, or where an instance admin turned it on in the saved list:
  `all`, `all-…`, unset and blank leave it off, as an upgrade that adds one does. The
  core's `registry` is the one exception: those turn it on where `QORY_REGISTRY`, the
  registry's address, is set. Only an opt-in feature may need one, and it is never one a
  page shows or hides for an organisation (`built/0`).

  A feature that is off is absent, not disabled: its pages answer not found, and the
  navigation leaves it out. Every surface checks `on?/1`, or
  `visible?/2` with the scope of the person it serves; the discovery document of the
  server contract reads no feature.

  ## What a person is shown

  Below the instance a feature is shown or hidden, never switched off. What a person is not
  shown in an organisation is the edition's answer (`c:Apiary.Edition.hidden/1`), features
  and parts, as `hidden_of/1` keeps it; the core's answer is nothing. The scope a
  person's page or a context function holds carries it, `hidden`, loaded with it
  (`Apiary.Organisations.resolve_scope/4`) and read again with its membership
  (`Apiary.Access.reload/2`), so `visible?/2` reads nothing. A feature that needs a hidden
  one is hidden with it (`hidden_of/1`). A hidden feature is absent for that person as one
  the instance lacks is: its pages, menu entries and actions are not found. A hidden part
  is absent for that person the same way, and so is every part of a hidden feature: an
  action of the part (`Apiary.Access.Action`, `part`) is not found. Hiding `:nodes` hides
  the nodes' pages and actions from that person while the nodes keep working.
  What is hidden still works in full for everything that does not ask what a person is
  shown, which follows the instance's features alone (`on?/1`), or a run's (`on?/2`):
  what a node is served (a run's registration, events, attach, outcome and reload, and
  its run configuration),
  rendering, the instance's jobs, retention and the audit trail, and the guides at
  `/docs`, the sign-in and landing pages and the routes' first answer
  (`ApiaryWeb.Features.Routes`).
  """

  alias Apiary.AccessKeys.AccessKey
  alias Apiary.Accounts.Scope

  # The core's features, in the order the instance lists them, each with the features it
  # needs, whether it is built, `default: false` for one that is opt-in, and `docs: false`
  # for one the documentation does not differ by.
  #
  # `path_rules` is the Paths field of a policy rule's form: an instance without it draws
  # the form without its Paths row (`ApiaryWeb.PolicyComponents.rule_form/1`, `paths`),
  # and the rules, their paths and everything else about paths stay as they are. The
  # served documentation is the same with it on or off (`docs: false`): the guides
  # describe a rule's paths, which every instance keeps.
  #
  # `factory` is the work items of a workspace and what they are taken in from, and the
  # documentation differs by it: an instance without it is served none of the text marked
  # for it. It needs `secrets`: the model providers' pages, where the model key its runs
  # need is set, are of `secrets` (`ApiaryWeb.ProviderLive.Index`).
  #
  # `workflow_model` is the process of each workspace (`Apiary.Processes`), and the
  # documentation differs by it. The versions of a workspace's process are kept whether it
  # is on or off: a workspace is made with its first version, and the actions on the
  # process are of this feature.
  #
  # `registry` is the private image registry's tokens and each run's registry credential
  # (`Apiary.Registry`), opt-in: `all` turns it on only where `QORY_REGISTRY` is set
  # (`defaults/1`), as an instance without the registry's address does not boot with it.
  # No feature needs it. The served documentation is the same with it on or off
  # (`docs: false`): the Install guide lists it, and the docs of its modules are hidden.
  #
  # `model_proxies` is the model providers whose description lists no models, such as
  # LiteLLM, where a provider is offered to choose (`Apiary.Kinds.Providers.offered?/1`),
  # opt-in. An instance without it leaves them out of every list a person chooses a
  # provider from, and keeps everything else as it is: the providers already added, the
  # model choices that use them, and what runs resolve. The lists are on pages that need
  # `factory` and `secrets`, so the feature needs `factory`, as `workflow_model` does,
  # with `observability`, `security` and `secrets`, which `factory` needs: `closed/1`
  # checks only the needs listed. The served documentation is the same with it on or off
  # (`docs: false`): the Install guide lists it.
  #
  # `member_sessions` is the log-in from the terminal: a member key made by it, the part
  # Computers of a person's account page, and the calls it needs. Opt-in and not released
  # (`built: false`, `unreleased/0`): no page and no document lists it, and only
  # `QORY_FEATURES` turns it on, by its name. It needs `workflow_model` and what that
  # needs, as a member's session works on a stage of a process.
  @core [
    observability: [needs: [], built: true, parts: [:terminal]],
    security: [needs: [:observability], built: true],
    secrets: [needs: [:security], built: true],
    path_rules: [needs: [:security], built: true, docs: false],
    factory: [needs: [:observability, :security, :secrets], built: true, docs: true],
    registry: [needs: [:security], built: true, default: false, docs: false],
    model_proxies: [
      needs: [:observability, :security, :secrets, :factory],
      built: true,
      default: false,
      docs: false
    ],
    workflow_model: [
      needs: [:observability, :security, :secrets, :factory],
      built: true,
      docs: true
    ],
    member_sessions: [
      needs: [:observability, :security, :secrets, :factory, :workflow_model],
      built: false,
      default: false,
      docs: false
    ]
  ]

  # The parts that belong to no feature, after the features' parts in `parts/0`: the
  # nodes, the node pools, their access keys and the gateways.
  @featureless [:nodes]

  # Names `QORY_FEATURES` once took, of a feature since built into every instance: a value
  # that still names one is read as if it did not, so the instance boots as before.
  @retired ["instance_mail"]

  # What `registry/1` says an entry is, when it refuses one.
  @entry_shape "a feature is {name, needs: [feature], built: boolean}, " <>
                 "with default: boolean and docs: boolean where they are given " <>
                 "and parts: [atom] where they are, got: "

  @typedoc "A feature: one of `all/0`."
  @type feature :: atom

  @typedoc """
  A part: one of `parts/0`, `:\"<feature>.<part>\"` for a part of a feature, or a part of
  none, `:nodes`.
  """
  @type part :: atom

  @typedoc "A feature or a part of one."
  @type name :: feature | part

  @typedoc "The features of the core and the edition, as `registry/1` checks them."
  @type registry :: %{
          all: [feature],
          needs: %{feature => [feature]},
          built: [feature],
          opt_in: [feature],
          unreleased: [feature],
          documented: [feature],
          parts: [part],
          part_of: %{part => feature | nil}
        }

  @doc """
  built/0 is the features listed with `built: true` and not opt-in (`opt_in/0`), in the
  order of `all/0`: the ones a page of an edition may show or hide for an organisation.
  Any other keeps whatever an edition says of it.
  """
  @spec built() :: [feature]
  def built, do: registry().built

  @doc """
  opt_in/0 is the features listed with `default: false`, in the order of `all/0`: on only
  where the value of `QORY_FEATURES` lists them by name, or where the saved list has them
  (`Apiary.Features.Saved`), but `registry`, which `all` also turns on where
  `QORY_REGISTRY` is set (`parse/2`); and never offered to show or hide for an
  organisation (`built/0`).
  """
  @spec opt_in() :: [feature]
  def opt_in, do: registry().opt_in

  @doc false
  # unreleased/0 is the opt-in features listed with `built: false`: `QORY_FEATURES` alone
  # turns one on, by its name. Instance settings › Features does not show it, and the saved
  # list neither keeps it nor counts it as seen (`Apiary.Features.Saved`), so the release
  # that builds it treats it as a new feature.
  @spec unreleased() :: [feature]
  def unreleased, do: registry().unreleased

  @doc "Every feature, the core's and then the edition's, in the order the instance lists them."
  @spec all() :: [feature]
  def all, do: registry().all

  @doc """
  documented/0 is the features the documentation at `/docs` differs by, in the order of
  `all/0`: every feature but the ones listed with `docs: false`, which change nothing the
  documentation says. `mix docs` (`Mix.Tasks.Docs.All`) builds its trees over these alone,
  and `ApiaryWeb.DocsController` names and picks a tree by them: an instance is served the
  same tree with a `docs: false` feature on or off.
  """
  @spec documented() :: [feature]
  def documented, do: registry().documented

  @doc false
  # The core's features listed with `docs: false`, read from the list itself rather than
  # the registry, so a module's documentation may leave out what belongs to them as it
  # is compiled (`Apiary.Access`'s tables).
  @spec core_undocumented() :: [feature]
  def core_undocumented,
    do: for({name, opts} <- @core, Keyword.get(opts, :docs, true) == false, do: name)

  @doc """
  parts/0 is every part: the parts of the features, `:"<feature>.<part>"`, in the order of
  `all/0` and, for one feature, in the order its entry lists them; then the parts of no
  feature, `:nodes`.
  """
  @spec parts() :: [part]
  def parts, do: registry().parts

  @doc """
  feature_of/1 is the feature `name` belongs to: the feature of a part (`parts/0`), nil
  for a part of no feature, and a feature itself. Raises `ArgumentError` for a name that
  is neither a feature nor a part.
  """
  @spec feature_of(name) :: feature | nil
  def feature_of(name) do
    %{all: all, part_of: part_of} = registry()

    cond do
      name in all ->
        name

      is_map_key(part_of, name) ->
        Map.fetch!(part_of, name)

      true ->
        raise ArgumentError,
              "#{inspect(name)} is not a feature of Apiary.Features, nor a part of one"
    end
  end

  @doc "The features `feature` needs on. Raises `ArgumentError` for a name that is no feature."
  @spec needs(feature) :: [feature]
  def needs(feature), do: Map.fetch!(registry().needs, known!(feature))

  @doc """
  registry/1 checks a list of features, the core's followed by the edition's, and returns
  what `all/0`, `needs/1`, `built/0`, `opt_in/0`, `documented/0`, `parts/0` and
  `feature_of/1` answer from; raises `ArgumentError` on a mistake: an entry that is not
  `{name, needs: [feature], built: boolean}`, with `default: boolean` where it is given
  (`true` where it is not, `false` for an opt-in feature), `docs: boolean` where it is
  given (`true` where it is not, `false` for a feature the documentation does not differ
  by) and `parts: [atom]` where they are (none where they are not), a name listed twice,
  a part that is not an atom or is listed twice, a feature named as a part of no feature
  (`nodes`), a feature that needs itself or one the list does not have, or a feature that
  is not opt-in and needs one that is. The parts of no feature follow the features' parts.
  """
  @spec registry([{feature, keyword}]) :: registry
  def registry(features) do
    Enum.each(features, &check_entry!/1)
    names = Enum.map(features, &elem(&1, 0))

    case names -- Enum.uniq(names) do
      [] -> :ok
      twice -> raise ArgumentError, "a feature is listed once, got twice: #{names(twice)}"
    end

    for {name, opts} <- features, need <- opts[:needs], need == name or need not in names do
      raise ArgumentError, "the feature #{name} needs #{need}, which is no other feature"
    end

    opt_in = for {name, opts} <- features, opts[:default] == false, do: name

    part_of =
      for {name, opts} <- features,
          part <- Keyword.get(opts, :parts, []),
          do: {part_name(name, part), name}

    part_of = part_of ++ Enum.map(@featureless, &{&1, nil})
    parts = Enum.map(part_of, &elem(&1, 0))

    # A part's name is its feature's name and the part's, or the name of a part of no
    # feature: listed twice, or the name of a feature, it would answer for two things.
    case (parts -- Enum.uniq(parts)) ++ Enum.filter(parts, &(&1 in names)) do
      [] -> :ok
      twice -> raise ArgumentError, "a part is listed once, got twice: #{names(Enum.uniq(twice))}"
    end

    # `all` may leave the opt-in features off, so only another opt-in feature may need one.
    for {name, opts} <- features, name not in opt_in, need <- opts[:needs], need in opt_in do
      raise ArgumentError,
            "the feature #{name} needs #{need}, which is opt-in: so is a feature that needs one"
    end

    %{
      all: names,
      needs: Map.new(features, fn {name, opts} -> {name, opts[:needs]} end),
      built: for({name, opts} <- features, opts[:built], name not in opt_in, do: name),
      opt_in: opt_in,
      unreleased: for({name, opts} <- features, name in opt_in, !opts[:built], do: name),
      documented: for({name, opts} <- features, Keyword.get(opts, :docs, true), do: name),
      parts: parts,
      part_of: Map.new(part_of)
    }
  end

  defp part_name(feature, part), do: :"#{feature}.#{part}"

  defp check_entry!({name, opts} = entry) when is_atom(name) and is_list(opts) do
    needs = opts[:needs]

    parts = Keyword.get(opts, :parts, [])

    unless is_list(needs) and Enum.all?(needs, &is_atom/1) and is_boolean(opts[:built]) and
             is_boolean(Keyword.get(opts, :default, true)) and
             is_boolean(Keyword.get(opts, :docs, true)) and is_list(parts) do
      raise ArgumentError, @entry_shape <> inspect(entry)
    end

    for part <- parts, not is_atom(part) or is_nil(part) or is_boolean(part) do
      raise ArgumentError, "a part of #{name} is an atom, got: #{inspect(part)}"
    end
  end

  defp check_entry!(entry), do: raise(ArgumentError, @entry_shape <> inspect(entry))

  # The core's features and the edition's, checked once and kept for the life of the node.
  defp registry do
    case :persistent_term.get({__MODULE__, :registry}, nil) do
      nil ->
        registry = registry(@core ++ Apiary.Edition.features())
        :persistent_term.put({__MODULE__, :registry}, registry)
        registry

      registry ->
        registry
    end
  end

  # A feature of the list, or an `ArgumentError`: asking of a name that is no feature is a
  # mistake in the caller, never its input.
  defp known!(feature) do
    if feature in registry().all,
      do: feature,
      else: raise(ArgumentError, "#{inspect(feature)} is not a feature of Apiary.Features")
  end

  @doc """
  The features a value of `QORY_FEATURES` names: `{:ok, features}` in the order of `all/0`,
  or `{:error, reason}`.

    * `nil`, an empty or a blank value, and `all`: every feature but the opt-in ones
      (`opt_in/0`), and `registry` too where `QORY_REGISTRY` is set and not blank.
    * `all-workflow_model`: those of `all` but the ones after `all-`, separated by commas.
    * `observability,security`: those features and no other; an opt-in feature is on only
      where a list names it.

  `all` may not be one of the features of a list. `observability` is in every result,
  whichever form leaves it out, so a list or an `all-…` without it keeps it on.
  `instance_mail`, a name the list once took, is accepted in either list and ignored.

  Options: `registry:`, a value of `QORY_REGISTRY` to read in place of the instance's, for
  a test; `config:`, the features the server's config turns on
  (`c:Apiary.Edition.config_features/0`), which a set value that is not empty has as if it
  listed them, but those an `all-…` leaves out by name, with the same check of their
  needs. `[]` unless given.
  """
  @spec parse(String.t() | nil, keyword) :: {:ok, [feature]} | {:error, String.t()}
  def parse(value, opts \\ [])

  def parse(nil, opts), do: {:ok, defaults(opts)}

  def parse(value, opts) when is_binary(value) do
    # What `all` names.
    all = defaults(opts)

    case String.trim(value) do
      "" ->
        {:ok, all}

      "all" ->
        with_config(all, [], opts)

      "all-" <> left_out ->
        with {:ok, left_out} <- known(terms(left_out)),
             do: with_config(all -- left_out, left_out, opts)

      list ->
        names = terms(list)

        cond do
          # Only commas and blanks: as good as unset.
          names == [""] ->
            {:ok, all}

          Enum.any?(names, &(&1 == "all" or String.starts_with?(&1, "all-"))) ->
            {:error, "all is not a feature to list: all, all-<features>, or the features on"}

          true ->
            with {:ok, listed} <- known(names), do: with_config(listed, [], opts)
        end
    end
  end

  # What `all` names: every feature but the opt-in ones, and `registry` where the
  # registry's address, `QORY_REGISTRY`, is set and not blank, as `config/runtime.exs`
  # keeps it (`:registry_setting`). A malformed address turns the feature on too, so
  # `Apiary.Registry.boot!/0` stops the boot with its fix. `registry:` is a value to read
  # in place of the instance's, for a test.
  defp defaults(opts) do
    setting =
      Keyword.get_lazy(opts, :registry, fn -> Application.get_env(:apiary, :registry_setting) end)

    registry? = String.trim(setting || "") != ""
    opt_in = opt_in()
    Enum.filter(all(), &(&1 not in opt_in or (&1 == :registry and registry?)))
  end

  # `features` and the config's features but those `left_out` names, checked for their
  # needs, with `observability`, in the order of `all/0`.
  defp with_config(features, left_out, opts) do
    config = Keyword.get(opts, :config, []) -- left_out
    check_needs(always(features ++ config))
  end

  # `features` with `observability`, which every instance has, in the order of `all/0`.
  defp always(features), do: Enum.filter(all(), &(&1 == :observability or &1 in features))

  # The names of a list separated by commas. A list with none names the empty name, so that
  # `all-` alone is refused as naming nothing.
  defp terms(list) do
    case list |> String.split(",") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == "")) do
      [] -> [""]
      names -> names
    end
  end

  defp known(names) do
    known = Map.new(all(), &{Atom.to_string(&1), &1})
    names = Enum.reject(names, &(&1 in @retired and not Map.has_key?(known, &1)))

    case Enum.reject(names, &Map.has_key?(known, &1)) do
      [] ->
        {:ok, Enum.map(names, &Map.fetch!(known, &1))}

      unknown ->
        # The message does not list the features: an instance shows nothing of a feature
        # it does not have, its boot errors included. The Install guide lists them.
        {:error,
         "unknown #{plural(unknown, "feature", "features")} #{names(unknown)}; " <>
           "the Install guide at /docs lists the features"}
    end
  end

  defp check_needs(features) do
    missing =
      for feature <- features, need <- needs(feature), need not in features, do: {feature, need}

    case missing do
      [] ->
        {:ok, features}

      [{feature, need} | _] ->
        {:error, "#{feature} needs #{need}, which is left out"}
    end
  end

  defp names(list), do: Enum.map_join(list, ", ", &name/1)
  defp name(""), do: ~s("")
  defp name(name), do: to_string(name)
  defp plural([_], one, _many), do: one
  defp plural(_, _one, many), do: many

  @doc """
  Reads `QORY_FEATURES` as `config/runtime.exs` left it, checks it and writes the node's
  copy of the instance's features: the variable's list, with the features the server's
  config turns on as if it listed them (`config_on/0`), or the defaults where it is not
  set or is blank. Called first thing at boot; raises on a list of features `registry/1`
  refuses, or on a value `parse/1` refuses, so the instance does not start. Once the
  database is reachable, `Apiary.Features.Cache` writes the copy again from the saved
  list where the variable is not set (`Apiary.Features.Saved`).
  """
  @spec boot!() :: [feature]
  def boot! do
    case parse(Application.get_env(:apiary, :features_setting), config: config_on()) do
      {:ok, features} ->
        Application.put_env(:apiary, :features, features)
        features

      {:error, reason} ->
        raise ArgumentError, """
        environment variable QORY_FEATURES is not valid: #{reason}.
        Remove it to use the saved features, set it to all, or name the features, for example:
        QORY_FEATURES=observability
        """
    end
  end

  # The features the edition's config turns on (`c:Apiary.Edition.config_features/0`), of
  # this release.
  defp config_on,
    do: for({feature, true} <- Apiary.Edition.config_features(), feature in all(), do: feature)

  @doc """
  The features this instance has, in the order of `all/0`. Before `boot!/0`, as under
  `bin/apiary eval`, where the application is loaded and not started, the value of
  `QORY_FEATURES` is read here: a command run beside an instance has the variable's
  features where it is set, else the defaults (`parse/1`), not the saved list.
  """
  @spec enabled() :: [feature]
  def enabled do
    case Application.fetch_env(:apiary, :features) do
      {:ok, features} -> features
      :error -> boot!()
    end
  end

  @doc """
  Whether `feature` is on for the instance. Raises `ArgumentError` for a name that is no
  feature.
  """
  @spec on?(feature) :: boolean
  def on?(feature), do: known!(feature) in enabled()

  @doc """
  on?/2 is whether `feature` is on for a run that keeps `recorded`, the names of the
  features it was claimed with (`recorded/0`, `Apiary.Runs.Run`, `features`): whether
  `recorded` has it. A run with none kept, nil, was claimed before runs kept them and
  follows the instance (`on?/1`). Raises `ArgumentError` for a name that is no feature.
  """
  @spec on?(feature, [String.t()] | nil) :: boolean
  def on?(feature, nil), do: on?(feature)

  def on?(feature, recorded) when is_list(recorded),
    do: Atom.to_string(known!(feature)) in recorded

  @doc """
  recorded/0 is what a run keeps of the instance's features when it is claimed or
  registered: the names of `enabled/0`, in its order.
  """
  @spec recorded() :: [String.t()]
  def recorded, do: Enum.map(enabled(), &Atom.to_string/1)

  @doc """
  Whether `name`, a feature or a part, is shown where `scope` is: its feature on for the
  instance (`on?/1`), as a part of no feature is on every instance, and, for a person's
  `Apiary.Accounts.Scope`, neither the name nor its feature among what the scope hides
  (`hidden`, the edition's answer, `c:Apiary.Edition.hidden/1`, with the features that
  need a hidden one, as `hidden_of/1` keeps it). An access key, an access key's scope, the
  instance's scope, a scope that carries no `hidden`, as the scope of a job no person
  enqueued, and `nil` answer as the instance. Raises `ArgumentError` for a name that is no
  feature or part.
  """
  @spec visible?(Scope.t() | AccessKey.t() | nil, name) :: boolean
  def visible?(%Scope{access_key: nil, instance: false, hidden: hidden}, name)
      when is_list(hidden) do
    case feature_of(name) do
      nil -> name not in hidden
      feature -> on?(feature) and feature not in hidden and name not in hidden
    end
  end

  def visible?(_scope, name) do
    case feature_of(name) do
      nil -> true
      feature -> on?(feature)
    end
  end

  @doc """
  hidden_of/1 is the edition's answer to `c:Apiary.Edition.hidden/1` as a scope keeps it,
  `hidden`, with the features that depend on a hidden one added: a feature that needs a
  hidden feature, directly or through another (`needs/1`), is hidden too. The features
  come in the order of `all/0`, then the parts in the order of `parts/0`, without a
  feature the instance lacks or a part of one; a part of no feature is kept on every
  instance. Raises `ArgumentError` on a name that is no feature or part: an edition's
  mistake, as `registry/1` treats one.
  """
  @spec hidden_of([name]) :: [name]
  def hidden_of(names) when is_list(names) do
    Enum.each(names, &feature_of/1)
    names = with_dependants(names, registry().needs)
    enabled = enabled()

    Enum.filter(enabled ++ parts(), fn name ->
      name in names and (feature_of(name) in enabled or is_nil(feature_of(name)))
    end)
  end

  # `names` with every feature that needs one of them, directly or through another.
  defp with_dependants(names, needs) do
    dependants =
      for {feature, its} <- needs,
          feature not in names,
          Enum.any?(its, &(&1 in names)),
          do: feature

    if dependants == [], do: names, else: with_dependants(names ++ dependants, needs)
  end

  @doc """
  closed/1 is `features` in the order of `all/0`, without a feature whose needs are not
  among them.
  """
  @spec closed([feature]) :: [feature]
  def closed(features) do
    %{all: all, needs: needs} = registry()

    Enum.filter(all, fn feature ->
      feature in features and Enum.all?(Map.fetch!(needs, feature), &(&1 in features))
    end)
  end
end
