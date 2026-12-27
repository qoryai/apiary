defmodule Apiary.Outputs do
  @moduledoc """
  Reads a delivered output by its type's JSON Schema: the members of a type in display
  order, and the value of each member by its primitive. The order is `required` first, then
  the other members by name, because a jsonb column drops the order of keys. The delivered
  types and their schemas are the entries of `Apiary.Processes.delivered_entries/1`.

  A member is a primitive when its `$ref` is
  `https://qory.dev/contracts/harness/v1/primitives.schema.json#/$defs/<name>`, directly or
  through the `$defs` of its schema (`Apiary.Artifacts.ChangeEntry.refers_to/2`), where
  `<name>` is `title`, `text`, `link`, `amount` or `reference`. A member with
  `type: boolean` is a boolean, a list of objects is a table, and any other member is
  plain. A stored version is untrusted: a value that does not have the shape of its
  primitive is read as `{:other, value}`, and a text is cut at the limit of its primitive.
  """

  alias Apiary.Artifacts.ChangeEntry

  @primitive_kinds %{
    "title" => :title,
    "text" => :text,
    "link" => :link,
    "amount" => :amount,
    "reference" => :reference
  }

  # The limits of the primitives: a title (and a schema's title or mark) is at most 256
  # characters, a text at most 20000, a reference's collection and path at most 200
  # characters, a link at most 2048 bytes.
  @max_title 256
  @max_text 20_000
  @max_reference 200
  @max_url 2048
  @max_plain 1024
  @max_rows 500
  # The commits shown for one version: the newest ones and the head.
  @max_commits 100
  @decimal ~r/\A-?\d{1,30}(\.\d{1,18})?\z/
  # The things an adapter's reply lists as applied (`changes-submitted.schema.json`).
  @max_applied 100
  @commit ~r/\A([0-9a-f]{40}|[0-9a-f]{64})\z/
  @id ~r/\A[A-Za-z0-9][A-Za-z0-9._-]{0,63}\z/

  # The members that make the one Commits entry. The members with an `x-qory-fill` mark are
  # recognised by the mark.
  # shortcut: steps is recognised by name where a member is marked pushed-commits, replace it
  # when the schema marks steps
  @commits_marks ["pushed-commits", "pushed-head", "pushed-base", "pushed-commits-left-out"]
  @commits_names ["steps"]
  @branch_marks ["pushed-branch", "pushed-base-branch"]

  @typedoc "A member of a schema: its name, label, kind, mark and, for a table, columns."
  @type member :: %{
          name: String.t(),
          title: String.t(),
          kind: atom,
          mark: String.t() | nil,
          columns: [member]
        }

  @typedoc "One entry of an output: the member's title, its kind and its value."
  @type row :: %{title: String.t(), primitive: atom, value: term}

  @doc """
  The members of `schema` in display order: the names in `required` first, in the order of
  that list, then the other members by name. A jsonb column keeps the order of an array
  but not of the keys of an object, so the keys of `properties` have no order to keep, and
  this order is the same for a schema read from the database and from a file. Every member
  of the pull-request schema that is shown is in `required`, so the order the schema
  writes is kept there. A member has `title` (the schema's, else the member's name),
  `kind` (`:title`, `:text`, `:link`, `:amount`, `:reference`, `:boolean`, `:table`,
  `:branch` or `:plain`), `mark` (`x-qory-fill`) and, for a table, `columns`.
  """
  @spec members(map) :: [member]
  def members(schema), do: members(schema, schema)

  # The members of `schema`, an object of the JSON Schema `root` (a table's `items`, or
  # `root` itself), whose `$ref`s point into the `$defs` of `root`.
  defp members(%{"properties" => %{} = properties} = schema, root) do
    required =
      case schema["required"] do
        names when is_list(names) ->
          names |> Enum.filter(&(is_binary(&1) and is_map_key(properties, &1))) |> Enum.uniq()

        _none ->
          []
      end

    rest = properties |> Map.keys() |> Enum.sort() |> Kernel.--(required)

    for name <- required ++ rest,
        %{} = member <- [properties[name]],
        do: member(name, member, root)
  end

  defp members(_schema, _root), do: []

  @doc """
  Reads `content`, the stored version, by `schema`: `%{rows: [row], target: label | nil}`.

  A row is `%{title, primitive, value}` for each member of `schema` that `content` has,
  in the order of `members/1`. The values are a text for `:title`, `:text`, `:branch` and
  `:plain`; the address for `:link`; `%{value, currency, unit}` for `:amount`;
  `%{label, collection, system, path}` for `:reference` (`label` is `path`, else
  `collection`; `system` and `path` are nil without an address);
  a boolean; `%{columns: [%{title, primitive}], rows: [[value]]}` for `:table`
  (a cell the row does not have is nil); and `{:other, value}` for a value of the wrong
  shape. The members marked `pushed-commits`, `pushed-head`, `pushed-base` and
  `pushed-commits-left-out`, and the member `steps`, make one row, `:commits`, where the
  `pushed-commits` member is, with `%{count, earlier, head, base, entries}`: `count` is the
  commits listed plus those in the member marked `pushed-commits-left-out`, `earlier` is
  `count` less the entries, `base` is `%{commit, collection, system}` (`collection` and
  `system` nil where the version has none), and `entries` are those members with
  `%{step, head}`, all of them up to
  100, else the newest 99 other than the head, then the head. A list whose head is not in
  it shows its newest 100. `step` is `{:change, id, nil}` for `deliverable:<id>`,
  `{:fix, finding}` for `fix:<finding>`, else nil. `target` is `destination_label/1`.
  """
  @spec read(map, map) :: %{rows: [row], target: String.t() | nil}
  def read(schema, content) when is_map(content) do
    members = members(schema)
    commits? = Enum.any?(members, &(&1.mark == "pushed-commits"))

    rows =
      for member <- members, not hidden?(member, commits?), is_map_key(content, member.name) do
        %{
          title: member.title,
          primitive: primitive(member),
          value: shown(member, members, content)
        }
      end

    %{rows: rows, target: destination_label(content)}
  end

  def read(_schema, _content), do: %{rows: [], target: nil}

  @doc """
  The first row of `rows` (from `read/2`) with the primitive `primitive`, nil for none.
  When two members have one primitive, the entry uses the first in the order of
  `members/1`.
  """
  @spec first_row([row], atom) :: row | nil
  def first_row(rows, primitive), do: Enum.find(rows, &(&1.primitive == primitive))

  @doc """
  The title of the member that the JSON pointer `pointer` into a stored version
  (`#/steps/3/step`) points into, as it is written in the schema: the title of the nearest
  member on the path that has one, here `Steps`. nil for `#`, for a pointer with no titled
  member on its path and for text that is not a pointer. `~1` and `~0` in a segment are
  `/` and `~`.
  """
  @spec title_at(map, String.t()) :: String.t() | nil
  def title_at(schema, pointer) do
    case segments(pointer) do
      {:ok, path} -> walk(path, schema, nil)
      :error -> nil
    end
  end

  @doc """
  The title of the member of a version that a delivery failed on, from `pointer`, a pointer
  into the entry sent to the adapter (the `delivery_detail` of a version): `#/title` is the
  first member with the primitive `title`, `#/text` the first with `text`, `#/target` and
  below the member `target`, and `#/data/...` the member of the version that the rest of the
  pointer points into, as `title_at/2` has it. nil for `#`, for any other pointer and for a
  schema with no such member, so a caller uses the title of the work item.
  """
  @spec entry_title(map, String.t()) :: String.t() | nil
  def entry_title(schema, pointer) do
    members = members(schema)

    case segments(pointer) do
      {:ok, ["title" | _rest]} -> member_title(Enum.find(members, &(&1.kind == :title)))
      {:ok, ["text" | _rest]} -> member_title(Enum.find(members, &(&1.kind == :text)))
      {:ok, ["target" | _rest]} -> member_title(Enum.find(members, &(&1.name == "target")))
      {:ok, ["data" | [_member | _rest] = path]} -> walk(path, schema, nil)
      _other -> nil
    end
  end

  defp member_title(%{title: title}), do: title
  defp member_title(nil), do: nil

  defp segments("#/" <> path), do: {:ok, path |> String.split("/") |> Enum.map(&unescape/1)}
  defp segments(_pointer), do: :error

  @doc """
  The destination of `content`, the stored version, as plain text, from its `target`
  member: the address path, or the collection when `target` has no address. It is the
  label of the `target` row that `read/2` returns. For a delivery whose target row is
  gone. nil when the version has no valid `target`.
  """
  @spec destination_label(map) :: String.t() | nil
  def destination_label(%{"target" => target}) do
    case reference(target) do
      %{label: label} -> label
      {:other, _value} -> nil
    end
  end

  def destination_label(_content), do: nil

  @doc """
  Where a version's delivery stands, from the fields of the version (`delivery`,
  `delivery_reply`, `delivery_failure`, `delivery_detail`), its `schema` and its stored
  `content`: nil for a version with no delivery or a state that is not read, `:sent`,
  `{:delivered, %{action, applied}}` from the adapter's reply (`action` nil where the reply
  has none; `applied` the things it changed, each `%{item, before, now}`: `item` a
  reference as a `:reference` member reads it, `before` and `now` an amount as an
  `:amount` member reads it, a line, or nil; `[]` for none), or
  `{:failed, reason, %{member, destination, detail}}`.
  `member` is the title of the member that an `invalid` failure is about
  (`entry_title/2`), nil for any other reason, `destination` is `destination_label/1`, and
  `detail` is the adapter's text of a `refused` or `too_long` failure (`delivery_detail`),
  nil for none and for any other reason.
  """
  @spec delivery(map, map, map) ::
          nil
          | :sent
          | {:delivered, %{action: String.t() | nil, applied: [map]}}
          | {:failed, atom,
             %{
               member: String.t() | nil,
               destination: String.t() | nil,
               detail: String.t() | nil
             }}
  def delivery(%{delivery: :sent}, _schema, _content), do: :sent

  def delivery(%{delivery: :delivered} = version, _schema, _content) do
    reply = Map.get(version, :delivery_reply)
    reply = if is_map(reply), do: reply, else: %{}
    {:delivered, %{action: text_or_nil(reply["action"]), applied: applied(reply["applied"])}}
  end

  def delivery(%{delivery: :failed, delivery_failure: reason} = version, schema, content)
      when not is_nil(reason) do
    member =
      if reason == :invalid, do: entry_title(schema, Map.get(version, :delivery_detail) || "#")

    detail =
      if reason in [:refused, :too_long], do: text_or_nil(Map.get(version, :delivery_detail))

    {:failed, reason, %{member: member, destination: destination_label(content), detail: detail}}
  end

  def delivery(_version, _schema, _content), do: nil

  defp applied(entries) when is_list(entries) do
    for %{} = entry <- Enum.take(entries, @max_applied) do
      %{
        item: reference(entry["item"]),
        before: applied_value(entry["before"]),
        now: applied_value(entry["now"])
      }
    end
  end

  defp applied(_other), do: []

  defp applied_value(nil), do: nil
  defp applied_value(line) when is_binary(line), do: String.slice(line, 0, @max_plain)
  defp applied_value(amount), do: value(%{kind: :amount}, amount)

  defp text_or_nil(text) when is_binary(text), do: String.slice(text, 0, @max_plain)
  defp text_or_nil(_other), do: nil

  # An absolute `https` address of at most 2048 bytes with a host and no user name or
  # password; nil for any other.
  defp https(url) when is_binary(url) and byte_size(url) <= @max_url do
    case URI.new(url) do
      {:ok, %URI{scheme: "https", host: host, userinfo: nil}}
      when is_binary(host) and host != "" ->
        url

      _other ->
        nil
    end
  end

  defp https(_other), do: nil

  defp member(name, schema, root) do
    %{
      name: name,
      title:
        if(is_binary(schema["title"]),
          do: String.slice(schema["title"], 0, @max_title),
          else: name
        ),
      kind: kind(schema, root),
      mark: mark(schema["x-qory-fill"]),
      columns: columns(schema, root)
    }
  end

  defp mark(mark) when is_binary(mark), do: String.slice(mark, 0, @max_title)
  defp mark(_other), do: nil

  defp kind(schema, root) do
    case ChangeEntry.refers_to(schema, root) do
      name when is_map_key(@primitive_kinds, name) -> @primitive_kinds[name]
      _other -> shape(schema)
    end
  end

  defp shape(%{"x-qory-fill" => mark}) when mark in @branch_marks, do: :branch
  defp shape(%{"type" => "boolean"}), do: :boolean
  defp shape(%{"type" => "array", "items" => %{"type" => "object"}}), do: :table
  defp shape(_schema), do: :plain

  defp columns(%{"type" => "array", "items" => %{"type" => "object"} = items}, root),
    do: members(items, root)

  defp columns(_schema, _root), do: []

  defp primitive(%{mark: "pushed-commits"}), do: :commits
  defp primitive(%{kind: kind}), do: kind

  defp hidden?(%{mark: mark, name: name}, commits?),
    do:
      (mark in @commits_marks and mark != "pushed-commits") or
        (commits? and name in @commits_names)

  defp shown(%{mark: "pushed-commits"}, members, content), do: commits(members, content)
  defp shown(member, _members, content), do: value(member, content[member.name])

  defp value(%{kind: :title}, value) when is_binary(value) and value != "",
    do: String.slice(value, 0, @max_title)

  defp value(%{kind: :text}, value) when is_binary(value), do: String.slice(value, 0, @max_text)

  defp value(%{kind: kind}, value) when kind in [:plain, :branch] and is_binary(value),
    do: String.slice(value, 0, @max_plain)

  defp value(%{kind: :plain}, value) when is_number(value), do: value
  defp value(%{kind: :boolean}, value) when is_boolean(value), do: value
  defp value(%{kind: :reference}, value), do: reference(value)

  # shortcut: a link is a string with an https address, replace it when the primitives file
  # defines link
  # shortcut: {:other, value} keeps the stored value uncut, the caller bounds the stored file,
  # cut it when a page shows it
  defp value(%{kind: :link}, url), do: https(url) || {:other, url}

  defp value(%{kind: :amount}, %{"value" => number} = amount) when is_binary(number) do
    currency = amount["currency"]
    unit = amount["unit"]

    if Regex.match?(@decimal, number) and (word?(currency) or word?(unit)) and
         Enum.all?([currency, unit], &(is_nil(&1) or word?(&1))),
       do: %{value: number, currency: currency, unit: unit},
       else: {:other, amount}
  end

  defp value(%{kind: :table, columns: columns}, rows) when is_list(rows) do
    if Enum.all?(rows, &is_map/1) do
      %{
        columns: Enum.map(columns, &%{title: &1.title, primitive: primitive(&1)}),
        rows:
          for row <- Enum.take(rows, @max_rows) do
            for column <- columns do
              if is_map_key(row, column.name), do: value(column, row[column.name])
            end
          end
      }
    else
      {:other, rows}
    end
  end

  defp value(_member, value), do: {:other, value}

  defp word?(text), do: is_binary(text) and text != "" and String.length(text) <= 32

  defp reference(%{"collection" => collection} = value) when is_binary(collection) do
    address =
      case value["address"] do
        nil -> {nil, nil}
        %{"path" => path} = address when is_binary(path) -> {text_or_nil(address["system"]), path}
        _bad -> :error
      end

    with {system, path} <- address,
         true <- short?(collection) and (is_nil(path) or short?(path)) do
      %{label: path || collection, collection: collection, system: system, path: path}
    else
      _bad -> {:other, value}
    end
  end

  defp reference(value), do: {:other, value}

  defp short?(text), do: text != "" and String.length(text) <= @max_reference

  # The Commits entry. `head` and `base` are commits (a reference whose path is the commit
  # id). The list is oldest first. All commits up to 100, else the newest 99 and the head.
  # shortcut: the commits and steps lists are read in full, the caller bounds the stored file
  # (1 MiB, `Apiary.OutputVersions`), cap the lists if a caller does not
  defp commits(members, content) do
    commits =
      for value <- list(content, members, "pushed-commits"), commit = commit(value), do: commit

    ids = Enum.map(commits, & &1.commit)

    steps =
      for %{"commit" => commit, "step" => step} <- list(content["steps"]),
          is_binary(commit),
          into: %{},
          do: {commit, step(step)}

    left_out = filled(members, content, "pushed-commits-left-out")
    left_out = if is_integer(left_out), do: max(left_out, 0), else: 0
    head = with %{commit: id} <- commit(filled(members, content, "pushed-head")), do: id

    head_at =
      ids |> Enum.with_index() |> Enum.filter(&(elem(&1, 0) == head)) |> List.last() |> at()

    entries =
      for index <- kept(ids, head, head_at) do
        commit = Enum.at(commits, index)
        Map.merge(commit, %{step: steps[commit.commit], head: index == head_at})
      end

    %{
      count: length(ids) + left_out,
      earlier: length(ids) + left_out - length(entries),
      head: head,
      base: commit(filled(members, content, "pushed-base")),
      entries: entries
    }
  end

  defp at({_id, index}), do: index
  defp at(nil), do: nil

  # The indexes of the commits shown: all of them up to 100, in the order of the list, else
  # the newest 99 other than the head in the order of the list, then the head. A copy of the
  # head id before its last copy is not listed. A list whose head is not in it shows the
  # newest 100.
  defp kept(ids, head, head_at) do
    listed = for {id, index} <- Enum.with_index(ids), index == head_at or id != head, do: index

    cond do
      length(listed) <= @max_commits -> listed
      is_integer(head_at) -> Enum.take(listed -- [head_at], -(@max_commits - 1)) ++ [head_at]
      true -> Enum.take(listed, -@max_commits)
    end
  end

  defp step("deliverable:" <> id), do: if(Regex.match?(@id, id), do: {:change, id, nil})
  defp step("fix:" <> finding), do: if(Regex.match?(@id, finding), do: {:fix, finding})
  defp step(_other), do: nil

  defp list(content, members, mark), do: list(filled(members, content, mark))
  defp list(value) when is_list(value), do: value
  defp list(_value), do: []

  defp filled(members, content, mark) do
    case Enum.find(members, &(&1.mark == mark)) do
      %{name: name} -> content[name]
      nil -> nil
    end
  end

  defp commit(%{"address" => %{"path" => path} = address} = value) when is_binary(path) do
    if Regex.match?(@commit, path),
      do: %{
        commit: path,
        collection: text_or_nil(value["collection"]),
        system: text_or_nil(address["system"])
      }
  end

  defp commit(_value), do: nil

  defp unescape(segment), do: segment |> String.replace("~1", "/") |> String.replace("~0", "~")

  defp walk([segment | rest], %{"properties" => %{} = properties}, title) do
    case properties[segment] do
      %{} = member -> walk(rest, member, titled(member, title))
      _none -> title
    end
  end

  defp walk([segment | rest], %{"items" => %{} = items}, title) do
    if Regex.match?(~r/\A\d+\z/, segment),
      do: walk(rest, items, titled(items, title)),
      else: title
  end

  defp walk(_path, _schema, title), do: title

  defp titled(%{"title" => title}, _title) when is_binary(title),
    do: String.slice(title, 0, @max_title)

  defp titled(_member, title), do: title
end
