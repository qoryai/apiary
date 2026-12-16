defmodule Apiary.Artifacts.VerdictSchemaTest do
  # The schema of the type verdict, `priv/schemas/artifacts/verdict.schema.json`, is a byte
  # copy of qory's verdict format, `contracts/harness/v1/verdict.schema.json`. The test
  # pins the file's SHA-256: update the hash with the file.
  use ExUnit.Case, async: true

  alias Apiary.Kinds.Bounds

  @path Path.expand("../../../priv/schemas/artifacts/verdict.schema.json", __DIR__)
  @sha256 "2a7e6c63b931196c4932d4c6fd9f40034efcc3f2c679fa6275cbd2aa99cabe8c"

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

  describe "stage" do
    @stage %{"id" => "st_0000000001", "reason" => "The ticket has its design."}

    test "is valid with passed, and refused with changes-requested and escalate" do
      assert valid?(%{"verdict" => "passed", "stage" => @stage})
      refute valid?(%{"verdict" => "changes-requested", "stage" => @stage})

      refute valid?(%{
               "verdict" => "escalate",
               "points" => [%{"text" => "A test fails.", "action" => "run_again"}],
               "stage" => @stage
             })
    end

    test "is an id of a stage and a reason of one line, and nothing else" do
      for bad <- [
            %{"id" => "st_0000000001"},
            %{"reason" => "x"},
            %{"id" => "explore", "reason" => "x"},
            %{"id" => "st_000000000i", "reason" => "x"},
            %{"id" => "st_00000000011", "reason" => "x"},
            %{"id" => "st_0000000001", "reason" => ""},
            %{"id" => "st_0000000001", "reason" => String.duplicate("x", 301)},
            %{"id" => "st_0000000001", "reason" => "two\nlines"},
            %{"id" => "st_0000000001", "reason" => "x", "more" => 1},
            "st_0000000001",
            nil
          ] do
        refute valid?(%{"verdict" => "passed", "stage" => bad}), inspect(bad)
      end

      assert valid?(%{
               "verdict" => "passed",
               "stage" => %{@stage | "reason" => String.duplicate("x", 300)}
             })
    end
  end

  describe "a line" do
    defp with_text(text),
      do: %{
        "verdict" => "changes-requested",
        "points" => [%{"text" => text, "action" => "run_again"}]
      }

    test "refuses a tag character and an Arabic number sign, in every one-line text" do
      # U+E0067 is a tag character, as in the flag of Scotland; U+0600 is a format character.
      for bad <- ["A flag \u{E0067}", "A sign \u0600"] do
        refute valid?(with_text(bad)), inspect(bad)
        track = %{"id" => "small-change", "reason" => bad}
        refute valid?(%{"verdict" => "passed", "track" => track}), inspect(bad)
      end
    end

    test "takes the joiners of emoji" do
      assert valid?(with_text("A family \u{1F468}\u200D\u{1F469}, a ligature \u200C."))
    end
  end
end
