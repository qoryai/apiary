defmodule ApiaryWeb.ActivityWorkItemLinksTest do
  # The Activity lines of a member's acts on a work item's links to change requests, made
  # by `Apiary.ChangeRequests.Links` and read back from the trail.
  use Apiary.DataCase, async: true

  import Ecto.Query, only: [from: 2]
  import Apiary.DeliveryFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.Audit.Entry
  alias Apiary.ChangeRequests.Links
  alias ApiaryWeb.Activity.Describer.Core

  @moduletag needs: :factory

  @action :"work_item.link_change"

  test "the label, offered in the filter, and the sentences" do
    %{scope: scope} = sign_up_fixture()
    work_item = work_item_fixture(scope)
    connection = ticket_connection_fixture(scope)
    collection = source_collection_fixture(scope, connection)

    row =
      seen_change_request_fixture(scope.organisation.id,
        adapter_id: connection.adapter_id,
        collection: collection.external_ref
      )

    {:ok, _link} = Links.link_by_member(scope, work_item, row)
    {:ok, _link} = Links.remove_link(scope, work_item, row)

    assert Core.label(@action) == "Change request link changed"
    assert Core.offered?(scope, @action)

    entries =
      Repo.all(from e in Entry, where: e.action == ^Atom.to_string(@action), order_by: e.id)

    assert Enum.map(entries, &Core.sentence(@action, &1, %{})) == [
             "Linked a change request to a work item",
             "Removed a change request's link to a work item"
           ]
  end
end
