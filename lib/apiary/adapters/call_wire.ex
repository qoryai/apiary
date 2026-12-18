defmodule Apiary.Adapters.CallWire do
  # The bodies of Qory Apiary's calls to an adapter, and of the adapter's answers, as the
  # integration contract has them, decoded as `Apiary.Adapters.Wire.decode/1` decodes
  # them: `call?/2` holds a call's body to its schema before it is sent, and `answer/3`
  # reads an answer, `version` 1 and `revision` 1, to its schema. A call's body has only
  # the members its schema defines. An answer's member that its schema does not define is
  # ignored, at any depth, and an answer whose `must_understand` lists a member that the
  # reader does not read is refused (`Apiary.Contract.MustUnderstand`): the answer's
  # `answer_reads/1`; and in a run credential, the credential's and each apply item's,
  # `credential_reads/0` and `item_reads/0`.
  #
  #   * `run-credential` (`run-credential.schema.json`): `resources`, refs, each once,
  #     `access` (`read` or `write`) and `purpose`: for `harness`, 1 to 64 resources,
  #     `grant_ref` and the access `read`; for `work`, the refs of collections, 1 to 250
  #     for the access `read` and exactly one for `write`, and `connection_id`, the
  #     connection of those collections, with no `grant_ref`.
  #     Its answer is `credential`, the Forager contract's credential document as the
  #     integration contract narrows it (`run-credential-answer.schema.json`): `version` 1,
  #     `token`, 1 to 16,384 bytes with no NUL, carriage return or line feed and no space
  #     or tab at its start or its end, `expires_at` when given, later than `now`, and
  #     `apply`, 1 or more items, each with `hosts` (exact names, none `*.`), `scheme`
  #     (`bearer`, `basic` or `header`), and `username`, `header`, `methods` (1 to 7 of
  #     `GET`, `HEAD`, `POST`, `PUT`, `PATCH`, `DELETE` and `OPTIONS`, none twice) and
  #     `paths` when given, no `token`, `push_refs` or `push_ref`; and no `placeholders`.
  #     `{:ok, credential}`, the document as decoded, with any member the reader ignores:
  #     `Apiary.Adapters.RunCredential` keeps only the members read.
  #   * `resolve` (`resolve.schema.json`): `addresses`, 1 to 64, each once, 1 to 2,048
  #     printable ASCII characters. Its answer is `results`, one for each address, in the
  #     call's order: `address`, then `grant_ref` and `resource_ref`, with `public`, true,
  #     and `public_ref` when given; or `resource_ref`, `public`, true, and `public_ref`,
  #     with no `grant_ref`; or `covered`, false, and no ref. The first two forms may
  #     have `path`, the resource's path as the adapter writes it, in the grammar of
  #     `definitions.schema.json` `$defs/address_path`. `{:ok, [%{address:, grant_ref:,
  #     resource_ref:} | %{address:, grant_ref:, resource_ref:, public: true, public_ref:}
  #     | %{address:, resource_ref:, public: true, public_ref:}
  #     | %{address:, covered: false}]}`, each with `path:` where the result has one.
  #   * `read` (`read.schema.json`): `grant_ref`, `resource_ref`, `path`, a relative path
  #     of 1 to 1,024 characters with no NUL, no empty part and no part `.` or `..`, and
  #     `at`, a version ref. Its answer is `resolved_at`, a version ref, and `content`, UTF-8
  #     of at most 262,144 bytes with no NUL, or `found`, false, and no `content`.
  #     `{:ok, %{resolved_at:, content: content | nil, found: boolean}}`.
  #   * `read-public` (`read-public.schema.json`): the members of `read` but `grant_ref`,
  #     with a public result's `public_ref` as `resource_ref`. Its answer is the answer to
  #     `read`.
  #
  # A ref is 1 to 200 characters with no NUL; a version ref 1 to 255 of `A-Z`, `a-z`,
  # `0-9`, `.`, `_`, `/` and `-`.
  #
  # The module reference leaves out this module of the `factory` feature.
  @moduledoc false

  @revision 1
  @max_token 16_384
  @max_content 262_144
  @token ~r/\A[^\x00\r\n \t](?:[^\x00\r\n]*[^\x00\r\n \t])?\z/
  @host ~r/\A(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)*[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\z/
  @username ~r/\A[^:\s]+\z/u
  @header ~r/\A[A-Za-z0-9-]+\z/
  @methods ~w(GET HEAD POST PUT PATCH DELETE OPTIONS)
  @apply_path ~r/\A\/(?:\{\}|[^*?#\s\{\}\/]*)(?:\/(?:\{\}|[^*?#\s\{\}\/]*))*\*?\z/u
  @rfc3339 ~r/\A\d{4}-\d{2}-\d{2}[Tt]\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:[Zz]|[+-]\d{2}:\d{2})\z/
  @connection_id ~r/\Aac_[0-9a-hjkmnp-tv-z]{16}\z/
  @address ~r/\A[!-~]{1,2048}\z/
  @version_ref ~r/\A[A-Za-z0-9._\/-]{1,255}\z/
  @address_path ~r/\A[^\x{0}-\x{1F}\x{7F}{}]+\z/u
  @part "(?:[^/\\x00.][^/\\x00]*|\\.[^/\\x00.][^/\\x00]*|\\.\\.[^/\\x00]+)"
  @document_path Regex.compile!("\\A#{@part}(?:/#{@part})*\\z", "u")

  @doc false
  # call?/2 is whether `body`, a call's body as decoded, with `version` and `time`, is
  # what the schema of the call `path` allows.
  @spec call?(String.t(), map) :: boolean
  def call?(path, %{"version" => 1, "time" => time} = body) do
    time?(time) and call_members?(path, Map.drop(body, ["version", "time"]))
  end

  def call?(_path, _body), do: false

  # A harness credential is read only, under the grant `grant_ref`; a work credential
  # lists the collections it covers and the connection of those collections.
  defp call_members?("run-credential", %{"purpose" => "harness"} = body) do
    keys?(body, ~w(access grant_ref purpose resources)) and ref?(body["grant_ref"]) and
      run_credential?(body, 64) and body["access"] == "read"
  end

  defp call_members?("run-credential", %{"purpose" => "work"} = body) do
    keys?(body, ~w(access connection_id purpose resources)) and
      connection_id?(body["connection_id"]) and
      run_credential?(body, if(body["access"] == "write", do: 1, else: 250))
  end

  defp call_members?("resolve", body) do
    keys?(body, ~w(addresses)) and addresses?(body["addresses"])
  end

  defp call_members?("read", body) do
    keys?(body, ~w(at grant_ref path resource_ref)) and ref?(body["grant_ref"]) and
      ref?(body["resource_ref"]) and document_path?(body["path"]) and
      version_ref?(body["at"])
  end

  defp call_members?("read-public", body) do
    keys?(body, ~w(at path resource_ref)) and ref?(body["resource_ref"]) and
      document_path?(body["path"]) and version_ref?(body["at"])
  end

  defp call_members?(_path, _body), do: false

  defp run_credential?(body, max),
    do: refs?(body["resources"], max) and body["access"] in ["read", "write"]

  defp connection_id?(value), do: is_binary(value) and Regex.match?(@connection_id, value)

  defp time?(value), do: match?({:ok, _time}, Apiary.Adapters.Wire.time(value))

  # The members of a result of the answer to `resolve`.
  @result_keys ~w(address covered grant_ref path public public_ref resource_ref)

  # The members of an apply item and of a credential that `answer/4` reads, as their
  # `must_understand` lists name them.
  @item_reads [["hosts"], ["hosts", :index], ["scheme"], ["username"], ["header"]] ++
                [["methods"], ["methods", :index], ["paths"], ["paths", :index]]
  @credential_reads [["version"], ["token"], ["expires_at"], ["apply"], ["apply", :index]] ++
                      Enum.map(@item_reads, &["apply", :index | &1])
  # An apply item's members that the reader refuses: no item has its own token, and the
  # claim, not the adapter, sets the refs a push may write.
  @item_refused ~w(token push_refs push_ref)

  # Each answer's members that `answer/4` reads below `version` and `revision`, and the
  # pointers of its `must_understand` that it accepts: every pointer its schema allows.
  @answers %{
    "resolve" =>
      {~w(results),
       [["results"], ["results", :index]] ++ Enum.map(@result_keys, &["results", :index, &1])},
    "run-credential" =>
      {~w(credential),
       [["credential"], ["credential", "apply"], ["credential", "apply", :index]] ++
         Enum.map(
           [["hosts"], ["hosts", :index], ["methods"], ["methods", :index]],
           &["credential", "apply", :index | &1]
         ) ++ [["credential", "token"]]},
    "read" => {~w(content found resolved_at), [["content"], ["found"], ["resolved_at"]]},
    "read-public" => {~w(content found resolved_at), [["content"], ["found"], ["resolved_at"]]}
  }

  @doc false
  # answer_reads/1 is the members of the answer to the call `path` that `answer/4` reads,
  # as its `must_understand` names them.
  @spec answer_reads(String.t()) :: [Apiary.Contract.MustUnderstand.pointer()]
  def answer_reads(path) do
    {_members, reads} = Map.fetch!(@answers, path)
    reads ++ [["revision"], ["version"]]
  end

  @doc false
  # credential_reads/0 is the members of a run credential that `answer/4` reads, as the
  # credential's `must_understand` names them.
  @spec credential_reads() :: [Apiary.Contract.MustUnderstand.pointer()]
  def credential_reads, do: @credential_reads

  @doc false
  # item_reads/0 is the members of a run credential's apply item that `answer/4` reads, as
  # the item's `must_understand` names them.
  @spec item_reads() :: [Apiary.Contract.MustUnderstand.pointer()]
  def item_reads, do: @item_reads

  @doc false
  # answer/3 reads `body`, the answer as decoded, to the call `path` whose body was
  # `call`, the call's members as decoded, at `now`. `{:ok, value}` or `:error`.
  @spec answer(String.t(), map, map, DateTime.t()) :: {:ok, term} | :error
  def answer(path, body, call, now \\ DateTime.utc_now())

  def answer(path, %{"version" => 1, "revision" => @revision} = body, call, now)
      when is_map_key(@answers, path) do
    {members, _reads} = Map.fetch!(@answers, path)

    if understood?(body, answer_reads(path)),
      do: read(path, Map.take(body, members), call, now),
      else: :error
  end

  def answer(_path, _body, _call, _now), do: :error

  defp read("run-credential", %{"credential" => credential}, _call, now) do
    if credential?(credential, now),
      do: {:ok, credential},
      else: :error
  end

  defp read("resolve", %{"results" => results}, %{"addresses" => addresses}, _now)
       when is_list(results) and length(results) == length(addresses) do
    case results(results, addresses) do
      read when is_list(read) -> {:ok, read}
      _other -> :error
    end
  end

  defp read(path, body, _call, _now) when path in ["read", "read-public"] do
    with true <- version_ref?(body["resolved_at"]),
         {:ok, content, found} <- document(body) do
      {:ok, %{resolved_at: body["resolved_at"], content: content, found: found}}
    else
      _other -> :error
    end
  end

  defp read(_path, _body, _call, _now), do: :error

  # The credential document: Forager's `credential.schema.json`, as the integration
  # contract narrows it, with no `placeholders`.
  defp credential?(%{} = credential, now) do
    not Map.has_key?(credential, "placeholders") and
      understood?(credential, @credential_reads) and
      credential["version"] === 1 and token?(credential["token"]) and
      expires_at?(Map.get(credential, "expires_at", :none), now) and
      apply?(credential["apply"])
  end

  defp credential?(_credential, _now), do: false

  defp token?(token) when is_binary(token),
    do: byte_size(token) <= @max_token and Regex.match?(@token, token)

  defp token?(_token), do: false

  defp expires_at?(:none, _now), do: true

  defp expires_at?(value, now) when is_binary(value) do
    with true <- Regex.match?(@rfc3339, value),
         {:ok, time, _offset} <- DateTime.from_iso8601(String.upcase(value)) do
      DateTime.compare(time, now) == :gt
    else
      _other -> false
    end
  end

  defp expires_at?(_value, _now), do: false

  defp apply?([_ | _] = items), do: Enum.all?(items, &apply_item?/1)
  defp apply?(_items), do: false

  defp apply_item?(%{"hosts" => hosts, "scheme" => scheme} = item) do
    not Enum.any?(@item_refused, &Map.has_key?(item, &1)) and
      understood?(item, @item_reads) and
      unique?(hosts, &(is_binary(&1) and Regex.match?(@host, &1))) and
      scheme in ["bearer", "basic", "header"] and
      optional?(item, "username", &Regex.match?(@username, &1)) and
      optional?(item, "header", &Regex.match?(@header, &1)) and
      (not Map.has_key?(item, "methods") or unique?(item["methods"], &(&1 in @methods))) and
      (not Map.has_key?(item, "paths") or
         unique?(item["paths"], &(is_binary(&1) and Regex.match?(@apply_path, &1))))
  end

  defp apply_item?(_item), do: false

  # A string member that is absent, or matches.
  defp optional?(item, key, match?) do
    case Map.fetch(item, key) do
      :error -> true
      {:ok, value} when is_binary(value) -> match?.(value)
      {:ok, _value} -> false
    end
  end

  # One result for each address, in the call's order. A member a result's schema does not
  # define is dropped before the result is read.
  defp results(results, addresses) do
    results
    |> Enum.map(fn
      %{} = result -> Map.take(result, @result_keys)
      other -> other
    end)
    |> Enum.zip(addresses)
    |> Enum.reduce_while([], fn
      {%{"address" => address, "covered" => false} = result, address}, read ->
        if map_size(result) == 2,
          do: {:cont, [%{address: address, covered: false} | read]},
          else: {:halt, :error}

      {%{"address" => address, "grant_ref" => grant, "resource_ref" => resource} = result,
       address},
      read ->
        covered = %{address: address, grant_ref: grant, resource_ref: resource}
        {covered, result} = with_path(covered, result)

        cond do
          covered == :error or not (ref?(grant) and ref?(resource)) ->
            {:halt, :error}

          map_size(result) == 3 ->
            {:cont, [covered | read]}

          map_size(result) == 5 and public?(result) ->
            public = %{public: true, public_ref: result["public_ref"]}
            {:cont, [Map.merge(covered, public) | read]}

          true ->
            {:halt, :error}
        end

      {%{"address" => address, "resource_ref" => resource} = result, address}, read ->
        public = %{address: address, resource_ref: resource}
        {public, result} = with_path(public, result)

        if public != :error and map_size(result) == 4 and ref?(resource) and public?(result),
          do:
            {:cont, [Map.merge(public, %{public: true, public_ref: result["public_ref"]}) | read]},
          else: {:halt, :error}

      _other, _read ->
        {:halt, :error}
    end)
    |> case do
      :error -> :error
      read -> Enum.reverse(read)
    end
  end

  # A result's `path`, when it has one: the resource's path in the target grammar
  # (`definitions.schema.json` `$defs/address_path`), 1 to 200 characters with no control
  # character and no `{` or `}`. `{covered, result}` with `path` moved from `result` to
  # `covered`; `{:error, result}` for a `path` of another form.
  defp with_path(covered, %{"path" => path} = result) do
    if address_path?(path),
      do: {Map.put(covered, :path, path), Map.delete(result, "path")},
      else: {:error, result}
  end

  defp with_path(covered, result), do: {covered, result}

  defp address_path?(path) when is_binary(path) do
    String.valid?(path) and (path |> String.to_charlist() |> length()) in 1..200 and
      Regex.match?(@address_path, path)
  end

  defp address_path?(_path), do: false

  # A public result: `public`, true, and `public_ref`, a ref.
  defp public?(result), do: result["public"] === true and ref?(result["public_ref"])

  # A read answer's document: `content`, or `found`, false; not both, not neither.
  defp document(body) do
    case Map.drop(body, ["resolved_at"]) do
      %{"content" => content} = rest when map_size(rest) == 1 and is_binary(content) ->
        if byte_size(content) <= @max_content and not String.contains?(content, <<0>>),
          do: {:ok, content, true},
          else: :error

      %{"found" => false} = rest when map_size(rest) == 1 ->
        {:ok, nil, false}

      _other ->
        :error
    end
  end

  # `body` has exactly `keys`, sorted.
  defp keys?(body, keys), do: Enum.sort(Map.keys(body)) == keys

  # Whether each pointer of the `must_understand` of `object`, if it has one, is among
  # `reads`.
  defp understood?(object, reads),
    do:
      Apiary.Contract.MustUnderstand.check(Map.get(object, "must_understand", :absent), reads) ==
        :ok

  @doc false
  # A ref: 1 to 200 characters, none a NUL.
  @spec ref?(term) :: boolean
  def ref?(value) when is_binary(value) do
    String.valid?(value) and (value |> String.to_charlist() |> length()) in 1..200 and
      not String.contains?(value, <<0>>)
  end

  def ref?(_value), do: false

  defp refs?(refs, max), do: count?(refs, 1..max) and unique?(refs, &ref?/1)

  @doc false
  # An address to resolve: 1 to 2,048 printable ASCII characters.
  @spec address?(term) :: boolean
  def address?(value), do: is_binary(value) and Regex.match?(@address, value)

  defp addresses?(addresses), do: count?(addresses, 1..64) and unique?(addresses, &address?/1)

  @doc false
  # A document's path in a resource: relative, 1 to 1,024 characters, no NUL, no empty
  # part, and no part `.` or `..`.
  @spec document_path?(term) :: boolean
  def document_path?(value) when is_binary(value) do
    String.valid?(value) and (value |> String.to_charlist() |> length()) in 1..1024 and
      Regex.match?(@document_path, value)
  end

  def document_path?(_value), do: false

  @doc false
  # A version ref: 1 to 255 of `A-Z`, `a-z`, `0-9`, `.`, `_`, `/` and `-`.
  @spec version_ref?(term) :: boolean
  def version_ref?(value), do: is_binary(value) and Regex.match?(@version_ref, value)

  defp count?(list, range), do: is_list(list) and length(list) in range

  # A non-empty list, each item once, each as `item?` allows.
  defp unique?([_ | _] = list, item?),
    do: Enum.all?(list, item?) and length(Enum.uniq(list)) == length(list)

  defp unique?(_list, _item?), do: false
end
