defmodule Apiary.Kinds.PatternMemoryTest do
  use ExUnit.Case, async: true

  alias Apiary.Kinds.PatternMemory

  # The most a compile holds: what a pattern whose code is past PCRE's limit is counted.
  defp cap, do: PatternMemory.estimate("(?:a){65535}", [])

  describe "estimate/1 and estimate/2" do
    # Measured on OTP 29 (PCRE2 10.47): the bytes each source holds once compiled as JSV
    # 0.29.1 compiles a "pattern" (`JSV.Helpers.RegexExt.compile_bounded_regex/1`), with two
    # bytes, "z1", added at its end; the node's memory outside process heaps, read with 1000
    # or more compiled patterns held, per pattern, the source as JSV rewrites it included.
    @measured [
      {"abc", 467},
      {String.duplicate("a", 1000), 2792},
      {"^" <> String.duplicate("a", 16_000), 47_763},
      {String.duplicate("ä", 500), 2211},
      {String.duplicate("𝄞", 250), 2069},
      {"\\Q" <> String.duplicate("𝄞", 1000) <> "\\E", 8648},
      {"[a-z]", 430},
      {"[" <> String.duplicate("a-z", 333) <> "]", 810},
      {"[^\\x{100}-\\x{10FFFF}]", 374},
      {"[\\p{L}\\p{N}_-]", 442},
      {"[" <> String.duplicate("\\w\\d\\s\\p{Lu}", 200) <> "]", 21_618},
      {"\\p{Letter}+", 385},
      {"\\w+\\d+\\s+", 525},
      {String.duplicate("\\p{L}", 1000), 7768},
      {String.duplicate("\\x{10FFFF}", 1000), 14_754},
      {String.duplicate("\\p{L}{3}", 1000), 13_786},
      {"(?i)" <> String.duplicate("k", 1000), 3857},
      {"(?i)" <> String.duplicate("𐐀", 1000), 8874},
      {"(?i)" <> String.duplicate("[ǅ-ǈ𐐀]", 500), 16_154},
      {"a{65535}", 573},
      {"[a-z]{1,40}", 472},
      {String.duplicate("[a-z]{2,9}", 1000), 48_580},
      {"(?:a){10}b", 667},
      {"(?:a){1000}b", 8585},
      {"(?:a){7900}b", 63_626},
      {"(?:ab){5000}", 50_568},
      {"(a){5000}", 50_380},
      {"(?:a|b){4000}", 52_519},
      {"(?:[a-z]){1000}", 39_432},
      {"(?:(?:a){10}){100}", 9184},
      {"(?:(?:a){10}){700}", 60_625},
      {"(?:a){0,4000}", 60_403},
      {"(?:a){4000,}", 32_347},
      {"(?:a){ 7000 }b", 56_428},
      {"(?:a)\\E{7000}b", 56_401},
      {"(a)(?1){5000}", 15_401},
      {"(a)" <> String.duplicate("\\1", 1000), 22_800},
      {Enum.map_join(1..1000, "|", &"a#{&1}"), 15_443},
      {"(?<=" <> Enum.map_join(1..500, "|", &String.duplicate("b", rem(&1, 7) + 1)) <> ")x",
       9392},
      {String.duplicate("(?=a)(?!b)(?<=c)(?<!d)", 125), 7374},
      {"(?=(?:a){5000})", 40_525},
      {"^[a-z0-9]{1,40}$", 395},
      {"^[A-Za-z0-9.]{1,64}$", 462},
      {"^https://", 394},
      {"^(a+)+$", 427},
      {".", 323},
      {"\\s", 518},
      {String.duplicate(".", 1000), 66_762},
      {String.duplicate("\\s", 1000), 157_730},
      {String.duplicate("[\\s\\S]", 300), 81_021},
      {String.duplicate("[^]", 1000), 18_817},
      {String.duplicate("[]", 500), 25_790},
      {String.duplicate("[\\w-]", 1000), 38_382},
      {"(?<n>a)" <> String.duplicate("\\k<n>", 1000), 24_847},
      {String.duplicate("\\u{10FFFF}", 1000), 14_810},
      {"(?:\\s){1000}", 45_939},
      {"(?i)" <> String.duplicate("\\s", 500), 78_954},
      {Enum.map_join(1..255, &"(?<#{String.duplicate("n", 120)}#{&1}>a)"), 67_209},
      {String.duplicate("[^\\s]", 500), 79_248},
      {String.duplicate("[\\S]", 500), 124_704},
      {String.duplicate(".*", 1000), 68_949},
      {String.duplicate("\\s+", 500), 79_753},
      # The source JSV keeps, 16100 bytes, is more than the compiled pattern.
      {String.duplicate("\\p{Script_Extensions=Old_Hungarian}", 460), 17_353}
    ]

    test "is at least what each family of patterns was measured to hold" do
      for {source, measured} <- @measured do
        estimate = PatternMemory.estimate(source <> "z1")
        assert estimate >= measured, "#{inspect(source)}: #{estimate} < #{measured}"
      end
    end

    # Measured the same way, each source compiled as `Apiary.Kinds.RegexFormat` compiles
    # a value, `Regex.compile/1` with no options: each byte of a character is one.
    @measured_bytes [
      {"(?:a)(?#c){7000}b", 56_591},
      {Enum.map_join(1..2000, &"(?<n#{&1}>)"), 53_328},
      {String.duplicate("ä", 500), 4345},
      {String.duplicate("𝄞", 250), 4349},
      {"\\Q" <> String.duplicate("𝄞", 1000) <> "\\E", 16_348},
      {"(?i)" <> String.duplicate("𐐀", 1000), 16_360},
      {"(?i)" <> String.duplicate("[ǅ-ǈ𐐀]", 500), 27_857},
      {String.duplicate("\\x{ff}", 1000), 14_342},
      {String.duplicate("\\p{L}", 1000), 13_345},
      {String.duplicate("[a-z]{2,9}", 1000), 58_401},
      {"(?:a){7900}b", 63_797},
      {"(?J)(?<" <> String.duplicate("a", 128) <> ">)" <> String.duplicate("(?<b>)", 1500),
       227_258}
    ]

    test "with no options, is at least what each family was measured to hold" do
      for {source, measured} <- @measured_bytes do
        estimate = PatternMemory.estimate(source <> "z1", [])
        assert estimate >= measured, "#{inspect(source)}: #{estimate} < #{measured}"
      end
    end

    test "counts a pattern's code at most at the cap, and its names beyond it" do
      assert PatternMemory.estimate("(?:a){7900}b") == cap() + byte_size("(?:a){7900}b")

      assert PatternMemory.estimate("(?:(?:(?:a){1000}){1000}){1000}") ==
               cap() + byte_size("(?:(?:(?:a){1000}){1000}){1000}")

      names = "(?J)(?<" <> String.duplicate("a", 128) <> ">)" <> String.duplicate("(?<b>)", 1500)
      assert PatternMemory.estimate(names, [:unicode, :ucp]) > cap()
    end

    test "counts at the cap what it does not read" do
      for source <- ["(?x)a", "(?ix-s)a", "(?x:a)", "(?C1)a", "(?C)a", "(*ACCEPT)", "(?*a)"] do
        assert PatternMemory.estimate(source) >= cap(), inspect(source)
        assert PatternMemory.estimate(source, []) == cap(), inspect(source)
      end

      # JSV refuses to rewrite these, and PCRE takes them.
      for source <- ["a]", "a(?#c)", String.duplicate("(a)", 256)] do
        assert PatternMemory.estimate(source) == cap(), source
        assert PatternMemory.estimate(source, []) < cap(), source
      end

      assert PatternMemory.estimate("a", [:caseless]) == cap()
      assert PatternMemory.estimate("a", [:unicode, :ucp]) < cap()
    end

    test "counts what JSV writes in place of a short escape" do
      assert PatternMemory.estimate("\\s") > PatternMemory.estimate("\\s", [:unicode, :ucp])
      assert PatternMemory.estimate(String.duplicate("\\s", 1000)) > cap()
    end

    test "a quantifier after a comment, a lone \\E or options applies to the group before" do
      for source <- [
            "(?:a)(?#c){7000}b",
            "(?:a)\\E{7000}b",
            "(?:a)\\Q\\E{7000}b",
            "(?:a)(?i){7000}b"
          ] do
        assert PatternMemory.estimate(source, [:unicode, :ucp]) == cap(), inspect(source)
      end
    end

    test "a class ends where PCRE ends it" do
      # PCRE reads [:alpha:] inside the class and ends it at the next "]", so the group
      # that follows is repeated.
      assert PatternMemory.estimate("[[:alpha:][](?:a){7000}]", [:unicode, :ucp]) == cap()
      assert PatternMemory.estimate("[\\Q]\\E[](?:a){7000}]", [:unicode, :ucp]) == cap()
      assert PatternMemory.estimate("[]a](?:a){7000}", [:unicode, :ucp]) == cap()

      # Before the class, PCRE skips each \E, each \Q\E and one ^, in any order, so the
      # "]" after them is a literal and the class ends at the next one: the group is
      # repeated 1500 times. Measured on OTP 29, with "u" and with no options, each holds
      # at most 62114 bytes.
      for opening <- ["[\\E", "[^\\E", "[\\Q\\E", "[\\E^", "[\\E\\E", "[\\Q\\E\\E^"],
          options <- [[:unicode, :ucp], []] do
        source = "(?:a" <> opening <> "])]){1500}"
        assert PatternMemory.estimate(source, options) == cap(), source
      end

      # A second ^ is a literal, and a \Q with something before its \E ends the skipping.
      assert PatternMemory.estimate("[^\\E^](?:a){7000}", [:unicode, :ucp]) == cap()
      assert PatternMemory.estimate("[\\Qa\\E](?:a){7000}]", [:unicode, :ucp]) == cap()
    end
  end

  describe "schema/1" do
    defp one(source), do: PatternMemory.estimate(source)

    # A schema whose properties r0, r1, ... refer to `refs` in turn, its definitions `defs`.
    defp refers(refs, defs, extra \\ %{}) do
      Map.merge(
        %{
          "type" => "object",
          "properties" =>
            Map.new(Enum.with_index(refs), fn {ref, i} -> {"r#{i}", %{"$ref" => ref}} end),
          "$defs" => defs
        },
        extra
      )
    end

    defp deep(n, leaf), do: Enum.reduce(1..n, leaf, fn _, inner -> %{"allOf" => [inner]} end)

    test "counts patterns, keys of patternProperties and patterns of propertyNames" do
      schema = %{
        "type" => "object",
        "properties" => %{
          "a" => %{"pattern" => "^a$"},
          "b" => %{"patternProperties" => %{"^k1$" => true, "^k2$" => %{}}},
          "c" => %{"propertyNames" => %{"pattern" => "^n$"}}
        }
      }

      assert PatternMemory.schema(schema) == one("^a$") + one("^k1$") + one("^k2$") + one("^n$")
      assert PatternMemory.schema(%{"type" => "object"}) == 0
    end

    # The times JSV 0.29.1 compiled the pattern while it built each schema, traced: at
    # least that many estimates of it are counted.
    test "counts a pattern again for each distinct reference that builds it" do
      p = "^p$"

      cases = [
        # One string twice: built once.
        {refers(["#/$defs/d", "#/$defs/d"], %{"d" => %{"pattern" => p}}), 1},
        # Three pointers, each into the one before: built three times.
        {refers(["#/$defs/d", "#/$defs/d/allOf/0", "#/$defs/d/allOf/0/allOf/0"], %{
           "d" => deep(2, %{"pattern" => p})
         }), 3},
        # Two spellings of one index: built twice.
        {refers(["#/$defs/d/allOf/0", "#/$defs/d/allOf/00"], %{"d" => deep(1, %{"pattern" => p})}),
         2},
        # A pointer and its percent-encoding: built once.
        {refers(["#/$defs/d", "#/%24defs/d"], %{"d" => %{"pattern" => p}}), 1},
        # An anchor and a pointer to one place: built twice.
        {refers(["#a", "#/$defs/d"], %{"d" => %{"$anchor" => "a", "pattern" => p}}), 2},
        # A pointer into a const: built once.
        {refers(["#/$defs/c/const"], %{"c" => %{"const" => %{"pattern" => p}}}), 1},
        # A pointer to a property built from the root: built twice.
        {%{
           "type" => "object",
           "properties" => %{"a" => %{"pattern" => p}, "b" => %{"$ref" => "#/properties/a"}}
         }, 2},
        # A nested $id, referred to by it and by a pointer: built once.
        {refers(["urn:n", "#/$defs/n"], %{"n" => %{"$id" => "urn:n", "pattern" => p}}), 1},
        # 64 pointers, each into the one before: built 64 times.
        {refers(
           for(i <- 0..63, do: "#/$defs/d" <> String.duplicate("/allOf/0", i)),
           %{"d" => deep(63, %{"pattern" => p})}
         ), 64}
      ]

      for {schema, built} <- cases do
        assert PatternMemory.schema(schema) >= built * one(p), inspect(schema, limit: 4)
      end
    end

    # JSV reads "~1", then "~0", then percent-decodes, so "%7E1" is the property "~1",
    # not "/". Traced: the pattern of "~1" built twice, that of "/" once.
    test "reads a pointer's segments in JSV's order" do
      big = "(?:a){7000}"
      small = "^s$"

      schema = %{
        "type" => "object",
        "properties" => %{
          "~1" => %{"pattern" => big},
          "/" => %{"pattern" => small},
          "r" => %{"$ref" => "#/properties/%7E1"}
        }
      }

      assert PatternMemory.schema(schema) == 2 * one(big) + one(small)

      schema = put_in(schema, ["properties", "r", "$ref"], "#/properties/~1")
      assert PatternMemory.schema(schema) == one(big) + 2 * one(small)
    end

    # JSV reads "#/" as it reads "#", the root, and builds it once; a reference to the
    # root counts the root once more.
    test "counts \"#/\" as the root" do
      schema = %{"type" => "object", "properties" => %{"a" => %{"pattern" => "^w$"}}}

      for ref <- ["#", "#/"] do
        assert PatternMemory.schema(put_in(schema, ["properties", "b"], %{"$ref" => ref})) ==
                 2 * one("^w$"),
               ref
      end
    end

    test "counts an unresolved reference as the whole schema and the meta-schemas" do
      whole = %{"type" => "object", "properties" => %{"a" => %{"pattern" => "^w$"}}}

      # A build of the draft 2020-12 meta-schema compiles its 2 patterns, traced.
      meta = one("^[A-Za-z_][-A-Za-z0-9._]*$") + one("^[^#]*#?$")

      # A malformed "%" is not decoded, and no place has its name.
      for ref <- [
            "https://json-schema.org/draft/2020-12/schema",
            "other.json#/a",
            "#/nowhere",
            "#/properties/%zz",
            "#/%"
          ] do
        schema = put_in(whole, ["properties", "b"], %{"$ref" => ref})
        assert PatternMemory.schema(schema) >= 2 * one("^w$") + meta, ref
      end
    end

    test "counts a $dynamicRef as the whole schema and every dynamic anchor of its name" do
      schema =
        refers([], %{
          "t" => %{
            "$dynamicAnchor" => "t",
            "pattern" => "^t$",
            "allOf" => [%{"$dynamicAnchor" => "t", "pattern" => "^u$"}]
          }
        })
        |> put_in(["properties", "a"], %{"$dynamicRef" => "#t"})

      assert PatternMemory.schema(schema) >= 2 * one("^t$") + 3 * one("^u$")
    end
  end
end
