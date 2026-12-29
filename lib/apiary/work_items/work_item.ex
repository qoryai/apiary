defmodule Apiary.WorkItems.WorkItem do
  # A work item of a workspace: something its members took in to work on, numbered from 1
  # in the workspace (`number`, `Apiary.WorkItems.Number`), never twice.
  #
  # What it was taken in from is kept as it was at that moment: `connection_id`, the
  # organisation's connection to an adapter the ticket came through
  # (`Apiary.Adapters.Connection`), and `adapter_id`, that connection's adapter, which
  # says what system it is of; `item_id`, the ticket (`Apiary.Sources.Item`), or nil once
  # the ticket's row is gone; `external_ref`, the ticket's ref at its source, an external
  # id, 1 to 200 characters; `url`, its address, `https://`, 2,048 characters at most;
  # `title`, 1 to 1,024 characters; `collection_title`, the title of the collection that
  # contains it, 1 to 1,024 characters; and where a change for it goes, its target: the ref
  # of one of its adapter's collections, `target_collection_external_ref`, 1 to 200
  # characters, and, when the place has one, its address, both or neither:
  # `target_system`, a host name to the contract's pattern, and `target_path`, 1 to 200
  # characters. A confirmation sets the targets of a work item in its target rows
  # (`Apiary.WorkItems.WorkItemTarget`), not here. A work item without a ref has no
  # target, and no address either. Whether
  # it needs a target is its workspace's domain's rule
  # (`Apiary.Lingo.Domain.target_required?/1`). A later change at the source does not change it until a take in again,
  # which takes the ticket's current record, its connection, its title, its address and
  # its collection's title as they are then (`take_in_again_changeset/2`). A ticket has
  # one work item in an organisation, live or not, by its adapter and its ref, so that a
  # take in again has one work item to find; `take_in` counts the take ins of the work
  # item, from 1. No end of its ticket, the ticket's collection, its connection or its
  # adapter deletes a work item.
  # `owner_id` is the person who owns it, and `first_instruction` what a person said
  # first at its latest take in, 0 to 4,000 characters, none of them one a run's input
  # refuses.
  #
  # `state` is where it stands (`Apiary.WorkItems.State`): `:exploring`, `:closed` or
  # `:undone`. A closed one has the time it closed, `closed_at`, and the person who closed
  # it, `closed_by_id`, where a person did; no other has them.
  #
  # `member_id` is the member who has the work item in a program on their computer, and
  # `member_since` when they took it, both nil for none. It counts only while the work item
  # is `:exploring`, and only with a member: the deletion of an account clears it
  # (`Apiary.Accounts.delete_user/2`), and so do a close and a take in again. No changeset
  # casts them.
  #
  # A test work item (`test` true, `test_changeset/2`) is one Qory Apiary makes from a line
  # a person types, with no ticket and no work source behind it: no `connection_id`,
  # `adapter_id`, `item_id`, `external_ref` or `url`, the line as its `title`, and the
  # fixed `collection_title` of `test_collection_title/0`.
  #
  # A work item taken in from a change request (`source_change_request_changeset/2`) has no
  # ticket either: `source_change_request_id` is the change request
  # (`Apiary.ChangeRequests.ChangeRequest`), its source, and `connection_id`, `adapter_id`,
  # `url`, `title` and `collection_title` are the change request's. It has no `item_id` and
  # no `external_ref`. It keeps its source when it is closed or undone, so a change request
  # is the source of one work item, and a fold of the change request moves it
  # (`Apiary.ChangeRequests.addressed/2`). One taken in for a comment on the change request
  # has the comment: `source_comment`, `source_comment_author`, its author's name in the
  # other system, and `source_comment_at`, when it was written. No changeset casts them.
  #
  # A take in that started at a later stage than the first has that stage,
  # `start_stage_id`, and the one line of why that the run that picked it gave,
  # `start_reason`, nil for a stage a member picked (`Apiary.Stages.start_at/4`). Each
  # stage before it is passed over whole, `started_later` (`Apiary.Stages.Skip`). A take in
  # again and an undo clear both. No changeset casts them.
  #
  # Any other has a connection, an adapter, an `external_ref` and a `url`. The database
  # holds all three shapes (`work_items_test_check`).
  #
  # `public_id` is its name outside the database: `wi_`, then sixteen lowercase Crockford
  # base32 characters, made once with it (`Apiary.PublicId`). `place_name` is the name of
  # the place its runs write, once in an organisation, from its number and its title when
  # it was taken in; nothing changes it after (`Apiary.WorkItems.PlaceName`). The database
  # holds every bound above, and counts characters as code points, as
  # `take_in_changeset/2` does.
  #
  # Every module of the work items is left out of the documentation at `/docs`
  # (`@moduledoc false`): the feature they belong to is one the documentation does not
  # differ by (`Apiary.Features`, `docs: false`).
  @moduledoc false
  use Ecto.Schema
  use Gettext, backend: ApiaryWeb.Gettext
  import Ecto.Changeset

  alias Apiary.Sources.Item
  alias Apiary.WorkItems.State

  @typedoc "A work item of a workspace."
  @type t :: %__MODULE__{}

  @prefix "wi"
  @max_external_ref 200
  @max_target_path 200
  @max_url 2048
  @max_title 1024
  @max_instruction 4000
  @test_collection_title "Test run"

  # definitions.schema.json: $defs.url as a ticket's is held, and $defs.target's system.
  @url ~r{\Ahttps://[^/?#@\s]+([/?#]\S*)?\z}
  @system ~r/\A[a-z0-9.-]{1,253}\z/

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  @derive {Phoenix.Param, key: :public_id}
  schema "work_items" do
    field :public_id, :string
    field :number, :integer
    field :place_name, :string
    field :external_ref, :string
    field :url, :string
    field :title, :string
    field :collection_title, :string
    field :target_collection_external_ref, :string
    field :target_system, :string
    field :target_path, :string
    field :take_in, :integer
    field :first_instruction, :string, default: ""
    field :test, :boolean, default: false
    field :state, Ecto.Enum, values: State.states()
    field :taken_in_at, :utc_datetime_usec
    field :closed_at, :utc_datetime_usec
    field :member_since, :utc_datetime_usec
    # `process_version` is the workspace's current version where a caller read it already,
    # so a check of Access on several work items reads it once; it is stored nowhere.
    field :process_version, :any, virtual: true
    # Where the work item is in its process, as its process row keeps it
    # (`Apiary.WorkItems.WorkItemProcess`), filled from the row where a caller read it
    # (`Apiary.Stages.at_row/1`) and stored nowhere here: its stage, the stage's state,
    # the round, when it entered the stage, the entry of the stage's sequence and, inside
    # a loop, the entry of the loop's body, each nil before the process places it; the
    # round that each loop the stage's sequence left in this pass ended with, by the
    # loop's index, empty before; and the workflow at the place (`Apiary.Stages.Place`),
    # "" at the sequence's end, nil for a work item in no stage. No changeset casts them.
    field :stage_id, :string, virtual: true
    field :stage_state, Ecto.Enum, values: Apiary.Processes.Version.stage_states(), virtual: true
    field :stage_round, :integer, virtual: true
    field :stage_entered_at, :utc_datetime_usec, virtual: true
    field :stage_entry, :integer, virtual: true
    field :loop_entry, :integer, virtual: true
    field :stage_loop_rounds, :map, default: %{}, virtual: true
    field :stage_workflow, :string, virtual: true
    # The row whose place the fields above carry: the taken-in row, or the row of another
    # process that `Apiary.Stages` steps (`Apiary.Stages.at_row/2`); nil for none.
    field :process_row_id, :binary_id, virtual: true
    # The row of the process whose stage the take in picked, which holds the place the
    # pages read (`Apiary.WorkItems.WorkItemProcess`); nil for a work item in no process.
    field :taken_in_work_item_process_id, :binary_id

    belongs_to :organisation, Apiary.Organisations.Organisation
    belongs_to :workspace, Apiary.Organisations.Workspace
    belongs_to :connection, Apiary.Adapters.Connection
    belongs_to :adapter, Apiary.Nodes.Node
    belongs_to :item, Item
    belongs_to :source_change_request, Apiary.ChangeRequests.ChangeRequest
    field :source_comment, :string
    field :source_comment_author, :string
    field :source_comment_at, :utc_datetime_usec
    field :start_stage_id, :string
    field :start_reason, :string
    belongs_to :owner, Apiary.Accounts.User
    belongs_to :taken_in_by, Apiary.Accounts.User
    belongs_to :closed_by, Apiary.Accounts.User
    belongs_to :member, Apiary.Accounts.User

    timestamps(type: :utc_datetime_usec)
  end

  # prefix/0 is the prefix of a work item's public id, `wi`.
  @doc false
  @spec prefix() :: String.t()
  def prefix, do: @prefix

  # with_member?/1 is whether a member has the work item in a program on their computer,
  # so no machine starts a run for it: it is live, and `member_id` is set.
  @doc false
  @spec with_member?(t) :: boolean
  def with_member?(%__MODULE__{state: :exploring, member_id: id}) when is_binary(id), do: true
  def with_member?(%__MODULE__{}), do: false

  # with_member/0 is the work items `with_member?/1` is true of, as a query.
  @doc false
  @spec with_member() :: Ecto.Query.t()
  def with_member do
    import Ecto.Query, only: [from: 2]
    from w in __MODULE__, where: w.state == :exploring and not is_nil(w.member_id)
  end

  # target/1 is the target (`Apiary.Lingo.Domain.target/0`) of a work item, or of a map
  # of its fields `adapter_id`, `target_collection_external_ref`, `target_system` and
  # `target_path`: its adapter, its collection ref and its address, both nil for a place
  # with none; nil for a work item with no collection ref, which has no target.
  @doc false
  @spec target(t | map) :: Apiary.Lingo.Domain.target() | nil
  def target(%{target_collection_external_ref: nil}), do: nil

  def target(%{target_collection_external_ref: ref} = work_item),
    do: %{
      adapter_id: work_item.adapter_id,
      collection_external_ref: ref,
      system: work_item.target_system,
      path: work_item.target_path
    }

  # max_instruction/0 is the most characters, code points, a first instruction has.
  @doc false
  @spec max_instruction() :: pos_integer
  def max_instruction, do: @max_instruction

  # take_in_changeset/2 is the changeset of a new work item's snapshot, the connection
  # and the adapter its ticket came through and the ticket among it, its target, both its
  # system and its path or neither (`validate_target/1`), its owner and its first
  # instruction, each within the bounds above, counted in code points as
  # the database counts them, with a fresh public id, at its first take in. The first
  # instruction holds no character a run's input refuses (`validate_instruction/1`). A
  # value the database refuses all the same is an error on its field, and a second work
  # item of the same ticket in the organisation an error on `external_ref`. The
  # workspace, the number, the place's name, the state and who took it in, and when, are
  # the caller's to put.
  @doc false
  @spec take_in_changeset(t, map) :: Ecto.Changeset.t()
  def take_in_changeset(%__MODULE__{} = work_item, attrs) do
    work_item
    |> first_take_in(attrs, [:item_id, :external_ref])
    |> validate_length(:external_ref, min: 1, max: @max_external_ref, count: :codepoints)
    |> check_constraint(:external_ref, name: :work_items_external_ref_check)
    |> unique_constraint(:external_ref,
      name: :work_items_organisation_id_adapter_id_external_ref_index
    )
    |> foreign_key_constraint(:item_id, name: :work_items_item_id_fkey)
  end

  # source_change_request_changeset/2 is `take_in_changeset/2` for a new work item taken in
  # from a change request: it has the change request, `source_change_request_id`, where
  # another has its ticket and the ticket's ref. A second work item of the same change
  # request is an error on `source_change_request_id`, and so is a change request that is
  # gone or of another organisation.
  @doc false
  @spec source_change_request_changeset(t, map) :: Ecto.Changeset.t()
  def source_change_request_changeset(%__MODULE__{} = work_item, attrs) do
    work_item
    |> first_take_in(attrs, [:source_change_request_id])
    |> unique_constraint(:source_change_request_id)
    |> foreign_key_constraint(:source_change_request_id)
  end

  # What the two changesets of a new work item from a source hold, with `source`, the
  # fields that only one of them has, each required.
  defp first_take_in(work_item, attrs, source) do
    required =
      [:connection_id, :adapter_id, :url, :title, :collection_title, :owner_id] ++ source

    optional = [
      :target_collection_external_ref,
      :target_system,
      :target_path,
      :first_instruction
    ]

    work_item
    |> cast(attrs, required ++ optional, empty_values: [nil])
    |> validate_required(required)
    |> validate_length(:url, max: @max_url, count: :codepoints)
    |> validate_format(:url, @url)
    |> validate_length(:title, min: 1, max: @max_title, count: :codepoints)
    |> validate_length(:collection_title, min: 1, max: @max_title, count: :codepoints)
    |> validate_target()
    |> validate_instruction()
    |> put_change(:public_id, Apiary.PublicId.generate(@prefix))
    |> put_change(:take_in, 1)
    |> check_constraint(:url, name: :work_items_url_check)
    |> check_constraint(:title, name: :work_items_title_check)
    |> check_constraint(:collection_title, name: :work_items_collection_title_check)
    |> check_constraint(:target_system, name: :work_items_target_check)
    |> check_constraint(:target_system, name: :work_items_target_shape_check)
    |> check_constraint(:target_path, name: :work_items_target_pair_check)
    |> check_constraint(:target_collection_external_ref,
      name: :work_items_target_collection_check
    )
    |> check_constraint(:target_collection_external_ref,
      name: :work_items_target_collection_external_ref_check
    )
    |> check_constraint(:first_instruction, name: :work_items_first_instruction_check)
    |> unique_constraint(:number, name: :work_items_workspace_id_number_index)
    |> unique_constraint(:place_name, name: :work_items_organisation_id_place_name_index)
    |> foreign_key_constraint(:owner_id, name: :work_items_owner_id_fkey)
    |> foreign_key_constraint(:connection_id, name: :work_items_connection_id_fkey)
  end

  # take_in_again_changeset/2 is the changeset of a take in again of an ended work item:
  # the ticket's current record and the connection it came through, the ticket's title
  # and address and its collection's title as that record and its collection hold them
  # now, and the target, the owner and the first instruction of this take in, each within
  # the bounds `take_in_changeset/2` holds, with the take in counted one more. Its adapter
  # and its ref stay: they are the key the work item was found by. No member has the work
  # item after it. The state, who took it
  # in and when, the ended fields and a move to another workspace are the caller's to put.
  # A work item taken in from a change request has no ticket record: its changeset has no
  # `item_id`.
  @doc false
  @spec take_in_again_changeset(t, map) :: Ecto.Changeset.t()
  def take_in_again_changeset(%__MODULE__{take_in: take_in} = work_item, attrs)
      when is_integer(take_in) do
    ticket = if work_item.source_change_request_id, do: [], else: [:item_id]

    work_item
    |> cast(
      attrs,
      [
        :connection_id,
        :url,
        :title,
        :collection_title,
        :target_collection_external_ref,
        :target_system,
        :target_path,
        :owner_id,
        :first_instruction
      ] ++ ticket,
      empty_values: [nil]
    )
    |> validate_required([:connection_id, :url, :title, :collection_title, :owner_id] ++ ticket)
    |> validate_length(:url, max: @max_url, count: :codepoints)
    |> validate_format(:url, @url)
    |> validate_length(:title, min: 1, max: @max_title, count: :codepoints)
    |> validate_length(:collection_title, min: 1, max: @max_title, count: :codepoints)
    |> validate_target()
    |> validate_instruction()
    |> put_change(:take_in, take_in + 1)
    |> change(member_id: nil, member_since: nil)
    |> check_constraint(:url, name: :work_items_url_check)
    |> check_constraint(:title, name: :work_items_title_check)
    |> check_constraint(:collection_title, name: :work_items_collection_title_check)
    |> check_constraint(:target_system, name: :work_items_target_check)
    |> check_constraint(:target_system, name: :work_items_target_shape_check)
    |> check_constraint(:target_path, name: :work_items_target_pair_check)
    |> check_constraint(:target_collection_external_ref,
      name: :work_items_target_collection_check
    )
    |> check_constraint(:target_collection_external_ref,
      name: :work_items_target_collection_external_ref_check
    )
    |> check_constraint(:first_instruction, name: :work_items_first_instruction_check)
    |> unique_constraint(:number, name: :work_items_workspace_id_number_index)
    |> foreign_key_constraint(:owner_id, name: :work_items_owner_id_fkey)
    |> foreign_key_constraint(:connection_id, name: :work_items_connection_id_fkey)
    |> foreign_key_constraint(:item_id, name: :work_items_item_id_fkey)
  end

  # test_collection_title/0 is the `collection_title` of every test work item.
  @doc false
  @spec test_collection_title() :: String.t()
  def test_collection_title, do: @test_collection_title

  # test_changeset/2 is the changeset of a new test work item: the line a person typed as
  # its `title`, and its owner. The title is not blank and is within the title's bounds.
  # It has no character that `Apiary.Names.validate_characters/3` refuses with
  # `lines: :crlf` (`validate_text/2`). The changeset has `test` set,
  # `test_collection_title/0` as its collection's title, a fresh public id and take in 1.
  # It has no ticket, no connection, no adapter and no target, whatever
  # `attrs` holds, in every domain. A second live test work item of the workspace is an
  # error on `test`. The workspace, the number, the place's name, the state and who took it
  # in, and when, are the caller's to put.
  @doc false
  @spec test_changeset(t, map) :: Ecto.Changeset.t()
  def test_changeset(%__MODULE__{} = work_item, attrs) do
    work_item
    |> cast(attrs, [:title, :owner_id], empty_values: [nil])
    |> validate_required([:title, :owner_id])
    |> validate_length(:title, min: 1, max: @max_title, count: :codepoints)
    |> validate_change(:title, fn :title, line ->
      if Apiary.Names.blank?(line),
        do: [title: {"can't be blank", validation: :required}],
        else: []
    end)
    |> validate_text(:title)
    |> put_change(:test, true)
    |> put_change(:collection_title, @test_collection_title)
    |> put_change(:public_id, Apiary.PublicId.generate(@prefix))
    |> put_change(:take_in, 1)
    |> check_constraint(:title, name: :work_items_title_check)
    |> check_constraint(:test, name: :work_items_test_check)
    |> unique_constraint(:test, name: :work_items_workspace_id_live_test_index)
    |> unique_constraint(:number, name: :work_items_workspace_id_number_index)
    |> unique_constraint(:place_name, name: :work_items_organisation_id_place_name_index)
    |> foreign_key_constraint(:owner_id, name: :work_items_owner_id_fkey)
  end

  # The target: its collection ref, 1 to `@max_external_ref` code points, or none for a
  # work item without one; its address both its system and its path, or neither, and
  # only with a ref, the system a host name's characters, and the path 1 to
  # `@max_target_path` code points. Whether a work item needs a target, and what else its
  # address must be, are its workspace's domain's rules, which Take in checks
  # (`Apiary.Lingo.Domain`).
  defp validate_target(changeset) do
    changeset =
      validate_length(changeset, :target_collection_external_ref,
        min: 1,
        max: @max_external_ref,
        count: :codepoints
      )

    case {get_field(changeset, :target_system), get_field(changeset, :target_path)} do
      {nil, nil} ->
        changeset

      {nil, _path} ->
        add_error(changeset, :target_system, "can't be blank", validation: :required)

      {_system, nil} ->
        add_error(changeset, :target_path, "can't be blank", validation: :required)

      {_system, _path} ->
        changeset
        |> validate_required(:target_collection_external_ref)
        |> validate_format(:target_system, @system)
        |> validate_length(:target_path, min: 1, max: @max_target_path, count: :codepoints)
    end
  end

  # The first instruction: at most `@max_instruction` code points. It has no character
  # that `Apiary.Names.validate_characters/3` refuses with `lines: :crlf`. So a work item
  # taken in can always be given to its run as it was written.
  defp validate_instruction(changeset) do
    changeset
    |> validate_length(:first_instruction, max: @max_instruction, count: :codepoints)
    |> validate_text(:first_instruction)
  end

  # A typed text that `Apiary.Names.refused?/2` refuses with `lines: :crlf` is an error.
  # Tab, line feed and carriage return pass. A control character (Cc) is the error
  # `must not contain control characters`. A format character (Cf), U+2028 or U+2029 is
  # the error `must not contain invisible characters`. Text that is not UTF-8 has both.
  defp validate_text(changeset, field) do
    validate_change(changeset, field, fn ^field, text ->
      kinds = refused_kinds(text)

      for {kind, message} <- [
            control: dgettext_noop("errors", "must not contain control characters"),
            invisible: dgettext_noop("errors", "must not contain invisible characters")
          ],
          kind in kinds,
          do: {field, message}
    end)
  end

  defp refused_kinds(text) do
    cond do
      not String.valid?(text) ->
        [:control, :invisible]

      Apiary.Names.refused?(text, lines: :crlf) ->
        for char <- String.codepoints(text),
            Apiary.Names.refused?(char, lines: :crlf),
            uniq: true,
            do: if(Regex.match?(~r/\p{Cc}/u, char), do: :control, else: :invisible)

      true ->
        []
    end
  end
end
