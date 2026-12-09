defmodule Apiary.WorkItems.TakeInAgainSentChangeTest do
  # A take in again into another workspace (`Apiary.WorkItems.take_in_again/3`) of a work
  # item whose change request was sent: its version keeps the adapter and the collection it
  # was sent to, and the adapter's reply or failure report still finds it, directly or
  # through `POST /v1/work-items/changes/submitted`, while the target's row stays in the
  # first workspace.
  use Apiary.DataCase, async: true

  import Phoenix.ConnTest, only: [build_conn: 0]
  import Apiary.ContractFixtures, only: [signed_post: 5, signed_answer?: 1]
  import Apiary.DeliveryFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.{Repo, WorkItems}
  alias Apiary.Artifacts.{Delivery, Version}
  alias Apiary.Runs.Target
  alias Apiary.WorkItems.WorkItem

  @moduletag needs: :factory

  # A work item taken in, with an artifact, the target's row of its workspace, and the
  # scope of a second workspace of the organisation.
  defp taken_in do
    %{scope: scope} = sign_up_fixture()
    connection = ticket_connection_fixture(scope)
    ticket = backlog_ticket_fixture(scope, connection: connection)
    {:ok, work_item} = WorkItems.take_in(scope, ticket.public_id)

    target_id =
      Target.id_of(work_item.organisation_id, work_item.workspace_id, WorkItem.target(work_item))

    %{
      scope: scope,
      connection: connection,
      ticket: ticket,
      work_item: work_item,
      target: Repo.get!(Target, target_id),
      artifact: artifact_fixture(work_item, "pull-request", "main"),
      elsewhere: workspace_scope(scope.user, workspace_fixture(scope.organisation))
    }
  end

  # Where a version sent to `target` went, as `Apiary.Artifacts.Delivery` stores it.
  defp sent_to(target, attrs) do
    attrs ++
      [
        delivery_adapter_id: target.adapter_id,
        delivery_collection_ref: target.collection_external_ref
      ]
  end

  # Closes the work item, ends its ticket, and takes it in again in the second workspace.
  defp take_in_again!(ctx) do
    {:ok, _closed} = WorkItems.close(ctx.scope, Repo.get!(WorkItem, ctx.work_item.id))
    ctx.ticket |> Ecto.Changeset.change(disconnected_at: DateTime.utc_now()) |> Repo.update!()

    record =
      backlog_ticket_fixture(ctx.elsewhere,
        connection: ctx.connection,
        external_ref: ctx.ticket.external_ref
      )

    assert {:ok, again} = WorkItems.take_in_again(ctx.elsewhere, record.public_id)
    assert again.workspace_id == ctx.elsewhere.workspace.id
    again
  end

  test "moves a work item with a sent change request to another workspace" do
    ctx = taken_in()

    version =
      version_fixture(
        ctx.artifact,
        1,
        sent_to(ctx.target,
          delivery: :delivered,
          delivery_reply: %{
            "action" => "created",
            "address" => %{"url" => "https://forge.example.com/p/1"}
          },
          delivery_at: DateTime.utc_now()
        )
      )

    take_in_again!(ctx)

    assert %{
             workspace_id: workspace_id,
             delivery: :delivered,
             delivery_adapter_id: adapter_id,
             delivery_collection_ref: collection
           } = Repo.get!(Version, version.id)

    assert {workspace_id, adapter_id, collection} ==
             {ctx.elsewhere.workspace.id, ctx.target.adapter_id,
              ctx.target.collection_external_ref}

    assert Repo.get!(Target, ctx.target.id).workspace_id == ctx.work_item.workspace_id
  end

  test "stores the adapter's reply and failure report on versions sent before the move" do
    ctx = taken_in()
    replied = version_fixture(ctx.artifact, 1, sent_to(ctx.target, delivery: :sent))
    refused = version_fixture(ctx.artifact, 2, sent_to(ctx.target, delivery: :sent))

    take_in_again!(ctx)

    reply = %{"action" => "created", "address" => %{"url" => "https://forge.example.com/p/1"}}
    collection = ctx.target.collection_external_ref

    assert Delivery.delivered(ctx.target.adapter_id, %{
             change_request_id: replied.public_id,
             collection: collection,
             reply: reply
           }) == {:ok, :stored}

    assert Delivery.failed(ctx.target.adapter_id, %{
             change_request_id: refused.public_id,
             collection: collection,
             reason: :refused,
             detail: "The forge closed the repository."
           }) == {:ok, :stored}

    assert %{delivery: :delivered, delivery_reply: ^reply, workspace_id: workspace_id} =
             Repo.get!(Version, replied.id)

    assert workspace_id == ctx.elsewhere.workspace.id

    assert %{
             delivery: :failed,
             delivery_failure: :refused,
             delivery_detail: "The forge closed the repository."
           } = Repo.get!(Version, refused.id)
  end

  test "stores the reply that the adapter posts to the endpoint after the move" do
    ctx = taken_in()
    version = version_fixture(ctx.artifact, 1, sent_to(ctx.target, delivery: :sent))

    take_in_again!(ctx)

    adapter = Repo.get!(Apiary.Nodes.Node, ctx.target.adapter_id)

    %{access_key: key, pair: pair} =
      Apiary.AccessKeysFixtures.enrolled_key_fixture(instance_admin_scope(), adapter)

    body = %{
      "version" => 1,
      "time" => DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601(),
      "change_request_id" => version.public_id,
      "target" => %{"collection" => ctx.target.collection_external_ref},
      "action" => "created",
      "address" => %{"url" => "https://support.example.org/cases/CASE-1042/replies/3"}
    }

    conn =
      signed_post(build_conn(), key.key_id, pair.secret, body,
        target: "/v1/work-items/changes/submitted",
        content_type: "application/json",
        delivery: nil
      )

    assert conn.status == 204
    assert signed_answer?(conn)

    assert %{delivery: :delivered, delivery_reply: reply, workspace_id: workspace_id} =
             Repo.get!(Version, version.id)

    assert reply == Map.take(body, ~w(action address))
    assert workspace_id == ctx.elsewhere.workspace.id
  end
end
