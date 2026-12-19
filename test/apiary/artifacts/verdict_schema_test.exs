defmodule Apiary.Artifacts.VerdictSchemaTest do
  # The schema of the type verdict, `priv/schemas/artifacts/verdict.schema.json`, is a byte
  # copy of qory's verdict format, `contracts/harness/v1/verdict.schema.json`. The test
  # pins the file's SHA-256: update the hash with the file.
  use ExUnit.Case, async: true

  alias Apiary.Kinds.Bounds

  @path Path.expand("../../../priv/schemas/artifacts/verdict.schema.json", __DIR__)
  @sha256 "ec4d374716d8f83fc7441f4bdbf0f5934ec1b772ee6bead715a7bf20efee7c20"

  test "is the bytes of the verdict schema the hash pins" do
    bytes = File.read!(@path)
    assert Base.encode16(:crypto.hash(:sha256, bytes), case: :lower) == @sha256
  end

  test "limits a list to 32 entries, a point's variables, and an object to 5 members" do
    assert @path |> File.read!() |> Jason.decode!() |> Bounds.from_schema() ==
             [list: 32, members: 5]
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
      refute valid?(with_points("changes-requested", [%{"text" => "x", "action" => "retry"}]))
    end
  end

  describe "a kind or an action that a later format adds" do
    test "is valid in the form of the format, up to 64 characters" do
      retry = %{"text" => "A test fails.", "action" => "retry_later"}
      assert valid?(with_points("escalate", [retry]))
      assert valid?(with_points("approve-with-conditions", [retry]))
      assert valid?(%{"verdict" => String.duplicate("a", 64)})
      assert valid?(with_points("escalate", [%{retry | "action" => String.duplicate("a", 64)}]))

      for kind <- ["Approved", "1-approved", "approve_with", "", String.duplicate("a", 65)] do
        refute valid?(%{"verdict" => kind}), inspect(kind)
      end

      for action <- ["Retry", "retry-later", "", String.duplicate("a", 65)] do
        refute valid?(with_points("escalate", [%{retry | "action" => action}])), inspect(action)
      end
    end

    test "with escalate, refuses go_back alone" do
      go_back = %{"text" => "Criterion 2 cannot be met as worded.", "action" => "go_back"}
      refute valid?(with_points("escalate", [go_back]))
      assert valid?(with_points("approve-with-conditions", [go_back]))
    end
  end

  describe "a point's variables" do
    @asks %{"text" => "The build needs the site's address.", "action" => "run_again"}

    test "are 1 to 32 names, each once, with run_again" do
      assert valid?(with_points("escalate", [Map.put(@asks, "variables", ["SITE_URL"])]))

      names = for i <- 1..32, do: "NAME_#{i}"
      assert valid?(with_points("escalate", [Map.put(@asks, "variables", names)]))

      for bad <- [[], ["NAME_0" | names], ["A", "A"], ["SITE-URL"], [String.duplicate("A", 129)]] do
        refute valid?(with_points("escalate", [Map.put(@asks, "variables", bad)])), inspect(bad)
      end
    end

    test "are refused with answer and go_back" do
      answer = %{@asks | "action" => "answer"} |> Map.put("question", "q1")
      refute valid?(with_points("escalate", [Map.put(answer, "variables", ["SITE_URL"])]))

      go_back = %{@asks | "action" => "go_back"}
      refute valid?(with_points("changes-requested", [Map.put(go_back, "variables", ["A"])]))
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
