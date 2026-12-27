defmodule Apiary.WorkItemsFixtures do
  @moduledoc "Test helpers for the work items of a workspace and their events."

  import Ecto.Query, only: [from: 2]

  alias Apiary.Accounts.Scope
  alias Apiary.Adapters.{Collection, Connection}
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Nodes.Node
  alias Apiary.Repo
  alias Apiary.Runs.{Event, Run, Target}
  alias Apiary.Sources.Item
  alias Apiary.WorkItems.{Number, PlaceName, WorkItem, WorkItemEvent, WorkItemTarget}

  @doc """
  A work item of the scope's workspace, taken in by the scope's person, who owns it,
  with the next number and its `taken_in` event, written in one transaction as a take in
  writes them. `attrs` overrides the snapshot: `connection_id` (else a new connection of
  the scope's organisation, `ticket_connection_fixture/1`), `item_id` (else a new ticket
  of that connection with the work item's ref, `source_item_fixture/2`), `external_ref`,
  `url`, `title`, `collection_title`, `target_system`, `target_path`,
  `target_collection_external_ref` (else the target's path, for a work item with a
  target), `owner_id` and `first_instruction`. The adapter is the connection's.
  """
  def work_item_fixture(%Scope{user: user} = scope, attrs \\ %{}) do
    attrs =
      attrs
      |> Map.new()
      |> Map.put_new_lazy(:connection_id, fn -> ticket_connection_fixture(scope).id end)
      |> Enum.into(%{
        external_ref: "acme/shop#12",
        url: "https://forge.example.com/acme/shop/issues/12",
        title: "The checkout keeps the old price",
        collection_title: "acme/shop",
        target_system: "forge.example.com",
        target_path: "acme/shop",
        owner_id: user.id
      })
      |> put_target_ref(:target_path)

    connection = Repo.get!(Connection, attrs.connection_id)

    attrs =
      attrs
      |> Map.put(:adapter_id, connection.adapter_id)
      |> Map.put_new_lazy(:item_id, fn ->
        source_item_fixture(scope, connection: connection, external_ref: attrs.external_ref).id
      end)

    taken_in!(scope, &WorkItem.take_in_changeset(&1, attrs))
  end

  @doc """
  A work item of the scope's workspace taken in from the change request `change_request`,
  one that an adapter saw, by the scope's person, who owns it: with the change request's
  address, title and collection, and the connection of its adapter, which the scope's
  organisation has, written straight to the database. `attrs` overrides the snapshot.
  """
  def source_work_item_fixture(%Scope{} = scope, change_request, attrs \\ %{}) do
    connection =
      Repo.get_by!(Connection,
        organisation_id: change_request.organisation_id,
        adapter_id: change_request.adapter_id
      )

    attrs =
      Enum.into(attrs, %{
        source_change_request_id: change_request.id,
        connection_id: connection.id,
        adapter_id: change_request.adapter_id,
        url: change_request.url,
        title: change_request.title,
        collection_title: change_request.collection,
        target_collection_external_ref: change_request.collection,
        owner_id: scope.user.id
      })

    taken_in!(scope, &WorkItem.source_change_request_changeset(&1, attrs))
  end

  # A work item with the changeset of `changeset_of`, the next number, its place's name
  # and its `taken_in` event.
  defp taken_in!(%Scope{workspace: workspace, user: user}, changeset_of) do
    {:ok, work_item} =
      Repo.transact(fn ->
        now = DateTime.utc_now()
        number = Number.next(workspace)

        changeset =
          %WorkItem{
            organisation_id: workspace.organisation_id,
            workspace_id: workspace.id,
            number: number,
            state: :exploring,
            taken_in_by_id: user.id,
            taken_in_at: now
          }
          |> changeset_of.()

        title = Ecto.Changeset.get_field(changeset, :title)

        work_item =
          changeset
          |> Ecto.Changeset.put_change(:place_name, PlaceName.next(workspace, number, title))
          |> Repo.insert!()

        %WorkItemEvent{
          organisation_id: workspace.organisation_id,
          workspace_id: workspace.id,
          work_item_id: work_item.id
        }
        |> WorkItemEvent.changeset(%{
          kind: :taken_in,
          actor_kind: :person,
          actor_id: user.id,
          at: now
        })
        |> Repo.insert!()

        {:ok, work_item}
      end)

    work_item
  end

  @doc """
  A collection of the connection, of the scope's organisation, linked to the scope's
  workspace, with a ref no other collection has, written straight to the database.
  `attrs` overrides `external_ref`, `url`, `title`, `target_system`, `target_path`,
  `target_collection_external_ref` (else the collection's `external_ref`, for a collection
  with a target), `workspace_id`, `backlog` and `items`.
  """
  def source_collection_fixture(%Scope{} = scope, %Connection{} = connection, attrs \\ %{}) do
    unique = System.unique_integer([:positive])

    fields =
      Enum.into(attrs, %{
        external_ref: "acme/shop-#{unique}",
        url: "https://forge.example.com/acme/shop-#{unique}",
        title: "acme/shop",
        target_system: nil,
        target_path: nil,
        workspace_id: scope.workspace && scope.workspace.id
      })
      |> put_target_ref(:external_ref)

    Repo.insert!(
      struct!(
        %Collection{
          public_id: Apiary.PublicId.generate(Collection.prefix()),
          organisation_id: connection.organisation_id,
          adapter_id: connection.adapter_id,
          connection_id: connection.id,
          last_listed_at: DateTime.utc_now() |> DateTime.truncate(:second)
        },
        fields
      )
    )
  end

  @doc """
  A destination of the scope's workspace, as an assign makes one: a collection of a new
  connection whose adapter's collections have targets, linked to the workspace, with a
  target at `system` and `path` (forge.example.com and a unique path unless `attrs` sets
  them, `:no_address` as the system for a target with no address), and that target made
  in the workspace (`Apiary.Runs.Target.insert_new/3`). Returns the target's row.
  """
  def destination_fixture(%Scope{} = scope, attrs \\ %{}) do
    attrs = Map.new(attrs)
    connection = Map.get_lazy(attrs, :connection, fn -> ticket_connection_fixture(scope) end)
    unique = System.unique_integer([:positive])
    path = Map.get(attrs, :path, "acme/service-#{unique}")
    ref = Map.get(attrs, :ref, "R_#{unique}")

    {system, path} =
      case Map.get(attrs, :system, "forge.example.com") do
        :no_address -> {nil, nil}
        system -> {system, path}
      end

    {1, _rows} =
      Repo.update_all(from(n in Node, where: n.id == ^connection.adapter_id),
        set: [targets: true]
      )

    collection =
      source_collection_fixture(scope, connection, %{
        external_ref: ref,
        title: path || ref,
        target_collection_external_ref: ref,
        target_system: system,
        target_path: path
      })

    target = %{
      adapter_id: collection.adapter_id,
      collection_external_ref: ref,
      system: system,
      path: path
    }

    :ok = Target.insert_new(scope.organisation.id, scope.workspace.id, [target])
    Repo.one!(Target.by_key(scope.workspace.id, target))
  end

  @doc """
  Sets on `work_item`, which a take in left with no target, the target its ticket names,
  else its ticket's collection, in its target columns, which a work item with no target
  rows runs in (`Apiary.WorkItems.WorkItemTarget.run_targets/1`): for a test that runs a
  stage after Explore. Its runs queued with no target run in that target, as a run queued
  after a confirmation does. Returns the work item read again.
  """
  def confirmed_target!(%WorkItem{item_id: item_id} = work_item) when is_binary(item_id) do
    item = Repo.get!(Item, item_id)
    collection = Repo.get!(Collection, item.collection_id)
    row = if item.target_collection_external_ref, do: item, else: collection

    {1, _rows} =
      Repo.update_all(from(w in WorkItem, where: w.id == ^work_item.id),
        set: [
          target_collection_external_ref: row.target_collection_external_ref,
          target_system: row.target_system,
          target_path: row.target_path
        ]
      )

    confirmed = Repo.get!(WorkItem, work_item.id)

    if target = WorkItem.target(confirmed) do
      target_id = Target.id_of(confirmed.organisation_id, confirmed.workspace_id, target)

      Repo.update_all(
        from(d in DispatchRun,
          where: d.work_item_id == ^work_item.id and is_nil(d.target_id)
        ),
        set: [target_id: target_id]
      )
    end

    Apiary.Stages.at_row(confirmed)
  end

  @doc """
  `work_item`, whose target columns hold its target, with that target in its target rows
  and its target columns empty, as a confirmation leaves it
  (`Apiary.WorkItems.WorkItemTarget.set/2`). Its runs keep the target they run in.
  Returns the work item read again.
  """
  def target_in_rows!(%WorkItem{id: id} = work_item) do
    target_id =
      Target.id_of(work_item.organisation_id, work_item.workspace_id, WorkItem.target(work_item))

    {:ok, _held} =
      Repo.transact(fn ->
        held = Repo.one!(from w in WorkItem, where: w.id == ^id, lock: "FOR UPDATE")
        WorkItemTarget.set(held, [{Repo.get!(Target, target_id), "The change is there."}])
      end)

    {1, _rows} =
      Repo.update_all(from(w in WorkItem, where: w.id == ^id),
        set: [target_collection_external_ref: nil, target_system: nil, target_path: nil]
      )

    Apiary.Stages.at_row(Repo.get!(WorkItem, id))
  end

  @doc """
  `work_item`'s ticket's collection made one that can change the work item's target, as
  a code forge's collection is (`Apiary.Runs.RunCredentials.form_work/3`): its target set
  to the work item's, and its adapter's `targets` true, as a start stores it. Returns the
  collection.
  """
  def target_candidate!(%WorkItem{item_id: item_id} = work_item) when is_binary(item_id) do
    collection =
      Repo.one!(
        from c in Collection,
          join: i in Item,
          on: i.collection_id == c.id,
          where: i.id == ^item_id
      )

    {1, _rows} =
      Repo.update_all(from(n in Node, where: n.id == ^collection.adapter_id),
        set: [targets: true]
      )

    {1, _rows} =
      Repo.update_all(from(c in Collection, where: c.id == ^collection.id),
        set: [
          target_collection_external_ref: work_item.target_collection_external_ref,
          target_system: work_item.target_system,
          target_path: work_item.target_path
        ]
      )

    Repo.get!(Collection, collection.id)
  end

  @doc """
  A ticket, an open item of a collection, as an adapter sends one, written through
  `Apiary.Sources.Item.changeset/2`. `attrs` takes `collection` (else a new one of
  `connection`, else of a new connection of the scope's organisation) and overrides any
  field of the item.
  """
  def source_item_fixture(%Scope{} = scope, attrs \\ %{}) do
    attrs = Map.new(attrs)

    collection =
      Map.get_lazy(attrs, :collection, fn ->
        connection = Map.get_lazy(attrs, :connection, fn -> ticket_connection_fixture(scope) end)
        source_collection_fixture(scope, connection)
      end)

    now = DateTime.utc_now() |> DateTime.truncate(:second)

    fields =
      attrs
      |> Map.drop([:collection, :connection])
      |> Enum.into(%{
        external_ref: "acme/shop#12",
        key: "#12",
        url: "https://forge.example.com/acme/shop/issues/12",
        title: "The checkout keeps the old price",
        body: "The basket shows the price from before the sale.",
        body_format: "markdown",
        filed_by_name: "Avery Example",
        filed_by_kind: :person,
        labels: ["bug"],
        state: :open,
        state_reason: nil,
        comment_count: 0,
        source_created_at: now,
        source_updated_at: now
      })
      |> put_target_ref(:target_path)

    %Item{
      organisation_id: collection.organisation_id,
      adapter_id: collection.adapter_id,
      collection_id: collection.id
    }
    |> Item.changeset(fields)
    |> Repo.insert!()
  end

  @doc """
  A ticket in the Backlog of the scope's workspace, which a member may take in: an open
  item of a new collection linked to that workspace, with a target, of `connection` (else
  of a new connection of the scope's organisation). `attrs` takes `connection` and
  `collection` (attrs of the collection, `source_collection_fixture/3`), and overrides any
  field of the item.
  """
  def backlog_ticket_fixture(%Scope{} = scope, attrs \\ %{}) do
    attrs = Map.new(attrs)
    connection = Map.get_lazy(attrs, :connection, fn -> ticket_connection_fixture(scope) end)
    unique = System.unique_integer([:positive])

    collection =
      source_collection_fixture(
        scope,
        connection,
        Enum.into(Map.get(attrs, :collection, %{}), %{
          target_system: "forge.example.com",
          target_path: "acme/shop-#{unique}"
        })
      )

    source_item_fixture(
      scope,
      attrs
      |> Map.drop([:connection])
      |> Map.put(:collection, collection)
      |> Map.put_new(:external_ref, "acme/shop-#{unique}#12")
    )
  end

  @doc """
  Moves `work_item`, taken in through `ticket` and `connection` in `scope`'s workspace, to
  the workspace of `there`, as a person does: its runs end, it is closed, the ticket's
  record ends and a new one comes in a collection of `there`'s workspace, and a Take in
  again there (`Apiary.WorkItems.take_in_again/3`) moves it. `%{work_item:, ticket:}`: the
  work item moved, and the ticket's record there.
  """
  def moved_work_item_fixture(%Scope{} = scope, work_item, ticket, connection, %Scope{} = there) do
    Repo.update_all(from(d in DispatchRun, where: d.work_item_id == ^work_item.id),
      set: [state: :ended, end_cause: :run_ended]
    )

    {:ok, _closed} =
      Apiary.WorkItems.close(scope, Apiary.Stages.at_row(Repo.get!(WorkItem, work_item.id)))

    ticket |> Ecto.Changeset.change(disconnected_at: DateTime.utc_now()) |> Repo.update!()

    record =
      backlog_ticket_fixture(there, connection: connection, external_ref: ticket.external_ref)

    {:ok, moved} = Apiary.WorkItems.take_in_again(there, record.public_id)
    %{work_item: moved, ticket: record}
  end

  @doc """
  A target of the scope's workspace (`Apiary.Runs.Target`), at forge.example.com acme/shop
  unless `attrs` sets them, keyed as `work_item_fixture/2` keys the target of a work item
  of a fresh ticket connection (`ticket_connection_fixture/1`): its adapter, and its path
  as the collection ref. `{target, attrs}`, where `attrs` contains that connection's id for
  `work_item_fixture/2`, for a test that writes a target's settings before its work item. Two work
  items of one connection need two `external_ref`s.
  """
  def ticket_target_fixture(%Scope{} = scope, attrs \\ %{}) do
    connection = ticket_connection_fixture(scope)
    attrs = Enum.into(attrs, %{system: "forge.example.com", path: "acme/shop"})

    target =
      Apiary.NodesFixtures.target_fixture(
        Map.merge(
          %{
            organisation_id: scope.organisation.id,
            workspace_id: scope.workspace.id,
            adapter_id: connection.adapter_id,
            collection_external_ref: attrs.path
          },
          attrs
        )
      )

    {target, %{connection_id: connection.id}}
  end

  @doc """
  A connected connection of the scope's organisation to a new adapter of the instance,
  the kind of row a work item's ticket comes through, written straight to the database
  so that it needs no feature on (`Apiary.NodesFixtures.connection_fixture/3` goes
  through `Apiary.Adapters.connect/2`, which does).
  """
  def ticket_connection_fixture(%Scope{organisation: organisation, user: user}) do
    adapter =
      %Node{
        kind: :adapter,
        organisation_id: nil,
        workspace_id: nil,
        created_by_id: user.id,
        instance_limit: nil,
        gateway_choice: :direct
      }
      |> Node.adapter_changeset(%{name: Apiary.NodesFixtures.unique_node_name()})
      |> Repo.insert!()

    now = DateTime.utc_now()

    Repo.insert!(%Connection{
      public_id: Apiary.PublicId.generate(Connection.prefix()),
      organisation_id: organisation.id,
      adapter_id: adapter.id,
      created_by_id: user.id,
      state: :connected,
      pass_nonce: :crypto.strong_rand_bytes(16),
      pass_nonce_used_at: now,
      connected_at: now
    })
  end

  # The run this fixture writes places the work item in no stage. With the workflow model
  # on, the next run of such a work item has the workflow of the workspace's stack row
  # with a workflow, and with none it ends when it is queued
  # (`Apiary.Harnesses.WalkJob.queue/2`). So a workspace with no such row gets one, for
  # `explore-a-ticket`, so the next run of the work item waits for its walk.
  defp explore_workflow!(%WorkItem{organisation_id: organisation_id, workspace_id: id}) do
    workflow? =
      Repo.exists?(
        from s in Apiary.Stacks.Stack,
          where: s.workspace_id == ^id and not is_nil(s.workflow)
      )

    if Apiary.Stages.on?() and not workflow? do
      Repo.insert!(
        %Apiary.Stacks.Stack{
          organisation_id: organisation_id,
          workspace_id: id,
          owner_organisation_id: organisation_id,
          workflow: "explore-a-ticket"
        },
        on_conflict: :nothing
      )
    end

    :ok
  end

  @doc """
  A run of the queue of `work_item`, of its current take in unless `take_in:` says,
  `attempt:` one past the highest of that take in unless given, of 3, written straight to
  the database, with the run registered for it where it has one. `state:` is `:ended`
  unless given (`:waiting`, `:claimed`, `:handed_over`); an ended run has `end_cause:`,
  `:run_ended` unless given. A run handed over, and one ended `run_ended`, `lost` or
  `released`, has a registered run (`registered: false` leaves it out): completed, its
  exit folded and its outcome a minute old unless `run:` changes it. `result:` is what the
  run pushed during the run (`push_result!/3`): `understood_result/1` a proposal,
  `questions_result/1` questions; nil, the default, is nothing. `targets:`,
  `[%{"id" => id, "why" => why}]`, lists each target's id among the run's destinations
  and adds them as the proposal's `targets.json`. With a `result:`,
  `decisions:` are the questions whose option the run chose, pushed after it
  (`push_decided!/3`). A run ended `run_ended` or `lost` is then settled as its end
  settles it (`Apiary.Dispatches.Settle.settle_locked/1`, unless `settle: false`). A run
  ended for a cause its handover gives (`variables_invalid`, `ticket_gone`,
  `inputs_invalid`, `target_access_gone`, `write_without_work_item`,
  `shared_access_differs`, `change_request_unwritable`) has the outcome `:error`, as the handover writes
  it. With the workflow model on, a workspace with no stack row with a workflow first gets
  one for `explore-a-ticket` (`explore_workflow!/1`). Returns `%{dispatch_run:
  dispatch_run, run: run_or_nil}`.
  """
  def explore_run_fixture(%WorkItem{} = work_item, opts \\ []) do
    :ok = explore_workflow!(work_item)
    take_in = Keyword.get(opts, :take_in, work_item.take_in)
    state = Keyword.get(opts, :state, :ended)
    end_cause = if state == :ended, do: Keyword.get(opts, :end_cause, :run_ended)

    attempt =
      Keyword.get_lazy(opts, :attempt, fn ->
        highest =
          Repo.one(
            from d in DispatchRun,
              where: d.work_item_id == ^work_item.id and d.take_in == ^take_in,
              select: max(d.attempt)
          )

        (highest || 0) + 1
      end)

    now = DateTime.utc_now()

    # A run that pushes a result pushes it while it is live (`Apiary.Artifacts.push/5`
    # refuses a run that ended): it is handed over until then, and ends after.
    pushes? =
      state == :ended and is_map(Keyword.get(opts, :result)) and
        Keyword.get(opts, :registered, end_cause in [:run_ended, :lost, :released])

    dispatch_run =
      %DispatchRun{
        organisation_id: work_item.organisation_id,
        workspace_id: work_item.workspace_id
      }
      |> DispatchRun.queue_changeset(%{
        work_item_id: work_item.id,
        step: "workflow",
        take_in: take_in,
        attempt: attempt,
        of: 3,
        queued_at: DateTime.add(now, -120, :second)
      })
      # In the target its queue gives it (`Apiary.Dispatches.queue_stage/3`).
      |> Ecto.Changeset.change(target_id: hd(WorkItemTarget.run_targets(work_item)))
      |> Ecto.Changeset.change(
        if(pushes?,
          do: [state: :handed_over, end_cause: nil],
          else: [state: state, end_cause: end_cause]
        )
      )
      |> Ecto.Changeset.change(
        result_outcome: unformed_outcome(end_cause),
        end_detail: Keyword.get(opts, :end_detail)
      )
      |> Repo.insert!()

    registered? =
      Keyword.get(
        opts,
        :registered,
        state == :handed_over or end_cause in [:run_ended, :lost, :released]
      )

    run =
      if registered? do
        defaults =
          if state == :ended,
            do: %{
              state: "completed",
              exit_state: "completed",
              started_at: DateTime.add(now, -90, :second),
              exited_at: DateTime.add(now, -60, :second),
              outcome_state: "succeeded",
              outcome_time: DateTime.add(now, -60, :second),
              outcome_received_at: DateTime.add(now, -60, :second),
              outcome_digest: :crypto.strong_rand_bytes(32)
            },
            else: %{state: "running", started_at: DateTime.add(now, -30, :second)}

        %Run{
          number:
            Apiary.RunEventsFixtures.next_run_number(
              work_item.organisation_id,
              work_item.workspace_id
            ),
          organisation_id: work_item.organisation_id,
          workspace_id: work_item.workspace_id,
          node_run_id: dispatch_run.run_id,
          dispatch_run_id: dispatch_run.id
        }
        |> Ecto.Changeset.change(Map.merge(defaults, Map.new(Keyword.get(opts, :run, %{}))))
        |> Apiary.RunEventsFixtures.insert_run!()
      end

    case {run, Keyword.get(opts, :result)} do
      {%Run{} = run, %{} = result} ->
        targets = Keyword.get(opts, :targets)
        destinations!(run, targets)
        result = if targets, do: Map.put(result, "targets", targets), else: result
        push_result!(dispatch_run, run, result)

      _none ->
        nil
    end

    case {run, Keyword.get(opts, :decisions, [])} do
      {%Run{} = run, [_ | _] = decisions} ->
        push_decided!(dispatch_run, run, decisions)

      _none ->
        nil
    end

    dispatch_run =
      if pushes? do
        dispatch_run
        |> Ecto.Changeset.change(state: state, end_cause: end_cause)
        |> Repo.update!()
      else
        dispatch_run
      end

    dispatch_run =
      if state == :ended and end_cause in [:run_ended, :lost] and
           Keyword.get(opts, :settle, true) do
        {:ok, _told} =
          Repo.transact(fn -> {:ok, Apiary.Dispatches.Settle.settle_locked(dispatch_run)} end)

        Repo.get!(DispatchRun, dispatch_run.id)
      else
        dispatch_run
      end

    %{dispatch_run: dispatch_run, run: run}
  end

  @doc """
  Pushes what the run `run` of the run of the queue `dispatch_run` gave, as the run
  pushes it through the run API: `push_output!/3`, then the verdict `passed`, which a
  normal end writes, questions open or not.
  """
  def push_result!(%DispatchRun{} = dispatch_run, %Run{} = run, %{"verdict" => _} = result) do
    push_output!(dispatch_run, run, result)

    push_as_run!(
      dispatch_run,
      Apiary.Stages.at_row(Repo.get!(WorkItem, dispatch_run.work_item_id)),
      "verdict",
      %{
        filename: "verdict.json",
        content_type: "application/json",
        binary: Jason.encode!(%{"verdict" => "passed"})
      }
    )
  end

  @doc """
  Pushes what the run gave and no verdict, as a run that stopped before its verdict does:
  for `understood_result/1`, its `message` as a version of the work item's proposal; for
  `questions_result/1`, its questions added, open, to the newest questions, each with the
  id `q<n>` and asked by the run. A question of more than one line keeps its first line
  as the question and the whole as its context. A question given as a map with an
  `"about"` keeps it, else it is about the work item, and one with a `"context"` keeps
  that context.
  """
  def push_output!(%DispatchRun{} = dispatch_run, %Run{} = run, %{"verdict" => verdict} = result) do
    work_item = Apiary.Stages.at_row(Repo.get!(WorkItem, dispatch_run.work_item_id))

    case verdict do
      "understood" ->
        push_as_run!(
          dispatch_run,
          work_item,
          "proposal",
          [
            %{
              filename: "proposal.md",
              content_type: "text/markdown",
              binary: result["message"] || "A proposal."
            }
          ] ++ targets_file(result["targets"])
        )

      "not_understood" ->
        earlier =
          case Apiary.Explore.Questions.newest(work_item) do
            {_version, document} -> document["questions"]
            nil -> []
          end

        at = DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()

        added =
          result["questions"]
          |> Enum.with_index(length(earlier) + 1)
          |> Enum.map(fn {question, n} ->
            question_entry(question, "q#{n}", %{"run" => run.number, "at" => at})
          end)

        push_as_run!(
          dispatch_run,
          work_item,
          "questions",
          Apiary.Explore.Questions.file(%{"questions" => earlier ++ added})
        )
    end
  end

  @doc """
  Pushes, as the run `run` of the run of the queue `dispatch_run`, the newest questions of
  its work item with `decisions` added after them, each with the option the run chose: a
  map with the `"question"`, its `"options"` (titles and explanations, none recommended),
  the `"option"` the run chose and its `"reason"`. Each has the id `q<n>`, by its place.
  """
  def push_decided!(%DispatchRun{} = dispatch_run, %Run{} = run, decisions)
      when is_list(decisions) do
    work_item = Apiary.Stages.at_row(Repo.get!(WorkItem, dispatch_run.work_item_id))

    earlier =
      case Apiary.Explore.Questions.newest(work_item) do
        {_version, document} -> document["questions"]
        nil -> []
      end

    at = DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()

    added =
      decisions
      |> Enum.with_index(length(earlier) + 1)
      |> Enum.map(fn {decision, n} ->
        %{
          "id" => "q#{n}",
          "question" => decision["question"],
          "options" => decision["options"],
          "state" => "decided",
          "about" => %{"work_item" => true},
          "asked" => %{"run" => run.number, "at" => at},
          "decision" => %{
            "option" => decision["option"],
            "reason" => decision["reason"],
            "run" => run.number,
            "at" => at
          }
        }
      end)

    push_as_run!(
      dispatch_run,
      work_item,
      "questions",
      Apiary.Explore.Questions.file(%{"questions" => earlier ++ added})
    )
  end

  defp question_entry(%{"question" => text} = question, id, asked) do
    entry = %{
      "id" => id,
      "question" => text |> String.trim() |> String.split("\n") |> hd(),
      "options" => question["options"] || [],
      "state" => "open",
      "about" => question["about"] || %{"work_item" => true},
      "asked" => asked
    }

    entry =
      cond do
        is_binary(question["context"]) -> Map.put(entry, "context", question["context"])
        String.contains?(String.trim(text), "\n") -> Map.put(entry, "context", String.trim(text))
        true -> entry
      end

    entry
  end

  @doc """
  The `comments` of `Apiary.WorkItems.another_round/4` with one comment, `text`, on the
  whole stage, as `Apiary.WorkItems.Feedback.send_all/5` gives it.
  """
  def on_the_stage(text), do: fn _held -> {:ok, [%{on: nil, text: text}]} end

  @doc """
  Pushes, as the run `run` of the run of the queue `dispatch_run`, the newest review
  comments of its work item with the run's reply added to each open review comment, which
  it closes: the reply's `outcome` (`"changed"` unless given), and for `"asked"` the id of
  the question in `question`.
  """
  def reply_as_run!(
        %DispatchRun{} = dispatch_run,
        %Run{} = run,
        outcome \\ "changed",
        question \\ nil
      ) do
    work_item = Apiary.Stages.at_row(Repo.get!(WorkItem, dispatch_run.work_item_id))
    {_version, document} = Apiary.Explore.ReviewComments.newest(work_item)
    at = DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()

    reply =
      %{"text" => "Changed the proposal.", "by" => %{"run" => run.number}, "at" => at}
      |> Map.put("outcome", outcome)
      |> then(&if(question, do: Map.put(&1, "question", question), else: &1))

    comments =
      Enum.map(document["review_comments"], fn
        %{"state" => "open"} = comment ->
          comment
          |> Map.put("replies", (comment["replies"] || []) ++ [reply])
          |> Map.put("state", "closed")

        comment ->
          comment
      end)

    push_as_run!(
      dispatch_run,
      work_item,
      "review-comments",
      Apiary.Explore.ReviewComments.file(%{"review_comments" => comments})
    )
  end

  # The run's explore inputs list each target of `targets`, `[%{"id", "why"}]`, as
  # destinations, as its claim stores them (`runs.run_documents`), so the run's proposal
  # can name them in a `targets.json`; nothing for nil.
  defp destinations!(_run, nil), do: :ok

  defp destinations!(%Run{id: id}, targets) do
    documents = %{"inputs" => %{"destinations" => for(t <- targets, do: %{"id" => t["id"]})}}

    {1, _rows} =
      Repo.update_all(from(r in Run, where: r.id == ^id),
        set: [run_documents: Jason.encode!(documents)]
      )

    :ok
  end

  # The proposal's `targets.json` for `targets`, in a list; [] for nil.
  defp targets_file(nil), do: []

  defp targets_file(targets),
    do: [
      %{
        filename: "targets.json",
        content_type: "application/json",
        binary: Jason.encode!(%{"targets" => targets})
      }
    ]

  defp push_as_run!(dispatch_run, work_item, type, file) do
    {:ok, version} =
      Apiary.Artifacts.push({:run, dispatch_run}, work_item, type, List.wrap(file),
        name: "main",
        stage_id: dispatch_run.stage_id
      )

    version
  end

  # A run its handover could not form ended with an error, as the handover writes it.
  defp unformed_outcome(cause)
       when cause in [
              :variables_invalid,
              :ticket_gone,
              :inputs_invalid,
              :target_access_gone,
              :write_without_work_item,
              :shared_access_differs,
              :change_request_unwritable,
              :build_failed,
              :harness_unresolved
            ],
       do: :error

  defp unformed_outcome(_cause), do: nil

  @doc "Stores a `dev.qory.runtime.result` event of `run` at `sequence`, with `data`."
  def result_event!(%Run{} = run, sequence, data) do
    Repo.insert!(%Event{
      organisation_id: run.organisation_id,
      workspace_id: run.workspace_id,
      run_id: run.id,
      sequence: sequence,
      node_event_id: Ecto.UUID.generate(),
      type: "dev.qory.runtime.result",
      time: DateTime.utc_now(),
      data: data,
      received_at: DateTime.utc_now()
    })
  end

  @doc "An explore result whose verdict is `understood`; `attrs` overrides its members."
  def understood_result(attrs \\ %{}) do
    Map.merge(
      %{
        "version" => 1,
        "verdict" => "understood",
        "message" => """
        ## What this is

        The basket keeps the price from before the sale.

        ## How to do it

        Read the price from the catalogue each time.

        ## Alternatives

        - Clear the basket at a sale. Why not: it loses what people chose.
        """
      },
      Map.new(attrs)
    )
  end

  @doc """
  An explore result whose verdict is `not_understood`, asking `questions`: each a question
  with its options, or a text, a question that offers none.
  """
  def questions_result(questions \\ ["Which basket?", "Which sale?"]) do
    questions =
      Enum.map(questions, fn
        text when is_binary(text) -> %{"question" => text, "options" => []}
        %{} = question -> question
      end)

    %{"version" => 1, "verdict" => "not_understood", "questions" => questions}
  end

  # `fields` with the collection ref of its target, the value of `key` in `fields`, for a
  # target that has an address and no ref, so that the row keeps the rule that a row
  # with a target system has a ref.
  defp put_target_ref(%{target_system: system} = fields, key) when is_binary(system),
    do: Map.put_new(fields, :target_collection_external_ref, Map.fetch!(fields, key))

  defp put_target_ref(fields, _key), do: fields
end
