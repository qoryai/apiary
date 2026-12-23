defmodule Apiary.Artifacts.VerificationSchemaTest do
  # The schema of the type verification, `priv/schemas/artifacts/verification.schema.json`,
  # is a byte copy of qory's verification format,
  # `contracts/harness/v1/verification.schema.json`, at qory commit a0c4022d. The test pins
  # the file's SHA-256: update the hash and the commit with the file.
  use ExUnit.Case, async: true

  @path Path.expand("../../../priv/schemas/artifacts/verification.schema.json", __DIR__)
  @sha256 "1fd2edd3a7847e81a661729f650fdea64b1115bd8e14e1365876cad17c6d741b"

  test "is the bytes of the verification schema the hash pins" do
    bytes = File.read!(@path)
    assert Base.encode16(:crypto.hash(:sha256, bytes), case: :lower) == @sha256
  end
end
