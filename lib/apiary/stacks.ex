defmodule Apiary.Stacks do
  # The stacks of an organisation (`Apiary.Stacks.Stack`): harness documents, the
  # contents of the `harness` section of qory's format written in YAML
  # (`Apiary.Stacks.Document`), set at five levels, a run's workflow, and the harness
  # choices a run's walk follows (`Apiary.Harnesses.Walk`). A row may set only the
  # workflow.
  #
  # ## A run's workflow
  #
  # An explore run the stage runner did not queue has the workflow of the one row with a
  # workflow at the run's places, its workspace and its target (`workflow_for/2`). With no
  # such row and the workflow model off, it has the first workflow of the first stage of
  # the workspace's current process version. With two or more rows, or with no row and
  # no version, the run has no workflow and no harness, whatever the levels have. A
  # stage's run has its stage entry's workflow (`Apiary.Stages.run_workflow/1`), with or
  # without a row. The walk reads no document of a row with a workflow.
  #
  # ## The harness choices
  #
  # A `choice` is on a row with no workflow, at one of three places, each with its
  # document: a target's row, the stack chosen for that target (`target_choice/2`); the
  # workspace's row, the workspace's choice (`choice/1`); the organisation's row, the
  # harness it shares with every workspace (`shared/1`). The choice `:qory` is the Qory
  # harness, with the document that extends the harness of the workspace's type
  # (`Apiary.Lingo.Domain.definition/1`) at the workspace's stack
  # (`Apiary.Organisations.Workspace.qory_stack/1`); `:repository` a harness repository or a stack of
  # one, with the document that extends it. The row's version (`Apiary.Stacks.Stack`)
  # gives the `ref` a run reads the base at (`version_ref/3`); a row with no version is
  # read at its document's `ref`. `chosen_for/4` reads the choice for a run, and
  # `Apiary.Stacks.Sources.choose/3` and `Apiary.Stacks.Sources.choose_target/3` save one.
  #
  # ## Writes
  #
  # `put_stack/3` and `delete_stack/1` set and remove the stack at one place. They check no
  # access and write no audit entry. Tests call them, the demo (`mix apiary.demo.console`)
  # calls `put_stack/3`, and Workspace settings › Harness calls both through
  # `Apiary.Stacks.Sources.save/3`, which asks `harness.save`, the access action for a
  # save, first. A new workspace's harness calls `put_stack/4` through
  # `Apiary.Stacks.Sources.save_start/3` and `save_qory_start/2`, after the checks of
  # `Apiary.Organisations.create_workspace_from_template/3` or
  # `create_workspace_of_kind/3`. A write records the person who saved the value and, in
  # `owner_organisation_id`, the option `owner:` where the caller gives it, as
  # `save_start/3` does with the shared row's owner, else the organisation of the scope:
  # the scope's organisation when the scope reaches it through a membership there alone
  # (`saved_by/1`), and the instance's organisation for an instance admin who reaches it
  # any other way. A scope with neither, such as the instance acting by itself, saves
  # nothing (`{:error, :forbidden}`).
  #
  # ## Refused on save
  #
  # `harness`: a harness document under the save rules of `Apiary.Stacks.Document`, or
  # nil at a place with a workflow. `workflow`: a lower-case letter, then up to 54
  # lower-case letters, digits and hyphens. `access`: `:read` or `:write` at a place with
  # a workflow, nil at any place. `choice`: `:qory` or `:repository` at a place with no
  # workflow and with a document, nil at any place. `version_kind`: only with a choice,
  # `:branch`, `:tag` and `:commit` under either choice, `:workspace` only at a target;
  # `version_name` with `:branch`, `:tag` and `:commit` alone. Each refusal is a changeset error on its
  # field.
  #
  # ## Locks
  #
  # A write takes the row of its place `FOR UPDATE`, when there is one; two first writes
  # at one place meet at the unique index, and the second is a changeset error on
  # `harness`. A read for a run takes no lock.
  @moduledoc false

  use Gettext, backend: ApiaryWeb.Gettext

  import Ecto.Changeset
  import Ecto.Query, warn: false

  alias Apiary.{Edition, Repo}
  alias Apiary.Accounts.Scope
  alias Apiary.Harnesses.Reader
  alias Apiary.Harnesses.Qory
  alias Apiary.Organisations.{Membership, Organisation, Workspace}
  alias Apiary.Runs.Target
  alias Apiary.Stacks.{Document, Resolution, Stack}

  @workflow ~r/\A[a-z][a-z0-9-]{0,54}\z/
  @access_without_workflow dgettext_noop("errors", "is recorded only at a place with a workflow")

  @typedoc """
  A place a stack is set at: the organisation's default, the workspace, or a target,
  each of the last two with or without a workflow.
  """
  @type place ::
          {:organisation, Organisation.t()}
          | {:workspace, Workspace.t()}
          | {:workspace, Workspace.t(), String.t()}
          | {:target, Target.t()}
          | {:target, Target.t(), String.t()}

  ## Reading

  @doc false
  # workflow_for/2 is the workflow of an explore run of `workspace` at `target`, the work
  # item's (`Apiary.Lingo.Domain.target/0`), nil for none (`workflow/2`). A target no row
  # of the workspace has counts as none.
  @spec workflow_for(Workspace.t(), Apiary.Lingo.Domain.target() | nil) ::
          String.t() | nil
  def workflow_for(%Workspace{} = workspace, target),
    do: workflow(workspace, target_row(workspace, target))

  @doc false
  # workflow/2 is the workflow of the runs of `workspace` at `target`, a target row of
  # the workspace or nil for none: the workflow of the one row with a workflow at the
  # workspace level and, for a run with a target, the target level. With no such row and
  # the workflow model off, the first workflow of the first stage of the workspace's
  # current version (`Apiary.Stages.first_workflow/1`), read without inserting a version;
  # nil for a workspace with no version, and nil with the model on. Nil for two or more
  # rows, whatever their workflows. Read without a lock.
  @spec workflow(Workspace.t(), Target.t() | nil) :: String.t() | nil
  def workflow(%Workspace{} = workspace, target) do
    case resolve_workflow(workspace, target) do
      {:ok, workflow} -> workflow
      {:none, _cause} -> nil
    end
  end

  @doc false
  # workflow_or_cause/2 is `workflow_for/2` with the cause where it is nil: `{:ok,
  # workflow}`, or `{:none, cause}`, with `:many_stacks` for two or more rows with a
  # workflow at the run's places; `:no_stage_run` for no such row with the workflow model
  # on, where the stage runner did not queue the run; `:no_process` for no such row and no
  # current version with the model off; and `:no_first_workflow` for no such row and a
  # current version whose first stage has no workflow. Read without a lock.
  @spec workflow_or_cause(Workspace.t(), Apiary.Lingo.Domain.target() | nil) ::
          {:ok, String.t()}
          | {:none, :many_stacks | :no_stage_run | :no_process | :no_first_workflow}
  def workflow_or_cause(%Workspace{} = workspace, target),
    do: resolve_workflow(workspace, target_row(workspace, target))

  defp resolve_workflow(workspace, target) do
    case workflow_rows(workspace, target) do
      [%{workflow: workflow}] -> {:ok, workflow}
      [] -> first_workflow(workspace)
      _two_or_more -> {:none, :many_stacks}
    end
  end

  # With no row with a workflow: the first workflow of the first stage of the workspace's
  # current version, read without inserting a version, with the workflow model off.
  defp first_workflow(workspace) do
    if Apiary.Stages.on?() do
      {:none, :no_stage_run}
    else
      case Apiary.Processes.current_or_nil(workspace) do
        nil ->
          {:none, :no_process}

        version ->
          case Apiary.Stages.first_workflow(version) do
            nil -> {:none, :no_first_workflow}
            workflow -> {:ok, workflow}
          end
      end
    end
  end

  @doc false
  # recorded_access/3 is the access level recorded for a run of `workspace` at `target`,
  # the work item's (`Apiary.Lingo.Domain.target/0`), nil for none. Read without a lock,
  # when the walk runs.
  #
  # For a run the stage runner did not queue, `workflow` is the name its walk reads by:
  # the `access` of the row `workflow/2` reads, nil where that row records none. `:read`
  # where that row's workflow is no longer `workflow`, or where no such row is left, so a
  # row of another workflow, or none, never gives this run's level.
  #
  # For a stage's run, `{:stage, workflow}`, with the workflow of its stage entry, which
  # needs no row: the lower level of the rows with that workflow at the run's places, nil
  # where no such row records a level or there is no such row. A row of another workflow
  # counts for nothing. The stage entry's `access` lowers the run's level at its claim
  # (`Apiary.Stages.limits/1`), not here.
  @spec recorded_access(
          Workspace.t(),
          Apiary.Lingo.Domain.target() | nil,
          String.t() | {:stage, String.t()}
        ) :: :read | :write | nil
  def recorded_access(%Workspace{} = workspace, target, {:stage, workflow})
      when is_binary(workflow) do
    levels =
      Repo.all(
        from s in Stack,
          where: s.organisation_id == ^workspace.organisation_id,
          where: s.workspace_id == ^workspace.id and s.workflow == ^workflow,
          where: ^in_place(target_row(workspace, target)),
          select: s.access
      )

    cond do
      :read in levels -> :read
      :write in levels -> :write
      true -> nil
    end
  end

  def recorded_access(%Workspace{} = workspace, target, workflow) when is_binary(workflow) do
    case workflow_row(workspace, target_row(workspace, target)) do
      %{workflow: ^workflow, access: access} -> access
      _changed_or_gone -> :read
    end
  end

  # The workflow and the access level of the one row with a workflow at the run's
  # places (`workflow/2`), nil for none or for two or more.
  defp workflow_row(%Workspace{} = workspace, target) do
    case workflow_rows(workspace, target) do
      [row] -> row
      _none_or_several -> nil
    end
  end

  # At most two of the rows with a workflow at the run's places.
  defp workflow_rows(%Workspace{} = workspace, target) do
    Repo.all(
      from s in Stack,
        where: s.organisation_id == ^workspace.organisation_id,
        where: s.workspace_id == ^workspace.id and not is_nil(s.workflow),
        where: ^in_place(target),
        select: %{workflow: s.workflow, access: s.access},
        limit: 2
    )
  end

  # The rows at a run's places: its workspace and `target`, a target row or nil for none.
  defp in_place(%Target{id: id}), do: dynamic([s], is_nil(s.target_id) or s.target_id == ^id)
  defp in_place(nil), do: dynamic([s], is_nil(s.target_id))

  @doc false
  # choice/1 is the row of `workspace`'s harness choice (the moduledoc), nil for none.
  # Read without a lock.
  @spec choice(Workspace.t()) :: Stack.t() | nil
  def choice(%Workspace{id: id, organisation_id: organisation_id}) do
    Repo.one(
      from s in Stack,
        where: s.organisation_id == ^organisation_id and s.workspace_id == ^id,
        where: is_nil(s.target_id) and is_nil(s.workflow) and not is_nil(s.choice)
    )
  end

  @doc false
  # shared/1 is the row of the harness `organisation` shares with every workspace (the
  # moduledoc), nil for none. Read without a lock.
  @spec shared(Organisation.t()) :: Stack.t() | nil
  def shared(%Organisation{id: organisation_id}) do
    Repo.one(
      from s in Stack,
        where: s.organisation_id == ^organisation_id and is_nil(s.workspace_id),
        where: is_nil(s.target_id) and is_nil(s.workflow) and not is_nil(s.choice)
    )
  end

  @doc false
  # target_choice/2 is the row of the stack chosen for `target` of `workspace`, a target
  # (`Apiary.Lingo.Domain.target/0`) or a target row, nil for none. Read without a lock.
  @spec target_choice(Workspace.t(), Target.t() | Apiary.Lingo.Domain.target()) ::
          Stack.t() | nil
  def target_choice(%Workspace{} = workspace, %Target{id: target_id}) do
    Repo.one(
      from s in Stack,
        where: s.organisation_id == ^workspace.organisation_id,
        where: s.workspace_id == ^workspace.id and s.target_id == ^target_id,
        where: is_nil(s.workflow) and not is_nil(s.choice)
    )
  end

  def target_choice(%Workspace{} = workspace, %{collection_external_ref: _ref} = target) do
    case target_row(workspace, target) do
      %Target{} = row -> target_choice(workspace, row)
      nil -> nil
    end
  end

  @doc false
  # chosen_for/4 is the harness choice an explore run of `workflow` of `workspace` of
  # `organisation` at `target` (`Apiary.Lingo.Domain.target/0`) or nil for none, takes, in
  # this order:
  #
  #   * the stack chosen for the target: `{:chosen, resolution}`;
  #   * the workspace's choice, else the organisation's shared one: `{:chosen,
  #     resolution}`;
  #   * `:none`.
  #
  # The resolution is the one row's document at its level, its owner and whether the run
  # hides it, as `Apiary.Stacks.Resolution` reads a row, with the `ref` of the row's
  # version (`version_ref/3`), nil for a row with no version. The walk reads the target's
  # harness file before any of them (`Apiary.Harnesses.Walk`). Read without a lock.
  @spec chosen_for(
          Organisation.t(),
          Workspace.t(),
          Apiary.Lingo.Domain.target() | nil,
          String.t()
        ) :: {:chosen, Resolution.t()} | :none
  def chosen_for(%Organisation{} = organisation, %Workspace{} = workspace, target, workflow)
      when is_binary(workflow) do
    target_row = target_row(workspace, target)
    by_target = target_row && target_choice(workspace, target_row)

    cond do
      by_target ->
        {:chosen, resolved(organisation, workspace, target_row.id, workflow, by_target)}

      row = choice(workspace) || shared(organisation) ->
        {:chosen, resolved(organisation, workspace, nil, workflow, row)}

      true ->
        :none
    end
  end

  # The resolution of the one choice row `row` for a run (`Apiary.Stacks.Resolution`),
  # with the `ref` of its version.
  defp resolved(organisation, workspace, target_id, workflow, %Stack{} = row) do
    {:ok, resolution} =
      Resolution.resolve(%{
        stacks: [row],
        organisation_id: organisation.id,
        workspace_id: workspace.id,
        target_id: target_id,
        workflow: workflow
      })

    {ref, kind} =
      if row.version_kind,
        do: {version_ref(row, workspace, organisation), ref_kind(row, workspace, organisation)},
        else: {nil, nil}

    %{resolution | ref: ref, ref_kind: kind, qory: row.choice == :qory}
  end

  @doc false
  # workspace_harness/2 is the row of the harness of `workspace`: its choice, else the
  # harness `organisation` shares; nil for none, where its runs take the Qory harness at
  # its default branch. Read without a lock.
  @spec workspace_harness(Workspace.t(), Organisation.t()) :: Stack.t() | nil
  def workspace_harness(%Workspace{} = workspace, %Organisation{} = organisation),
    do: choice(workspace) || shared(organisation)

  @doc false
  # version_ref/3 is the `ref` a run reads the base of `row`'s document at, by the row's
  # version (`Apiary.Stacks.Stack`), for a run of `workspace` of `organisation`:
  #
  #   * no version: the document's `ref`, nil for a document with no base or no `ref`;
  #   * `:branch`, `:tag` and `:commit`: the name, or the full commit id;
  #   * `:workspace`: the `ref` of the workspace's harness (`workspace_harness/2`), that
  #     of the Qory harness at its default branch for none
  #     (`Apiary.Harnesses.Qory.default_branch/0`). A row whose choice and address differ
  #     from those of the workspace's harness reads its document's `ref`: a save that
  #     wrote it while the workspace changed harness wrote the old harness.
  #
  # Read without a lock.
  @spec version_ref(Stack.t(), Workspace.t() | nil, Organisation.t() | nil) :: String.t() | nil
  def version_ref(%Stack{version_kind: kind, harness: harness}, _workspace, _organisation)
      when kind == nil,
      do: document_ref(harness)

  def version_ref(%Stack{version_kind: kind, version_name: name}, _workspace, _organisation)
      when kind in [:branch, :tag, :commit],
      do: name

  def version_ref(%Stack{version_kind: :workspace} = row, workspace, organisation) do
    harness = workspace_harness(workspace, organisation)

    if harness_repository(row) == harness_repository(harness) do
      case harness do
        # A workspace's or an organisation's row has no `:workspace` version.
        %Stack{version_kind: :workspace} -> nil
        %Stack{} -> version_ref(harness, workspace, organisation)
        nil -> Qory.default_branch()
      end
    else
      document_ref(row.harness)
    end
  end

  # Whether the `ref` that `version_ref/3` gives for `row` is a `:branch`, a `:tag` or a
  # `:commit`, by the same steps; nil where that `ref` is the document's.
  defp ref_kind(%Stack{version_kind: kind}, _workspace, _organisation)
       when kind in [:branch, :tag, :commit],
       do: kind

  defp ref_kind(%Stack{version_kind: :workspace} = row, workspace, organisation) do
    harness = workspace_harness(workspace, organisation)

    if harness_repository(row) == harness_repository(harness) do
      case harness do
        %Stack{version_kind: :workspace} -> nil
        %Stack{} -> ref_kind(harness, workspace, organisation)
        nil -> :branch
      end
    end
  end

  defp ref_kind(%Stack{}, _workspace, _organisation), do: nil

  # The choice and the address of the harness a row's document extends, the Qory
  # harness for no row.
  defp harness_repository(nil), do: {:qory, Qory.git()}

  defp harness_repository(%Stack{choice: choice, harness: harness}) do
    case is_binary(harness) && Reader.document(harness) do
      {:ok, %{"extends" => %{"git" => git}}} -> {choice, git}
      _none -> {choice, nil}
    end
  end

  # The `ref` of the base the document `harness` extends, nil for none.
  defp document_ref(harness) do
    case is_binary(harness) && Reader.document(harness) do
      {:ok, %{"extends" => %{"ref" => ref}}} when is_binary(ref) -> ref
      _none -> nil
    end
  end

  # The target row of the workspace of `target`, by its adapter and collection ref, nil
  # for none.
  defp target_row(_workspace, nil), do: nil

  defp target_row(%Workspace{} = workspace, %{collection_external_ref: _ref} = target) do
    Repo.one(
      from t in Target.by_key(workspace.id, target),
        where: t.organisation_id == ^workspace.organisation_id
    )
  end

  ## Writing

  @doc false
  # put_stack/4 sets the harness document at `place` to `harness`, nil for none at a
  # place with a workflow, replacing what the place had, saved by the scope's person and
  # owned by the organisation `owner/1` returns for the scope. `opts`: `access`, the
  # access level recorded for the runs of the place's workflow, `:read` or `:write`, nil
  # for none (the default); and `choice`, the harness choice at a place with no workflow
  # (the moduledoc), nil for none (the default), so a write there without one removes
  # the choice. `{:ok, stack}`; `{:error, :forbidden}` when `owner/1` returns nil; or
  # `{:error, changeset}` with the reason on its field. `version`, `{kind, name}`, is the
  # version of a choice (`Apiary.Stacks.Stack`), nil for none (the default). `owner` is
  # the organisation that owns the row, in place of `owner/1`'s answer. `workflow_name`
  # is the name the harness gives the place's workflow, nil for none (the default),
  # bounded where it is read (`Apiary.Harnesses.Reader.workflow_name/2`). It
  # checks no access (the moduledoc).
  @spec put_stack(Scope.t(), place, term, keyword) ::
          {:ok, Stack.t()} | {:error, Ecto.Changeset.t() | :forbidden}
  def put_stack(%Scope{organisation: %Organisation{}} = scope, place, harness, opts \\ []) do
    columns = columns(place)
    user_id = scope.user && scope.user.id

    case Keyword.get_lazy(opts, :owner, fn -> owner(scope) end) do
      owner when is_binary(owner) ->
        Repo.transact(fn ->
          current = lock_row(columns)

          {kind, name} = Keyword.get(opts, :version) || {nil, nil}

          changes =
            Map.merge(columns, %{
              harness: harness,
              access: Keyword.get(opts, :access),
              workflow_name: Keyword.get(opts, :workflow_name),
              choice: Keyword.get(opts, :choice),
              version_kind: kind,
              version_name: name,
              owner_organisation_id: owner,
              updated_by_id: user_id
            })

          changes = if current, do: changes, else: Map.put(changes, :created_by_id, user_id)

          (current || %Stack{})
          |> changeset(changes)
          |> Repo.insert_or_update()
        end)

      nil ->
        {:error, :forbidden}
    end
  end

  @doc false
  # delete_stack/1 removes the stack at `place`, so the next level applies. `{:ok,
  # stack}`, as it was, or `{:error, :not_found}` for a place with none. It checks no
  # access (the moduledoc).
  @spec delete_stack(place) :: {:ok, Stack.t()} | {:error, :not_found}
  def delete_stack(place) do
    columns = columns(place)

    Repo.transact(fn ->
      case lock_row(columns) do
        %Stack{} = current -> Repo.delete(current)
        nil -> {:error, :not_found}
      end
    end)
  end

  @doc false
  # saved_by/1 is the scope's organisation when the scope's membership is in it and the
  # scope reaches it through that membership alone (`reach` nil or `:membership`), else
  # nil: the first answer of `owner/1`.
  @spec saved_by(Scope.t()) :: Ecto.UUID.t() | nil
  def saved_by(%Scope{
        organisation: %Organisation{id: id},
        membership: %Membership{organisation_id: id},
        reach: reach
      })
      when reach in [nil, :membership],
      do: id

  def saved_by(%Scope{}), do: nil

  # The organisation that owns a harness document the person of `scope` saves: the
  # scope's organisation for a member who reaches it through that membership
  # (`saved_by/1`), else the instance's organisation for an instance admin, else nil.
  defp owner(scope) do
    with nil <- saved_by(scope) do
      if Apiary.Access.instance_admin?(scope), do: Edition.instance_organisation_id()
    end
  end

  # The columns of a place: its organisation, workspace, target and workflow.
  defp columns({:organisation, %Organisation{id: id}}),
    do: %{organisation_id: id, workspace_id: nil, target_id: nil, workflow: nil}

  defp columns({:workspace, %Workspace{} = workspace}), do: columns(workspace, nil, nil)

  defp columns({:workspace, %Workspace{} = workspace, workflow}),
    do: columns(workspace, nil, workflow)

  defp columns({:target, %Target{} = target}), do: columns(target, target.id, nil)

  defp columns({:target, %Target{} = target, workflow}),
    do: columns(target, target.id, workflow)

  defp columns(%Workspace{id: id, organisation_id: organisation_id}, target_id, workflow),
    do: %{
      organisation_id: organisation_id,
      workspace_id: id,
      target_id: target_id,
      workflow: workflow
    }

  defp columns(%Target{} = target, target_id, workflow),
    do: %{
      organisation_id: target.organisation_id,
      workspace_id: target.workspace_id,
      target_id: target_id,
      workflow: workflow
    }

  # The stack at the place of `columns`, held `FOR UPDATE`, or nil.
  defp lock_row(columns) do
    query =
      from s in Stack, where: s.organisation_id == ^columns.organisation_id, lock: "FOR UPDATE"

    [:workspace_id, :target_id, :workflow]
    |> Enum.reduce(query, fn name, query ->
      case Map.fetch!(columns, name) do
        nil -> where(query, [s], is_nil(field(s, ^name)))
        value -> where(query, [s], field(s, ^name) == ^value)
      end
    end)
    |> Repo.one()
  end

  # The changes, checked against the rules of the moduledoc.
  defp changeset(%Stack{} = row, changes) do
    fields = [
      :harness,
      :workflow,
      :workflow_name,
      :access,
      :choice,
      :version_kind,
      :version_name
    ]

    row
    |> change(Map.drop(changes, fields))
    |> cast(changes, fields)
    |> validate_harness_or_workflow()
    |> validate_access()
    |> validate_choice()
    |> validate_version()
    |> validate_change(:harness, fn :harness, value ->
      for error <- Document.errors(value), do: {:harness, error}
    end)
    |> validate_format(:workflow, @workflow)
    |> check_constraint(:harness, name: :stacks_harness_or_workflow, message: "can't be blank")
    |> check_constraint(:harness, name: :stacks_harness_size, message: "is too long")
    |> check_constraint(:access, name: :stacks_access_check, message: @access_without_workflow)
    |> check_constraint(:choice, name: :stacks_choice_check, message: "is invalid")
    |> check_constraint(:version_kind, name: :stacks_version_check, message: "is invalid")
    |> unique_constraint(:harness, name: :stacks_place_index)
  end

  # A row sets a harness document, a workflow or a choice, or more than one. A value that
  # did not cast has the error "is invalid" already.
  defp validate_harness_or_workflow(changeset) do
    if is_nil(get_field(changeset, :harness)) and is_nil(get_field(changeset, :workflow)) and
         is_nil(get_field(changeset, :choice)) and
         not Keyword.has_key?(changeset.errors, :harness),
       do: add_error(changeset, :harness, "can't be blank", validation: :required),
       else: changeset
  end

  # A choice only at a place with no workflow, and only with its document.
  defp validate_choice(changeset) do
    cond do
      is_nil(get_field(changeset, :choice)) ->
        changeset

      get_field(changeset, :workflow) != nil ->
        add_error(changeset, :choice, "is invalid")

      is_nil(get_field(changeset, :harness)) and not Keyword.has_key?(changeset.errors, :harness) ->
        add_error(changeset, :harness, "can't be blank", validation: :required)

      true ->
        changeset
    end
  end

  # A version only with a choice, each kind under its choice and with its name (the
  # moduledoc).
  defp validate_version(changeset) do
    kind = get_field(changeset, :version_kind)
    choice = get_field(changeset, :choice)
    named? = is_binary(get_field(changeset, :version_name))

    valid? =
      case kind do
        nil -> not named?
        kind when kind in [:branch, :tag, :commit] -> choice != nil and named?
        :workspace -> workspace_version?(changeset, choice, named?)
      end

    if valid? or Keyword.has_key?(changeset.errors, :version_kind),
      do: changeset,
      else: add_error(changeset, :version_kind, "is invalid")
  end

  defp workspace_version?(changeset, choice, named?),
    do: choice != nil and get_field(changeset, :target_id) != nil and not named?

  # An access level only at a place with a workflow.
  defp validate_access(changeset) do
    if get_field(changeset, :access) && is_nil(get_field(changeset, :workflow)),
      do: add_error(changeset, :access, @access_without_workflow),
      else: changeset
  end
end
