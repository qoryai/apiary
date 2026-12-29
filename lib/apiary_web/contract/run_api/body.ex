defmodule ApiaryWeb.Contract.RunApi.Body do
  @moduledoc false

  # The bodies of the run API's four POSTs, read from the raw bytes the request was signed
  # over, each held to its size before it is decoded.
  #
  # - `push/1`: `{"type", "name"?, "note"?, "decision"?, "files": [{"filename",
  #   "content_type", "content_base64"}], "withdraw"?}`, at most `max_bytes(:push)` bytes.
  #   `decision` is text, the id of a person's note that the caller checks. The file
  #   contents stay base64 here; `decode_files/1` decodes them once the type's limits have
  #   been checked against their decoded sizes (`decoded_size/1`). With `withdraw` true,
  #   `files` may be absent, null or empty, which reads as no files; files sent with it are
  #   read as without it, and the caller refuses them.
  # - `verdict/1`: `{"verdict", "points"?, "track"?, "stage"?}`, at most
  #   `max_bytes(:verdict)` bytes. `verdict` is a kind of the verdict format: a lower-case
  #   letter, then lower-case letters, digits and `-`, up to 64 characters, so a kind that a
  #   later format adds passes. The points, the track and the stage pass as they are:
  #   the schema of the type `verdict` checks them
  #   (`priv/schemas/artifacts/verdict.schema.json`), and `Apiary.Artifacts.push/5` checks
  #   who may send a stage.
  # - `pushed_commits/3`: `{"repositories": [{"system", "path", "collection",
  #   "write_path", "commit"}]}`, at most `max_bytes(:pushed_commits)` bytes, else
  #   `{:error, :too_large}`, and at most `max_repositories/0` repositories, else
  #   `{:error, :invalid_request, "repositories"}`. `commit` has the form that the
  #   workspace's domain gives a result (`Apiary.Lingo.Domain.result_ref?/2`). For the run
  #   of a member (`member?`), an entry may have `commits`, 1 to `@max_push_commits` objects
  #   `{"commit", "subject", "time"}`, the last one the entry's `commit`: `subject` is one
  #   line of 0 to 200 characters, and `time` is in UTC with whole seconds.
  # - `next_session/1`: `{"session", "state", "reason", "draft_version"?, "base"?,
  #   "base_version"?, "change_requests"?}`, at most `max_bytes(:next_session)` bytes, as
  #   the run contract's
  #   `next-session-request.schema.json` has it: `session` an integer from 0, where 0 is the
  #   request before the first session, whose `state` and `reason` are null; else `state`
  #   `succeeded`, `failed` or `cancelled`, and `reason` null or a code of a lower-case
  #   letter, then lower-case letters, digits and `_`, up to 64 characters; a `cancelled`
  #   session has a reason, `timeout` and `interrupted` are for a `cancelled` session only,
  #   and `gateway_lost` for a `failed` one only, else `{:error, :invalid_request,
  #   "reason"}`. `draft_version` and `base_version`, when present, are 1 to 256 characters
  #   with no line feed, and `base` is `current`, `merged` or `conflicted`; absent, each
  #   reads as nil, and null is refused. `change_requests`, absent read as `[]`, is 1 to 16
  #   entries `{"name", "draft_version"?, "base"?, "base_version"?}`, one for each folder
  #   of a change request other than the working folder, with the forms of the request's
  #   members of the same names, and no two with one `name`, else `{:error,
  #   :invalid_request, "change_requests[1].name"}` for the second. A member the schema
  #   does not define is ignored, at any depth. A `must_understand` that lists a member the
  #   schema does not define, or breaks the schema's bounds
  #   (`Apiary.Contract.MustUnderstand`), is `{:error, :invalid_request, "must_understand"}`.
  #
  # In the other three bodies, a member the body does not define is
  # `{:error, :invalid_request, member}`. In every body, a member of the wrong form or a
  # body that is not a JSON object is `{:error, :invalid_request, member}`, where `member`
  # is the path of the first member that failed, such as `files[0].filename`. A body over
  # its size is `{:error, :too_large}`.

  alias Apiary.Contract.MustUnderstand
  alias ApiaryWeb.Contract.RunApi.Boundary

  # A push of base64 JSON: at most 32 MiB encoded, about 24 MiB of files decoded. A larger
  # version cannot be pushed through this API, whatever the type's size limit.
  @push_max_bytes 32 * 1024 * 1024
  @verdict_max_bytes 64 * 1024
  @pushed_commits_max_bytes 64 * 1024
  @max_repositories 64
  @max_push_commits 20
  @max_subject 200
  @utc_second ~r/\A\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ\z/
  # The gateway's limit of the next-session request's body.
  @next_session_max_bytes 4 * 1024
  @session_states ["succeeded", "failed", "cancelled"]
  @reason ~r/\A[a-z][a-z0-9_]{0,63}\z/
  @bases ["current", "merged", "conflicted"]
  @max_version 256
  @max_change_requests 16
  # The name of a folder of a change request, as qory gives it.
  @folder_name ~r/\A[a-z0-9][a-z0-9-]{0,63}\z/
  # The members of a next-session request that its reader reads: every member the
  # request's schema defines.
  @next_session_reads [
    ["base"],
    ["base_version"],
    ["change_requests"],
    ["change_requests", :index],
    ["change_requests", :index, "base"],
    ["change_requests", :index, "base_version"],
    ["change_requests", :index, "draft_version"],
    ["change_requests", :index, "name"],
    ["draft_version"],
    ["reason"],
    ["session"],
    ["state"]
  ]

  # A media type: `type/subtype`, without parameters.
  @content_type ~r/\A[A-Za-z0-9][A-Za-z0-9!#$&^_.+-]{0,126}\/[A-Za-z0-9][A-Za-z0-9!#$&^_.+-]{0,126}\z/
  @max_note 4000
  @max_files 100

  # A kind of the verdict format, as `verdict.schema.json` has it.
  @verdict_kind ~r/\A[a-z][a-z0-9-]{0,63}\z/

  @spec max_bytes(:push | :verdict | :pushed_commits | :next_session) :: pos_integer
  def max_bytes(:push), do: @push_max_bytes
  def max_bytes(:verdict), do: @verdict_max_bytes
  def max_bytes(:pushed_commits), do: @pushed_commits_max_bytes
  def max_bytes(:next_session), do: @next_session_max_bytes

  @doc "The most repositories one report of pushed commits has."
  @spec max_repositories() :: pos_integer
  def max_repositories, do: @max_repositories

  @spec push(binary) ::
          {:ok,
           %{
             type: String.t(),
             name: String.t(),
             note: String.t() | nil,
             decision: String.t() | nil,
             files: [map],
             withdraw: boolean
           }}
          | {:error, :too_large}
          | {:error, :invalid_request, String.t()}
  def push(raw_body) when byte_size(raw_body) > @push_max_bytes, do: {:error, :too_large}

  def push(raw_body) do
    with {:ok, body} <- object(raw_body),
         :ok <- members(body, ~w(type name note decision files withdraw)),
         {:ok, type} <- required(body, "type", &name?/1),
         {:ok, name} <- optional(body, "name", &name?/1, "main"),
         {:ok, note} <- optional(body, "note", &note?/1, nil),
         {:ok, decision} <- optional(body, "decision", &is_binary/1, nil),
         {:ok, withdraw} <- optional(body, "withdraw", &is_boolean/1, false),
         {:ok, files} <- push_files(body["files"], withdraw) do
      {:ok,
       %{
         type: type,
         name: name,
         note: note,
         decision: decision,
         files: files,
         withdraw: withdraw
       }}
    end
  end

  # A withdrawal's files: none, as `files` absent, null or empty.
  defp push_files(files, true) when files in [nil, []], do: {:ok, []}
  defp push_files(files, _withdraw), do: files(files)

  @spec verdict(binary) ::
          {:ok, %{verdict: String.t(), points: term, track: term, stage: term}}
          | {:error, :too_large}
          | {:error, :invalid_request, String.t()}
  def verdict(raw_body) when byte_size(raw_body) > @verdict_max_bytes, do: {:error, :too_large}

  def verdict(raw_body) do
    with {:ok, body} <- object(raw_body),
         :ok <- members(body, ~w(verdict points track stage)),
         {:ok, verdict} <- required(body, "verdict", &(is_binary(&1) and &1 =~ @verdict_kind)) do
      {:ok,
       %{
         verdict: verdict,
         points: Map.get(body, "points"),
         track: Map.get(body, "track"),
         stage: Map.get(body, "stage")
       }}
    end
  end

  @spec pushed_commits(binary, %Apiary.Organisations.Workspace{}, boolean) ::
          {:ok,
           [
             %{
               system: String.t(),
               path: String.t(),
               commit: String.t(),
               commits: [%{String.t() => String.t()}] | nil
             }
           ]}
          | {:error, :too_large}
          | {:error, :invalid_request, String.t()}
  def pushed_commits(raw_body, _workspace, _member?)
      when byte_size(raw_body) > @pushed_commits_max_bytes,
      do: {:error, :too_large}

  def pushed_commits(raw_body, workspace, member?) do
    with {:ok, body} <- object(raw_body),
         :ok <- members(body, ~w(repositories)) do
      repositories(body["repositories"], {workspace, member?})
    end
  end

  @spec next_session(binary) ::
          {:ok,
           %{
             session: non_neg_integer,
             state: String.t() | nil,
             reason: String.t() | nil,
             draft_version: String.t() | nil,
             base: String.t() | nil,
             base_version: String.t() | nil,
             change_requests: [
               %{
                 name: String.t(),
                 draft_version: String.t() | nil,
                 base: String.t() | nil,
                 base_version: String.t() | nil
               }
             ]
           }}
          | {:error, :too_large}
          | {:error, :invalid_request, String.t()}
  def next_session(raw_body) when byte_size(raw_body) > @next_session_max_bytes,
    do: {:error, :too_large}

  def next_session(raw_body) do
    with {:ok, body} <- object(raw_body),
         :ok <- understood(body, @next_session_reads),
         {:ok, session} <- required(body, "session", &(is_integer(&1) and &1 >= 0)),
         {:ok, state} <- required(body, "state", &state?(session, &1)),
         {:ok, reason} <- required(body, "reason", &reason?(session, &1)),
         :ok <- reason_of(state, reason),
         {:ok, draft_version} <- unless_absent(body, "draft_version", &version?/1),
         {:ok, base} <- unless_absent(body, "base", &(&1 in @bases)),
         {:ok, base_version} <- unless_absent(body, "base_version", &version?/1),
         {:ok, change_requests} <- change_requests(Map.get(body, "change_requests", :absent)) do
      {:ok,
       %{
         session: session,
         state: state,
         reason: reason,
         draft_version: draft_version,
         base: base,
         base_version: base_version,
         change_requests: change_requests
       }}
    end
  end

  defp change_requests(:absent), do: {:ok, []}

  defp change_requests([_ | _] = entries) when length(entries) <= @max_change_requests do
    entries
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, []}, fn {entry, index}, {:ok, read} ->
      case change_request(entry, index) do
        {:ok, %{name: name} = entry} ->
          if Enum.any?(read, &(&1.name == name)),
            do: {:halt, invalid("change_requests[#{index}].name")},
            else: {:cont, {:ok, [entry | read]}}

        error ->
          {:halt, error}
      end
    end)
    |> case do
      {:ok, read} -> {:ok, Enum.reverse(read)}
      error -> error
    end
  end

  defp change_requests(_entries), do: invalid("change_requests")

  defp change_request(%{} = entry, index) do
    member = &"change_requests[#{index}].#{&1}"

    with {:ok, name} <- prefixed(required(entry, "name", &folder_name?/1), member),
         {:ok, draft_version} <-
           prefixed(unless_absent(entry, "draft_version", &version?/1), member),
         {:ok, base} <- prefixed(unless_absent(entry, "base", &(&1 in @bases)), member),
         {:ok, base_version} <-
           prefixed(unless_absent(entry, "base_version", &version?/1), member) do
      {:ok, %{name: name, draft_version: draft_version, base: base, base_version: base_version}}
    end
  end

  defp change_request(_entry, index), do: invalid("change_requests[#{index}]")

  defp folder_name?(name), do: is_binary(name) and Regex.match?(@folder_name, name)

  @doc false
  # The members of a next-session request that `next_session/1` reads, as
  # `Apiary.Contract.MustUnderstand.check/2` takes them.
  @spec next_session_reads() :: [MustUnderstand.pointer()]
  def next_session_reads, do: @next_session_reads

  defp understood(body, reads) do
    case MustUnderstand.check(Map.get(body, "must_understand", :absent), reads) do
      :ok -> :ok
      :error -> invalid("must_understand")
    end
  end

  # The members of a run's end that `run_end/1` reads, as a `must_understand` names them.
  @run_end_reads [
    ["state"],
    ["reason"],
    ["exit_code"],
    ["outputs"],
    ["outputs", :index],
    ["fault"],
    ["fault", "module"],
    ["fault", "from"]
  ]
  @run_end_states ["succeeded", "failed", "cancelled"]
  @output_name ~r/\A[a-z][a-z0-9]*(-[a-z0-9]+)*\z/
  @max_exit_code 2_147_483_647

  # run_end/1 is the end of a run that a member has, `{:ok, outcome}` with the members of
  # the run contract's outcome that the body has (`outcome.schema.json`), without a reason
  # that Forager keeps for itself (`Apiary.Runs.Outcome.reserved_reasons/0`), as such a
  # reason is dropped from any outcome; or `{:ok, :kept}` for the empty body, the end
  # that Qory Apiary keeps from the run's last next-session request.
  @doc false
  @spec run_end(binary) ::
          {:ok, %{String.t() => term} | :kept} | {:error, :invalid_request, String.t()}
  def run_end(raw_body) do
    with {:ok, body} <- object(raw_body) do
      if body == %{}, do: {:ok, :kept}, else: outcome(body)
    end
  end

  defp outcome(body) do
    with :ok <- understood(body, @run_end_reads),
         {:ok, _state} <- required(body, "state", &(&1 in @run_end_states)),
         {:ok, reason} <-
           unless_absent(body, "reason", &(is_binary(&1) and Regex.match?(@reason, &1))),
         {:ok, _code} <-
           unless_absent(body, "exit_code", &(is_integer(&1) and &1 in -1..@max_exit_code)),
         {:ok, _names} <- unless_absent(body, "outputs", &outputs?(&1, reason)),
         {:ok, _fault} <- unless_absent(body, "fault", &fault?/1) do
      body = Map.take(body, ~w(state reason exit_code outputs fault))
      reserved? = reason in Apiary.Runs.Outcome.reserved_reasons()
      {:ok, if(reserved?, do: Map.delete(body, "reason"), else: body)}
    end
  end

  # The names of 1 to 32 outputs, each once, which only the reason `outputs_invalid` has.
  defp outputs?(names, "outputs_invalid") when is_list(names) do
    length(names) in 1..32 and Enum.uniq(names) == names and
      Enum.all?(
        names,
        &(is_binary(&1) and byte_size(&1) <= 64 and Regex.match?(@output_name, &1))
      )
  end

  defp outputs?(_names, _reason), do: false

  defp fault?(%{"module" => module, "from" => from})
       when is_binary(module) and from in ["qory", "workspace"],
       do: String.valid?(module) and code_points(module) in 1..64

  defp fault?(_fault), do: false

  # Session 0, before the first session, has state and reason null, and only it has.
  defp state?(0, state), do: is_nil(state)
  defp state?(_session, state), do: state in @session_states

  defp reason?(0, reason), do: is_nil(reason)
  defp reason?(_session, nil), do: true
  defp reason?(_session, reason), do: is_binary(reason) and Regex.match?(@reason, reason)

  # A version of the change request or of its base: 1 to 256 characters, no line feed.
  defp version?(version) do
    is_binary(version) and String.valid?(version) and
      code_points(version) in 1..@max_version and not String.contains?(version, "\n")
  end

  # A member that may be absent, which reads as nil; present, null included, it is checked.
  defp unless_absent(body, member, valid?) do
    case Map.fetch(body, member) do
      {:ok, value} -> if valid?.(value), do: {:ok, value}, else: invalid(member)
      :error -> {:ok, nil}
    end
  end

  defp reason_of("cancelled", nil), do: invalid("reason")

  defp reason_of(state, reason)
       when reason in ["timeout", "interrupted"] and state != "cancelled",
       do: invalid("reason")

  defp reason_of(state, "gateway_lost") when state != "failed", do: invalid("reason")
  defp reason_of(_state, _reason), do: :ok

  defp repositories([_ | _] = repositories, reads)
       when length(repositories) <= @max_repositories do
    repositories
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, []}, fn {repository, index}, {:ok, read} ->
      case repository(repository, index, reads) do
        {:ok, repository} -> {:cont, {:ok, [repository | read]}}
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, read} -> {:ok, Enum.reverse(read)}
      error -> error
    end
  end

  defp repositories(_repositories, _reads), do: invalid("repositories")

  defp repository(%{} = repository, index, {workspace, member?}) do
    member = &"repositories[#{index}].#{&1}"
    names = ~w(system path collection write_path commit)

    with :ok <-
           prefixed(
             members(repository, if(member?, do: ["commits" | names], else: names)),
             member
           ),
         {:ok, system} <- prefixed(required(repository, "system", &label?/1), member),
         {:ok, path} <- prefixed(required(repository, "path", &label?/1), member),
         {:ok, collection} <- prefixed(required(repository, "collection", &label?/1), member),
         {:ok, write_path} <- prefixed(required(repository, "write_path", &label?/1), member),
         {:ok, commit} <-
           prefixed(required(repository, "commit", &result_ref?(&1, workspace)), member),
         {:ok, commits} <-
           prefixed(
             push_commits(Map.get(repository, "commits", :absent), commit, workspace),
             member
           ) do
      {:ok,
       %{
         system: system,
         path: path,
         collection: collection,
         write_path: write_path,
         commit: commit,
         commits: commits
       }}
    end
  end

  defp repository(_repository, index, _reads), do: invalid("repositories[#{index}]")

  # The commits of a member's push, whose last is `commit`, the entry's.
  defp push_commits(:absent, _commit, _workspace), do: {:ok, nil}

  defp push_commits([_ | _] = commits, commit, workspace)
       when length(commits) <= @max_push_commits do
    commits
    |> Enum.with_index()
    |> Enum.find_value(fn {entry, index} ->
      with {:ok, _entry} <- push_commit(entry, index, workspace), do: nil
    end)
    |> case do
      nil ->
        if List.last(commits)["commit"] == commit,
          do: {:ok, commits},
          else: invalid("commits[#{length(commits) - 1}].commit")

      error ->
        error
    end
  end

  defp push_commits(_commits, _commit, _workspace), do: invalid("commits")

  defp push_commit(%{} = entry, index, workspace) do
    member = &"commits[#{index}].#{&1}"

    with :ok <- prefixed(members(entry, ~w(commit subject time)), member),
         {:ok, _commit} <-
           prefixed(required(entry, "commit", &result_ref?(&1, workspace)), member),
         {:ok, _subject} <- prefixed(required(entry, "subject", &subject?/1), member),
         {:ok, _time} <- prefixed(required(entry, "time", &utc_second?/1), member),
         do: {:ok, entry}
  end

  defp push_commit(_entry, index, _workspace), do: invalid("commits[#{index}]")

  # One line, without the null character, which the database takes in no text.
  defp subject?(subject) do
    is_binary(subject) and String.valid?(subject) and code_points(subject) <= @max_subject and
      not String.contains?(subject, ["\n", "\r", "\0"])
  end

  defp utc_second?(time) do
    is_binary(time) and Regex.match?(@utc_second, time) and
      match?({:ok, _at, 0}, DateTime.from_iso8601(time))
  end

  # A label's limits, which the table holds too, then the form of the workspace's domain.
  defp result_ref?(value, workspace),
    do: label?(value) and Apiary.Lingo.Domain.result_ref?(workspace, value)

  defp label?(value), do: Apiary.Runs.Target.label(value) != nil

  # decoded_size/1 is the size in bytes of a file's content once decoded, read from the
  # length of its base64 alone.
  @spec decoded_size(map) :: non_neg_integer
  def decoded_size(%{content_base64: encoded}) do
    padding =
      cond do
        String.ends_with?(encoded, "==") -> 2
        String.ends_with?(encoded, "=") -> 1
        true -> 0
      end

    max(div(byte_size(encoded), 4) * 3 - padding, 0)
  end

  # decode_files/1 is the files with their contents decoded, as `Apiary.Artifacts.push/5`
  # takes them, or the member whose content is not strict base64.
  @spec decode_files([map]) :: {:ok, [map]} | {:error, :invalid_request, String.t()}
  def decode_files(files) do
    files
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, []}, fn {file, index}, {:ok, decoded} ->
      case Base.decode64(file.content_base64) do
        {:ok, binary} ->
          entry = %{filename: file.filename, content_type: file.content_type, binary: binary}
          {:cont, {:ok, [entry | decoded]}}

        :error ->
          {:halt, {:error, :invalid_request, "files[#{index}].content_base64"}}
      end
    end)
    |> case do
      {:ok, decoded} -> {:ok, Enum.reverse(decoded)}
      error -> error
    end
  end

  defp object(raw_body) do
    case Jason.decode(raw_body) do
      {:ok, %{} = body} -> {:ok, body}
      _other -> {:error, :invalid_request, "body"}
    end
  end

  # The first member of `body` that is not `known`, by name, and `body` for a name over 64
  # bytes.
  defp members(body, known) do
    case Enum.sort(Map.keys(body) -- known) do
      [] -> :ok
      [member | _] when byte_size(member) <= 64 -> invalid(member)
      [_long | _] -> {:error, :invalid_request, "body"}
    end
  end

  defp required(body, member, valid?) do
    case Map.fetch(body, member) do
      {:ok, value} -> if valid?.(value), do: {:ok, value}, else: invalid(member)
      :error -> invalid(member)
    end
  end

  defp optional(body, member, valid?, default) do
    case Map.fetch(body, member) do
      {:ok, nil} -> {:ok, default}
      {:ok, value} -> if valid?.(value), do: {:ok, value}, else: invalid(member)
      :error -> {:ok, default}
    end
  end

  defp files([_ | _] = files) when length(files) <= @max_files do
    files
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, []}, fn {file, index}, {:ok, read} ->
      case file(file, index) do
        {:ok, file} -> {:cont, {:ok, [file | read]}}
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, read} -> unique(Enum.reverse(read))
      error -> error
    end
  end

  defp files(_files), do: invalid("files")

  defp file(%{} = file, index) do
    member = &"files[#{index}].#{&1}"

    with :ok <- prefixed(members(file, ~w(filename content_type content_base64)), member),
         {:ok, filename} <- prefixed(required(file, "filename", &Boundary.filename?/1), member),
         {:ok, content_type} <-
           prefixed(required(file, "content_type", &content_type?/1), member),
         {:ok, encoded} <- prefixed(required(file, "content_base64", &is_binary/1), member) do
      {:ok, %{filename: filename, content_type: content_type, content_base64: encoded}}
    end
  end

  defp file(_file, index), do: invalid("files[#{index}]")

  defp prefixed({:error, :invalid_request, name}, member), do: invalid(member.(name))
  defp prefixed(result, _member), do: result

  # Two files of one version under one filename: the second is an error.
  defp unique(files) do
    files
    |> Enum.with_index()
    |> Enum.reduce_while(MapSet.new(), fn {file, index}, seen ->
      if MapSet.member?(seen, file.filename),
        do: {:halt, invalid("files[#{index}].filename")},
        else: {:cont, MapSet.put(seen, file.filename)}
    end)
    |> case do
      %MapSet{} -> {:ok, files}
      error -> error
    end
  end

  defp name?(value), do: Boundary.name?(value)

  defp content_type?(value), do: is_binary(value) and Regex.match?(@content_type, value)

  # A note: no character `Apiary.Artifacts` refuses in one. Carriage return passes too:
  # `Apiary.Artifacts` turns it into a line feed before its check.
  defp note?(value) do
    is_binary(value) and String.valid?(value) and code_points(value) <= @max_note and
      not Apiary.Names.refused?(value, lines: :crlf)
  end

  # The length counted in code points, never graphemes: a letter with any number of
  # combining marks is one grapheme.
  defp code_points(text), do: text |> String.codepoints() |> length()

  defp invalid(member), do: {:error, :invalid_request, member}
end
