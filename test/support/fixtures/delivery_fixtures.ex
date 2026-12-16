defmodule Apiary.DeliveryFixtures do
  @moduledoc """
  Test helpers for the delivery of a version to an adapter (`Apiary.Artifacts.Delivery`):
  an artifact, its versions and a change request written straight into the tables, with
  the fields of `attrs`.
  """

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
