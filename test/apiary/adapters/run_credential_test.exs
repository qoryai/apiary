defmodule Apiary.Adapters.RunCredentialTest do
  # `Apiary.Adapters.RunCredential`: the credential document is kept with only the members
  # Qory Apiary reads, so no member it did not check reaches a run.
  use ExUnit.Case, async: true

  alias Apiary.Adapters.RunCredential

  @document %{
    "version" => 1,
    "token" => "fixture-token",
    "expires_at" => "2026-10-15T13:00:00Z",
    "apply" => [
      %{
        "hosts" => ["code.example.com"],
        "scheme" => "basic",
        "username" => "x-access-token",
        "paths" => ["/acme/shop"]
      },
      %{
        "hosts" => ["api.example.com"],
        "scheme" => "header",
        "header" => "X-Token",
        "methods" => ["GET", "HEAD"]
      }
    ]
  }

  test "a document of the members Qory Apiary reads is kept as it is" do
    assert %RunCredential{document: @document, expires_at: ~U[2026-10-15 13:00:00Z]} =
             RunCredential.new(@document)

    document = Map.delete(@document, "expires_at")
    assert %RunCredential{document: ^document, expires_at: nil} = RunCredential.new(document)
  end

  test "a member the contract does not define is absent from the kept document, at any depth" do
    [first, second] = @document["apply"]

    answer =
      Map.merge(@document, %{
        "extra" => "x",
        "must_understand" => ["/token"],
        "apply" => [
          Map.put(first, "extra", %{"a" => 1}),
          Map.merge(second, %{"push_refs" => ["refs/heads/main"], "must_understand" => []})
        ]
      })

    %RunCredential{document: document} = RunCredential.new(answer)
    assert document == @document
    refute Map.has_key?(document, "extra")
    refute Map.has_key?(document, "must_understand")
    refute Enum.any?(document["apply"], &Map.has_key?(&1, "extra"))
    refute Enum.any?(document["apply"], &Map.has_key?(&1, "push_refs"))
  end
end
