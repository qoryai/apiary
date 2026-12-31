defmodule Apiary.Integrations.Description do
  @moduledoc """
  Description reads an integration's `description.json` and checks it as the
  integrations contract says (`priv/contract/integration/description.schema.json`,
  vendored from the contract at the commit `.integration-contract-ref` names). The
  contract has two forms of a description. The program form, with a `program_version`,
  is what the `describe` command of an integration's program prints and the
  integration's release publishes. The data form, without a `program_version`, is a file of data that no program prints: its
  one role is `model_provider`, and no value of its settings has a member `writeOnly`.
  The contract's data descriptions of model providers are vendored under
  `priv/contract/integration/descriptions/`.

  `parse/1` refuses a document in which an object repeats a member, at any depth, the
  names compared once their escapes are read: Jason keeps the first value of a repeated
  name, and a reader that keeps the last would read another document. It then
  validates the decoded document with JSV against the vendored schema, its patterns read
  as the contract reads them (`Apiary.Kinds.Pattern`), once the document is within the
  limits below, and checks what the schema cannot:

    * every secret, a top-level property marked `writeOnly`, has a `<name>_file` beside
      it, and no secret is nested in another setting;
    * the credential role's `argument` compiles;
    * no two items of the source role's `event_kinds` have the same kind, and each key
      of its `change_nouns` is a kind that its `change_kinds` lists;
    * each host of the source role's `apply` items has an equal entry in
      `egress_hosts`, and each path template of them stays in Forager's path grammar
      whatever target path fills it;
    * the top-level `must_understand` lists no pointer that Qory Apiary does not read
      (`reads?/1`), such as `/roles/source/program`, which only the program's host reads.

  The `auth` of a model provider's API is the Forager contract's `auth.schema.json`
  (vendored under `priv/contract/`), which takes a member it does not define. Such a
  member is read and kept in the document, and a run's configuration leaves it out, as it
  leaves out `must_understand`: the configuration takes only the six members the schema
  defines besides `must_understand`. The schema refuses an auth whose `must_understand`
  lists such a member, or `/must_understand`, so the description is refused and no run
  of it gets a key with that auth.

  A role other than `credential` is read as it is: the `source` and `model_provider`
  roles once the schema has checked their shapes, and, in the program form, a role the
  schema does not name whatever it holds, once its name matches the schema's pattern and
  its value is within the bounds. The schema refuses a data description with any role
  other than `model_provider`. A refusal is `{:error, {:description_invalid, problems}}`.

  A description of more than 262144 bytes (256 KiB), as `parse/1` is given it, is refused
  before it is decoded, `{:error, {:description_invalid, [:too_large]}}`: the schema's
  description bounds its raw bytes so, and only the bytes as they were sent can be
  measured, since an encoding of the decoded document writes its numbers and its
  whitespace otherwise.

  A description is refused before the schema when it holds a list of more than 1024
  entries, an object of more than 1024 members, more than 4096 values in all, a string of
  more than 16 KiB or more than 64 lists and objects nested in one another
  (`Apiary.Kinds.Bounds.within?/2`): `{:error, {:description_invalid, [{:schema,
  %{valid: false, limits: limits}}]}}`. The schema's keywords state three of these
  bounds, the entries of a list, the members of an object and the length of a string,
  this one in characters rather than bytes, and its description states the rest; a value
  past any of them is never given to JSV. Its `settings`, the schema `check_settings/2`
  builds from, is inside the description and so within the same limits.

  The description also bounds what a workspace stores for its connection:
  `check_settings/2` for the plain settings, and `check_argument/2` for the argument.
  """

  # The `source` role is the `factory` feature's. Of
  # it, four members are read out (`item_noun/1`, `items?/1`, `collection_noun/1`,
  # `access/1`): its words for one item and for many, `item_noun`, `one` and `other`, each
  # 1 to 32 characters: lower-case letters in words joined by single spaces or hyphens,
  # never a noun the schema keeps out (the `not` of `$defs.noun`); `items`, which, when
  # there, is `false`: the source reports collections and no items, and names no words for
  # them; its words for one collection and for many, `collection_noun`, `one` and `other`,
  # the same shape as `item_noun`'s, never such a noun either, beside `items: false` too;
  # and `access`, a prose line of 1 to 300 characters with no control characters, on how
  # to change, at the source, which collections the adapter reaches. The schema holds all
  # four to that.
  #
  # The `application_adapter` role is that feature's too: an adapter of an application, no
  # source of work. It reports no items and no collections (`items?/1`, `collections?/1`).
  # Its `secrets` and `guide` are read as the source role's, and `connection_secrets/1` and
  # `disconnect/1` read the names of the keys that it stores for each connection and its
  # sentence on where to end them.

  require Logger

  alias Apiary.Kinds.{
    Bounds,
    Budget,
    CanonicalJSON,
    Endpoint,
    Pattern,
    PatternMemory,
    RegexFormat,
    Schema,
    SettingsResolver
  }

  alias Apiary.Integrations.ApplyTemplates
  alias Apiary.Policy.Grammar

  @enforce_keys [:name, :title, :program_version, :document]
  defstruct name: nil,
            title: nil,
            about: nil,
            domains: nil,
            links: nil,
            program_version: nil,
            roles: [],
            secrets: [],
            settings: [],
            item_noun: nil,
            items: true,
            collection_noun: nil,
            access: nil,
            document: nil

  @typedoc """
  A description, read: the integration's `name`, `title`, `about` (its `description`),
  `domains`, `links` (the link templates, each a `system` and a `template` on that system,
  nil for none), `program_version` (nil in the data form), every role it names, its secrets
  (each `name`, and `title`, the secret's title or else its name), the names of its plain
  settings, what its source role says (nil, and `items` true, without one; `items` false
  for an adapter of an application), and the decoded document.
  """
  # Of the source role: its words for its items (`item_noun`, nil where it names none),
  # whether that source reports items (`items`, `items?/1`), its words for
  # its collections (`collection_noun`, nil where it names none), and its line on how to
  # change which collections the adapter reaches (`access`, nil without a source role).
  @type t :: %__MODULE__{
          name: String.t(),
          title: String.t(),
          about: String.t() | nil,
          domains: [String.t()] | nil,
          links: [%{String.t() => String.t()}] | nil,
          program_version: String.t() | nil,
          roles: [String.t()],
          secrets: [%{name: String.t(), title: String.t()}],
          settings: [String.t()],
          item_noun: item_noun | nil,
          items: boolean,
          collection_noun: collection_noun | nil,
          access: String.t() | nil,
          document: map
        }

  @typedoc "A source's words for one of its items and for many, as its description gives them."
  @type item_noun :: %{one: String.t(), other: String.t()}

  # A source's words for one collection and for many, as its description gives them.
  @typedoc false
  @type collection_noun :: %{one: String.t(), other: String.t()}

  # The pointers that the schema's top-level `must_understand` allows, and those of them
  # that Qory Apiary reads (`reads?/1`): `#` stands for an index of a list, `*` for a member
  # name, and `/**` for any pointer below. Below `settings`, Qory Apiary reads each
  # property's schema, which validates a connection's settings, and what the properties
  # refer to; not the top level's `type`, `required` or any rule across settings. The
  # pointers the schema allows and Qory Apiary does not read:
  # `/roles/model_provider/key_lifetime_days`,
  # `/roles/model_provider/apis/#/oauth_refresh/scope`, of the source role `connect`,
  # `credential_scope`, `description`, `disconnect`, `program`,
  # `setup` and below it, and `start`, and of the application_adapter role the same but
  # `credential_scope`, which it does not have, and `disconnect`, which Qory Apiary reads.
  @schema_file Path.expand("../../../priv/contract/integration/description.schema.json", __DIR__)
  @external_resource @schema_file
  @pointer @schema_file
           |> File.read!()
           |> Jason.decode!()
           |> get_in(["$defs", "must_understand", "items", "pattern"])
           |> Regex.compile!()

  @read_pointers ~w(
    /description /domains /domains/# /egress_hosts /egress_hosts/# /egress_hosts/#/setting
    /links /links/# /links/#/system /links/#/template
    /name /product /program_version /title /vendor /version /roles
    /roles/application_adapter /roles/application_adapter/connection_secrets
    /roles/application_adapter/connection_secrets/# /roles/application_adapter/disconnect
    /roles/application_adapter/guide /roles/application_adapter/guide/connect
    /roles/application_adapter/guide/connect/after
    /roles/application_adapter/guide/connect/before
    /roles/application_adapter/guide/connect/steps
    /roles/application_adapter/guide/connect/steps/# /roles/application_adapter/guide/setup
    /roles/application_adapter/guide/setup/after
    /roles/application_adapter/guide/setup/before
    /roles/application_adapter/guide/setup/steps
    /roles/application_adapter/guide/setup/steps/# /roles/application_adapter/secrets
    /roles/application_adapter/secrets/#
    /roles/credential /roles/credential/argument /roles/credential/hosts
    /roles/credential/hosts/#
    /roles/model_provider /roles/model_provider/apis /roles/model_provider/apis/#
    /roles/model_provider/key_help /roles/model_provider/key_help/after
    /roles/model_provider/key_help/command /roles/model_provider/key_help/text
    /roles/model_provider/apis/#/auth /roles/model_provider/apis/#/endpoint
    /roles/model_provider/apis/#/endpoint/setting /roles/model_provider/apis/#/format
    /roles/model_provider/apis/#/key_prefixes /roles/model_provider/apis/#/key_prefixes/#
    /roles/model_provider/apis/#/oauth_device
    /roles/model_provider/apis/#/oauth_device/poll_url
    /roles/model_provider/apis/#/oauth_device/redirect_uri
    /roles/model_provider/apis/#/oauth_device/setting
    /roles/model_provider/apis/#/oauth_device/usercode_url
    /roles/model_provider/apis/#/oauth_device/verification_url
    /roles/model_provider/apis/#/oauth_refresh
    /roles/model_provider/apis/#/oauth_refresh/client_id
    /roles/model_provider/apis/#/oauth_refresh/url
    /roles/model_provider/apis/#/paths /roles/model_provider/apis/#/paths/#
    /roles/model_provider/apis/#/runtimes /roles/model_provider/apis/#/runtimes/#
    /roles/model_provider/limit_windows /roles/model_provider/limit_windows/#
    /roles/model_provider/models /roles/model_provider/models/#
    /roles/model_provider/models/#/effort /roles/model_provider/models/#/effort/#
    /roles/model_provider/models/#/id /roles/model_provider/models/#/title
    /roles/source /roles/source/access /roles/source/applied_titles
    /roles/source/applied_titles/* /roles/source/apply /roles/source/apply/#
    /roles/source/apply/#/header /roles/source/apply/#/hosts /roles/source/apply/#/hosts/#
    /roles/source/apply/#/methods /roles/source/apply/#/methods/#
    /roles/source/apply/#/paths /roles/source/apply/#/paths/# /roles/source/apply/#/scheme
    /roles/source/apply/#/username /roles/source/change_kinds /roles/source/change_kinds/#
    /roles/source/change_nouns /roles/source/change_nouns/* /roles/source/change_nouns/*/one
    /roles/source/change_nouns/*/other
    /roles/source/collection_noun /roles/source/collection_noun/one
    /roles/source/collection_noun/other /roles/source/comments /roles/source/event_kinds
    /roles/source/event_kinds/# /roles/source/event_kinds/#/kind
    /roles/source/event_kinds/#/label /roles/source/guide /roles/source/keys_unique
    /roles/source/guide/connect /roles/source/guide/connect/after
    /roles/source/guide/connect/before /roles/source/guide/connect/steps
    /roles/source/guide/connect/steps/# /roles/source/guide/setup
    /roles/source/guide/setup/after /roles/source/guide/setup/before
    /roles/source/guide/setup/steps /roles/source/guide/setup/steps/#
    /roles/source/item_noun /roles/source/item_noun/one /roles/source/item_noun/other
    /roles/source/items /roles/source/secrets /roles/source/secrets/# /roles/source/targets
    /settings /settings/properties /settings/properties/* /settings/properties/*/**
    /settings/$schema /settings/$id /settings/$defs /settings/$defs/** /settings/definitions
    /settings/definitions/**
  )
  @read Regex.compile!(
          "\\A(?:" <>
            Enum.map_join(@read_pointers, "|", fn pointer ->
              pointer
              |> Regex.escape()
              |> String.replace("\\#", "(?:0|[1-9][0-9]*)")
              |> String.replace("/\\*\\*", "(?:/(?:[^/~]|~[01])*)+")
              |> String.replace("\\*", "(?:[^/~]|~[01])+")
            end) <> ")\\z"
        )

  @settings_max 65_536
  @max_bytes 262_144

  # The limits of a description, and of the plain settings checked against its schema,
  # before a schema is applied (see the module's documentation and `check_settings/2`).
  @limits [list: 1024, members: 1024, nodes: 4096, string: 16_384, depth: 64]
  @settings_limits [list: 1024, members: 1024, nodes: 4096, depth: 64]

  # The budget of the settings check, the build of the schema and the validation
  # (`Apiary.Kinds.Budget`): 5000000 reductions, 2097152 words of heap (16 MiB on a
  # 64-bit machine), and 10 s, a bound only on a check that runs away while it counts few
  # reductions. The reductions and the heap decide, and neither depends on the machine:
  # the same check does the same reductions on any machine running the same OTP release.
  # Measured, the binaries the process refers to counted with its heap: settings at the
  # limits above do 1486055 reductions, 3.4 times fewer than the budget, and pass within
  # 199216 words of heap; 1000 settings of 1000 properties, each against a pattern, 696940
  # reductions within 523394 words, 4 times fewer than the budget; 1000 settings of a
  # description of 257138 bytes, whose 1000 properties are each described in a string of
  # 215 bytes, 643064 reductions within 362281 words; the settings of the fixtures under
  # 7000 reductions. The slowest, the settings at the limits, took 527 ms
  # with 32 checks at once on one scheduler that a busy process shared. Every measured
  # attack passed the reductions or the heap within 320 ms. The budget is not larger:
  # backtracking patterns count about 17 million reductions a second where the rest of
  # the check counts about 100 million, so at 5000000 they take about 300 ms to stop,
  # while Connections holds the organisation's integrations lock
  # (`Apiary.Connections.lock/1`). So valid settings against an extreme schema are refused
  # by the cap, the same way on every run: a list of 1000 strings, each checked against
  # 200 alternative patterns, does 7857408 reductions. A compile for `"format": "regex"`
  # is charged in reductions (`Apiary.Kinds.RegexFormat`): the check of one such setting
  # of 15000 bytes does about 152000. These figures were measured before the patterns were
  # estimated (`@pattern_bytes`), which adds reductions: measured on OTP 29, the estimate
  # for 1000 settings, each against a pattern, did 183118, and the check of a setting of
  # 15000 bytes against `"format": "regex"`, with its estimate, 228189.
  @settings_budget [reductions: 5_000_000, heap_words: 2_097_152, ms: 10_000]

  # The most bytes the patterns of a settings check may hold once compiled, those of the
  # schema and the settings checked against `"format": "regex"`, by the estimates of
  # `Apiary.Kinds.PatternMemory`: 16 MiB, as much as the heap of the budget. Measured on
  # OTP 29: 1000 settings, each against `^[a-z0-9]{1,40}$`, are estimated at 1144000
  # bytes, 14.7 times fewer, and their compiled patterns hold about 219 bytes each; a
  # schema of 1950 patterns such as `(?:a){7900}b1` is estimated at 161766150 bytes, and
  # built, it took the node 126 MiB more memory.
  @pattern_bytes 16_777_216

  @doc """
  parse/1 reads and checks the bytes of a `description.json`: `{:ok, description}`, or
  `{:error, {code, details}}` (see the module's documentation).
  """
  @spec parse(binary) :: {:ok, t} | {:error, {atom, term}}
  def parse(bytes) when is_binary(bytes) do
    with :ok <- within_bytes(bytes),
         {:ok, document} <- decode(bytes),
         :ok <- schema(document),
         [] <- problems(document) do
      {:ok, read(document)}
    else
      {:error, reason} -> {:error, reason}
      problems when is_list(problems) -> {:error, {:description_invalid, problems}}
    end
  end

  @doc "max_bytes/0 is the most bytes of a description `parse/1` reads, 262144."
  @spec max_bytes() :: pos_integer
  def max_bytes, do: @max_bytes

  defp within_bytes(bytes) when byte_size(bytes) <= @max_bytes, do: :ok
  defp within_bytes(_bytes), do: {:error, {:description_invalid, [:too_large]}}

  # The bytes are decoded twice: once keeping every member of each object in order, to
  # find a name held twice, then as maps, which keep only one value of a name, for the
  # rest of the checks.
  defp decode(bytes) do
    case Jason.decode(bytes, objects: :ordered_objects) do
      {:ok, %Jason.OrderedObject{} = ordered} ->
        if repeats_member?([ordered]),
          do: {:error, {:description_invalid, [:member_repeated]}},
          else: {:ok, Jason.decode!(bytes)}

      {:ok, _other} ->
        {:error, {:description_invalid, [:not_an_object]}}

      {:error, _error} ->
        {:error, {:description_invalid, [:not_json]}}
    end
  end

  # Whether an object of the ordered decode, at any depth, holds a member name twice. The
  # values still to read are kept in a list and each function calls the next last, so
  # nesting of any depth runs in constant stack.
  defp repeats_member?([]), do: false

  defp repeats_member?([%Jason.OrderedObject{values: members} | rest]),
    do: members_repeat?(members, %{}, rest)

  defp repeats_member?([list | rest]) when is_list(list), do: repeats_member?(list ++ rest)
  defp repeats_member?([_scalar | rest]), do: repeats_member?(rest)

  defp members_repeat?([], _seen, rest), do: repeats_member?(rest)

  defp members_repeat?([{name, value} | members], seen, rest) do
    if is_map_key(seen, name),
      do: true,
      else: members_repeat?(members, Map.put(seen, name, true), [value | rest])
  end

  defp schema(document) do
    case Schema.validate(document, root(), @limits) do
      :ok -> :ok
      {:error, errors} -> {:error, {:description_invalid, [{:schema, errors}]}}
    end
  end

  @doc false
  def root do
    Schema.file!(["contract", "integration", "description.schema.json"])
  end

  defp properties(document), do: get_in(document, ["settings", "properties"]) || %{}

  defp secret?(%{"writeOnly" => true}), do: true
  defp secret?(_property), do: false

  defp secret_names(document),
    do: for({name, property} <- properties(document), secret?(property), do: name)

  defp problems(document) do
    properties = properties(document)

    without_file =
      for name <- secret_names(document),
          not Map.has_key?(properties, name <> "_file"),
          do: {:secret_without_file, name}

    nested =
      for {name, property} <- properties, nested_secret?(property), do: {:secret_nested, name}

    argument =
      for pattern <- List.wrap(get_in(document, ["roles", "credential", "argument"])),
          match?({:error, _}, Pattern.compile(pattern)),
          do: {:argument_invalid, "credential"}

    apply =
      document
      |> get_in(["roles", "source", "apply"])
      |> ApplyTemplates.problems(egress_host_entries(document))

    not_read =
      for pointer <- List.wrap(document["must_understand"]),
          not reads?(pointer),
          do: {:must_understand, pointer}

    kinds = event_kind_repeated(document) ++ change_noun_not_listed(document)

    without_file ++ nested ++ argument ++ apply ++ kinds ++ not_read
  end

  # The first key of the source role's `change_nouns`, in the order of the keys, that its
  # `change_kinds` does not list, which the schema cannot compare, as the contract's reader
  # refuses it (integrations `contracts.CheckDescription`), with the contract's message.
  # The schema refuses `change_nouns` without `change_kinds`.
  defp change_noun_not_listed(document) do
    source = get_in(document, ["roles", "source"]) || %{}
    nouns = source |> Map.get("change_nouns", %{}) |> Map.keys() |> Enum.sort()

    case nouns -- List.wrap(source["change_kinds"]) do
      [kind | _rest] ->
        [
          {:change_noun_not_listed,
           "List the kind #{inspect(kind)} in change_kinds of the source role, or remove it " <>
             "from change_nouns: change_nouns has nouns only for kinds that change_kinds lists."}
        ]

      [] ->
        []
    end
  end

  # The first item of the source role's `event_kinds` whose kind an earlier item has, which
  # the schema cannot count, as the contract's reader refuses it (integrations
  # `contracts.CheckDescription`), with the contract's message.
  defp event_kind_repeated(document) do
    document
    |> get_in(["roles", "source", "event_kinds"])
    |> List.wrap()
    |> Enum.with_index()
    |> Enum.reduce_while(%{}, fn {%{"kind" => kind}, index}, first ->
      case first do
        %{^kind => earlier} ->
          {:halt,
           [
             {:event_kind_repeated,
              "Remove event_kinds[#{index}] of the source role: its kind #{inspect(kind)} " <>
                "is also that of event_kinds[#{earlier}], and each kind is in one item only."}
           ]}

        _new ->
          {:cont, Map.put(first, kind, index)}
      end
    end)
    |> case do
      problems when is_list(problems) -> problems
      _kinds -> []
    end
  end

  @doc """
  reads?/1 is whether Qory Apiary reads the member of a description at `pointer`, a JSON
  Pointer counted from the description: one that the schema's `must_understand` allows
  and that Qory Apiary reads. Below `settings`, those are each property's schema and what
  it refers to.
  """
  @spec reads?(term) :: boolean
  def reads?(pointer) when is_binary(pointer),
    do: Regex.match?(@pointer, pointer) and Regex.match?(@read, pointer)

  def reads?(_pointer), do: false

  @doc false
  # read_pointers/0 is the pointers of a description that Qory Apiary reads, written as
  # `reads?/1` takes them.
  @spec read_pointers() :: [String.t()]
  def read_pointers, do: @read_pointers

  defp nested_secret?(%{} = schema) do
    Enum.any?(schema, fn
      {_key, %{"writeOnly" => true}} ->
        true

      {_key, %{} = sub} ->
        nested_secret?(sub)

      {_key, list} when is_list(list) ->
        Enum.any?(list, &(is_map(&1) and (secret?(&1) or nested_secret?(&1))))

      _ ->
        false
    end)
  end

  defp nested_secret?(_schema), do: false

  defp read(document) do
    properties = properties(document)
    secrets = secret_names(document) |> Enum.sort()
    files = Enum.map(secrets, &(&1 <> "_file"))

    %__MODULE__{
      name: document["name"],
      title: document["title"],
      about: document["description"],
      domains: document["domains"],
      links: links(document["links"]),
      program_version: document["program_version"],
      roles: document["roles"] |> Map.keys() |> Enum.sort(),
      secrets: for(name <- secrets, do: %{name: name, title: title(properties[name], name)}),
      settings:
        properties |> Map.keys() |> Enum.reject(&(&1 in secrets or &1 in files)) |> Enum.sort(),
      item_noun: read_noun(get_in(document, ["roles", "source", "item_noun"])),
      items:
        reports_collections?(document) and
          get_in(document, ["roles", "source", "items"]) != false,
      collection_noun: read_noun(get_in(document, ["roles", "source", "collection_noun"])),
      access: get_in(document, ["roles", "source", "access"]),
      document: document
    }
  end

  # An adapter of an application alone reports no collections, so no items either.
  defp reports_collections?(%{"roles" => roles}),
    do: not is_map_key(roles, "application_adapter") or is_map_key(roles, "source")

  # The entries whose template has its system as the host, nil for none: the contract has a
  # reader ignore any other entry.
  defp links(entries) when is_list(entries) do
    kept =
      for %{"system" => system, "template" => template} <- entries,
          String.starts_with?(template, "https://" <> system <> "/"),
          do: %{"system" => system, "template" => template}

    if kept != [], do: kept
  end

  defp links(nil), do: nil

  defp read_noun(%{"one" => one, "other" => other}), do: %{one: one, other: other}
  defp read_noun(nil), do: nil

  @doc """
  item_noun/1 is the source role's words for one of its items and for many,
  `%{one: one, other: other}`, or nil when it names none, as for a description with no
  source role.
  """
  @spec item_noun(t) :: item_noun | nil
  def item_noun(%__MODULE__{item_noun: item_noun}), do: item_noun

  @doc """
  items?/1 says whether the source of `description` reports items: false when its source
  role says `items: false`, and for an adapter of an application, which has no source
  role; true otherwise.
  """
  @spec items?(t) :: boolean
  def items?(%__MODULE__{items: items}), do: items

  @doc false
  # collections?/1 says whether the adapter reports collections: false for a description
  # with the application_adapter role and no source role; true otherwise.
  @spec collections?(t) :: boolean
  def collections?(%__MODULE__{document: document}), do: reports_collections?(document)

  # collection_noun/1 is the source role's words for one of its collections and for many,
  # `%{one: one, other: other}`, or nil when it names none, as for a description with no
  # source role.
  @doc false
  @spec collection_noun(t) :: collection_noun | nil
  def collection_noun(%__MODULE__{collection_noun: collection_noun}), do: collection_noun

  @doc """
  access/1 is the source role's `access` line, how to change, at the source, what the
  adapter reaches, as the integration's words, or nil for a description with no source
  role.
  """
  @spec access(t) :: String.t() | nil
  def access(%__MODULE__{access: access}), do: access

  @doc """
  source_secrets/1 is the source role's `secrets`, or else the application_adapter
  role's: the names of the secrets the adapter stores in Qory Apiary for itself, sorted,
  or nil for a description that lists none.
  """
  @spec source_secrets(t) :: [String.t()] | nil
  def source_secrets(%__MODULE__{} = description),
    do: description |> source_or_application("secrets") |> sorted_names()

  @doc false
  # connection_secrets/1 is the application_adapter role's `connection_secrets`, the names
  # of the keys that the adapter stores in Qory Apiary for each connection, sorted, or nil
  # for a description that lists none.
  @spec connection_secrets(t) :: [String.t()] | nil
  def connection_secrets(%__MODULE__{document: document}),
    do:
      document |> get_in(["roles", "application_adapter", "connection_secrets"]) |> sorted_names()

  defp sorted_names([_ | _] = names), do: Enum.sort(names)
  defp sorted_names(_none), do: nil

  # `member` of the source role, or else of the application_adapter role; nil for neither.
  defp source_or_application(%__MODULE__{document: document}, member),
    do:
      get_in(document, ["roles", "source", member]) ||
        get_in(document, ["roles", "application_adapter", member])

  @doc false
  # disconnect/1 is the application_adapter role's `disconnect`, one sentence on where a
  # person ends the keys at the external system, or nil for a description with no such
  # role.
  @spec disconnect(t) :: String.t() | nil
  def disconnect(%__MODULE__{document: document}),
    do: get_in(document, ["roles", "application_adapter", "disconnect"])

  @doc false
  # source_guide/1 is the source role's `guide`, or else the application_adapter role's: the steps for setting the adapter up
  # (`setup`) and for connecting it (`connect`), each with `steps` and an optional
  # `before` and `after`, as decoded; nil for a description with none.
  @spec source_guide(t) :: map | nil
  def source_guide(%__MODULE__{} = description), do: source_or_application(description, "guide")

  @doc false
  # targets?/1 says whether the adapter's collections can have a target, a place where a
  # run's changes go: true when its source role says `targets: true`; false when it says
  # nothing, and for a description with no source role.
  @spec targets?(t) :: boolean
  def targets?(%__MODULE__{document: document}),
    do: get_in(document, ["roles", "source", "targets"]) == true

  @doc false
  # comments?/1 is true when the adapter's source takes comments that members write in
  # Qory Apiary, so that each gets a `comment` entry in the adapter's feed: when its
  # source role is set to `comments: true`. It is false when the source role has no
  # `comments`, and for a description with no source role.
  @spec comments?(t) :: boolean
  def comments?(%__MODULE__{document: document}),
    do: get_in(document, ["roles", "source", "comments"]) == true

  @doc false
  # keys_unique?/1 says whether the key of an item of the adapter's source is unique among
  # all the source's collections, such as SHOP-12: true when its source role says
  # `keys_unique: true` and the source reports items (`items?/1`). It is false when the
  # source role says false or nothing, for a source with `items: false`, which has no
  # items, and for a description with no source role.
  @spec keys_unique?(t) :: boolean
  def keys_unique?(%__MODULE__{items: items, document: document}),
    do: items and get_in(document, ["roles", "source", "keys_unique"]) == true

  @doc false
  # change_kinds/1 is the source role's `change_kinds`, the kinds of change request that
  # the adapter applies at its system, as the description lists them, or nil for a
  # description with none and for one with no source role. A run's stored change gets a
  # `change_request` entry in the adapter's feed only when its kind is in the list.
  @spec change_kinds(t) :: [String.t()] | nil
  def change_kinds(%__MODULE__{document: document}),
    do: get_in(document, ["roles", "source", "change_kinds"])

  @doc false
  # event_kinds/1 is the source role's `event_kinds`, the kinds of work item event that the
  # adapter sends, each `%{"kind" => kind, "label" => label}` as the description lists
  # them, or nil for a description with none and for one with no source role.
  @spec event_kinds(t) :: [%{String.t() => String.t()}] | nil
  def event_kinds(%__MODULE__{document: document}),
    do: get_in(document, ["roles", "source", "event_kinds"])

  @doc false
  # applied_titles/1 is the source role's `applied_titles`, a map from a kind of change
  # request to the title of the things the adapter changed for it, as the description has
  # it, or nil for a description with none and for one with no source role.
  @spec applied_titles(t) :: %{String.t() => String.t()} | nil
  def applied_titles(%__MODULE__{document: document}),
    do: get_in(document, ["roles", "source", "applied_titles"])

  @doc false
  # change_nouns/1 is the source role's `change_nouns`, a map from a kind of change request
  # to the integration's words for one change request of that kind and for many,
  # `%{"one" => one, "other" => other}`, as the description has it, or nil for a
  # description with none and for one with no source role.
  @spec change_nouns(t) :: %{String.t() => %{String.t() => String.t()}} | nil
  def change_nouns(%__MODULE__{document: document}),
    do: get_in(document, ["roles", "source", "change_nouns"])

  @doc false
  # source_apply/1 is the source role's `apply` items, the templates of the run's work
  # credential from this adapter, as decoded, or nil for a description with none
  # (`Apiary.Integrations.ApplyTemplates`).
  @spec source_apply(t) :: [map] | nil
  def source_apply(%__MODULE__{document: document}),
    do: get_in(document, ["roles", "source", "apply"])

  @doc false
  # credential_scope/1 is how far one credential the adapter answers to a run-credential
  # call reaches, the source role's `credential_scope`: `:grant`, every resource of the
  # grant, where it says `grant`; else `:resource`, only the resources of the call, also
  # where it says nothing and for a description with no source role.
  @spec credential_scope(t) :: :resource | :grant
  def credential_scope(%__MODULE__{document: document}) do
    case get_in(document, ["roles", "source", "credential_scope"]) do
      "grant" -> :grant
      _resource -> :resource
    end
  end

  @doc false
  # exact_egress_hosts/1 is the entries of `egress_hosts` that are hosts, each exact, in
  # their order, without the entries of a setting; nil for none.
  @spec exact_egress_hosts(t) :: [String.t()] | nil
  def exact_egress_hosts(%__MODULE__{document: document}) do
    case egress_host_entries(document) do
      [] -> nil
      hosts -> hosts
    end
  end

  defp egress_host_entries(document) do
    for host <- List.wrap(document["egress_hosts"]),
        is_binary(host),
        Grammar.exact_host?(host),
        do: host
  end

  defp title(%{"title" => title}, name) when is_binary(title),
    do: if(String.trim(title) == "", do: name, else: title)

  defp title(_property, name), do: name

  @doc """
  check_settings/2 checks `settings`, a workspace's plain settings for a connection of
  `description`, before they are stored:

    * every name must be one of its plain settings, a top-level setting that is neither
      a secret nor a secret's `<name>_file`, else `integration_settings_not_allowed`: a
      connection never holds a secret, and a `<name>_file` is a path on the node that a
      server never sends;
    * their canonical JSON is at most 65536 bytes, `integration_settings_too_large`;
    * each setting must be valid against its property's schema in the description's
      `settings`, else `integration_settings_invalid` with `%{valid: false}`, as for a
      schema that JSV cannot build: JSV's errors are not returned. Before that schema is
      applied, settings that hold a list of more than 1024 entries, an object of more
      than 1024 members, more than 4096 values in all or more than 64 lists and objects
      nested in one another are refused so, with `%{valid: false, limits: limits}`: the
      schema comes from the description and need bound none of them. For the same reason
      the schema is built and the settings validated in another process
      (`Apiary.Kinds.Budget`), within 5000000 reductions, the runtime's count of its
      work, and 2097152 words of heap (16 MiB on a 64-bit machine), the binaries the
      process refers to counted in it: a schema of a few references can make the work
      grow exponentially with their nesting. Settings whose check goes over that budget
      are refused as `integration_settings_invalid` with
      `%{valid: false, budget: :exceeded}`, and settings whose check fails with
      `%{valid: false, crashed: true}`. A compiled pattern is memory outside the heap,
      which that budget does not count, so before the schema is built the patterns it
      would compile are estimated (`Apiary.Kinds.PatternMemory.schema/1`), and so is each
      setting checked against `"format": "regex"` before it is compiled
      (`Apiary.Kinds.RegexFormat`): a check whose patterns would hold more than 16 MiB in
      all is refused the same way, as `%{valid: false, budget: :exceeded}`.

  `:ok`, or `{:error, {code, names_or_errors}}`.
  """
  @spec check_settings(t, term) :: :ok | {:error, {atom, term}}
  def check_settings(%__MODULE__{} = description, settings),
    do: check_settings(description, settings, false)

  @doc """
  recheck_settings/2 checks `settings` that a connection saved as `check_settings/2` does,
  and returns what it returns, but for a check stopped for a cause that depends on the
  node and not on the settings: when the check runs out of time or crashes, it returns
  `{:error, :unchecked}`. A check stopped at its reductions, its heap or its patterns
  depends on the settings, and returns the error of `check_settings/2`.
  """
  @spec recheck_settings(t, term) :: :ok | {:error, {atom, term} | :unchecked}
  def recheck_settings(%__MODULE__{} = description, settings),
    do: check_settings(description, settings, true)

  defp check_settings(%__MODULE__{} = description, settings, recheck?) when is_map(settings) do
    refused = for {name, _value} <- settings, name not in description.settings, do: name

    cond do
      refused != [] ->
        {:error, {:integration_settings_not_allowed, Enum.sort(refused)}}

      byte_size(CanonicalJSON.encode!(settings)) > @settings_max ->
        {:error, {:integration_settings_too_large, @settings_max}}

      true ->
        # The process is given copies of the schema it builds and of the settings, never
        # the description: a string of the description can be a part of its bytes, which
        # the budget would count in full for each such string (`Apiary.Kinds.Budget`).
        # The copies are linear in the schema, a part of the description, and so bounded
        # by the bytes a release's description may have (`Apiary.Integrations`), and in
        # the settings, at most 65536 bytes as canonical JSON.
        schema = copy(plain_schema(description, settings))
        settings = copy(settings)
        within_budget(description, fn -> check(schema, settings) end, recheck?)
    end
  end

  defp check_settings(%__MODULE__{}, _settings, _recheck?),
    do: {:error, {:integration_settings_invalid, :not_an_object}}

  # A connection holds a part of the settings document, its plain settings, so each is
  # checked against its own property's schema alone: a rule across settings, such as the
  # top level's `required` or a `oneOf` between a secret and its `<name>_file`, is the
  # program's to check once the document is whole. The definitions a property refers to
  # stay where its references point.
  defp plain_schema(description, settings) do
    document = description.document["settings"]

    document
    |> Map.take(["$schema", "$id", "$defs", "definitions"])
    |> Map.merge(%{
      "type" => "object",
      "properties" => Map.take(document["properties"] || %{}, Map.keys(settings))
    })
  end

  # `term` with every binary in it, the keys of its maps too, copied, so that none is a
  # part of a larger binary.
  defp copy(map) when is_map(map),
    do: Map.new(map, fn {key, value} -> {copy(key), copy(value)} end)

  defp copy(list) when is_list(list), do: Enum.map(list, &copy/1)
  defp copy(binary) when is_binary(binary), do: :binary.copy(binary)
  defp copy(other), do: other

  # The settings check, in the budget's process. The patterns the build would compile are
  # estimated first, and a schema whose patterns would hold more than @pattern_bytes stops
  # the check before anything is compiled: `{:stopped, :patterns}`. What is left of
  # @pattern_bytes bounds the settings RegexFormat compiles, which stop the check the same
  # way. The answer leaves that process, so a refusal by the schema, or of a schema JSV
  # cannot build, is `%{valid: false}` alone: JSV's errors stay in the process and end
  # with it. They refer to the settings and the schema, and the message of an error about
  # a pattern, which `Schema.valid?/2` does not make, would copy that pattern. Settings
  # over the limits are never given to JSV.
  defp check(schema, settings) do
    schema = without_casts(schema)

    with :ok <- within_pattern_bytes(schema),
         {:ok, root} <-
           Schema.build(schema, resolver: SettingsResolver, formats: RegexFormat.formats()),
         {:limits, true} <- {:limits, Bounds.within?(settings, @settings_limits)},
         true <- valid?(settings, root) do
      :ok
    else
      {:stopped, reason} ->
        {:stopped, reason}

      {:limits, false} ->
        {:error,
         {:integration_settings_invalid, %{valid: false, limits: Map.new(@settings_limits)}}}

      _refused ->
        {:error, {:integration_settings_invalid, %{valid: false}}}
    end
  end

  defp within_budget(description, check, recheck?) do
    case budget_run().(check, @settings_budget) do
      {:ok, {:stopped, reason}} -> stopped(description, reason, recheck?)
      {:ok, result} -> result
      {:error, reason} -> stopped(description, reason, recheck?)
    end
  end

  # The test build (`test_seam: true` in `config/test.exs`) has `put_test_budget_run/1`,
  # which sets a function that runs the settings check in place of `Budget.run/2`, so a
  # test can stop a check at its time or with a crash without a slow schema. No other
  # build reads the application environment here.
  if Application.compile_env(:apiary, [__MODULE__, :test_seam], false) do
    @doc false
    @spec put_test_budget_run((function, Budget.budget() -> term) | nil) :: :ok
    def put_test_budget_run(nil), do: Application.delete_env(:apiary, :settings_budget_run)

    def put_test_budget_run(run) when is_function(run, 2),
      do: Application.put_env(:apiary, :settings_budget_run, run)

    defp budget_run, do: Application.get_env(:apiary, :settings_budget_run, &Budget.run/2)
  else
    defp budget_run, do: &Budget.run/2
  end

  defp stopped(description, reason, recheck?) do
    Logger.warning(
      "an integration's settings check was stopped name=#{description.name} " <>
        "program_version=#{description.program_version} reason=#{reason}"
    )

    if recheck? and reason in [:time, :crashed],
      do: {:error, :unchecked},
      else: {:error, {:integration_settings_invalid, budget_refusal(reason)}}
  end

  defp within_pattern_bytes(schema) do
    used = PatternMemory.schema(schema)

    if used <= @pattern_bytes,
      do: RegexFormat.pattern_bytes(used, @pattern_bytes),
      else: {:stopped, :patterns}
  end

  defp valid?(settings, root) do
    Schema.valid?(settings, root)
  catch
    :throw, {RegexFormat, :pattern_bytes} -> {:stopped, :patterns}
  end

  # JSV builds a `jsv-cast` or `x-jsv-cast` keyword by loading the module it names, which
  # `atoms: false` and `cast: false` do not stop, so a settings schema loses both keys from
  # every object in it, at any depth. A `$ref` can point anywhere in the document, even into
  # a `const` or under `properties`, and JSV builds what it points at, so no object keeps
  # them: a setting named so loses its schema, and a value that holds one loses it.
  @casts ~w(jsv-cast x-jsv-cast)

  defp without_casts(map) when is_map(map),
    do: for({key, value} <- map, key not in @casts, into: %{}, do: {key, without_casts(value)})

  defp without_casts(list) when is_list(list), do: Enum.map(list, &without_casts/1)
  defp without_casts(other), do: other

  defp budget_refusal(:crashed), do: %{valid: false, crashed: true}

  defp budget_refusal(over) when over in [:reductions, :heap, :time, :patterns],
    do: %{valid: false, budget: :exceeded}

  @doc """
  check_argument/2 checks the argument a connection of `description` stores:
  nil, or matched whole by the credential role's `argument` pattern.
  `:ok`, or `{:error, {:integration_argument_not_allowed, ["credential"]}}`.
  """
  @spec check_argument(t, String.t() | nil) :: :ok | {:error, {atom, [String.t()]}}
  def check_argument(%__MODULE__{}, nil), do: :ok

  def check_argument(%__MODULE__{} = description, argument) when is_binary(argument) do
    case argument_pattern(description) do
      nil -> :ok
      pattern -> if Pattern.whole_match?(pattern, argument), do: :ok, else: refused()
    end
  end

  defp refused, do: {:error, {:integration_argument_not_allowed, ["credential"]}}

  @doc "argument_pattern/1 is the credential role's `argument` pattern, or nil when it has none."
  @spec argument_pattern(t) :: String.t() | nil
  def argument_pattern(%__MODULE__{document: document}),
    do: get_in(document, ["roles", "credential", "argument"])

  @doc "hosts/1 is every host pattern of `description`'s credential `hosts`."
  @spec hosts(t) :: [String.t()]
  def hosts(%__MODULE__{document: document}),
    do: get_in(document, ["roles", "credential", "hosts"]) || []

  @doc """
  egress_hosts/2 is the hosts of `description`'s `egress_hosts`, the hosts that runs of
  the integration need to reach, for a connection with the plain settings `settings`:
  `{hosts, refused}`. Every host in `hosts` is exact (`Apiary.Policy.Grammar.exact_host?/1`),
  each once, in the order of the entries.

  A host entry is taken when it is exact; the schema at the pinned integrations commit
  refuses any other. A `{"setting": name}` entry is the host of that setting's address,
  or of the setting's `default` where `settings` has none. The address must pass the rule
  of `Apiary.Kinds.Endpoint`, and its host must be exact; otherwise the entry is left
  out, and `name` is in `refused`. A setting with no address and no `default` adds
  nothing to either list.
  """
  @spec egress_hosts(t, map) :: {[String.t()], [String.t()]}
  def egress_hosts(%__MODULE__{document: document}, settings) when is_map(settings) do
    read =
      for entry <- Map.get(document, "egress_hosts", []),
          do: egress_host(entry, document, settings)

    hosts = for {:ok, host} <- read, uniq: true, do: host
    refused = for {:refused, name} <- read, uniq: true, do: name
    {hosts, refused}
  end

  defp egress_host(host, _document, _settings) when is_binary(host) do
    if Grammar.exact_host?(host), do: {:ok, host}, else: :none
  end

  defp egress_host(%{"setting" => name}, document, settings) do
    address =
      case Map.fetch(settings, name) do
        {:ok, value} -> value
        :error -> setting_default(document, name)
      end

    with false <- is_nil(address),
         {:ok, host} <- Endpoint.host(address),
         true <- Grammar.exact_host?(host) do
      {:ok, host}
    else
      true -> :none
      _refused -> {:refused, name}
    end
  end

  defp egress_host(_entry, _document, _settings), do: :none

  # The `default` of the setting `name`, read only from a property schema that is an
  # object: JSON Schema also takes `true` or `false` as a property's schema.
  defp setting_default(document, name) do
    case get_in(document, ["settings", "properties"]) do
      %{^name => %{} = property} -> Map.get(property, "default")
      _other -> nil
    end
  end
end
