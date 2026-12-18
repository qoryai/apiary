defmodule Apiary.Adapters.CallWireResourcesTest do
  # The `resources` of a run-credential call for the purpose `work`, as
  # `run-credential.schema.json` bounds them: 1 to 250, none twice, for the access `read`,
  # and exactly one for `write`.
  use ExUnit.Case, async: true

  alias Apiary.Adapters.{CallWire, Wire}

  @fixtures Path.expand("../../fixtures/integration-contract/adapter/run-credential", __DIR__)

  defp fixture(name) do
    {:ok, body} = @fixtures |> Path.join(name) |> File.read!() |> Wire.decode()
    body
  end

  defp refs(count), do: for(n <- 1..count, do: "C_#{n}")

  defp work(access, resources),
    do: %{fixture("write-work.json") | "access" => access, "resources" => resources}

  test "a read work call that lists 250 resources is accepted" do
    body = fixture("read-work-250-resources.json")

    assert length(body["resources"]) == 250
    assert CallWire.call?("run-credential", body)
  end

  test "a read work call that lists 2 resources is accepted" do
    body = fixture("read-work-two-resources.json")

    assert length(body["resources"]) == 2
    assert CallWire.call?("run-credential", body)
  end

  test "a read work call that lists 251 resources is refused" do
    assert CallWire.call?("run-credential", work("read", refs(250)))
    refute CallWire.call?("run-credential", work("read", refs(251)))
  end

  test "a read work call that lists a resource twice is refused" do
    assert CallWire.call?("run-credential", work("read", ["C_1", "C_2"]))
    refute CallWire.call?("run-credential", work("read", ["C_1", "C_1"]))
    refute CallWire.call?("run-credential", work("read", refs(249) ++ ["C_1"]))
  end

  test "a read work call that lists no resource is refused" do
    refute CallWire.call?("run-credential", work("read", []))
  end

  test "a write work call lists exactly one resource" do
    assert CallWire.call?("run-credential", work("write", ["C_1"]))
    refute CallWire.call?("run-credential", work("write", ["C_1", "C_2"]))
    refute CallWire.call?("run-credential", work("write", []))
  end

  test "a harness call keeps its limit of 64 resources" do
    harness = fixture("read-harness.json")

    assert CallWire.call?("run-credential", %{harness | "resources" => refs(64)})
    refute CallWire.call?("run-credential", %{harness | "resources" => refs(65)})
  end
end
