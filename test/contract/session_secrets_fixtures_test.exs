defmodule Apiary.Contract.SessionSecretsFixturesTest do
  # The Forager contract's fixtures of session secrets, vendored at the commit in
  # `.forager-contract-ref`: the valid run configuration passes the schema as Forager and
  # Qory Apiary read it, and the one with a name that is no variable's name is refused by
  # both; the secrets request for session secrets alone passes its schema; and the sealed
  # plaintext with a session value passes the plaintext's schema.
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

  test "the run configuration with session secrets passes the schema" do
    bytes = fixture("run-configuration/session-secrets.json")
    assert ForagerSchemas.validate("run-configuration.schema.json", bytes) == :ok
    assert Schema.validate(bytes) == :ok
    assert Jason.decode!(bytes)["session_secrets"] == ["SIGNING_KEY", "DATABASE_PASSWORD"]
  end

  test "a session secret whose name is no variable's name fails the schema" do
    bytes = fixture("invalid/run-configuration-session-secrets-name.json")
    assert {:error, _} = ForagerSchemas.validate("run-configuration.schema.json", bytes)
    assert {:error, _} = Schema.validate(bytes)
  end

  test "a secrets request for session secrets alone passes its schema" do
    bytes = fixture("secrets-request/start-session-secrets.json")
    assert ForagerSchemas.validate("secrets-request.schema.json", bytes) == :ok
    refute Map.has_key?(Jason.decode!(bytes), "credentials")
  end

  test "a sealed plaintext with session values passes its schema" do
    bytes = fixture("sealed/plaintext-session-not-requested.json")
    assert ForagerSchemas.validate("sealed-plaintext.schema.json", bytes) == :ok
    assert Jason.decode!(bytes)["session_secrets"] == ["SIGNING_KEY"]
  end
end
