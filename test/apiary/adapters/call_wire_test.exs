defmodule Apiary.Adapters.CallWireTest do
  # The bodies of the calls for a run's credential, to resolve addresses and to read a
  # document, under a grant or as public, and their answers (`Apiary.Adapters.CallWire`), against the integration
  # contract's fixtures: each valid one accepted, each invalid one refused, and the
  # rules the schemas leave to the reader, checked one by one.
  use ExUnit.Case, async: true

  alias Apiary.Adapters.{CallWire, Wire}

  @fixtures Path.expand("../../fixtures/integration-contract/adapter", __DIR__)

  defp fixture(path) do
    {:ok, body} = @fixtures |> Path.join(path) |> File.read!() |> Wire.decode()
    body
  end

  # The fixtures' time, and a moment before every expires_at in them.
  @now ~U[2026-10-15 12:00:00Z]

  @paths %{
    "run-credential" => "run-credential",
    "resolve" => "resolve",
    "read" => "read",
    "read-public" => "read-public"
  }

  # The path of the longest prefix of `name`, so `read-public-…` is not `read`.
  defp call_path(name) do
    @paths
    |> Enum.sort_by(fn {prefix, _path} -> -String.length(prefix) end)
    |> Enum.find_value(fn {prefix, path} ->
      if String.starts_with?(name, prefix <> "-") or name == prefix, do: path
    end)
  end

  defp answer(path, body, call \\ nil), do: CallWire.answer(path, body, call || call(path), @now)

  # The call each answer fixture answers.
  defp call("run-credential"), do: fixture("run-credential/read-harness.json")
  defp call("resolve"), do: fixture("resolve/two-addresses.json")
  defp call("read"), do: fixture("read/at-a-name.json")
  defp call("read-public"), do: fixture("read-public/at-a-name.json")

  test "the valid calls are accepted as written" do
    for {dir, path} <- [
          {"run-credential", "run-credential"},
          {"resolve", "resolve"},
          {"read", "read"},
          {"read-public", "read-public"}
        ],
        file <- Path.wildcard(Path.join([@fixtures, dir, "*.json"])),
        name = Path.relative_to(file, @fixtures) do
      assert CallWire.call?(path, fixture(name)), file
    end

    refute CallWire.call?("other", fixture("resolve/two-addresses.json"))

    # A read under a grant is no public read, and the other way round.
    refute CallWire.call?("read-public", fixture("read/at-a-name.json"))
    refute CallWire.call?("read", fixture("read-public/at-a-name.json"))
  end

  test "the valid answers are read as written" do
    assert {:ok, %{"token" => "fixture-access-token-for-tests-only"}} =
             answer("run-credential", fixture("run-credential-answer/read.json"))

    assert {:ok, %{"apply" => [%{"scheme" => "basic", "username" => "x-access"}]}} =
             answer("run-credential", fixture("run-credential-answer/write-without-expiry.json"))

    assert {:ok, %{"apply" => [%{"methods" => ["GET", "HEAD"], "paths" => ["/api/*"]}]}} =
             answer("run-credential", fixture("run-credential-answer/read-only-methods.json"))

    assert answer("resolve", fixture("resolve-answer/one-covered.json")) ==
             {:ok,
              [
                %{
                  address: "https://code.example.com/acme/harness",
                  grant_ref: "G_1",
                  resource_ref: "R_1001"
                },
                %{address: "reader@code.example.com:acme/tools", covered: false}
              ]}

    # The addresses each public answer is to.
    addresses = &%{"addresses" => for(%{"address" => a} <- &1["results"], do: a)}
    public = fixture("resolve-answer/public.json")
    both = fixture("resolve-answer/public-and-covered.json")

    assert answer("resolve", public, addresses.(public)) ==
             {:ok,
              [
                %{
                  address: "https://code.example.com/acme/public-stack",
                  resource_ref: "R_2001",
                  public: true,
                  public_ref: "example.com/team/project"
                },
                %{address: "https://code.example.com/acme/private-stack", covered: false}
              ]}

    assert answer("resolve", both, addresses.(both)) ==
             {:ok,
              [
                %{
                  address: "https://code.example.com/acme/harness",
                  grant_ref: "G_1",
                  resource_ref: "R_1001",
                  public: true,
                  public_ref: "example.com/team/harness"
                }
              ]}

    assert answer("read-public", fixture("read-answer/at-a-fixed-version.json")) ==
             answer("read", fixture("read-answer/at-a-fixed-version.json"))

    assert answer("read", fixture("read-answer/at-a-fixed-version.json")) ==
             {:ok,
              %{
                resolved_at: "3f2a91c4d5e6f708192a3b4c5d6e7f8091a2b3c4",
                content: "harness:\n  extends:\n    ref: v1\n",
                found: true
              }}

    assert answer("read", fixture("read-answer/no-document.json")) ==
             {:ok,
              %{
                resolved_at: "3f2a91c4d5e6f708192a3b4c5d6e7f8091a2b3c4",
                content: nil,
                found: false
              }}
  end

  test "each invalid call and answer of the contract is refused" do
    names =
      @fixtures
      |> Path.join("invalid/{run-credential,resolve,read}*.json")
      |> Path.wildcard()
      |> Enum.map(&Path.basename/1)

    assert length(names) == 57

    for name <- names do
      body = fixture("invalid/" <> name)
      path = call_path(name)

      if String.contains?(name, "-answer-"),
        do: assert(answer(path, body) == :error, name),
        else: refute(CallWire.call?(path, body), name)
    end
  end

  # The contract's reader ignores a member that it does not define, so this fixture is under
  # `closed/`: it fails only a closed copy of the schema. A call is Qory Apiary's, which
  # sends only the members the call's schema defines, so the member is still refused.
  test "a public read with a grant_ref is refused" do
    name = "read-public-with-grant-ref.json"
    refute CallWire.call?(call_path(name), fixture("closed/" <> name))
  end

  describe "a run credential's answer" do
    defp credential(changes) do
      body = fixture("run-credential-answer/read.json")
      put_in(body, ["credential"], Map.merge(body["credential"], changes))
    end

    test "expires_at is later than the call, with a zone, in any offset" do
      for value <- ["2026-10-15T12:00:01Z", "2026-10-15T15:00:00+02:00", "2026-10-15t13:00:00z"],
          do: assert({:ok, _} = answer("run-credential", credential(%{"expires_at" => value})))

      for value <- [
            "2026-10-15T12:00:00Z",
            "2026-10-15T13:00:00+02:00",
            "2026-10-15 13:00:00Z",
            1
          ] do
        assert answer("run-credential", credential(%{"expires_at" => value})) == :error,
               inspect(value)
      end
    end

    test "the token is 1 to 16,384 bytes, counted in bytes" do
      assert {:ok, _} =
               answer("run-credential", credential(%{"token" => String.duplicate("é", 8192)}))

      for token <- [String.duplicate("é", 8193), "", 1] do
        assert answer("run-credential", credential(%{"token" => token})) == :error
      end
    end

    test "each apply item has hosts, a scheme, and only the members the contract allows" do
      item = %{"hosts" => ["code.example.com"], "scheme" => "bearer"}

      for good <- [
            item,
            %{item | "scheme" => "header"} |> Map.put("header", "X-Token"),
            Map.put(item, "paths", ["/", "/api/*"]),
            Map.put(item, "paths", ["/repos/acme/shop/pulls/{}", "/a/{}/b", "/a/{}/{}*"]),
            Map.put(item, "methods", ["HEAD", "GET"]),
            Map.put(item, "methods", ~w(GET HEAD POST PUT PATCH DELETE OPTIONS))
          ] do
        assert {:ok, _} = answer("run-credential", credential(%{"apply" => [good]})),
               inspect(good)
      end

      for bad <- [
            Map.delete(item, "hosts"),
            Map.delete(item, "scheme"),
            %{item | "scheme" => "digest"},
            %{item | "hosts" => []},
            %{item | "hosts" => ["code.example.com", "code.example.com"]},
            %{item | "hosts" => ["Code.example.com"]},
            Map.put(item, "username", "a:b"),
            Map.put(item, "header", "X Token"),
            Map.put(item, "methods", ["TRACE"]),
            Map.put(item, "methods", [1]),
            Map.put(item, "paths", []),
            Map.put(item, "paths", ["api/*"]),
            Map.put(item, "paths", ["/a*b"]),
            Map.put(item, "paths", ["/a{b"]),
            Map.put(item, "paths", ["/a/{x}"]),
            Map.put(item, "paths", ["/a/{"]),
            Map.put(item, "paths", ["/a/}"]),
            Map.put(item, "paths", ["/a/a{}"]),
            Map.put(item, "paths", ["/a/{}b"]),
            Map.put(item, "paths", ["/a/{}x"]),
            Map.put(item, "paths", ["/a/{{}"]),
            Map.put(item, "paths", ["/a/{}}"]),
            Map.put(item, "push_refs", ["refs/heads/qory/wi_0123456789abcdef"]),
            Map.put(item, "push_refs", ["refs/heads/main"]),
            Map.put(item, "push_ref", "refs/heads/main"),
            Map.put(item, "token", "another-token")
          ] do
        assert answer("run-credential", credential(%{"apply" => [bad]})) == :error, inspect(bad)
      end

      assert answer("run-credential", credential(%{"apply" => []})) == :error
      assert answer("run-credential", credential(%{"placeholders" => ["X"]})) == :error
    end
  end

  describe "a run credential's answer's members" do
    @schema Path.expand(
              "../../fixtures/contract/integration/v1/run-credential-answer.schema.json",
              __DIR__
            )

    test "the answer's are every member its schema's must_understand allows" do
      assert Apiary.MustUnderstandPointers.reads(CallWire.answer_reads("run-credential")) ==
               Apiary.MustUnderstandPointers.schema(@schema)
    end

    test "a member the contract does not define is ignored, at any depth" do
      {:ok, read} = answer("run-credential", fixture("run-credential-answer/read.json"))

      assert answer(
               "run-credential",
               fixture("closed/run-credential-answer-undefined-member.json")
             ) ==
               {:ok, read}

      body = fixture("run-credential-answer/read.json")
      [item] = body["credential"]["apply"]

      assert {:ok, %{"zz" => 1, "apply" => [%{"zz" => 2}]}} =
               answer(
                 "run-credential",
                 put_in(body, ["credential"], %{
                   body["credential"]
                   | "apply" => [Map.put(item, "zz", 2)]
                 })
                 |> put_in(["credential", "zz"], 1)
               )
    end

    test "a must_understand that lists only members the reader reads is read" do
      body = fixture("run-credential-answer/read.json")
      [item] = body["credential"]["apply"]

      for list <- [[], ["/credential/apply/0/hosts", "/credential/token", "/version"]],
          do: assert({:ok, _} = answer("run-credential", Map.put(body, "must_understand", list)))

      for list <- [["/expires_at", "/apply/0/paths/0", "/apply/0/methods"], []] do
        assert {:ok, _} =
                 answer("run-credential", put_in(body, ["credential", "must_understand"], list)),
               inspect(list)
      end

      for list <- [["/hosts/0", "/scheme", "/username", "/header", "/paths", "/methods"]] do
        item = Map.put(item, "must_understand", list)
        assert {:ok, _} = answer("run-credential", credential(%{"apply" => [item]}))
      end
    end

    test "a must_understand that lists a member the reader does not read is refused, at each level" do
      body = fixture("closed/run-credential-answer-undefined-member.json")
      [item] = body["credential"]["apply"]

      for list <- [
            ["/extra_member"],
            ["/credential/expires_at"],
            ["/credential/apply/0/push_refs"],
            ["/must_understand"],
            ["/credential/apply/01"],
            "/version"
          ] do
        assert answer("run-credential", Map.put(body, "must_understand", list)) == :error,
               inspect(list)
      end

      for list <- [["/zz"], ["/apply/0/push_refs"], ["/placeholders"], ["/must_understand"]] do
        assert answer("run-credential", put_in(body, ["credential", "must_understand"], list)) ==
                 :error,
               inspect(list)
      end

      for list <- [["/push_refs"], ["/zz"], ["/token"], nil] do
        item = Map.put(item, "must_understand", list)
        assert answer("run-credential", credential(%{"apply" => [item]})) == :error, inspect(list)
      end
    end
  end

  describe "a resolve answer" do
    test "has one result for each address, in the call's order" do
      body = fixture("resolve-answer/one-covered.json")
      [first, second] = body["results"]

      for results <- [[first], [second, first], [first, second, second]] do
        assert answer("resolve", %{body | "results" => results}) == :error
      end

      assert answer("resolve", %{body | "results" => [first, %{second | "address" => "other"}]}) ==
               :error

      assert answer("resolve", %{body | "results" => [Map.put(first, "covered", false), second]}) ==
               :error

      assert answer("resolve", %{body | "results" => [%{first | "grant_ref" => ""}, second]}) ==
               :error
    end

    test "a public result has resource_ref, public, true, and public_ref, with grant_ref or without, and nothing else" do
      body = fixture("resolve-answer/public.json")
      [first, second] = body["results"]
      call = %{"addresses" => [first["address"], second["address"]]}
      both = Map.put(first, "grant_ref", "G_1")

      assert {:ok, [%{grant_ref: "G_1", public: true, public_ref: "example.com/team/project"}, _]} =
               answer("resolve", %{body | "results" => [both, second]}, call)

      for bad <- [
            %{first | "public" => "true"},
            %{first | "resource_ref" => ""},
            %{first | "public_ref" => ""},
            Map.delete(first, "public_ref"),
            Map.delete(both, "public_ref"),
            Map.delete(first, "public"),
            Map.delete(first, "resource_ref"),
            Map.put(first, "covered", false),
            %{both | "public" => false}
          ] do
        assert answer("resolve", %{body | "results" => [bad, second]}, call) == :error,
               inspect(bad)
      end
    end
  end

  describe "a resolve answer's members" do
    @schema Path.expand(
              "../../fixtures/contract/integration/v1/resolve-answer.schema.json",
              __DIR__
            )

    test "are every member its schema defines" do
      assert Apiary.MustUnderstandPointers.reads(CallWire.answer_reads("resolve")) ==
               Apiary.MustUnderstandPointers.schema(@schema)
    end

    test "a member the schema does not define is ignored, at any depth, as the closed fixtures have it" do
      {:ok, read} = answer("resolve", fixture("resolve-answer/one-covered.json"))

      for name <-
            ~w(resolve-answer-undefined-member.json resolve-answer-result-undefined-member.json) do
        assert answer("resolve", fixture("closed/" <> name)) == {:ok, read}, name
      end

      public = fixture("resolve-answer/public.json")
      [first, second] = public["results"]
      call = %{"addresses" => [first["address"], second["address"]]}
      {:ok, read_public} = answer("resolve", public, call)

      assert answer(
               "resolve",
               %{public | "results" => [Map.put(first, "other", 1), second]},
               call
             ) ==
               {:ok, read_public}
    end

    test "an answer whose must_understand lists only members it reads is read" do
      body = fixture("resolve-answer/one-covered.json")
      {:ok, read} = answer("resolve", body)

      for list <- [
            [],
            ["/results"],
            ["/results/0/grant_ref", "/results/1/covered", "/version", "/revision"]
          ] do
        assert answer("resolve", Map.put(body, "must_understand", list)) == {:ok, read},
               inspect(list)
      end
    end

    test "an answer whose must_understand lists a member it does not read, or breaks the bounds, is refused" do
      body = Map.put(fixture("resolve-answer/one-covered.json"), "extra_member", "x")

      for list <- [
            ["/extra_member"],
            ["/must_understand"],
            ["/results/0/extra_member"],
            ["/results/01"],
            ["/results", "/results"],
            ["/results~2"],
            Enum.map(1..33, &"/results/#{&1}"),
            nil,
            "/results"
          ] do
        assert answer("resolve", Map.put(body, "must_understand", list)) == :error,
               inspect(list)
      end
    end
  end

  describe "a resolve result's path" do
    test "is read beside a covered result and a public one" do
      body = fixture("resolve-answer/with-path.json")
      call = %{"addresses" => for(%{"address" => a} <- body["results"], do: a)}

      assert answer("resolve", body, call) ==
               {:ok,
                [
                  %{
                    address: "https://code.example.com/example-org/example-repo",
                    grant_ref: "G_1",
                    resource_ref: "R_1001",
                    path: "example-org/example-repo"
                  },
                  %{
                    address: "https://code.example.com/example-org/public-repo",
                    resource_ref: "R_2001",
                    path: "example-org/public-repo",
                    public: true,
                    public_ref: "code.example.com/example-org/public-repo"
                  }
                ]}
    end

    test "is 1 to 200 characters with no control character and no brace" do
      body = fixture("resolve-answer/with-path.json")
      [first, second] = body["results"]
      call = %{"addresses" => [first["address"], second["address"]]}

      assert {:ok, [%{path: path}, _]} =
               answer(
                 "resolve",
                 %{body | "results" => [%{first | "path" => String.duplicate("é", 200)}, second]},
                 call
               )

      assert String.length(path) == 200

      for bad <- ["", String.duplicate("a", 201), "a{b", "a}b", "a\nb", "a\u007fb", 1] do
        assert answer("resolve", %{body | "results" => [%{first | "path" => bad}, second]}, call) ==
                 :error,
               inspect(bad)
      end
    end
  end

  describe "a read answer" do
    test "its content is at most 262,144 bytes, counted in bytes" do
      body = fixture("read-answer/at-a-fixed-version.json")

      assert {:ok, %{found: true}} =
               answer("read", %{body | "content" => String.duplicate("é", 131_072)})

      assert answer("read", %{body | "content" => String.duplicate("é", 131_073)}) == :error
      assert {:ok, %{content: ""}} = answer("read", %{body | "content" => ""})
      assert answer("read", %{body | "resolved_at" => "a b"}) == :error
    end
  end

  describe "a read answer's members" do
    @schema Path.expand("../../fixtures/contract/integration/v1/read-answer.schema.json", __DIR__)

    test "are every member its schema defines" do
      for path <- ["read", "read-public"] do
        assert Apiary.MustUnderstandPointers.reads(CallWire.answer_reads(path)) ==
                 Apiary.MustUnderstandPointers.schema(@schema)
      end
    end

    test "a member the schema does not define is ignored, as the closed fixture has it" do
      {:ok, read} = answer("read", fixture("read-answer/at-a-fixed-version.json"))
      undefined = fixture("closed/read-answer-undefined-member.json")

      for path <- ["read", "read-public"], do: assert(answer(path, undefined) == {:ok, read})

      {:ok, none} = answer("read", fixture("read-answer/no-document.json"))

      assert answer("read", Map.put(fixture("read-answer/no-document.json"), "zz", 1)) ==
               {:ok, none}
    end

    test "a must_understand that lists only members it reads is read, and any other is refused" do
      body = fixture("closed/read-answer-undefined-member.json")

      for list <- [[], ["/content", "/resolved_at"], ["/found", "/revision", "/version"]],
          do: assert({:ok, _} = answer("read", Map.put(body, "must_understand", list)))

      for list <- [["/extra_member"], ["/must_understand"], ["/content", "/content"], "/content"] do
        assert answer("read", Map.put(body, "must_understand", list)) == :error, inspect(list)
        assert answer("read-public", Map.put(body, "must_understand", list)) == :error
      end
    end
  end

  test "an answer of another version or revision is refused" do
    body = fixture("read-answer/no-document.json")
    assert answer("read", %{body | "revision" => 2}) == :error
    assert answer("read", %{body | "version" => 2}) == :error
    assert answer("read", Map.delete(body, "revision")) == :error
  end

  test "a ref, an address, a document's path and a version ref, one by one" do
    assert CallWire.ref?("G_1")
    assert CallWire.ref?(String.duplicate("é", 200))
    refute CallWire.ref?(String.duplicate("a", 201))
    refute CallWire.ref?("")
    refute CallWire.ref?("a\u0000b")

    assert CallWire.address?("reader@code.example.com:acme/tools")
    refute CallWire.address?("a b")
    refute CallWire.address?(String.duplicate("a", 2049))

    for path <- ["qory.yaml", "docs/qory.yaml", ".qory/a", "..a/b", "a/.b", "é/ü"],
        do: assert(CallWire.document_path?(path), path)

    for path <- ["", "/a", "a/", "a//b", ".", "..", "a/./b", "a/../b", "a\u0000"],
        do: refute(CallWire.document_path?(path), inspect(path))

    assert CallWire.version_ref?("refs/heads/main")
    refute CallWire.version_ref?("a b")
    refute CallWire.version_ref?(String.duplicate("a", 256))
  end
end
