defmodule Apiary.Adapters.EventKindsTest do
  # The kinds of work item event of an adapter, from its latest start's description
  # (`Apiary.Nodes.Node.source_role_changeset/2`): the items as the description has them,
  # and none where the description lists none.
  use Apiary.DataCase, async: true

  import Apiary.NodesFixtures

  alias Apiary.Nodes.Node
  alias Apiary.Repo

  @tag needs: :factory
  test "a start stores the description's event_kinds, and the next start replaces them" do
    adapter = adapter_fixture()
    assert adapter.event_kinds == []

    described = describe_source(adapter, "example-source-events.json")

    assert %{"kind" => "case.replied", "label" => "When a customer replies"} in described.event_kinds
    assert length(described.event_kinds) == 11
    assert Repo.get!(Node, adapter.id).event_kinds == described.event_kinds

    assert describe_source(described, "acme-tracker.json").event_kinds == []
    assert Repo.get!(Node, adapter.id).event_kinds == []
  end
end
