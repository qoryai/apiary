defmodule Apiary.Contract.StepsFixturesTest do
  # The Forager contract's fixtures of a host credential with `steps`, vendored at the
  # commit in `.forager-contract-ref`: the valid fixture passes the run configuration
  # schema as Forager and Qory Apiary read it; each fixture the schema refuses is refused
  # by both; and `dev.qory.run.policy_applied` lists a credential's `steps`.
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

  test "the steps fixture passes the run configuration schema" do
    bytes = fixture("run-configuration/steps-read.json")
    assert ForagerSchemas.validate("run-configuration.schema.json", bytes) == :ok
    assert Schema.validate(bytes) == :ok

    for entry <- Jason.decode!(bytes)["credentials"] do
      assert entry["steps"] == "read"
      refute Map.has_key?(entry, "purpose")
      assert Enum.all?(entry["apply"], &match?(%{"paths" => [_ | _]}, &1))
    end
  end

  test "steps other than read, on an API credential, or with an item without paths fail the schema" do
    for file <- ~w(run-configuration-credentials-steps-write.json
                   run-configuration-credentials-api-steps.json
                   run-configuration-credentials-steps-no-paths.json) do
      bytes = fixture("invalid/" <> file)
      assert {:error, _} = ForagerSchemas.validate("run-configuration.schema.json", bytes), file
      assert {:error, _} = Schema.validate(bytes), file
    end
  end

  # Forager refuses these two past the schema, which takes them: a harness credential and
  # a push credential with `steps`. Qory Apiary sends `steps` on no entry with a `purpose`
  # (`Apiary.Runs.RunPackageSources`).
  test "the fixtures of steps on a harness or a push credential are vendored" do
    for file <- ~w(run-configuration-beyond-schema-credentials-harness-steps.json
                   run-configuration-beyond-schema-credentials-push-steps.json) do
      document = Jason.decode!(fixture("invalid/" <> file))
      assert Enum.any?(document["credentials"], &(&1["steps"] == "read" and &1["purpose"])), file
    end
  end

  test "a policy_applied event lists steps read of a credential, and no other value" do
    assert "priv/contract/events/run.policy_applied.schema.json" in Apiary.ContractFixtures.vendored()

    data = fn credential ->
      %{
        "mode" => "observe",
        "allow" => ["npm.example.com"],
        "source" => "none",
        "credentials" => [credential]
      }
    end

    credential = %{
      "name" => "package-1",
      "hosts" => ["npm.example.com"],
      "scheme" => "bearer",
      "paths" => ["/npm/*"]
    }

    schema = "events/run.policy_applied.schema.json"
    assert ForagerSchemas.validate(schema, data.(credential)) == :ok
    assert ForagerSchemas.validate(schema, data.(Map.put(credential, "steps", "read"))) == :ok

    assert {:error, _} =
             ForagerSchemas.validate(schema, data.(Map.put(credential, "steps", "write")))
  end
end
