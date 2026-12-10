defmodule Apiary.Contract.PushRefsFixturesTest do
  # The Forager contract's fixtures of an apply item with `push_refs` and of a push
  # credential, vendored at the commit in `.forager-contract-ref`: each valid fixture passes
  # the run configuration schema as Forager and Qory Apiary read it, and each invalid one is
  # refused by both.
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

  test "each push_refs fixture, with one ref and with two, passes the run configuration schema" do
    for file <- ~w(credentials-forge-push.json push-refs.json) do
      bytes = fixture("run-configuration/" <> file)
      assert ForagerSchemas.validate("run-configuration.schema.json", bytes) == :ok, file
      assert Schema.validate(bytes) == :ok, file
    end

    assert %{"credentials" => [%{"apply" => [%{"push_refs" => [_one, _two]}]}]} =
             "run-configuration/push-refs.json" |> fixture() |> Jason.decode!()
  end

  # No ref, a ref twice, 65 refs, a tag, a short branch name, and `push_ref`, the member
  # before `push_refs`.
  test "each invalid push_refs fixture fails the run configuration schema" do
    for file <- ~w(run-configuration-credentials-push-refs-empty.json
                   run-configuration-credentials-push-refs-twice.json
                   run-configuration-credentials-push-refs-65.json
                   run-configuration-credentials-push-refs-tag.json
                   run-configuration-credentials-push-refs-branch-name.json
                   run-configuration-credentials-push-ref.json) do
      bytes = fixture("invalid/" <> file)
      assert {:error, _} = ForagerSchemas.validate("run-configuration.schema.json", bytes), file
      assert {:error, _} = Schema.validate(bytes), file
    end
  end

  test "the push credential fixture passes the run configuration schema" do
    bytes = fixture("run-configuration/push.json")
    assert ForagerSchemas.validate("run-configuration.schema.json", bytes) == :ok
    assert Schema.validate(bytes) == :ok
  end

  test "a credential purpose other than harness, work and push fails the schema" do
    document = "run-configuration/push.json" |> fixture() |> Jason.decode!()

    bytes =
      update_in(document, ["credentials", Access.at(1), "purpose"], fn _push -> "merge" end)
      |> Jason.encode!()

    assert {:error, _} = ForagerSchemas.validate("run-configuration.schema.json", bytes)
    assert {:error, _} = Schema.validate(bytes)
  end
end
