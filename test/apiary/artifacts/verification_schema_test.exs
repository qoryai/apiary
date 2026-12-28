defmodule Apiary.Artifacts.VerificationSchemaTest do
  # The schema of the type verification, `priv/schemas/artifacts/verification.schema.json`,
  # is a byte copy of qory's verification format,
  # `contracts/harness/v1/verification.schema.json`, at qory commit 270047f5. The test pins
  # the file's SHA-256: update the hash and the commit with the file.
  use ExUnit.Case, async: true

  @path Path.expand("../../../priv/schemas/artifacts/verification.schema.json", __DIR__)
  @sha256 "ec4a74a5e39ea4080c82995d4cb7e967c43ade0e26f96b1031383c64bd72a205"

  test "is the bytes of the verification schema the hash pins" do
    bytes = File.read!(@path)
    assert Base.encode16(:crypto.hash(:sha256, bytes), case: :lower) == @sha256
  end
end
