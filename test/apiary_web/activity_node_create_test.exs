defmodule ApiaryWeb.ActivityNodeCreateTest do
  # The Change of `node.create`: the node's kind and the name it was created with, else
  # its id.
  use ExUnit.Case, async: true

  alias ApiaryWeb.Activity.Describer.Core

  test "names a pool or a gateway by its name" do
    assert Core.change(:"node.create", %{}, pool("spot-runners"), %{}) ==
             [["Pool", " ", "spot-runners"]]

    assert Core.change(:"node.create", %{}, %{pool("edge-01") | "kind" => "gateway"}, %{}) ==
             [["Gateway", " ", "edge-01"]]
  end

  test "keeps the id where the entry has no name" do
    assert Core.change(:"node.create", %{}, Map.delete(pool(nil), "name"), %{}) ==
             [["Pool", " ", {:m, "np_0123456789abcdef"}]]

    assert Core.change(:"node.create", %{}, pool(""), %{}) ==
             [["Pool", " ", {:m, "np_0123456789abcdef"}]]
  end

  defp pool(name),
    do: %{"kind" => "pool", "public_id" => "np_0123456789abcdef", "name" => name}
end
