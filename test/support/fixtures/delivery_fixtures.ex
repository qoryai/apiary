defmodule Apiary.DeliveryFixtures do
  @moduledoc """
  Test helpers for the delivery of a version to an adapter (`Apiary.Artifacts.Delivery`):
  an artifact, its versions and a change request written straight into the tables, with
  the fields of `attrs`.
  """

  import Ecto.Query, only: [from: 2]

  alias Apiary.Artifacts.{Artifact, Version}
  alias Apiary.ChangeRequests.ChangeRequest
  alias Apiary.Repo

  @doc "An artifact of `type` and `name` on `work_item`."
  def artifact_fixture(work_item, type, name) do
    Repo.insert!(%Artifact{
      public_id: Apiary.PublicId.generate("af"),
      organisation_id: work_item.organisation_id,
      workspace_id: work_item.workspace_id,
      work_item_id: work_item.id,
      type: type,
      name: name,
      inserted_at: ~U[2026-11-20 08:00:00.000000Z]
    })
  end

  @doc "Version `number` of `artifact`, a person's, with the fields of `attrs`."
  def version_fixture(%Artifact{} = artifact, number, attrs \\ []) do
    Repo.insert!(
      struct!(
        %Version{
          public_id: Apiary.PublicId.generate("av"),
          organisation_id: artifact.organisation_id,
          workspace_id: artifact.workspace_id,
          artifact_id: artifact.id,
          number: number,
          writer: :person,
          inserted_at: ~U[2026-11-20 09:00:00.000000Z]
        },
        attrs
      )
    )
  end

  @doc """
  An open change request of `work_item`, with the fields of `attrs`. A version belongs to
  it with `change_request_id` in the attrs of `version_fixture/3`.
  """
  def change_request_fixture(work_item, attrs \\ []) do
    Repo.insert!(
      struct!(
        %ChangeRequest{
          public_id: Apiary.PublicId.generate("cr"),
          organisation_id: work_item.organisation_id,
          workspace_id: work_item.workspace_id,
          work_item_id: work_item.id,
          collection: "example/shop",
          opened_at: ~U[2026-11-20 09:00:00.000000Z]
        },
        attrs
      )
    )
  end

  @doc """
  `version` delivered by an adapter of `scope`'s workspace: marked sent to it, as a send
  does, then its reply stored through `Apiary.Artifacts.Delivery.delivered/2`, with the
  change's address `url`. Returns the version as stored.
  """
  def delivered_fixture(scope, %Version{} = version, url) do
    collection = Apiary.NodesFixtures.collection_fixture(scope)

    {1, _rows} =
      Repo.update_all(
        from(v in Version, where: v.id == ^version.id),
        set: [
          delivery: :sent,
          delivery_adapter_id: collection.adapter_id,
          delivery_collection_ref: collection.external_ref
        ]
      )

    {:ok, :stored} =
      Apiary.Artifacts.Delivery.delivered(collection.adapter_id, %{
        change_request_id: version.public_id,
        collection: collection.external_ref,
        reply: %{"action" => "created", "address" => %{"url" => url, "ref" => "#42"}}
      })

    Repo.get!(Version, version.id)
  end

  @doc """
  An open change request that no run opened, of `organisation_id`, as an adapter reported
  it, with the fields of `attrs`: it has no work item and no workspace.
  """
  def seen_change_request_fixture(organisation_id, attrs \\ []) do
    ref = "#{System.unique_integer([:positive])}"

    Repo.insert!(
      struct!(
        %ChangeRequest{
          public_id: Apiary.PublicId.generate("cr"),
          organisation_id: organisation_id,
          origin: :seen,
          collection: "example/shop",
          external_ref: ref,
          url: "https://forge.example.com/acme/shop/pull/#{ref}",
          title: "Keep the sale price in the basket",
          change_kind: "pull-request",
          links: [],
          urls: [],
          texts: [],
          seen_at: ~U[2026-11-20 09:00:00Z],
          opened_at: ~U[2026-11-20 09:00:00.000000Z]
        },
        attrs
      )
    )
  end
end
