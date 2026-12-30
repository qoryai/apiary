defmodule Apiary.Artifacts.AcceptanceCriteriaSchemaTest do
  # The schema of the type acceptance-criteria,
  # `priv/schemas/artifacts/acceptance-criteria.schema.json`, is a byte copy of qory's
  # acceptance criteria format, `contracts/harness/v1/acceptance-criteria.schema.json`, at
  # qory commit a0cad186. The test pins the file's SHA-256: update the hash and the commit
  # with the file.
  use ExUnit.Case, async: true

  @path Path.expand("../../../priv/schemas/artifacts/acceptance-criteria.schema.json", __DIR__)
  @sha256 "ba8290f139b0712c8183d98af6b266362913f6cd00f1fdfb979145e8bc64658b"

  test "is the bytes of the acceptance criteria schema the hash pins" do
    bytes = File.read!(@path)
    assert Base.encode16(:crypto.hash(:sha256, bytes), case: :lower) == @sha256
  end
end
