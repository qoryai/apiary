defmodule Apiary.NamesTest do
  use ExUnit.Case, async: true

  alias Apiary.Names

  defp errors(name, opts \\ []) do
    {%{}, %{name: :string}}
    |> Ecto.Changeset.cast(%{name: name}, [:name])
    |> Names.validate_characters(:name, opts)
    |> Map.fetch!(:errors)
    |> Keyword.get_values(:name)
    |> Enum.map(&elem(&1, 0))
  end

  test "refuses a control character, C0, DEL or C1, anywhere in a name" do
    for cp <- [0x0, 0x7, 0x9, 0xA, 0xD, 0x1B, 0x1F, 0x7F, 0x80, 0x85, 0x9F],
        name <- ["#{<<cp::utf8>>}Build", "Bu#{<<cp::utf8>>}ild", "Build#{<<cp::utf8>>}"] do
      assert errors(name) == ["must not contain control characters"], inspect(name)
    end
  end

  test "refuses a bidirectional control: an embedding, override or isolate, LRM, RLM, ALM" do
    for cp <-
          Enum.to_list(0x202A..0x202E) ++ Enum.to_list(0x2066..0x2069) ++ [0x200E, 0x200F, 0x061C] do
      assert errors("Build#{<<cp::utf8>>}01") == ["must not contain control characters"],
             Integer.to_string(cp, 16)
    end
  end

  test "refuses another format character, and the line and paragraph separators" do
    # The zero-width space, word joiner, soft hyphen, Mongolian vowel separator, byte order
    # mark, an interlinear annotation, a language tag; U+2028 and U+2029.
    for cp <- [0x200B, 0x2060, 0xAD, 0x180E, 0xFEFF, 0xFFF9, 0xE0001, 0x2028, 0x2029] do
      assert errors("Build#{<<cp::utf8>>}01") == ["must not contain control characters"],
             Integer.to_string(cp, 16)
    end
  end

  test "keeps the join controls, letters beyond ASCII and an emoji sequence" do
    for name <- [
          "می#{<<0x200C::utf8>>}خواهم",
          "👩#{<<0x200D::utf8>>}💻 builds",
          "Übergrößen & Söhne",
          "Build 01"
        ] do
      assert errors(name) == [], inspect(name)
    end
  end

  test "refuses bytes that are not UTF-8 text" do
    assert errors(<<0xFF>> <> "Build") == ["must be UTF-8 text"]
    assert errors(<<0xFF>> <> "Build", lines: true) == ["must be UTF-8 text"]
  end

  test "without lines: true, tab and line feed stay refused" do
    assert errors("a\nb") == ["must not contain control characters"]
    assert errors("a\tb", lines: false) == ["must not contain control characters"]
  end

  test "refused?/2 is true for a text validate_characters/3 refuses, with the same lines:" do
    flag = "\u{1F3F4}\u{E0067}\u{E0062}\u{E0073}\u{E0063}\u{E0074}\u{E007F}"

    for text <- ["Build\u200B01", "Scotland #{flag}", "a\rb", "a\u2028b", <<0xFF>>] do
      assert Names.refused?(text), inspect(text)
      assert Names.refused?(text, lines: true), inspect(text)
    end

    for text <- ["a\nb", "a\tb"] do
      assert Names.refused?(text), inspect(text)
      refute Names.refused?(text, lines: true), inspect(text)
      refute Names.refused?(text, lines: :crlf), inspect(text)
    end

    assert Names.refused?("a\r\nb", lines: true)
    refute Names.refused?("a\r\nb", lines: :crlf)
    assert Names.refused?("a\r\n\u200Bb", lines: :crlf)

    assert_raise FunctionClauseError, fn -> Names.refused?("a", lines: :yes) end

    for text <- ["Build 01", "👩\u200D💻 builds", "می\u200Cخواهم", ""] do
      refute Names.refused?(text), inspect(text)
      refute Names.refused?(text, lines: true), inspect(text)
    end
  end

  test "blank?/1 is true for a text of only white space, U+200C and U+200D" do
    for text <- ["", "  ", "\u200C", "\u200D  ", " \u200C\u200D\t"],
        do: assert(Names.blank?(text))

    for text <- ["a", "\u200Ca", "👩\u200D💻"], do: refute(Names.blank?(text))
  end

  describe "a text kept as written (lines: :crlf)" do
    test "keeps tab, line feed and carriage return" do
      assert errors("One\tline\r\nand the next\r", lines: :crlf) == []
    end

    test "refuses every other control or format character" do
      for cp <- [0x0, 0x7, 0xB, 0xC, 0x1B, 0x7F, 0x85, 0x200B, 0x202E, 0xE0067, 0x2028] do
        assert errors("Build\r\n#{<<cp::utf8>>}01", lines: :crlf) ==
                 ["must not contain control characters"],
               Integer.to_string(cp, 16)
      end
    end
  end

  describe "a text of several lines (lines: true)" do
    test "keeps tab and line feed" do
      for text <- ["First line\nsecond line", "a\tb", "\n\nThree\n", "Build 01"] do
        assert errors(text, lines: true) == [], inspect(text)
      end
    end

    test "refuses every other control character, the carriage return among them" do
      for cp <- [0x0, 0x7, 0x8, 0xB, 0xC, 0xD, 0x1B, 0x1F, 0x7F, 0x80, 0x85, 0x9F],
          text <- ["#{<<cp::utf8>>}Build", "Bu#{<<cp::utf8>>}ild", "Build\n#{<<cp::utf8>>}"] do
        assert errors(text, lines: true) == ["must not contain control characters"],
               inspect(text)
      end
    end

    test "refuses a format character, and the line and paragraph separators" do
      for cp <-
            Enum.to_list(0x202A..0x202E) ++
              Enum.to_list(0x2066..0x2069) ++
              [0x200E, 0x200F, 0x061C, 0x200B, 0x2060, 0xAD, 0x180E, 0xFEFF, 0xFFF9, 0xE0001] ++
              [0x2028, 0x2029] do
        assert errors("Build\n#{<<cp::utf8>>}01", lines: true) ==
                 ["must not contain control characters"],
               Integer.to_string(cp, 16)
      end
    end

    test "keeps the join controls, letters beyond ASCII and an emoji sequence" do
      for text <- [
            "می#{<<0x200C::utf8>>}خواهم\nmore",
            "👩#{<<0x200D::utf8>>}💻 builds",
            "Übergrößen & Söhne\tand more"
          ] do
        assert errors(text, lines: true) == [], inspect(text)
      end
    end
  end
end
