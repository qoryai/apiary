defmodule Apiary.Adapters.Wire do
  @moduledoc false

  # The bodies an adapter (a node of kind `adapter`) posts, read as the integration
  # contract has them (qoryai/integrations, `contracts/integration/v1`). Pure functions:
  # nothing here touches the database or a log, and nothing here puts a value it was sent
  # in an error. Every function answers `:error` for anything it does not accept, never
  # raises on input.
  #
  # Each body reader below ignores a member that its schema does not define, at any
  # depth, and returns nothing of it. It refuses a body whose `must_understand` lists a
  # member that it does not read (`Apiary.Contract.MustUnderstand`); `reads/1` is each
  # reader's members.
  #
  # `decode/1` reads a raw body strictly: a JSON object, with no member twice in it or in
  # any object inside it, which a parser that keeps the last of them cannot tell
  # (`definitions.schema.json`: "no object repeats a member, at any depth"). A number
  # written with a fraction or an exponent decodes as a float, which no integer field
  # accepts, so `900.0` and `9e2` are refused where an integer is due. Each integer field
  # is checked so, one by one; the numbers inside an adapter's `description` are no such
  # field, and follow `description.schema.json`, which allows a fraction or an exponent.
  #
  # `time/1` reads a time as the contract writes it (`$defs/time`): RFC 3339 in UTC with
  # whole seconds, `2026-10-15T12:00:00Z`, never a leap second (`:60`), and nothing else.
  #
  # `url?/1` holds a URL to the description of the contract's `$defs/url`: at most 2,048
  # characters, `https://`, a host, then a port, a path, a query and a fragment, each
  # optional, as RFC 3986 writes them. The host is a name of letters, digits,
  # `-._~!$&'()*+,;=`, the percent-encodings `%80` to `%FF` in either case and `%25`, or
  # an IPv6 address in brackets, followed by nothing else. No user information comes
  # before the host. A colon after the host stands alone or is followed by a port of 1 to
  # 5 digits whose value is from 1 to 65,535. Every `%` starts a percent-encoding.
  #
  # `declaration/1` reads the raw body of `POST /v1/adapter` (`adapter.schema.json`),
  # decoded as `decode/1` decodes it: `version` (1), `time`, `connect_url`, `sync`,
  # which has `default_interval` and `minimum_interval`, integers from 60 to
  # 86,400, the minimum at most the default, and `sends_changes`, a boolean, `setup_url`
  # when given (`setup_url?/1`; nil when absent: the adapter has nothing to set up),
  # `call_url` when given (`call_url?/1`; nil when absent: Qory Apiary does not call it), and
  # `description`, the description the adapter's program prints, which
  # `Apiary.Integrations.Description.parse/1` reads and checks. It is given the
  # description's value as the body carries it, its bytes from the first of the value to
  # the last, found by a scan of the raw body (`member_value/2`), so the description's
  # limit on its raw bytes, 256 KiB, is measured on what the adapter sent: an encoding of
  # the decoded value would write its numbers and its whitespace otherwise, `1e5` as
  # `1.0e5`. A pointer below `/description` in the body's `must_understand` is read when
  # `Apiary.Integrations.Description.reads?/1` holds for the rest of it.
  #
  # `call_url?/1` holds the address at which Qory Apiary calls the adapter
  # (`Apiary.Adapters.Calls`) to what `adapter.schema.json` allows of `call_url`: a URL as
  # `url?/1` holds one, with no query and no fragment, whose path ends with `/`. A
  # declaration without it declares none.
  #
  # `setup_url?/1` holds the address an instance admin is sent to, to set the adapter up,
  # to what `adapter.schema.json` allows of `setup_url`: a URL as `url?/1` holds one, with
  # no fragment, and no query parameter named `state`, written plainly or percent-encoded
  # (`%73tate`), first in the query or after a `&`, with a value or without one. The pass
  # goes there as `state` (`Apiary.Adapters.SetupPass`). Any other query is allowed.
  #
  # `listing/1` reads the body of `POST /v1/source-collections`
  # (`source-collections.schema.json`): `version` (1), `time`, `connection_id`
  # (`ac_` and sixteen characters), `collections`, at most 100, each with `ref`,
  # `url`, `title` and `grant_ref`, a ref, the grant of the same connection that covers
  # it, `target` when given (`target/1`), and
  # `items` when given, which is `false` (`items: true` when it is not given), and
  # `environment_ref` when given, 1 to 200 characters like a ref (nil when absent: the
  # collection has no environment definition), and `default_ref` when given, with the rule
  # of a `write_path` (`$defs/write_path`, nil when absent: none is known); and `listing`,
  # with `id`, `part`,
  # `started_at` and `complete`. A ref named twice in one part is taken as the last time
  # it is named.
  #
  # `secrets_upload/1` reads the body of `POST /v1/adapter/secrets`
  # (`adapter-secrets.schema.json`): `version` (1), `time` and `sealed`, an object;
  # `Apiary.Secrets.AdapterSealing` reads what `sealed` holds.
  #
  # `source_disconnect/1` reads the body of `POST /v1/sources/disconnect`
  # (`sources-disconnect.schema.json`): `version` (1), `time`, `connection_id`
  # (`ac_` and sixteen characters, as a listing names it) and `collection_ref`.
  #
  # `grant_report/1` reads the body of `POST /v1/grants` (`grant.schema.json`):
  # `version` (1), `time`, `connection_id`, `grant_ref`, `account` (an object with
  # `ref` and `title`) and `pass_nonce`.
  #
  # `grant_end/1` reads the body of `POST /v1/grants/end` (`grant-end.schema.json`):
  # `version` (1), `time`, `connection_id` and `grant_ref`.
  #
  # Their text is counted in code points, as the contract's lengths are, and none of it
  # may hold U+0000, which the database cannot keep. A part numbered past `max_part/0`,
  # `$defs/listing`'s maximum, is refused: the parts of a listing are kept until it
  # completes.

  @whole_seconds ~r/\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\z/
  # The parts of `$defs/url`, as RFC 3986 writes them: `IPv6address`, a host name of
  # unreserved and sub-delims characters with the percent-encodings `%80` to `%FF` and
  # `%25`, and the characters of a path, a query and a fragment (`pchar`).
  @dec_octet "(?:25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])"
  @ipv4 "#{@dec_octet}(?:\\.#{@dec_octet}){3}"
  @h16 "[0-9A-Fa-f]{1,4}"
  @ls32 "(?:#{@h16}:#{@h16}|#{@ipv4})"
  @ipv6 "(?:(?:#{@h16}:){6}#{@ls32}" <>
          "|::(?:#{@h16}:){5}#{@ls32}" <>
          "|(?:#{@h16})?::(?:#{@h16}:){4}#{@ls32}" <>
          "|(?:(?:#{@h16}:){0,1}#{@h16})?::(?:#{@h16}:){3}#{@ls32}" <>
          "|(?:(?:#{@h16}:){0,2}#{@h16})?::(?:#{@h16}:){2}#{@ls32}" <>
          "|(?:(?:#{@h16}:){0,3}#{@h16})?::#{@h16}:#{@ls32}" <>
          "|(?:(?:#{@h16}:){0,4}#{@h16})?::#{@ls32}" <>
          "|(?:(?:#{@h16}:){0,5}#{@h16})?::#{@h16}" <>
          "|(?:(?:#{@h16}:){0,6}#{@h16})?::)"
  @host_name "(?:[A-Za-z0-9\\-._~!$&'()*+,;=]|%[89A-Fa-f][0-9A-Fa-f]|%25)+"
  @pchar "(?:[A-Za-z0-9\\-._~!$&'()*+,;=:@]|%[0-9A-Fa-f]{2})"
  @url Regex.compile!(
         "\\Ahttps://(?:#{@host_name}|\\[#{@ipv6}\\])(?::(?<port>[0-9]{0,5}))?" <>
           "(?:/(?:#{@pchar}|/)*)?(?:\\?(?:#{@pchar}|[/?])*)?(?:#(?:#{@pchar}|[/?])*)?\\z"
       )
  # A query parameter named `state`, each letter written plainly or percent-encoded: the
  # pattern `adapter.schema.json` refuses in `setup_url`, as written there.
  @state_parameter ~r/\A[^?#]*\?(?:[^&#]*&)*(?:s|%73)(?:t|%74)(?:a|%61)(?:t|%74)(?:e|%65)(?:[=&#]|\z)/
  @max_url 2048
  @min_interval 60
  @max_interval 86_400
  @declaration_keys ~w(connect_url description sync time version)
  @sync_keys ~w(default_interval minimum_interval sends_changes)
  @listing_body_keys ~w(collections connection_id listing time version)
  @listing_keys ~w(complete id part started_at)
  @collection_keys ~w(grant_ref ref title url)
  @address_keys ~w(path system)
  @disconnect_keys ~w(collection_ref connection_id time version)
  @grant_report_keys ~w(account connection_id grant_ref pass_nonce time version)
  @account_keys ~w(ref title)
  @grant_end_keys ~w(connection_id grant_ref time version)
  @secrets_upload_keys ~w(sealed time version)
  @sealed_keys ~w(ct enc server_key suite)

  # A target's pointers below the member that has it (`target/1`).
  @target_reads [
    ["target"],
    ["target", "address"],
    ["target", "address", "path"],
    ["target", "address", "system"],
    ["target", "collection"]
  ]

  # The members each body reader reads, as `Apiary.Contract.MustUnderstand.check/2` takes
  # them.
  @reads %{
    declaration:
      Enum.map(~w(call_url connect_url description setup_url sync), &[&1]) ++
        [["description", {:below, &Apiary.Integrations.Description.reads?/1}]] ++
        Enum.map(@sync_keys, &["sync", &1]) ++ [["time"], ["version"]],
    listing:
      [["collections"], ["collections", :index]] ++
        Enum.map(
          ~w(default_ref environment_ref grant_ref items ref title url),
          &["collections", :index, &1]
        ) ++
        Enum.map(@target_reads, &["collections", :index | &1]) ++
        [["connection_id"], ["listing"]] ++
        Enum.map(@listing_keys, &["listing", &1]) ++ [["time"], ["version"]],
    source_disconnect: Enum.map(@disconnect_keys, &[&1]),
    grant_report:
      [["account"]] ++
        Enum.map(@account_keys, &["account", &1]) ++
        Enum.map(~w(connection_id grant_ref pass_nonce time version), &[&1]),
    grant_end: Enum.map(@grant_end_keys, &[&1]),
    secrets_upload:
      [["sealed"]] ++ Enum.map(@sealed_keys, &["sealed", &1]) ++ [["time"], ["version"]]
  }
  @max_collections 100
  @max_part 10_000
  @max_title 1024
  @max_ref 200
  @system ~r/\A[a-z0-9.-]{1,253}\z/
  # definitions.schema.json `$defs/address_path`: no control character, U+0000 to U+001F
  # or U+007F.
  @path_control ~r/[\x{0}-\x{1F}\x{7F}]/u
  # definitions.schema.json `$defs/write_path`: the characters of a prose line.
  @write_path ~r/\A(?:[^\p{Cc}\p{Cf}\x{2028}\x{2029}]|[\x{200C}\x{200D}])*\z/u

  @type declaration :: %{
          time: DateTime.t(),
          connect_url: String.t(),
          setup_url: String.t() | nil,
          call_url: String.t() | nil,
          default_interval: pos_integer,
          minimum_interval: pos_integer,
          sends_changes: boolean,
          description: Apiary.Integrations.Description.t()
        }

  @typedoc """
  A target as `definitions.schema.json` has it (`$defs/target`): the ref of one of the
  adapter's collections, and its address, `system` and `path`, both nil for a place with
  no address.
  """
  @type target :: %{collection: String.t(), system: String.t() | nil, path: String.t() | nil}

  @type collection :: %{
          ref: String.t(),
          url: String.t(),
          title: String.t(),
          grant_ref: String.t(),
          target: target | nil,
          items: boolean,
          environment_ref: String.t() | nil,
          default_ref: String.t() | nil
        }

  @type listing :: %{
          time: DateTime.t(),
          connection_id: String.t(),
          collections: [collection],
          listing: %{
            id: String.t(),
            part: pos_integer,
            started_at: DateTime.t(),
            complete: boolean
          }
        }

  @type grant_report :: %{
          time: DateTime.t(),
          connection_id: String.t(),
          grant_ref: String.t(),
          account: %{ref: String.t(), title: String.t()},
          pass_nonce: <<_::128>>
        }

  @type grant_end :: %{
          time: DateTime.t(),
          connection_id: String.t(),
          grant_ref: String.t()
        }

  @type source_disconnect :: %{
          time: DateTime.t(),
          connection_id: String.t(),
          collection_ref: String.t()
        }

  # The members the body reader `kind` reads, each a list of member names with `:index`
  # for an index of a list (`Apiary.Contract.MustUnderstand`).
  @doc false
  @spec reads(atom) :: [Apiary.Contract.MustUnderstand.pointer()]
  def reads(kind), do: Map.fetch!(@reads, kind)

  # The pointers of a target below the member that has it, for a reader of items.
  @doc false
  @spec target_reads() :: [Apiary.Contract.MustUnderstand.pointer()]
  def target_reads, do: @target_reads

  # The shortest and the longest interval the contract allows, in seconds.
  @doc false
  @spec interval_range() :: Range.t()
  def interval_range, do: @min_interval..@max_interval

  # The raw body as a map of maps, or `:error` for anything that is not a JSON object, or
  # that holds a member twice at any depth.
  @doc false
  @spec decode(term) :: {:ok, map} | :error
  def decode(raw) when is_binary(raw) do
    case Jason.decode(raw, objects: :ordered_objects) do
      {:ok, %Jason.OrderedObject{} = object} -> plain(object)
      _other -> :error
    end
  end

  def decode(_raw), do: :error

  defp plain(%Jason.OrderedObject{values: values}) do
    keys = Enum.map(values, &elem(&1, 0))

    if length(Enum.uniq(keys)) == length(keys) do
      Enum.reduce_while(values, {:ok, %{}}, fn {key, value}, {:ok, acc} ->
        case plain(value) do
          {:ok, value} -> {:cont, {:ok, Map.put(acc, key, value)}}
          :error -> {:halt, :error}
        end
      end)
    else
      :error
    end
  end

  defp plain(list) when is_list(list) do
    list
    |> Enum.reduce_while({:ok, []}, fn value, {:ok, acc} ->
      case plain(value) do
        {:ok, value} -> {:cont, {:ok, [value | acc]}}
        :error -> {:halt, :error}
      end
    end)
    |> case do
      {:ok, reversed} -> {:ok, Enum.reverse(reversed)}
      :error -> :error
    end
  end

  defp plain(value), do: {:ok, value}

  # A time as the contract writes it, `{:ok, time}` in UTC, or `:error`.
  @doc false
  @spec time(term) :: {:ok, DateTime.t()} | :error
  def time(value) when is_binary(value) do
    with true <- Regex.match?(@whole_seconds, value),
         {:ok, time, 0} <- DateTime.from_iso8601(value) do
      {:ok, time}
    else
      _ -> :error
    end
  end

  def time(_value), do: :error

  # Whether `value` is a URL the instance stores and sends a person to.
  @doc false
  @spec url?(term) :: boolean
  def url?(value) when is_binary(value) do
    with true <- byte_size(value) <= @max_url,
         %{"port" => port} <- Regex.named_captures(@url, value) do
      port == "" or String.to_integer(port) in 1..65_535
    else
      _ -> false
    end
  end

  def url?(_value), do: false

  # Whether `value` is an address an adapter may declare to be set up at: `url?/1`'s, with
  # no fragment and no query parameter named `state`, as `adapter.schema.json` has it.
  @doc false
  @spec setup_url?(term) :: boolean
  def setup_url?(value) when is_binary(value) do
    url?(value) and not String.contains?(value, "#") and
      not Regex.match?(@state_parameter, value)
  end

  def setup_url?(_value), do: false

  # The address at which Qory Apiary calls an adapter: a URL as `url?/1` holds one, with no
  # query and no fragment, whose path ends with `/`, as `adapter.schema.json` has it.
  @doc false
  @spec call_url?(term) :: boolean
  def call_url?(value) when is_binary(value) do
    url?(value) and not String.contains?(value, ["?", "#"]) and String.ends_with?(value, "/")
  end

  def call_url?(_value), do: false

  # The raw body of `POST /v1/adapter`: `{:ok, declaration}` or `:error`. The description
  # is read last, once every other member is as the contract has it.
  @doc false
  @spec declaration(term) :: {:ok, declaration} | :error
  def declaration(raw) when is_binary(raw) do
    with {:ok, body} <- decode(raw),
         true <- has?(body, @declaration_keys),
         :ok <- understood(body, :declaration),
         true <- body["version"] === 1,
         {:ok, time} <- time(body["time"]),
         true <- url?(body["connect_url"]),
         {:ok, setup_url} <- setup_url(body),
         {:ok, call_url} <- call_url(body),
         %{} = sync <- body["sync"],
         true <- has?(sync, @sync_keys),
         default when is_integer(default) <- sync["default_interval"],
         minimum when is_integer(minimum) <- sync["minimum_interval"],
         true <- default in @min_interval..@max_interval,
         true <- minimum in @min_interval..@max_interval,
         true <- minimum <= default,
         sends_changes when is_boolean(sends_changes) <- sync["sends_changes"],
         {:ok, value} <- member_value(raw, "description"),
         {:ok, description} <- Apiary.Integrations.Description.parse(value) do
      {:ok,
       %{
         time: time,
         connect_url: body["connect_url"],
         setup_url: setup_url,
         call_url: call_url,
         default_interval: default,
         minimum_interval: minimum,
         sends_changes: sends_changes,
         description: description
       }}
    else
      _ -> :error
    end
  end

  def declaration(_raw), do: :error

  # `setup_url` when the body gives one, held to `setup_url?/1`; nil when it gives none.
  defp setup_url(%{"setup_url" => url}),
    do: if(setup_url?(url), do: {:ok, url}, else: :error)

  defp setup_url(%{}), do: {:ok, nil}

  # `call_url` when the body gives one, held to `call_url?/1`; nil when it gives none.
  defp call_url(%{"call_url" => url}), do: if(call_url?(url), do: {:ok, url}, else: :error)
  defp call_url(%{}), do: {:ok, nil}

  # The bytes of the value of the top-level member `name` of `raw`, as `raw` carries them:
  # from the first byte of the value to its last, without the whitespace around it.
  # `{:ok, bytes}`, or `:error` where the object has no such member.
  #
  # Meant for a `raw` that `decode/1` read: a JSON object that Jason accepted, with no
  # member twice, so the scan does not check the grammar again; on any other `raw` it
  # answers `:error` where it cannot read on, and never raises, but what it finds there
  # means nothing. It reads each member's
  # name as Jason does, its escapes read, so a name written `"descr\u0069ption"` is found
  # as `description`, and steps over each value: a string to its closing quote, past every
  # escaped character; an object or a list to the bracket that closes it, counting the
  # brackets outside strings; any other value to the first byte that cannot be in it.
  # Each step looks for its next byte with `:binary.match/3`, so the scan is linear in the
  # size of `raw`, at most the 1 MiB `ApiaryWeb.Contract.RawBody` reads.
  @doc false
  @spec member_value(binary, String.t()) :: {:ok, binary} | :error
  def member_value(raw, name) when is_binary(raw) and is_binary(name) do
    patterns = %{
      string: :binary.compile_pattern(["\"", "\\"]),
      nested: :binary.compile_pattern(["\"", "{", "[", "}", "]"]),
      scalar: :binary.compile_pattern([",", "}", "]", " ", "\t", "\n", "\r"])
    }

    case skip_space(raw) do
      "{" <> rest -> members(rest, name, patterns)
      _other -> :error
    end
  end

  def member_value(_raw, _name), do: :error

  defp members(rest, name, patterns) do
    with "\"" <> _ = rest <- skip_space(rest),
         {key, rest} <- string_span(rest, patterns),
         ":" <> rest <- skip_space(rest),
         {:ok, key} <- Jason.decode(key),
         value = skip_space(rest),
         after_value when is_binary(after_value) <- skip_value(value, patterns) do
      bytes = binary_part(value, 0, byte_size(value) - byte_size(after_value))

      case {key == name, skip_space(after_value)} do
        {true, _rest} -> {:ok, bytes}
        {false, "," <> rest} -> members(rest, name, patterns)
        {false, _end_of_object} -> :error
      end
    else
      _end_of_object_or_unreadable -> :error
    end
  end

  # JSON's whitespace: space, tab, line feed and carriage return.
  defp skip_space(<<c, rest::binary>>) when c in [?\s, ?\t, ?\n, ?\r], do: skip_space(rest)
  defp skip_space(rest), do: rest

  # `{string, rest}`: the string `rest` starts with, its quotes included, and what follows;
  # `:error` where it does not close.
  defp string_span("\"" <> body = rest, patterns) do
    case string_length(body, 0, patterns) do
      length when is_integer(length) ->
        {binary_part(rest, 0, length + 1), binary_part(body, length, byte_size(body) - length)}

      :error ->
        :error
    end
  end

  # The bytes of a string's body from the byte `at` up to its closing quote, that quote
  # included, counted from the body's first byte; `:error` where it does not close.
  defp string_length(body, at, _patterns) when at >= byte_size(body), do: :error

  defp string_length(body, at, patterns) do
    case :binary.match(body, patterns.string, scope: {at, byte_size(body) - at}) do
      {found, _} ->
        case :binary.at(body, found) do
          ?" -> found + 1
          ?\\ -> string_length(body, found + 2, patterns)
        end

      :nomatch ->
        :error
    end
  end

  # What follows the value `rest` starts with, or `:error` where it does not end.
  defp skip_value("\"" <> _ = rest, patterns) do
    case string_span(rest, patterns) do
      {_string, after_string} -> after_string
      :error -> :error
    end
  end

  defp skip_value(<<open, _::binary>> = rest, patterns) when open in [?{, ?[],
    do: skip_nested(rest, 1, 1, patterns)

  defp skip_value(rest, patterns) do
    case :binary.match(rest, patterns.scalar) do
      {at, _} -> binary_part(rest, at, byte_size(rest) - at)
      :nomatch -> ""
    end
  end

  # What follows the object or list `rest` starts with, `depth` brackets open before the
  # byte `at`, or `:error` where it does not close.
  defp skip_nested(rest, 0, at, _patterns), do: binary_part(rest, at, byte_size(rest) - at)
  defp skip_nested(rest, _depth, at, _patterns) when at >= byte_size(rest), do: :error

  defp skip_nested(rest, depth, at, patterns) do
    case :binary.match(rest, patterns.nested, scope: {at, byte_size(rest) - at}) do
      {found, _} -> skip_nested_at(rest, depth, found, patterns)
      :nomatch -> :error
    end
  end

  defp skip_nested_at(rest, depth, found, patterns) do
    case :binary.at(rest, found) do
      ?" ->
        tail = binary_part(rest, found + 1, byte_size(rest) - found - 1)

        case string_length(tail, 0, patterns) do
          length when is_integer(length) ->
            skip_nested(rest, depth, found + 1 + length, patterns)

          :error ->
            :error
        end

      close when close in [?}, ?]] ->
        skip_nested(rest, depth - 1, found + 1, patterns)

      _open ->
        skip_nested(rest, depth + 1, found + 1, patterns)
    end
  end

  # The highest part number of a listing that is read.
  @doc false
  @spec max_part() :: pos_integer
  def max_part, do: @max_part

  # The body of `POST /v1/source-collections`, decoded (`decode/1`): `{:ok, listing}` or
  # `:error`.
  @doc false
  @spec listing(term) :: {:ok, listing} | :error
  def listing(%{} = body) do
    with true <- has?(body, @listing_body_keys),
         :ok <- understood(body, :listing),
         true <- body["version"] === 1,
         {:ok, time} <- time(body["time"]),
         true <- Apiary.Adapters.Connection.public_id?(body["connection_id"]),
         {:ok, collections} <- collections(body["collections"]),
         {:ok, listing} <- listing_part(body["listing"]) do
      {:ok,
       %{
         time: time,
         connection_id: body["connection_id"],
         collections: collections,
         listing: listing
       }}
    else
      _ -> :error
    end
  end

  def listing(_body), do: :error

  defp collections(list) when is_list(list) and length(list) <= @max_collections do
    list
    |> Enum.reduce_while({:ok, []}, fn item, {:ok, acc} ->
      case collection(item) do
        {:ok, collection} -> {:cont, {:ok, [collection | acc]}}
        :error -> {:halt, :error}
      end
    end)
    |> case do
      # The last time a ref is named stands, once.
      {:ok, reversed} -> {:ok, reversed |> Enum.uniq_by(& &1.ref) |> Enum.reverse()}
      :error -> :error
    end
  end

  defp collections(_list), do: :error

  defp collection(%{} = item) do
    with {:ok, target} <- target(item),
         {:ok, items} <- items(item),
         {:ok, environment_ref} <- environment_ref(item),
         {:ok, default_ref} <- default_ref(item),
         true <- has?(item, @collection_keys),
         true <- text?(item["ref"], 1, @max_ref),
         true <- url?(item["url"]),
         true <- text?(item["title"], 1, @max_title),
         true <- text?(item["grant_ref"], 1, @max_ref) do
      {:ok,
       %{
         ref: item["ref"],
         url: item["url"],
         title: item["title"],
         grant_ref: item["grant_ref"],
         target: target,
         items: items,
         environment_ref: environment_ref,
         default_ref: default_ref
       }}
    else
      _ -> :error
    end
  end

  defp collection(_item), do: :error

  # A collection's `items`: `false` when given, the only value the contract has; true when
  # it is not.
  defp items(%{"items" => false}), do: {:ok, false}
  defp items(%{"items" => _other}), do: :error
  defp items(%{}), do: {:ok, true}

  # A collection's `environment_ref` (`$defs/environment_ref`, a ref): `{:ok, ref}`,
  # `{:ok, nil}` when the collection has none, or `:error`.
  defp environment_ref(%{"environment_ref" => ref}),
    do: if(text?(ref, 1, @max_ref), do: {:ok, ref}, else: :error)

  defp environment_ref(%{}), do: {:ok, nil}

  # A collection's `default_ref` (`$defs/write_path`): 1 to 255 code points with no control
  # character, no U+2028 or U+2029, and no format character but U+200C and U+200D;
  # `{:ok, ref}`, `{:ok, nil}` when none is known, or `:error`.
  defp default_ref(%{"default_ref" => ref}),
    do: if(text?(ref, 1, 255) and ref =~ @write_path, do: {:ok, ref}, else: :error)

  defp default_ref(%{}), do: {:ok, nil}

  # The `target` of `item`, a collection or an item (`$defs/target`): `{:ok, target}`,
  # `{:ok, nil}` when `item` has none, or `:error`. A target has `collection`, a ref, and
  # `address` when given, which has `system`, a host name, and `path`, 1 to 200
  # characters with no control character; any other member of either is ignored. The
  # collection need not be the one the target is of: a ticket's changes can go to another
  # collection of the adapter.
  @doc false
  @spec target(map) :: {:ok, target | nil} | :error
  def target(%{"target" => %{} = target}) do
    with true <- text?(target["collection"], 1, @max_ref),
         {:ok, address} <- address(target) do
      {:ok, Map.put(address, :collection, target["collection"])}
    else
      _ -> :error
    end
  end

  def target(%{"target" => _other}), do: :error
  def target(%{}), do: {:ok, nil}

  # A target's `address`: `{:ok, %{system:, path:}}`, both nil when the target has none,
  # or `:error`.
  @doc false
  @spec address(map) :: {:ok, %{system: String.t() | nil, path: String.t() | nil}} | :error
  def address(%{"address" => %{} = address}) do
    with true <- has?(address, @address_keys),
         system when is_binary(system) <- address["system"],
         true <- Regex.match?(@system, system),
         path when is_binary(path) <- address["path"],
         true <- text?(path, 1, @max_ref),
         false <- Regex.match?(@path_control, path) do
      {:ok, %{system: system, path: path}}
    else
      _ -> :error
    end
  end

  def address(%{"address" => _other}), do: :error
  def address(%{}), do: {:ok, %{system: nil, path: nil}}

  # One part of a listing (`$defs/listing`): `{:ok, part}` or `:error`.
  @doc false
  @spec listing_part(term) :: {:ok, map} | :error
  def listing_part(%{} = listing) do
    with true <- has?(listing, @listing_keys),
         true <- text?(listing["id"], 1, @max_ref),
         part when is_integer(part) and part in 1..@max_part <- listing["part"],
         {:ok, started_at} <- time(listing["started_at"]),
         complete when is_boolean(complete) <- listing["complete"] do
      {:ok, %{id: listing["id"], part: part, started_at: started_at, complete: complete}}
    else
      _ -> :error
    end
  end

  def listing_part(_listing), do: :error

  # The body of `POST /v1/sources/disconnect`, decoded (`decode/1`): `{:ok, disconnect}`
  # or `:error`.
  @doc false
  @spec source_disconnect(term) :: {:ok, source_disconnect} | :error
  def source_disconnect(%{} = body) do
    with true <- has?(body, @disconnect_keys),
         :ok <- understood(body, :source_disconnect),
         true <- body["version"] === 1,
         {:ok, time} <- time(body["time"]),
         true <- Apiary.Adapters.Connection.public_id?(body["connection_id"]),
         true <- text?(body["collection_ref"], 1, @max_ref) do
      {:ok,
       %{
         time: time,
         connection_id: body["connection_id"],
         collection_ref: body["collection_ref"]
       }}
    else
      _ -> :error
    end
  end

  def source_disconnect(_body), do: :error

  # The body of `POST /v1/grants` (`grant.schema.json`), decoded (`decode/1`):
  # `version` (1), `time`, `connection_id`, `grant_ref`, a ref, `account`, with `ref`,
  # a ref, and `title`, 1 to 1,024 code points in one line (`line?/1`), and `pass_nonce`,
  # 16 bytes in base64url without padding, decoded strictly. `{:ok, report}` or `:error`.
  @doc false
  @spec grant_report(term) :: {:ok, grant_report} | :error
  def grant_report(%{} = body) do
    with true <- has?(body, @grant_report_keys),
         :ok <- understood(body, :grant_report),
         true <- body["version"] === 1,
         {:ok, time} <- time(body["time"]),
         true <- Apiary.Adapters.Connection.public_id?(body["connection_id"]),
         true <- text?(body["grant_ref"], 1, @max_ref),
         {:ok, account} <- account(body["account"]),
         {:ok, nonce} <- Apiary.Contract.Ed25519.decode(body["pass_nonce"], 16) do
      {:ok,
       %{
         time: time,
         connection_id: body["connection_id"],
         grant_ref: body["grant_ref"],
         account: account,
         pass_nonce: nonce
       }}
    else
      _ -> :error
    end
  end

  def grant_report(_body), do: :error

  # A grant report's `account`: `{:ok, %{ref: ref, title: title}}` or `:error`.
  defp account(%{} = account) do
    with true <- has?(account, @account_keys),
         true <- text?(account["ref"], 1, @max_ref),
         true <- text?(account["title"], 1, @max_title),
         true <- line?(account["title"]) do
      {:ok, %{ref: account["ref"], title: account["title"]}}
    else
      _ -> :error
    end
  end

  defp account(_account), do: :error

  # The body of `POST /v1/grants/end` (`grant-end.schema.json`), decoded (`decode/1`):
  # `version` (1), `time`, `connection_id` and `grant_ref`, a ref.
  # `{:ok, grant_end}` or `:error`.
  @doc false
  @spec grant_end(term) :: {:ok, grant_end} | :error
  def grant_end(%{} = body) do
    with true <- has?(body, @grant_end_keys),
         :ok <- understood(body, :grant_end),
         true <- body["version"] === 1,
         {:ok, time} <- time(body["time"]),
         true <- Apiary.Adapters.Connection.public_id?(body["connection_id"]),
         true <- text?(body["grant_ref"], 1, @max_ref) do
      {:ok, %{time: time, connection_id: body["connection_id"], grant_ref: body["grant_ref"]}}
    else
      _ -> :error
    end
  end

  def grant_end(_body), do: :error

  # The raw body of `POST /v1/adapter/secrets` (`adapter-secrets.schema.json`), decoded as
  # `decode/1` decodes it: `version` (1), `time` and `sealed`, an object without `values`,
  # the secrets in clear, which the schema refuses. Of `sealed`, only `suite`,
  # `server_key`, `enc` and `ct` are returned, the members
  # `Apiary.Secrets.AdapterSealing.open_upload/4` reads. `{:ok, upload}` or `:error`.
  @doc false
  @spec secrets_upload(term) :: {:ok, %{time: DateTime.t(), sealed: map}} | :error
  def secrets_upload(raw) when is_binary(raw) do
    with {:ok, body} <- decode(raw),
         true <- has?(body, @secrets_upload_keys),
         :ok <- understood(body, :secrets_upload),
         true <- body["version"] === 1,
         {:ok, time} <- time(body["time"]),
         %{} = sealed <- body["sealed"],
         false <- Map.has_key?(sealed, "values") do
      {:ok, %{time: time, sealed: Map.take(sealed, @sealed_keys)}}
    else
      _ -> :error
    end
  end

  def secrets_upload(_raw), do: :error

  # Whether `map` has every member of `required`. A member it has besides is ignored.
  defp has?(map, required), do: Enum.all?(required, &Map.has_key?(map, &1))

  # The body's `must_understand`, held to the members the reader `kind` reads.
  defp understood(body, kind) do
    Apiary.Contract.MustUnderstand.check(
      Map.get(body, "must_understand", :absent),
      Map.fetch!(@reads, kind)
    )
  end

  # Whether `value` is a string of `min` to `max` code points, with no U+0000.
  @doc false
  @spec text?(term, non_neg_integer, pos_integer) :: boolean
  def text?(value, min, max) when is_binary(value) do
    byte_size(value) <= 4 * max and String.valid?(value) and
      not String.contains?(value, <<0>>) and length(String.codepoints(value)) in min..max//1
  end

  def text?(_value, _min, _max), do: false

  # Whether the string `value` is one line, as an account's title must be. It has no
  # character that `Apiary.Names.refused?/1` refuses, so no line feed or carriage return.
  defp line?(value) when is_binary(value), do: not Apiary.Names.refused?(value)
end
