defmodule Apiary.Artifacts.VerdictSchemaTest do
  # The schema of the type verdict, `priv/schemas/artifacts/verdict.schema.json`, revision
  # 1, is the source of the schema; qory keeps a byte copy of it at
  # `contracts/harness/v1/verdict.schema.json`. The test pins the file's SHA-256: update
  # the hash with the file, and name qory's commit here once that commit has these bytes.
  use ExUnit.Case, async: true

  alias Apiary.Kinds.Bounds

  @path Path.expand("../../../priv/schemas/artifacts/verdict.schema.json", __DIR__)
  @sha256 "cf4a0016391d9664c495bc1a824a91449cd53373d443239db356c0c25189f1e6"

  test "is the bytes of the verdict schema the hash pins" do
    bytes = File.read!(@path)
    assert Base.encode16(:crypto.hash(:sha256, bytes), case: :lower) == @sha256
  end

  test "limits a verdict to 20 points and at most 4 members in an object" do
    assert @path |> File.read!() |> Jason.decode!() |> Bounds.from_schema() ==
             [list: 20, members: 4]
  end

  defp valid?(document) do
    root = Apiary.Kinds.Schema.file!(["schemas", "artifacts", "verdict.schema.json"])
    match?({:ok, _}, JSV.validate(document, root, cast: false))
  end

  describe "a go_back point" do
    @go_back %{"text" => "The second criterion cannot be met as worded.", "action" => "go_back"}

    defp with_points(verdict, points), do: %{"verdict" => verdict, "points" => points}

    test "is valid with changes-requested, with and without a fix, beside run_again points" do
      assert valid?(with_points("changes-requested", [@go_back]))

      assert valid?(
               with_points("changes-requested", [Map.put(@go_back, "fix", "Word it again.")])
             )

      assert valid?(
               with_points("changes-requested", [
                 %{"text" => "A test fails.", "action" => "run_again"},
                 @go_back
               ])
             )
    end

    test "is refused with escalate and with passed" do
      refute valid?(with_points("escalate", [@go_back]))

      refute valid?(
               with_points("escalate", [
                 %{"text" => "A test fails.", "action" => "run_again"},
                 @go_back
               ])
             )

      refute valid?(with_points("passed", [@go_back]))
    end

    test "takes no question" do
      refute valid?(with_points("changes-requested", [Map.put(@go_back, "question", "q1")]))
    end

    test "leaves the points of escalate and changes-requested as they were" do
      answer = %{"text" => "Who may cancel?", "action" => "answer", "question" => "q1"}
      run_again = %{"text" => "A test fails.", "action" => "run_again", "fix" => "Fix it."}

      assert valid?(with_points("escalate", [answer, run_again]))
      assert valid?(with_points("changes-requested", [run_again]))
      refute valid?(with_points("changes-requested", [answer]))
      refute valid?(with_points("escalate", [%{"text" => "x", "action" => "retry"}]))
      refute valid?(with_points("changes-requested", [%{"text" => "x", "action" => "retry"}]))
    end
  end

  describe "track" do
    test "is an id and a reason of one line, and nothing else" do
      track = %{"id" => "small-change", "reason" => "One file changes."}
      assert valid?(%{"verdict" => "passed", "track" => track})
      assert valid?(%{"verdict" => "changes-requested", "track" => track})

      for bad <- [
            %{"id" => "small-change"},
            %{"reason" => "One file changes."},
            %{"id" => "Small", "reason" => "x"},
            %{"id" => String.duplicate("a", 41), "reason" => "x"},
            %{"id" => "a", "reason" => ""},
            %{"id" => "a", "reason" => String.duplicate("x", 301)},
            %{"id" => "a", "reason" => "two\nlines"},
            %{"id" => "a", "reason" => "x", "more" => 1},
            "a",
            nil
          ] do
        refute valid?(%{"verdict" => "passed", "track" => bad})
      end
    end
  end
end
