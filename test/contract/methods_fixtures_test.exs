defmodule Apiary.Contract.MethodsFixturesTest do
  # The Forager contract's fixtures of an apply item with `methods`, vendored at the commit
  # in `.forager-contract-ref`: the valid fixture passes the run configuration schema as
  # Forager and Qory Apiary read it, and each invalid one is refused by both.
  use ExUnit.Case, async: true

  alias Apiary.ForagerSchemas
  alias Apiary.Policy.Schema

  @moduletag :contract

  @root Path.expand("../..", __DIR__)
  @fixtures "test/fixtures/forager-contract/"

  defp fixture(path) do
    assert (@fixtures <> path) in Apiary.ContractFixtures.vendored(), path
    File.read!(Path.join([@root, @fixtures, path]))
  end

  test "the methods fixture passes the run configuration schema" do
    bytes = fixture("run-configuration/credentials-methods.json")
    assert ForagerSchemas.validate("run-configuration.schema.json", bytes) == :ok
    assert Schema.validate(bytes) == :ok
  end

  test "each invalid methods fixture fails the run configuration schema" do
    for name <- ~w(duplicate empty lower-case string unknown) do
      file = "invalid/run-configuration-credentials-apply-methods-#{name}.json"
      bytes = fixture(file)
      assert {:error, _} = ForagerSchemas.validate("run-configuration.schema.json", bytes), file
      assert {:error, _} = Schema.validate(bytes), file
    end
  end
end
