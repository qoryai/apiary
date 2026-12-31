defmodule Apiary.Adapters.ApplicationAdapterTest do
  # What Qory Apiary keeps of the description of an adapter of a connected application (the
  # role `application_adapter`, `Apiary.Nodes.Node.source_role_changeset/2`), which is no
  # source of work, and what the database holds it to.
  use Apiary.DataCase, async: true

  import Ecto.Query
  import Apiary.DescriptionFixtures
  import Apiary.NodesFixtures
  import Apiary.OrganisationsFixtures

  alias Apiary.{Adapters, Repo}
  alias Apiary.Integrations.Description
  alias Apiary.Nodes.Node

  @moduletag needs: :factory

  @file_name "example-application-adapter.json"

  defp webshop(change \\ & &1),
    do: @file_name |> contract_description() |> change.() |> read_description()

  test "its description has no items and no collections, and the keys of both kinds" do
    description = webshop()
    refute Description.items?(description)
    refute Description.collections?(description)
    assert Description.connection_secrets(description) == ["api-key", "client-secret"]
    assert Description.source_secrets(description) == ["client-secret"]

    assert Description.disconnect(description) ==
             "To end the key, delete it in Webshop: Settings, then API keys."

    assert %{"connect" => %{"steps" => [_, _]}} = Description.source_guide(description)
  end

  test "is kept on the adapter, and a later description of a source clears it" do
    adapter = describe_source(adapter_fixture(), @file_name)
    assert adapter.connection_secret_names == ["api-key", "client-secret"]
    assert adapter.secret_names == ["client-secret"]
    assert adapter.disconnect =~ "delete it in Webshop"
    refute Adapters.items?(adapter)
    refute Adapters.collections?(adapter)
    assert Adapters.connection_keys?(adapter)

    adapter = describe_source(adapter, "example-tracker.json")
    assert {adapter.connection_secret_names, adapter.disconnect} == {nil, nil}
    assert Adapters.items?(adapter)
    assert Adapters.collections?(adapter)
    refute Adapters.connection_keys?(adapter)
  end

  test "an adapter without keys for a connection keeps none" do
    description =
      webshop(fn document ->
        {_names, document} =
          pop_in(document, ["roles", "application_adapter", "connection_secrets"])

        document
      end)

    adapter = adapter_fixture() |> Node.source_role_changeset(description) |> Repo.update!()
    refute Adapters.connection_keys?(adapter)
    refute Adapters.collections?(adapter)
  end

  test "the database keeps these only on an adapter, and the names only in their form" do
    adapter = adapter_fixture()
    %{scope: scope} = sign_up_fixture()
    node = node_fixture(scope)

    for {id, set, check} <- [
          {adapter.id, [connection_secret_names: ["API-key"]], ~r/connection_secret_names_check/},
          {adapter.id, [connection_secret_names: []], ~r/connection_secret_names_check/},
          {node.id, [connection_secret_names: ["api-key"]], ~r/connection_secret_names_check/},
          {node.id, [disconnect: "text"], ~r/nodes_disconnect_check/},
          {node.id, [collections: false], ~r/nodes_collections_check/}
        ] do
      assert_raise Postgrex.Error, check, fn ->
        Repo.transaction(fn ->
          Repo.update_all(from(n in Node, where: n.id == ^id), set: set)
        end)
      end
    end
  end
end
