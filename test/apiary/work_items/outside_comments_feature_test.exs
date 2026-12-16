defmodule Apiary.WorkItems.OutsideCommentsFeatureTest do
  # A comment from outside on a work item's change request is in its Thread and its count
  # only with the workflow model on (`Apiary.WorkItems.thread/3`, `count_comments/2`). The
  # features are the node's, so this module is not async.
  use Apiary.DataCase, async: false

  import Apiary.DeliveryFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.WorkItems

  defp with_comment(scope) do
    work_item = work_item_fixture(scope)
    change_request = change_request_fixture(work_item)

    Repo.insert!(%Apiary.Facts.Fact{
      organisation_id: change_request.organisation_id,
      workspace_id: change_request.workspace_id,
      change_request_id: change_request.id,
      work_item_id: work_item.id,
      adapter_id: work_item.adapter_id,
      kind: "change.review_commented",
      key: "c1",
      state: :open,
      summary: "Riley Example commented on the change.",
      reported_at: DateTime.utc_now(),
      comment_author_name: "Riley Example",
      comment_text: "Round the tax too.",
      comment_url: "https://example.com/pull/7#comment-1"
    })

    work_item
  end

  defp outside(scope, work_item),
    do: for(%{kind: :outside_comment} = entry <- WorkItems.thread(scope, work_item), do: entry)

  @tag with_features: [:observability, :security, :secrets, :factory]
  test "with the factory alone, neither shows nor counts" do
    %{scope: scope} = sign_up_fixture()
    work_item = with_comment(scope)
    assert outside(scope, work_item) == []
    assert WorkItems.count_comments(scope, work_item) == 0
  end

  @tag with_features: [:observability, :security, :secrets, :factory, :workflow_model]
  test "with the workflow model, shows and counts" do
    %{scope: scope} = sign_up_fixture()
    work_item = with_comment(scope)

    assert [%{comment: %{author: "Riley Example", text: "Round the tax too."}}] =
             outside(scope, work_item)

    assert WorkItems.count_comments(scope, work_item) == 1
  end
end
