defmodule Apiary.Audit do
  @moduledoc """
  The audit trail: what people, access keys and the instance did to what Qory
  Apiary holds. Every change leaves one entry (`Apiary.Audit.Entry`): who, which action, on what,
  when, from where, and the fields it changed as they were and as they are. A member's
  answer, comment or reply leaves two entries: the move's, `work_item.answer`, and
  `artifact.write`, an audit action that no role takes, for the artifact version it
  writes. A comment, a reply and a
  send of the comments ask `work_item.review_comment` (`Apiary.Access`) and write
  the entry `work_item.answer`. The trail is not the record: the
  record is what runs did (their events, their log), the trail is what was done to Qory
  Apiary. The events the gateway posts are the record and leave no entry.

  ## Written with the change

  The context function that asked `Apiary.Access.authorize/3` writes the entry with
  `record/6`, in the same transaction as the change: a change that commits has its entry,
  and one that is refused or rolls back has none. `record/6` takes the step of an
  `Ecto.Multi`, or the repository inside `Apiary.Repo.transact/1`:

      Repo.transact(fn ->
        with :ok <- Access.authorize(scope, :"workspace.rename", workspace),
             {:ok, renamed} <- Repo.update(changeset),
             {:ok, _entry} <-
               Audit.record(Repo, scope, :"workspace.rename", renamed,
                 Audit.changed(workspace, renamed, [:name])
               ) do
          {:ok, renamed}
        end
      end)

  **The actor** is the scope's: a person (their user id), an access key (its row id), or
  the instance (`Apiary.Accounts.Scope.for_instance/2`), for a job no person enqueued.
  **The action** is one of `Apiary.Access.actions/0`. **The subject** is the row acted
  on, of a kind the trail knows (`subject_kinds/0`): an organisation, a workspace, a
  membership, an invitation, an access key, a node, a run, a target, a rule, a stored
  secret or a variable, and the rows of the edition's kinds
  (`c:Apiary.Edition.subject_kinds/0`). It gives
  the entry its organisation and workspace: none for what the organisation itself owns, a
  membership among it. **From
  where** is the scope's `origin`: the request's address and client, or the job's
  worker. **Before and after** are the changed fields (`changed/3`), and `details` what
  else the entry says, as JSON maps. They never hold a secret, and never a person's name
  or email address: a person is named by their user id, and a page looks the account up
  when it shows them. Two actions have one exception, `details.identity`:
  `provider.write` (a change of a model provider's keys) and `model_key.refresh` (a refresh
  of a ChatGPT sign-in) keep the identity line of the key as it was when the entry was
  written (`Apiary.ModelKeys.Identity`), and `details.label`, the name a person gave the
  key, where it has one, so that an Activity line keeps its text; a change of a provider's
  default key keeps those of the key that was the default too, `details.from_identity` and
  `details.from_label`. The line is the provider's name, and after a middle dot the email
  of the ChatGPT account of a sign-in, or the last 4 characters of a pasted key or of the
  account id, never the key or a token. The email is the vendor account's, not an account
  of Qory Apiary; the entry keeps it as long as it keeps the rest. The edition may add to
  `details` as each entry is written (`c:Apiary.Edition.audit_details/3`), such as how the
  actor reached the organisation, which the entry keeps after that way is gone.

  ## What is audited

  Every action of `Apiary.Access` that changes something (`audited?/1`); the others are
  listed with the reason by `not_audited/0`: reads, and the server contract's calls. What
  the application removes by itself is audited too, by the action that removes
  it: an expired invitation deleted when a new one goes to its address, and one whose
  email could not be delivered, are each an `invitation.revoke` by the person who sent
  the new invitation, `details.reason` `expired` or `undelivered` (the latter naming the
  entry that counted the sending it undoes, `details.entry_id`), and an invitation
  expired for 30 days, which the daily sweep deletes, an `invitation.revoke` by the
  instance with the reason `expired`. A release command run on the instance's machine that
  makes an account an owner of the instance's organisation, or an owner of it a member, is
  an `instance_admin.grant` or an `instance_admin.revoke` in that organisation's trail, by
  the instance. A password link, which an instance admin or a release command makes for an
  account (`Apiary.Accounts.build_password_link/3`), is an `account.password_link` in that
  organisation's trail too, by the person or the instance, naming the account by user id
  and never holding the link. Saving the instance's mail settings, sending their test link
  again and turning them on (`Apiary.Mail.save_settings/3`, `resend_test_link/2`,
  `turn_on/2`) are an `instance.mail_save`, an `instance.mail_resend` and an
  `instance.mail_on` there, by the instance admin, never holding the password. Setting the
  product's name (`Apiary.ProductName.rename/2`) is an `instance.rename` there, by the
  instance admin, with the name before and after, nil for none. Saving the instance's
  settings (`Apiary.InstanceConfig.save/3`) is an `instance.configure` there, by the
  instance admin, with the values before and after. Saving the support address
  (`Apiary.SupportAddress.save/2`) is an `instance.support_save` there, by the instance
  admin, with the address before and after: an https address without its query string or
  fragment, an email address only as `"email"`. Connecting an application, changing and
  removing it (`Apiary.ConnectedApplications`) are a `connected_application.create`, a
  `connected_application.edit` and a `connected_application.delete` there, by the instance
  admin, with its key's fingerprint alone. A new
  organisation's trail begins with the entry of its creation,
  `organisation.create` or the edition's action for it
  (`Apiary.Organisations.build_organisation/2`). An edition's actions leave their entries
  the same way, and what the edition changes in the core's transactions is an entry of
  the edition's actions. A person who deletes their account leaves the organisations they were
  in: each membership's end is a `member.remove` there, by the person, `details.reason`
  `account_deleted`; the account itself belongs to no organisation and has no entry. A workspace's deletion, its cancelling and its purge are
  entries of the organisation, with no workspace, so they outlive it; an organisation's
  purge deletes its trail with it. The record's retention is not a change to Qory
  Apiary and writes a separate record (`Apiary.Retention.RetentionRun`); a run marked lost is
  the record's too.

  ## Append-only

  Nothing in the application changes or deletes an entry but its retention, `prune/2`, and
  the purge of a deleted workspace or organisation (`Apiary.Deletion`), whose entries go
  with it: the trail keeps an organisation's entries for `retention_days/0` days, an
  instance setting, and a daily job per organisation (`Apiary.Audit.PruneJob`) deletes the
  older ones. The setting is `AUDIT_RETENTION_DAYS`, or the value saved in Instance
  settings › Configuration (`Apiary.InstanceConfig`), from 30 days to the edition's
  ceiling (`c:Apiary.Edition.audit_retention_max_days/0`), 90 days in the core, and 90
  when neither sets it.
  The address and the client an entry came from are personal data kept for no longer,
  `address_retention_days/0`, after which the same job clears them and leaves the rest.
  Each prune that deleted entries is itself an entry, by the instance.

  ## Read

  The organisation's Activity page reads the trail with `list_entries/3`, for a reader who
  may `audit.read`, and looks up the names of what it shows with `names/2`. The security
  policy's history is the trail's entries of the policy's actions
  (`Apiary.Policy.list_changes/3`).
  """

  import Ecto.Query, warn: false

  alias Apiary.{Access, Repo}
  alias Apiary.AccessKeys.AccessKey
  alias Apiary.Accounts.{Scope, User}
  alias Apiary.Adapters.Collection
  alias Apiary.Audit.Entry
  alias Apiary.Harnesses.Assignment
  alias Apiary.Nodes.Node
  alias Apiary.Organisations.{Invitation, Membership, Organisation, Workspace}
  alias Apiary.Policy.Rule
  alias Apiary.Runs.{Run, Target}
  alias Apiary.Connections.{Connection, ServiceDefinition}
  alias Apiary.Integrations.Release
  alias Apiary.ModelChoices.ModelChoice
  alias Apiary.Secrets.Secret
  alias Apiary.TimeLimits.TimeLimit
  alias Apiary.Variables.Variable
  alias Apiary.WorkItems.WorkItem

  @subject_kinds %{
    Organisation => "organisation",
    Workspace => "workspace",
    Membership => "membership",
    Invitation => "invitation",
    AccessKey => "access_key",
    Node => "node",
    Run => "run",
    Target => "target",
    Rule => "rule",
    Secret => "secret",
    Variable => "variable",
    Connection => "connection",
    ModelChoice => "model_choice",
    TimeLimit => "time_limit",
    ServiceDefinition => "service_definition",
    Release => "integration_release",
    WorkItem => "work_item",
    Collection => "collection",
    Assignment => "harness_assignment"
  }

  @default_retention_days 90
  @default_address_retention_days 90
  @retention_min 30
  @page_size 50
  @remote_ip_max 45
  @user_agent_max 255
  @worker_max 120

  @typedoc """
  What an entry holds beyond who, what and when: `before` and `after`, the changed fields
  as they were and are, and `details`. Maps, with atom or string keys.
  """
  @type data :: %{
          optional(:before) => map | nil,
          optional(:after) => map | nil,
          optional(:details) => map | nil
        }

  @typedoc "A value of a step of an `Ecto.Multi`, or a function of the changes before it."
  @type in_multi(value) :: value | (map -> value)

  @typedoc "A page of entries, newest first: `more?` when an older page follows."
  @type page :: %{entries: [Entry.t()], page: pos_integer, more?: boolean}

  ## What is audited

  @doc """
  audited?/1 says whether `action` of `Apiary.Access` leaves an entry: every action but
  those of `not_audited/0`, so a new action is audited unless it says why not
  (`Apiary.Access.Action`, its `audited`). False for anything that is no action.
  """
  @spec audited?(Access.action()) :: boolean
  def audited?(action),
    do: action in Access.actions() and Access.action(action).audited == true

  @doc "audited_actions/0 is the actions of `Apiary.Access` that leave an entry."
  @spec audited_actions() :: [Access.action()]
  def audited_actions, do: Enum.filter(Access.actions(), &audited?/1)

  @doc """
  not_audited/0 is the actions of `Apiary.Access` that leave no entry, and why, in the
  order of `Apiary.Access.actions/0`: each says so itself (`Apiary.Access.Action`, its
  `audited`).
  """
  @spec not_audited() :: [{Access.action(), String.t()}]
  def not_audited do
    for name <- Access.actions(),
        %{audited: {:not, reason}} <- [Access.action(name)],
        do: {name, reason}
  end

  ## Writing

  @doc """
  record/6 writes the entry of a change: `scope` took `action` on `subject`, with `data`
  (`t:data/0`).

  Given an `Ecto.Multi`, it adds a step that writes the entry, and `scope`, `subject` and
  `data` may each be a function of the changes of the steps before it, for a subject the
  multi inserts. Given the repository, as inside `Apiary.Repo.transact/1`, it writes the
  entry at once: `{:ok, entry}`, or `{:error, changeset}` should the database refuse it,
  which rolls the change back with it.

  `opts`, with the repository only: `id:`, the entry's id, for a caller that must name the
  entry before it is written, as a policy change does in the run configurations it
  renders; a version 7 UUID, `Ecto.UUID.generate(version: 7, precision: :monotonic)`.
  `place: :organisation` makes the entry the organisation's, with no workspace, though
  its subject is a workspace: the deletion, the restoring and the purge of a workspace,
  whose entries must outlive the workspace's entries, which its purge deletes. `edition:`, the
  module whose `audit_details/3` is asked, `Apiary.Edition` unless said, for tests.

  Every entry's `details` pass once through the edition's
  `c:Apiary.Edition.audit_details/3`, which may add keys, such as how the actor
  reached the organisation; the core's answer adds none.

  Raises `ArgumentError` for an action that is not one of `Apiary.Access.actions/0`, a
  scope without an actor, a subject of a kind the trail does not know, or a subject of
  another organisation than the scope's: a mistake in the caller, never the caller's
  input.
  """
  @spec record(
          Ecto.Multi.t(),
          in_multi(Scope.t()),
          Access.action(),
          in_multi(struct),
          in_multi(data),
          []
        ) :: Ecto.Multi.t()
  @spec record(module, Scope.t(), Access.action(), struct, data, keyword) ::
          {:ok, Entry.t()} | {:error, Ecto.Changeset.t()}
  def record(multi_or_repo, scope, action, subject, data \\ %{}, opts \\ [])

  def record(%Ecto.Multi{} = multi, scope, action, subject, data, []) do
    step = {:audit, action, System.unique_integer([:positive])}

    Ecto.Multi.run(multi, step, fn repo, changes ->
      record(repo, value(scope, changes), action, value(subject, changes), value(data, changes))
    end)
  end

  def record(repo, %Scope{} = scope, action, subject, data, opts) when is_atom(repo) do
    edition = Keyword.get(opts, :edition, Apiary.Edition)
    entry = build(scope, action, subject, data || %{}, edition)

    entry =
      case Keyword.get(opts, :place) do
        :organisation -> %{entry | workspace_id: nil}
        nil -> entry
      end

    case Keyword.get(opts, :id) do
      nil -> repo.insert(entry)
      id -> repo.insert(%{entry | id: id})
    end
  end

  defp value(fun, changes) when is_function(fun, 1), do: fun.(changes)
  defp value(value, _changes), do: value

  @doc """
  changed/3 is the `before` and `after` of an edit: the `fields` whose values differ
  between `old` and `new`, each as it was and as it is, `%{before: %{field => old}, after:
  %{field => new}}`; nil when none differs, which is no change to record.
  """
  @spec changed(map, map, [atom]) :: %{before: map, after: map} | nil
  def changed(old, new, fields) when is_map(old) and is_map(new) and is_list(fields) do
    case Enum.reject(fields, &(Map.get(old, &1) == Map.get(new, &1))) do
      [] ->
        nil

      fields ->
        %{
          before: Map.new(fields, &{&1, Map.get(old, &1)}),
          after: Map.new(fields, &{&1, Map.get(new, &1)})
        }
    end
  end

  @doc """
  subject_kinds/0 is the schemas an entry may be about, each with the kind the entry
  records: the core's, and the edition's (`c:Apiary.Edition.subject_kinds/0`). Read once,
  and kept for the life of the node; a schema or a kind named twice raises
  `ArgumentError`, at boot (`boot!/0`).
  """
  @spec subject_kinds() :: %{module => String.t()}
  def subject_kinds do
    case :persistent_term.get({__MODULE__, :subject_kinds}, nil) do
      nil ->
        kinds = subject_kinds(@subject_kinds, Apiary.Edition.subject_kinds())
        :persistent_term.put({__MODULE__, :subject_kinds}, kinds)
        kinds

      kinds ->
        kinds
    end
  end

  @doc """
  subject_kinds/2 is `core`'s subject kinds and `edition`'s, merged, as `subject_kinds/0`
  keeps them; raises `ArgumentError` for a schema that is both's, or a kind named twice.
  """
  @spec subject_kinds(%{module => String.t()}, %{module => String.t()}) ::
          %{module => String.t()}
  def subject_kinds(core, edition) when is_map(core) and is_map(edition) do
    for {module, kind} <- edition, not (is_atom(module) and is_binary(kind)) do
      raise ArgumentError,
            "the edition's subject kinds are %{schema => kind}, got: #{inspect({module, kind})}"
    end

    both = Enum.filter(Map.keys(edition), &Map.has_key?(core, &1))
    names = Map.values(core) ++ Map.values(edition)
    twice = Enum.uniq(names -- Enum.uniq(names))

    cond do
      both != [] ->
        raise ArgumentError,
              "a schema is the core's subject or the edition's, not both: #{inspect(both)}"

      twice != [] ->
        raise ArgumentError, "a subject kind is named once, got twice: #{Enum.join(twice, ", ")}"

      true ->
        Map.merge(core, edition)
    end
  end

  defp build(%Scope{} = scope, action, subject, data, edition) when is_map(data) do
    unless action in Access.actions() do
      raise ArgumentError, "#{inspect(action)} is not an action of Apiary.Access"
    end

    {actor_kind, actor_id} = actor(scope)
    {subject_kind, subject_id, organisation_id, workspace_id} = subject(subject, scope)

    unless organisation_id == organisation_id(scope) do
      raise ArgumentError, "an audit entry's subject must be of the scope's organisation"
    end

    struct!(
      Entry,
      Map.merge(
        %{
          organisation_id: organisation_id,
          workspace_id: workspace_id,
          actor_kind: actor_kind,
          actor_id: actor_id,
          action: Atom.to_string(action),
          subject_kind: subject_kind,
          subject_id: subject_id,
          before: json(data[:before]),
          after: json(data[:after]),
          details: edition_details(edition, scope, organisation_id, with_program(scope, data))
        },
        origin(scope)
      )
    )
  end

  # The keys the core finds entries by whatever their action, which an edition adding them
  # to another entry would make count: an invitation's allowance.
  @queried_details ["allowance_id"]

  # The entry's details as the edition leaves them (`c:Apiary.Edition.audit_details/3`), as
  # JSON has them: nil still for none, when the edition adds none either. The edition adds,
  # and changes nothing the core wrote.
  defp edition_details(edition, scope, organisation_id, details) do
    given = details || %{}

    case edition.audit_details(scope, organisation_id, given) do
      ^given ->
        details

      answer when is_map(answer) ->
        answer = json(answer)
        added = Map.keys(answer) -- Map.keys(given)

        cond do
          Map.take(answer, Map.keys(given)) !== given ->
            raise ArgumentError,
                  "the edition's audit details add keys, and change or remove none of the entry's"

          Enum.any?(added, &(&1 in @queried_details)) ->
            raise ArgumentError,
                  "the edition's audit details may not add #{Enum.join(@queried_details, ", ")}"

          true ->
            answer
        end

      answer ->
        raise ArgumentError, "the edition's audit details are a map, got: #{inspect(answer)}"
    end
  end

  # The one who acts: an access key at the server contract, the instance in its own job,
  # or a person. A scope that is none of them has done nothing to record.
  defp actor(%Scope{access_key: %AccessKey{id: id}}), do: {:access_key, id}
  defp actor(%Scope{instance: true, user: nil}), do: {:instance, nil}
  defp actor(%Scope{user: %User{id: id}}), do: {:person, id}

  defp actor(_scope),
    do: raise(ArgumentError, "an audit entry needs a person, an access key or the instance")

  # A key acting in an organisation other than the key's organisation records there
  # (`Apiary.Accounts.Scope.key_in_organisation/2`). Any other key without an organisation,
  # an adapter's or the instance's pool's or gateway's, is the instance's: it acts in the
  # trail of the instance's organisation, as its node's entries are.
  defp organisation_id(%Scope{
         access_key: %AccessKey{},
         key_organisation: %Organisation{id: id}
       }),
       do: id

  defp organisation_id(%Scope{access_key: %AccessKey{organisation_id: nil}}),
    do: Apiary.Edition.instance_organisation_id()

  defp organisation_id(%Scope{access_key: %AccessKey{organisation_id: id}}), do: id
  defp organisation_id(%Scope{organisation: %Organisation{id: id}}), do: id
  defp organisation_id(_scope), do: nil

  # The node of a key acting in another organisation (`organisation_id/1`), when the node
  # has no organisation, is the subject of an entry in that organisation's trail: the
  # instance's pool, about a dispatch for a workspace of that organisation
  # (`Apiary.Dispatches.Release`, `Apiary.Dispatches.MachineEnds`).
  defp subject(
         %Node{id: id, organisation_id: nil, workspace_id: nil} = subject,
         %Scope{
           access_key: %AccessKey{node_id: id},
           key_organisation: %Organisation{id: organisation_id}
         }
       )
       when is_binary(id) do
    {kind, _id, _organisation_id, _workspace_id} = subject(subject, nil)
    {kind, id, organisation_id, nil}
  end

  defp subject(%module{} = subject, _scope) do
    case Map.fetch(subject_kinds(), module) do
      {:ok, kind} ->
        {organisation_id, workspace_id} = place(subject)
        {kind, subject.id, organisation_id, workspace_id}

      :error ->
        raise ArgumentError, "the audit trail knows no subject #{inspect(module)}"
    end
  end

  defp place(%Organisation{id: id}), do: {id, nil}
  defp place(%Workspace{id: id, organisation_id: organisation_id}), do: {organisation_id, id}

  # An adapter and its access keys have no organisation: they are the instance's, and
  # their entries are in the trail of the instance's organisation, the one it is when the
  # entry is written (`c:Apiary.Edition.instance_organisation_id/0`), and stay there.
  defp place(%module{organisation_id: nil, workspace_id: nil}) when module in [Node, AccessKey],
    do: {Apiary.Edition.instance_organisation_id(), nil}

  # An instance assignment of a harness source is the instance's too, whichever
  # organisation it covers.
  defp place(%Assignment{}), do: {Apiary.Edition.instance_organisation_id(), nil}

  defp place(%{organisation_id: organisation_id, workspace_id: workspace_id}),
    do: {organisation_id, workspace_id}

  defp place(%{organisation_id: organisation_id}), do: {organisation_id, nil}

  # What the database gives back: string keys, and values as JSON has them.
  defp json(nil), do: nil
  defp json(map) when is_map(map), do: map |> Jason.encode!() |> Jason.decode!()

  # What the entry says, with the program that the person acted in where the request came
  # from one (`ApiaryWeb.Activity.Actor`).
  defp with_program(%Scope{origin: %{program: program}}, data) when is_binary(program),
    do: Map.put(json(data[:details]) || %{}, "program", program)

  defp with_program(_scope, data), do: json(data[:details])

  defp origin(%Scope{origin: %{worker: worker}}), do: %{worker: cut(worker, @worker_max)}

  defp origin(%Scope{origin: %{} = origin}) do
    %{
      remote_ip: cut(origin[:remote_ip], @remote_ip_max),
      user_agent: cut(origin[:user_agent], @user_agent_max)
    }
  end

  defp origin(_scope), do: %{}

  defp cut(value, max) when is_binary(value), do: String.slice(value, 0, max)
  defp cut(_value, _max), do: nil

  ## Reading

  @doc """
  list_entries/3 is a page of the scope's organisation's entries, newest first,
  #{@page_size} a page: `{:ok, %{entries:, page:, more?:}}`, `more?` when an older page
  follows. `{:error, reason}` for a reader who may not `audit.read`.

  `filters`, a map or a keyword list: `workspace_id`, a workspace's id, keeps its entries;
  `action`, an action of `Apiary.Access.actions/0` as an atom or a string, keeps that
  action's. A value that is neither is not a filter.
  """
  @spec list_entries(Scope.t(), map | keyword, pos_integer) ::
          {:ok, page} | {:error, Access.reason()}
  def list_entries(scope, filters \\ %{}, page \\ 1)

  def list_entries(
        %Scope{organisation: %Organisation{id: organisation_id}} = scope,
        filters,
        page
      ) do
    with :ok <- Access.authorize(scope, :"audit.read", scope.organisation) do
      filters = Map.new(filters)
      page = if is_integer(page) and page > 0, do: page, else: 1

      rows =
        from(e in Entry,
          where: e.organisation_id == ^organisation_id,
          order_by: [desc: e.inserted_at, desc: e.id],
          limit: ^(@page_size + 1),
          offset: ^((page - 1) * @page_size)
        )
        |> filter_workspace(filters[:workspace_id])
        |> filter_action(filters[:action])
        |> filter_first_versions(filters[:first_versions])
        |> Repo.all()

      {:ok, %{entries: Enum.take(rows, @page_size), page: page, more?: length(rows) > @page_size}}
    end
  end

  def list_entries(_scope, _filters, _page), do: {:error, :forbidden}

  defp filter_workspace(query, id) when is_binary(id) do
    case Ecto.UUID.cast(id) do
      {:ok, id} -> where(query, [e], e.workspace_id == ^id)
      :error -> query
    end
  end

  defp filter_workspace(query, _id), do: query

  # `first_versions: false` leaves out each workspace's `first_version` entry of its policy,
  # for a reader who is not shown the policy. No person made it, so it is the one entry of the
  # policy's actions that a workspace has where the `security` feature is off.
  defp filter_first_versions(query, false) do
    where(
      query,
      [e],
      e.action != "security_policy.edit" or
        fragment("?->>'change' IS DISTINCT FROM 'first_version'", e.details)
    )
  end

  defp filter_first_versions(query, _first_versions), do: query

  defp filter_action(query, action) when is_atom(action) and not is_nil(action),
    do: filter_action(query, Atom.to_string(action))

  # The Action filter offers `connection.write` for the three actions that split it, so
  # its entries are those of the three, as they were one action.
  @connection_writes ["connection.write", "provider.write", "runtime.write"]

  defp filter_action(query, "connection.write"),
    do: where(query, [e], e.action in ^@connection_writes)

  defp filter_action(query, action) when is_binary(action) do
    if action in Enum.map(Access.actions(), &Atom.to_string/1),
      do: where(query, [e], e.action == ^action),
      else: query
  end

  defp filter_action(query, _action), do: query

  @doc """
  action/1 is an entry's action as the atom of `Apiary.Access.actions/0`, or nil for a
  name this release does not know.
  """
  @spec action(Entry.t()) :: Access.action() | nil
  def action(%Entry{action: action}) do
    Enum.find(Access.actions(), &(Atom.to_string(&1) == action))
  end

  @typedoc """
  What a page needs to name the actors and subjects of some entries, read at the time it
  shows them: each map by id.
  """
  @type names :: %{
          users: %{Ecto.UUID.t() => String.t()},
          access_keys: %{Ecto.UUID.t() => %{label: String.t() | nil, key_id: String.t()}},
          nodes: %{Ecto.UUID.t() => String.t()},
          node_kinds: %{Ecto.UUID.t() => String.t()},
          workspaces: %{Ecto.UUID.t() => String.t()},
          targets: %{Ecto.UUID.t() => String.t()},
          runs: %{Ecto.UUID.t() => pos_integer},
          organisations: %{Ecto.UUID.t() => String.t()},
          collections: %{Ecto.UUID.t() => String.t()},
          item_nouns: %{Ecto.UUID.t() => %{one: String.t(), other: String.t()}},
          change_nouns: %{Ecto.UUID.t() => %{one: String.t(), other: String.t()}},
          source_change_nouns: %{
            Ecto.UUID.t() => %{one: String.t(), other: String.t()} | nil
          },
          collection_nouns: %{Ecto.UUID.t() => %{one: String.t(), other: String.t()}},
          connection_collection_nouns: %{String.t() => %{one: String.t(), other: String.t()}}
        }

  @doc """
  names/2 looks up the names of the actors and the subjects of `entries`, as they are now,
  in one query per kind: the email address of each person (the person named as actor, or
  in `details` as `user_id`), the label and key id of each access key, the name of each
  node, a deleted one's too, or an adapter's title where its description gives one, and
  its kind (`node_kinds`, `"node"`, `"pool"`, `"gateway"`, `"adapter"`, `"diagnostics"`
  or `"member"`), the
  name of each workspace (an entry's, or its subject), `system/path` of each target, the
  run id of each run, and the name of each other organisation an entry names by id, under
  a key that ends in `_id` in its `details`, `before` or `after`: the other side of a
  change that concerns two organisations, which an edition records. Only what the scope's
  organisation holds is looked up, people and those organisations aside; in the instance's
  organisation, the nodes and access keys of the instance, which no organisation holds,
  too. A person whose account is deleted, a key or a row that is gone has no key: the page
  says so. A workspace marked for deletion is still named until it is purged.
  """
  # For the entries of the `factory` feature, names/2 also looks up the title of each
  # source's collection; for the target of each entry
  # that turned a Backlog on or off (`collection.set_backlog`), what its sources call its
  # items, where they name it (Apiary.Adapters.target_item_nouns/2); for the work item of
  # each take in (`work_item.take_in`), what its source calls its items, where it names
  # them (Apiary.WorkItems.item_nouns/2), and, for one taken in from a change request,
  # what it calls that (Apiary.WorkItems.source_change_nouns/2, `source_change_nouns`,
  # nil where it has no word for one); for the work item of each change request handed
  # over for review or no longer (`change_request.hand_over`), what its integration calls
  # its change request, where it has a word for it (Apiary.WorkItems.change_nouns/2,
  # `change_nouns`); for the collection of each entry about a
  # collection, what the source behind the connection its `details` name by public id
  # (`connection_id`) calls its items and its collections, where it names them
  # (`collection_nouns`), even once the collection is gone; and for each entry that
  # assigns collections to a workspace or unassigns them (`collection.assign`), what the
  # source behind the connection its `details` name calls its collections, by that public
  # id (`connection_collection_nouns`), where it names them. A model choice
  # (`Apiary.ModelChoices`) and a time limit (`Apiary.TimeLimits`) are subjects too, and
  # the target their `details` have by `target_id` is looked up with the targets.
  @spec names(Scope.t(), [Entry.t()]) :: names
  def names(%Scope{organisation: %Organisation{id: organisation_id}}, entries)
      when is_list(entries) do
    ids = fn pick -> entries |> Enum.flat_map(pick) |> Enum.filter(&uuid?/1) |> Enum.uniq() end

    users =
      ids.(fn entry ->
        [if(entry.actor_kind == :person, do: entry.actor_id), details(entry, "user_id")]
      end)

    keys =
      ids.(fn entry ->
        [
          if(entry.actor_kind == :access_key, do: entry.actor_id),
          if(entry.subject_kind == "access_key", do: entry.subject_id)
        ]
      end)

    workspaces =
      ids.(&[&1.workspace_id, if(&1.subject_kind == "workspace", do: &1.subject_id)])

    nodes = ids.(&[if(&1.subject_kind == "node", do: &1.subject_id)])

    targets =
      ids.(
        &[
          if(&1.subject_kind == "target", do: &1.subject_id),
          if(&1.subject_kind in ["model_choice", "time_limit"], do: details(&1, "target_id"))
        ]
      )

    runs = ids.(&[if(&1.subject_kind == "run", do: &1.subject_id)])

    backlog_targets =
      ids.(
        &[
          if(&1.subject_kind == "target" and &1.action == "collection.set_backlog",
            do: &1.subject_id
          )
        ]
      )

    taken_in =
      ids.(
        &[
          if(&1.subject_kind == "work_item" and &1.action == "work_item.take_in",
            do: &1.subject_id
          )
        ]
      )

    handed_over =
      ids.(
        &[
          if(&1.subject_kind == "work_item" and &1.action == "change_request.hand_over",
            do: &1.subject_id
          )
        ]
      )

    collections = ids.(&[if(&1.subject_kind == "collection", do: &1.subject_id)])

    # Each entry about a collection, by its collection, with the connection its details
    # name; an entry that names none, or a public id of no connection, has no nouns.
    sources =
      for %Entry{subject_kind: "collection", subject_id: id} = entry <- entries,
          uuid?(id),
          connection_id = details(entry, "connection_id"),
          is_binary(connection_id),
          into: %{},
          do: {id, connection_id}

    # The connection each entry that assigns or unassigns collections names.
    assigning =
      for %Entry{action: "collection.assign"} = entry <- entries,
          connection_id = details(entry, "connection_id"),
          is_binary(connection_id),
          uniq: true,
          do: connection_id

    nouns =
      Apiary.Adapters.connection_nouns(organisation_id, Map.values(sources) ++ assigning)

    # The instance's nodes and keys, which have no organisation, have their entries in the
    # trail of the instance's organisation, and are named there alone.
    instance? = organisation_id == Apiary.Edition.instance_organisation_id()

    organisations =
      ids.(fn entry ->
        for field <- [:details, :before, :after],
            {key, id} <- Map.get(entry, field) || %{},
            String.ends_with?(key, "_id"),
            do: id
      end)

    %{
      users: lookup(users, from(u in User, where: is_nil(u.deleted_at), select: {u.id, u.email})),
      access_keys:
        lookup(
          keys,
          from(k in AccessKey,
            where:
              k.organisation_id == ^organisation_id or
                (^instance? and is_nil(k.organisation_id)),
            select: {k.id, %{label: k.label, key_id: k.key_id}}
          )
        ),
      nodes:
        lookup(
          nodes,
          from(n in Node,
            where:
              n.organisation_id == ^organisation_id or
                (^instance? and is_nil(n.organisation_id)),
            select: {n.id, coalesce(n.title, n.name)}
          )
        ),
      node_kinds:
        lookup(
          nodes,
          from(n in Node,
            where:
              n.organisation_id == ^organisation_id or
                (^instance? and is_nil(n.organisation_id)),
            select: {n.id, n.kind}
          )
        )
        |> Map.new(fn {id, kind} -> {id, Atom.to_string(kind)} end),
      workspaces:
        lookup(
          workspaces,
          from(w in Workspace,
            where: w.organisation_id == ^organisation_id,
            select: {w.id, w.name}
          )
        ),
      targets:
        lookup(
          targets,
          from(t in Target,
            where: t.organisation_id == ^organisation_id,
            select: {t.id, fragment("? || '/' || ?", t.system, t.path)}
          )
        ),
      runs:
        lookup(
          runs,
          from(r in Run,
            where: r.organisation_id == ^organisation_id,
            select: {r.id, r.number}
          )
        ),
      organisations: lookup(organisations, from(o in Organisation, select: {o.id, o.name})),
      collections:
        lookup(
          collections,
          from(c in Collection,
            where: c.organisation_id == ^organisation_id,
            select: {c.id, c.title}
          )
        ),
      item_nouns:
        Apiary.Adapters.target_item_nouns(organisation_id, backlog_targets)
        |> Map.merge(Apiary.WorkItems.item_nouns(organisation_id, taken_in))
        |> Map.merge(source_nouns(sources, nouns, :item)),
      change_nouns: Apiary.WorkItems.change_nouns(organisation_id, handed_over),
      source_change_nouns: Apiary.WorkItems.source_change_nouns(organisation_id, taken_in),
      collection_nouns: source_nouns(sources, nouns, :collection),
      connection_collection_nouns: source_nouns(Map.new(assigning, &{&1, &1}), nouns, :collection)
    }
  end

  # The nouns `which`, `:item` or `:collection`, of the connections `sources` names, by
  # the id each is named under; one whose source names none has no key.
  defp source_nouns(sources, nouns, which) do
    for {id, connection_id} <- sources,
        %{^which => %{} = noun} <- [nouns[connection_id]],
        into: %{},
        do: {id, noun}
  end

  defp lookup([], _query), do: %{}

  defp lookup(ids, query),
    do: query |> where([r], r.id in ^ids) |> Repo.all() |> Map.new()

  defp details(%Entry{details: %{} = details}, key), do: details[key]
  defp details(_entry, _key), do: nil

  defp uuid?(id), do: is_binary(id) and match?({:ok, _}, Ecto.UUID.cast(id))

  ## Retention

  @doc """
  prune/2 deletes the entries of the scope's organisation older than `retention_days/0`
  days, and clears the address and the client (`remote_ip`, `user_agent`) of those older
  than `address_retention_days/0`, which keep the rest of what they say. It records what
  it did as a separate entry when it deleted any (`audit.prune`, `details` with how
  many it deleted and cleared and the cut-offs), in one transaction: `{:ok, count}`, the
  entries deleted. Clearing alone writes no entry: it comes every day to an organisation
  that is used every day, and the trail would fill with its upkeep; how long an
  address is kept is the instance's setting, the same for every entry. The scope is the
  instance's (`Apiary.Accounts.Scope.for_instance/2`): nobody else may prune,
  `{:error, :forbidden}`.

  Options: `now:`, the time the periods are counted back from, `days:` and
  `address_days:`, the periods, for tests.
  """
  @spec prune(Scope.t(), keyword) :: {:ok, non_neg_integer} | {:error, term}
  def prune(
        %Scope{organisation: %Organisation{id: organisation_id} = organisation} = scope,
        opts \\ []
      ) do
    days = Keyword.get(opts, :days) || retention_days()
    address_days = Keyword.get(opts, :address_days) || address_retention_days()
    now = Keyword.get(opts, :now) || DateTime.utc_now()
    cutoff = DateTime.add(now, -days * 86_400, :second)
    address_cutoff = DateTime.add(now, -address_days * 86_400, :second)

    Repo.transact(fn ->
      with :ok <- Access.authorize(scope, :"audit.prune", organisation) do
        {count, _} =
          Repo.delete_all(
            from e in Entry,
              where: e.organisation_id == ^organisation_id and e.inserted_at < ^cutoff
          )

        # Read through `audit_entries_with_address_index`, which a cleared entry leaves.
        {cleared, _} =
          Repo.update_all(
            from(e in Entry,
              where: e.organisation_id == ^organisation_id and e.inserted_at < ^address_cutoff,
              where: not is_nil(e.remote_ip) or not is_nil(e.user_agent)
            ),
            set: [remote_ip: nil, user_agent: nil]
          )

        if count > 0 do
          details = %{
            removed: count,
            older_than: cutoff,
            retention_days: days,
            addresses_cleared: cleared,
            addresses_older_than: address_cutoff,
            address_retention_days: address_days
          }

          with {:ok, _entry} <-
                 record(Repo, scope, :"audit.prune", organisation, %{details: details}),
               do: {:ok, count}
        else
          {:ok, 0}
        end
      end
    end)
  end

  @doc """
  retention_days/0 is how many days the instance keeps an audit entry:
  `AUDIT_RETENTION_DAYS`, checked at boot (`boot!/0`), or the value saved in Instance
  settings › Configuration (`Apiary.InstanceConfig`), #{@default_retention_days} when
  neither sets it; never more than the edition's ceiling.
  """
  @spec retention_days() :: pos_integer
  def retention_days, do: Apiary.InstanceConfig.value(:audit_retention_days)

  @doc """
  address_retention_days/0 is how many days the instance keeps the address and the client
  an audit entry came from: `AUDIT_ADDRESS_RETENTION_DAYS`, checked at boot (`boot!/0`),
  or the value saved in Instance settings › Configuration (`Apiary.InstanceConfig`),
  #{@default_address_retention_days} when neither sets it; never longer than the trail's
  period.
  """
  @spec address_retention_days() :: pos_integer
  def address_retention_days, do: Apiary.InstanceConfig.value(:audit_address_retention_days)

  @doc """
  retention_min_days/0 is the fewest days the trail keeps an entry, the least
  `AUDIT_RETENTION_DAYS` takes (`parse_retention_days/1`): #{@retention_min}.
  """
  @spec retention_min_days() :: pos_integer
  def retention_min_days, do: @retention_min

  @doc """
  parse_retention_days/1 reads a value of `AUDIT_RETENTION_DAYS`: `{:ok, days}`, a whole
  number of days from #{@retention_min} to the edition's ceiling
  (`c:Apiary.Edition.audit_retention_max_days/0`, 90 in the core), or
  #{@default_retention_days} for nil or a blank value; `{:error, reason}` otherwise, which
  names the ceiling.
  """
  @spec parse_retention_days(String.t() | nil) :: {:ok, pos_integer} | {:error, String.t()}
  def parse_retention_days(value) do
    max = Apiary.Edition.audit_retention_max_days()

    case parse_days(value, @default_retention_days, @retention_min, max) do
      {:ok, days} -> {:ok, days}
      {:error, reason} -> {:error, reason <> "; #{max} days is the most Qory Apiary keeps"}
    end
  end

  @doc """
  parse_address_retention_days/2 reads a value of `AUDIT_ADDRESS_RETENTION_DAYS`, given
  the trail's period, `retention_days`: `{:ok, days}`, a whole number of days from 1 to
  `retention_days`, since an address is not kept longer than its entry, or
  #{@default_address_retention_days} for nil or a blank value, the trail's period when that
  is shorter; `{:error, reason}` otherwise.
  """
  @spec parse_address_retention_days(String.t() | nil, pos_integer) ::
          {:ok, pos_integer} | {:error, String.t()}
  def parse_address_retention_days(value, retention_days) do
    default = min(@default_address_retention_days, retention_days)

    case parse_days(value, default, 1, retention_days) do
      {:ok, days} ->
        {:ok, days}

      {:error, reason} ->
        {:error,
         reason <>
           "; an address is not kept longer than its entry, which AUDIT_RETENTION_DAYS " <>
           "keeps #{retention_days} days"}
    end
  end

  defp parse_days(nil, default, _min, _max), do: {:ok, default}

  defp parse_days(value, default, min, max) when is_binary(value) do
    case String.trim(value) do
      "" ->
        {:ok, default}

      trimmed ->
        case Integer.parse(trimmed) do
          {days, ""} when days >= min and days <= max ->
            {:ok, days}

          _other ->
            {:error, "it is a number of days from #{min} to #{max}, got: #{inspect(trimmed)}"}
        end
    end
  end

  @doc """
  boot!/0 reads `AUDIT_RETENTION_DAYS` and `AUDIT_ADDRESS_RETENTION_DAYS` as
  `config/runtime.exs` left them and checks them, the address's period against the
  trail's that the variable gives, or #{@default_retention_days} days where it is not
  set. It keeps each variable's value for the life of the node, under
  `:audit_retention_days` and `:audit_address_retention_days`: the number of days where
  the variable is set and not blank, nil otherwise, so the value saved in Instance
  settings › Configuration applies (`Apiary.InstanceConfig`). It reads no saved value,
  since it runs before the database is reached. It returns the trail's period the
  variable gives, #{@default_retention_days} where it is not set. Called at boot; raises
  on a value `parse_retention_days/1` or `parse_address_retention_days/2` refuses, and on
  subject kinds `subject_kinds/2` refuses, so the instance does not start.
  """
  @spec boot!() :: pos_integer
  def boot! do
    subject_kinds()

    retention_setting = Application.get_env(:apiary, :audit_retention_setting)

    days =
      case parse_retention_days(retention_setting) do
        {:ok, days} ->
          days

        {:error, reason} ->
          raise ArgumentError, """
          environment variable AUDIT_RETENTION_DAYS is not valid: #{reason}.
          Leave it unset for #{@default_retention_days} days, or set it, for example:
          AUDIT_RETENTION_DAYS=60
          """
      end

    setting = Application.get_env(:apiary, :audit_address_retention_setting)

    address_days =
      case parse_address_retention_days(setting, days) do
        {:ok, address_days} ->
          address_days

        {:error, reason} ->
          raise ArgumentError, """
          environment variable AUDIT_ADDRESS_RETENTION_DAYS is not valid: #{reason}.
          Leave it unset for #{min(@default_address_retention_days, days)} days, or set it, for example:
          AUDIT_ADDRESS_RETENTION_DAYS=#{min(30, days)}
          """
      end

    Application.put_env(:apiary, :audit_retention_days, set(retention_setting, days))
    Application.put_env(:apiary, :audit_address_retention_days, set(setting, address_days))
    days
  end

  # The value a variable sets: the days read from it where it is set and not blank, nil
  # where it is not set, or is blank.
  defp set(setting, days) when is_binary(setting),
    do: if(String.trim(setting) == "", do: nil, else: days)

  defp set(nil, _days), do: nil
end
