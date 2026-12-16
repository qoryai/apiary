defmodule Apiary.ChangeRequests.ChangeRequest do
  # A change request in another system, such as a pull request (`Apiary.ChangeRequests`).
  # `origin` is `:run` for one that a run opened, the one place that the versions of an
  # artifact are sent to, and `:seen` for one that no run opened and an adapter reported.
  #
  # `public_id` is `cr_` and sixteen lowercase Crockford base32 characters
  # (`Apiary.PublicId`). `adapter_id` is the adapter the entries went to, nil once the
  # adapter's row is gone, and `collection` the adapter's ref of the collection, as a
  # version's `delivery_adapter_id` and `delivery_collection_ref` are. `path` is the
  # `target.address.path` of the entry that opened it, such as `example/shop`; for a row
  # made by the migration, of its newest sent version's entry; nil for a place with no
  # address. `url` is the newest url and `external_ref` the newest ref that the adapter
  # reported, nil until it reports one. `state` is `:open`,
  # `:accepted` or `:closed`. `handed_over_reported` is what the adapter reported, false
  # until it does. `opened_at` is when the first version was sent, and `ended_at` when the
  # change request was accepted or closed, nil while it is open.
  #
  # A run's row is of its work item's workspace, held to it by the composite key, and
  # follows the work item to another workspace. A seen row has no work item and no
  # workspace: its work items are its links (`Apiary.ChangeRequests.Link`), and it has
  # `external_ref`, `url`, `title`, `change_kind` and `seen_at`.
  #
  # `title`, `change_kind`, `links`, `urls` and `texts` are what the adapter reported
  # last, and `seen_at` the `time` of that report (`seen_changeset/2`); each is nil on a
  # run's row until an adapter reports it. `links` are the addresses of the tickets that
  # the other system has linked to the change request, `urls` the addresses in its text,
  # and `texts` the places where people write a ticket's key. `title` and `texts` are
  # people's text, shown as data. `write_path` is the path inside the collection where a
  # run writes to update the change request, nil where the last report has none. A run's
  # row keeps it too, and nothing reads it there.
  #
  # `base_ref`, `author_name`, `created_at`, `body` and `body_format` are of the last
  # report too, nil where it has none: the ref that the change request merges into, who
  # opened it, when it was opened at the adapter's system (`opened_at` is Qory Apiary's
  # time), its text, and how that text is written, such as `markdown`. `author_name` and
  # `body` are people's text, shown as data, and no key or address is looked for in
  # `body`. `body` can have 65,536 characters, so no query reads it unless it asks for it:
  # a row has `body` nil unless its query has `select_merge: %{body: c.body}`.
  @moduledoc false
  use Ecto.Schema

  import Ecto.Changeset

  @typedoc "A change request that a run opened, or that an adapter reported."
  @type t :: %__MODULE__{}

  @prefix "cr"
  @max_url 2048
  @optional [:write_path, :base_ref, :author_name, :created_at, :body, :body_format]

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "change_requests" do
    field :public_id, :string
    field :collection, :string
    field :path, :string
    field :external_ref, :string
    field :url, :string
    field :origin, Ecto.Enum, values: [:run, :seen], default: :run
    field :state, Ecto.Enum, values: [:open, :accepted, :closed], default: :open
    field :handed_over_reported, :boolean, default: false
    field :opened_at, :utc_datetime_usec
    field :ended_at, :utc_datetime_usec
    field :title, :string
    field :change_kind, :string
    field :links, {:array, :string}
    field :urls, {:array, :string}
    field :texts, {:array, :string}
    field :write_path, :string
    field :base_ref, :string
    field :author_name, :string
    field :created_at, :utc_datetime
    field :body, :string, load_in_query: false
    field :body_format, :string
    field :seen_at, :utc_datetime

    belongs_to :organisation, Apiary.Organisations.Organisation
    belongs_to :workspace, Apiary.Organisations.Workspace
    belongs_to :work_item, Apiary.WorkItems.WorkItem
    belongs_to :adapter, Apiary.Nodes.Node
  end

  # prefix/0 is the prefix of a change request's public id, `cr`.
  @doc false
  @spec prefix() :: String.t()
  def prefix, do: @prefix

  # seen_changeset/2 is the changeset that writes an adapter's report of the change
  # request to `change_request`: its `title`, `change_kind`, `links`, `urls` and `texts`,
  # and `seen_at`, the report's `time`, each required, and its `write_path`, `base_ref`,
  # `author_name`, `created_at`, `body` and `body_format`, each nil for none. A held
  # `change_request` must have been read with its `body`: else a nil `body` is no change,
  # and the stored one stays.
  # A seen row takes the report's `url` too, and a run's row keeps the url of the
  # adapter's reply. The limits are the
  # contract's (`changes-seen.schema.json`): at most 32 `links` and 32 `urls`, each and
  # `url` of at most 2,048 bytes, at most 64 `texts` of 1 to 300 characters, a
  # `write_path` and a `base_ref` of 1 to 255 characters, an `author_name` of 1 to 100
  # and a `body` of 1 to 65,536. The
  # contract's addresses are ASCII, where a byte is a character, and the indexes on
  # `url`, `links` and `urls` hold bytes, so those three are counted in bytes. A report
  # past a limit gives an invalid changeset, so no value reaches an index that cannot
  # hold it.
  @doc false
  @spec seen_changeset(t, map) :: Ecto.Changeset.t()
  def seen_changeset(%__MODULE__{origin: origin} = change_request, attrs) do
    fields = [:title, :change_kind, :links, :urls, :texts, :seen_at]
    fields = if origin == :seen, do: [:url | fields], else: fields

    change_request
    |> cast(attrs, @optional ++ fields, empty_values: [])
    |> validate_required(fields -- [:links, :urls, :texts])
    |> validate_lists([:links, :urls, :texts])
    |> validate_length(:title, min: 1, max: 256)
    |> validate_length(:change_kind, max: 64)
    |> validate_format(:change_kind, ~r/\A[a-z0-9]+(-[a-z0-9]+)*\z/)
    |> validate_length(:write_path, min: 1, max: 255, count: :codepoints)
    |> validate_length(:base_ref, min: 1, max: 255, count: :codepoints)
    |> validate_length(:author_name, min: 1, max: 100, count: :codepoints)
    |> validate_length(:body, min: 1, max: 65_536, count: :codepoints)
    |> validate_format(:body_format, ~r/\A[a-z][a-z0-9_-]{0,39}\z/)
    |> validate_length(:links, max: 32)
    |> validate_length(:urls, max: 32)
    |> validate_length(:texts, max: 64)
    |> validate_length(:url, max: @max_url, count: :bytes)
    |> validate_each(:links, &byte_size/1, 1..@max_url)
    |> validate_each(:urls, &byte_size/1, 1..@max_url)
    |> validate_each(:texts, &String.length/1, 1..300)
    |> check_constraint(:title, name: :change_requests_seen_fields_check)
    |> check_constraint(:url, name: :change_requests_seen_check)
  end

  # Each string of the list `field` has a size in `range`, as `size` counts it.
  defp validate_each(changeset, field, size, range) do
    validate_change(changeset, field, fn ^field, values ->
      if Enum.all?(values, &(is_binary(&1) and size.(&1) in range)),
        do: [],
        else: [{field, "has an item that is empty or too long"}]
    end)
  end

  # An empty list is a value, which `validate_required/2` takes for none.
  defp validate_lists(changeset, fields) do
    Enum.reduce(fields, changeset, fn field, changeset ->
      if is_list(get_field(changeset, field)),
        do: changeset,
        else: add_error(changeset, field, "can't be blank", validation: :required)
    end)
  end
end
