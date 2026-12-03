defmodule Apiary.Sources.Wire do
  @moduledoc false

  # The bodies an adapter posts with the items of a collection and the comments of an item,
  # read as the integration contract has them (qoryai/integrations,
  # `contracts/integration/v1`). Pure functions: nothing here touches the database or a
  # log, nothing here puts a value it was sent in an error, and every function answers
  # `:error` for anything it does not accept, never raises on input. Each takes the raw
  # body, at most 1 MiB, or the map `Apiary.Adapters.Wire.decode/1` made of it.
  #
  # A member that a schema does not define is ignored, at any depth, and nothing of it is
  # returned. A body whose `must_understand` lists a member that its reader does not read
  # is refused (`Apiary.Contract.MustUnderstand`); `reads/1` is each reader's members.
  #
  # `items/1` reads the body of `POST /v1/source-items` (`source-items.schema.json`):
  # `version` (1), `time`, `collection_ref` and `items`, and `listing` when given.
  # Without `listing` the body is an event, with 1 to 100 items; with it, a part of a
  # listing, with 0 to 100. Each item has `ref`, `url`, `title`, `body`,
  # `body_format`, `filed_by`, `labels`, `state`, `state_reason`, `comment_count`, an
  # integer from 0 to 9,007,199,254,740,991 (2^53 - 1), `created_at` and `updated_at`, and
  # `key`, `type`, `target` and `truncated` when given.
  #
  # `comments/1` reads the body of `POST /v1/source-items/comments`
  # (`source-item-comments.schema.json`): `version` (1), `time`, `item_ref` and
  # `comments`, and `complete` when given, which has `since`. Without `complete`
  # the body has 1 to 100 comments; with it, 0 to 100. Each comment has `ref`,
  # `url`, `author`, `body`, `body_format`, `created_at` and `updated_at`, and
  # `comment_id` (a member's comment's id, `sc_` and sixteen lowercase Crockford base32
  # characters), `deleted` (only `true`) and `truncated` when given.
  #
  # `failed/1` reads the body of `POST /v1/work-items/changes/failed`
  # (`changes-failed.schema.json`): `version` (1), `time`, `comment_id` and
  # `reason`, one of `item_gone`, `not_permitted`, `too_long` and `unreachable`. It has
  # no `detail` and no `target`, which the schema allows only in a change request's
  # report, and a `must_understand` that lists either is refused.
  #
  # Every bound of the contract holds, and past one the body is refused: nothing is cut.
  # A count is bounded before the elements it counts are read. Text is counted in code
  # points, as the contract's lengths are, its size in bytes bounded first, and none of
  # it may hold U+0000, which the database cannot keep. Times, URLs, a target and a
  # listing part are read as `Apiary.Adapters.Wire` reads them for a listing of
  # collections: a part is numbered from 1 to `Apiary.Adapters.Wire.max_part/0`; a time
  # with a leap second (`:60`) is refused; and a URL may hold only RFC 3986's characters,
  # every `%` followed by two hexadecimal digits, a host, a port from 1 to 65,535 when one
  # is written, and no user information.
  #
  # An entry whose ref the body names twice is taken once: the one with the later
  # `updated_at`, and of two with the same `updated_at` the one named last, as the newer
  # `updated_at` wins when it is stored. The entries keep the order they were named in.

  alias Apiary.Adapters.Wire
  alias Apiary.Contract.MustUnderstand
  alias Apiary.Sources.Comment

  @max_bytes 1024 * 1024
  @max_entries 100
  @max_ref 200
  @max_key 64
  @max_title 1024
  @max_body 65_536
  @max_name 100
  @max_labels 100
  @max_label 100
  @max_state_reason 64
  @max_word 40
  # `$defs/item/comment_count`'s maximum, 2^53 - 1.
  @max_comment_count 9_007_199_254_740_991

  @items_required ~w(collection_ref items time version)
  @item_required ~w(body body_format comment_count created_at filed_by labels ref state
                    state_reason title updated_at url)
  @item_optional ~w(key target truncated type)
  @item_truncated ["title", "body", "filed_by.name", "labels"]

  @comments_required ~w(comments item_ref time version)
  @comment_required ~w(author body body_format created_at ref updated_at url)
  @comment_optional ~w(comment_id deleted truncated)
  @failed_keys ~w(comment_id reason time version)
  @listing_keys ~w(complete id part started_at)
  @failed_reasons %{
    "item_gone" => :item_gone,
    "not_permitted" => :not_permitted,
    "too_long" => :too_long,
    "unreachable" => :unreachable
  }
  @comment_truncated ["body", "author.name"]

  @person_keys ~w(kind name)

  # The members each reader reads, as `Apiary.Contract.MustUnderstand.check/2` takes them.
  @reads %{
    items:
      [["collection_ref"], ["items"], ["items", :index]] ++
        Enum.map(
          (@item_required -- ~w(filed_by labels)) ++ (@item_optional -- ~w(target)),
          &["items", :index, &1]
        ) ++
        [
          ["items", :index, "filed_by"],
          ["items", :index, "filed_by", "kind"],
          ["items", :index, "filed_by", "name"],
          ["items", :index, "labels"],
          ["items", :index, "labels", :index],
          ["items", :index, "truncated", :index]
        ] ++
        Enum.map(Wire.target_reads(), &["items", :index | &1]) ++
        [["listing"]] ++
        Enum.map(@listing_keys, &["listing", &1]) ++ [["time"], ["version"]],
    comments:
      [["comments"], ["comments", :index]] ++
        Enum.map(
          (@comment_required -- ~w(author)) ++ @comment_optional,
          &["comments", :index, &1]
        ) ++
        [
          ["comments", :index, "author"],
          ["comments", :index, "author", "kind"],
          ["comments", :index, "author", "name"],
          ["comments", :index, "truncated", :index],
          ["complete"],
          ["complete", "since"],
          ["item_ref"],
          ["time"],
          ["version"]
        ],
    failed: Enum.map(@failed_keys, &[&1])
  }
  @person_kinds ~w(person automation)
  @states ~w(open closed)

  # `$defs/type` and `$defs/body_format`, anchored at both ends of the string.
  @type_pattern ~r/\A[a-z][a-z ]{0,39}\z/
  @body_format_pattern ~r/\A[a-z][a-z0-9_-]{0,39}\z/

  @type person :: %{name: String.t(), kind: String.t()}

  @type item :: %{
          ref: String.t(),
          url: String.t(),
          key: String.t() | nil,
          type: String.t() | nil,
          title: String.t(),
          body: String.t(),
          body_format: String.t(),
          filed_by: person,
          labels: [String.t()],
          state: String.t(),
          state_reason: String.t() | nil,
          comment_count: non_neg_integer,
          created_at: DateTime.t(),
          updated_at: DateTime.t(),
          target: Wire.target() | nil,
          truncated: [String.t()]
        }

  @type items :: %{
          time: DateTime.t(),
          collection_ref: String.t(),
          items: [item],
          listing:
            %{id: String.t(), part: pos_integer, started_at: DateTime.t(), complete: boolean}
            | nil
        }

  @type comment :: %{
          ref: String.t(),
          url: String.t(),
          author: person,
          body: String.t(),
          body_format: String.t(),
          created_at: DateTime.t(),
          updated_at: DateTime.t(),
          comment_id: String.t() | nil,
          deleted: boolean,
          truncated: [String.t()]
        }

  @type failed :: %{
          time: DateTime.t(),
          comment_id: String.t(),
          reason: :item_gone | :not_permitted | :too_long | :unreachable
        }

  @type comments :: %{
          time: DateTime.t(),
          item_ref: String.t(),
          comments: [comment],
          complete: %{since: DateTime.t()} | nil
        }

  # The members the reader `kind` reads, each a list of member names with `:index` for an
  # index of a list (`Apiary.Contract.MustUnderstand`).
  @doc false
  @spec reads(:items | :comments | :failed) :: [MustUnderstand.pointer()]
  def reads(kind), do: Map.fetch!(@reads, kind)

  # The largest body read, in bytes.
  @doc false
  @spec max_bytes() :: pos_integer
  def max_bytes, do: @max_bytes

  # The body of `POST /v1/source-items`: `{:ok, items}` or `:error`.
  @doc false
  @spec items(term) :: {:ok, items} | :error
  def items(raw) when is_binary(raw), do: with({:ok, body} <- decode(raw), do: items(body))

  def items(%{} = body) do
    with true <- has?(body, @items_required),
         :ok <- understood(body, :items),
         true <- body["version"] === 1,
         {:ok, time} <- Wire.time(body["time"]),
         true <- Wire.text?(body["collection_ref"], 1, @max_ref),
         {:ok, listing} <- listing(body),
         {:ok, items} <- entries(body["items"], if(listing, do: 0, else: 1), &item/1) do
      {:ok, %{time: time, collection_ref: body["collection_ref"], items: items, listing: listing}}
    else
      _ -> :error
    end
  end

  def items(_body), do: :error

  # The body of `POST /v1/source-items/comments`: `{:ok, comments}` or `:error`.
  @doc false
  @spec comments(term) :: {:ok, comments} | :error
  def comments(raw) when is_binary(raw),
    do: with({:ok, body} <- decode(raw), do: comments(body))

  def comments(%{} = body) do
    with true <- has?(body, @comments_required),
         :ok <- understood(body, :comments),
         true <- body["version"] === 1,
         {:ok, time} <- Wire.time(body["time"]),
         true <- Wire.text?(body["item_ref"], 1, @max_ref),
         {:ok, complete} <- complete(body),
         {:ok, comments} <-
           entries(body["comments"], if(complete, do: 0, else: 1), &comment/1) do
      {:ok, %{time: time, item_ref: body["item_ref"], comments: comments, complete: complete}}
    else
      _ -> :error
    end
  end

  def comments(_body), do: :error

  # The body of `POST /v1/work-items/changes/failed`: `{:ok, failed}` or `:error`.
  @doc false
  @spec failed(term) :: {:ok, failed} | :error
  def failed(raw) when is_binary(raw), do: with({:ok, body} <- decode(raw), do: failed(body))

  def failed(%{} = body) do
    with true <- has?(body, @failed_keys),
         false <- Enum.any?(~w(detail target), &Map.has_key?(body, &1)),
         :ok <- understood(body, :failed),
         true <- body["version"] === 1,
         {:ok, time} <- Wire.time(body["time"]),
         true <- Comment.comment_id?(body["comment_id"]),
         {:ok, reason} <- Map.fetch(@failed_reasons, body["reason"]) do
      {:ok, %{time: time, comment_id: body["comment_id"], reason: reason}}
    else
      _ -> :error
    end
  end

  def failed(_body), do: :error

  defp decode(raw) when byte_size(raw) <= @max_bytes, do: Wire.decode(raw)
  defp decode(_raw), do: :error

  defp listing(%{"listing" => listing}) when is_map(listing), do: Wire.listing_part(listing)

  defp listing(%{"listing" => _other}), do: :error
  defp listing(%{}), do: {:ok, nil}

  defp complete(%{"complete" => %{} = complete}) do
    with true <- has?(complete, ["since"]),
         {:ok, since} <- Wire.time(complete["since"]) do
      {:ok, %{since: since}}
    else
      _ -> :error
    end
  end

  defp complete(%{"complete" => _other}), do: :error
  defp complete(%{}), do: {:ok, nil}

  # `min` to 100 entries, each read by `read`, and one per ref.
  defp entries(list, min, read) do
    if count_in?(list, min, @max_entries) do
      list
      |> Enum.reduce_while({:ok, []}, fn entry, {:ok, acc} ->
        case read.(entry) do
          {:ok, entry} -> {:cont, {:ok, [entry | acc]}}
          :error -> {:halt, :error}
        end
      end)
      |> case do
        {:ok, reversed} -> {:ok, one_per_ref(Enum.reverse(reversed))}
        :error -> :error
      end
    else
      :error
    end
  end

  # Of the entries that share a ref, the one with the latest `updated_at`, the last named
  # of those, at the place it was named.
  defp one_per_ref(entries) do
    entries
    |> Enum.with_index()
    |> Enum.reduce(%{}, fn {entry, index}, kept ->
      Map.update(kept, entry.ref, {index, entry}, fn {_index, earlier} = previous ->
        if DateTime.before?(entry.updated_at, earlier.updated_at),
          do: previous,
          else: {index, entry}
      end)
    end)
    |> Map.values()
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.map(&elem(&1, 1))
  end

  defp item(%{} = item) do
    with true <- has?(item, @item_required),
         true <- Wire.text?(item["ref"], 1, @max_ref),
         true <- Wire.url?(item["url"]),
         {:ok, key} <- optional(item, "key", &Wire.text?(&1, 1, @max_key)),
         {:ok, type} <- optional(item, "type", &word?(&1, @type_pattern)),
         true <- Wire.text?(item["title"], 1, @max_title),
         true <- Wire.text?(item["body"], 0, @max_body),
         true <- word?(item["body_format"], @body_format_pattern),
         {:ok, filed_by} <- person(item["filed_by"]),
         true <- labels?(item["labels"]),
         true <- item["state"] in @states,
         true <- state_reason?(item["state_reason"]),
         count when is_integer(count) and count in 0..@max_comment_count <-
           item["comment_count"],
         {:ok, created_at} <- Wire.time(item["created_at"]),
         {:ok, updated_at} <- Wire.time(item["updated_at"]),
         {:ok, target} <- Wire.target(item),
         {:ok, truncated} <- truncated(item, @item_truncated) do
      {:ok,
       %{
         ref: item["ref"],
         url: item["url"],
         key: key,
         type: type,
         title: item["title"],
         body: item["body"],
         body_format: item["body_format"],
         filed_by: filed_by,
         labels: item["labels"],
         state: item["state"],
         state_reason: item["state_reason"],
         comment_count: count,
         created_at: created_at,
         updated_at: updated_at,
         target: target,
         truncated: truncated
       }}
    else
      _ -> :error
    end
  end

  defp item(_item), do: :error

  defp comment(%{} = comment) do
    with true <- has?(comment, @comment_required),
         true <- Wire.text?(comment["ref"], 1, @max_ref),
         true <- Wire.url?(comment["url"]),
         {:ok, author} <- person(comment["author"]),
         true <- Wire.text?(comment["body"], 0, @max_body),
         true <- word?(comment["body_format"], @body_format_pattern),
         {:ok, created_at} <- Wire.time(comment["created_at"]),
         {:ok, updated_at} <- Wire.time(comment["updated_at"]),
         {:ok, comment_id} <- optional(comment, "comment_id", &Comment.comment_id?/1),
         {:ok, deleted} <- optional(comment, "deleted", &(&1 === true)),
         {:ok, truncated} <- truncated(comment, @comment_truncated) do
      {:ok,
       %{
         ref: comment["ref"],
         url: comment["url"],
         author: author,
         body: comment["body"],
         body_format: comment["body_format"],
         created_at: created_at,
         updated_at: updated_at,
         comment_id: comment_id,
         deleted: deleted == true,
         truncated: truncated
       }}
    else
      _ -> :error
    end
  end

  defp comment(_comment), do: :error

  # `$defs/person`: a name of 1 to 100 code points and its kind.
  defp person(%{} = person) do
    with true <- has?(person, @person_keys),
         true <- Wire.text?(person["name"], 1, @max_name),
         true <- person["kind"] in @person_kinds do
      {:ok, %{name: person["name"], kind: person["kind"]}}
    else
      _ -> :error
    end
  end

  defp person(_person), do: :error

  # `$defs/labels`: at most 100, each 1 to 100 code points, none twice.
  defp labels?(labels) do
    count_in?(labels, 0, @max_labels) and Enum.all?(labels, &Wire.text?(&1, 1, @max_label)) and
      length(Enum.uniq(labels)) == length(labels)
  end

  # `$defs/state_reason`: null, or at most 64 code points.
  defp state_reason?(nil), do: true
  defp state_reason?(reason), do: Wire.text?(reason, 0, @max_state_reason)

  # The fields an adapter cut: at least one, each of `fields`, none twice.
  defp truncated(%{"truncated" => list}, fields) do
    if count_in?(list, 1, length(fields)) and Enum.all?(list, &(&1 in fields)) and
         length(Enum.uniq(list)) == length(list),
       do: {:ok, list},
       else: :error
  end

  defp truncated(%{}, _fields), do: {:ok, []}

  # A member that may be left out: `{:ok, nil}` when it is, `{:ok, value}` when `valid?`
  # holds for it, `:error` otherwise. A member written as null is not left out.
  defp optional(map, key, valid?) do
    case Map.fetch(map, key) do
      :error -> {:ok, nil}
      {:ok, value} -> if valid?.(value), do: {:ok, value}, else: :error
    end
  end

  # A word of one to 40 ASCII characters that `pattern` holds, its size bounded first.
  defp word?(value, pattern),
    do: is_binary(value) and byte_size(value) <= @max_word and Regex.match?(pattern, value)

  # Whether `map` has every member of `required`. A member it has besides is ignored.
  defp has?(map, required), do: Enum.all?(required, &Map.has_key?(map, &1))

  # The body's `must_understand`, held to the members the reader `kind` reads.
  defp understood(body, kind),
    do: MustUnderstand.check(Map.get(body, "must_understand", :absent), Map.fetch!(@reads, kind))

  # Whether `list` is a list of `min` to `max` elements, counting no further than `max + 1`.
  defp count_in?(list, min, max) when is_list(list),
    do: length(Enum.take(list, max + 1)) in min..max//1

  defp count_in?(_list, _min, _max), do: false
end
