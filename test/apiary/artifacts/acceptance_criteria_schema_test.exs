defmodule Apiary.Artifacts.AcceptanceCriteriaSchemaTest do
  # The schema of the type acceptance-criteria,
  # `priv/schemas/artifacts/acceptance-criteria.schema.json`, is a byte copy of qory's
  # acceptance criteria format, `contracts/harness/v1/acceptance-criteria.schema.json`, at
  # qory commit a0c4022d. The test pins the file's SHA-256: update the hash and the commit
  # with the file.
  use ExUnit.Case, async: true

  @path Path.expand("../../../priv/schemas/artifacts/acceptance-criteria.schema.json", __DIR__)
  @sha256 "cc2623465da5e2fc0dbdffa6979d46a7eb66d87a446478c6a462ea4374bc9fcb"

  test "is the bytes of the acceptance criteria schema the hash pins" do
    bytes = File.read!(@path)
    assert Base.encode16(:crypto.hash(:sha256, bytes), case: :lower) == @sha256
  end
end
