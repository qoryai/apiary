defmodule Apiary.ChangeRequests.KeyMatchTest do
  # The key step that links a change request to a work item
  # (`Apiary.ChangeRequests.KeyMatch`): the integration contract's table of cases, each
  # through `matches/2`, and the folding of case.
  use ExUnit.Case, async: true

  alias Apiary.ChangeRequests.KeyMatch

  @fixtures Path.expand("../../fixtures", __DIR__)
  @table Path.join(@fixtures, "integration-contract/key-match/key-match-cases.json")
  @schema Path.join(@fixtures, "contract/integration/v1/key-match-cases.schema.json")

  @external_resource @table
  @cases @table |> File.read!() |> Jason.decode!() |> Map.fetch!("cases")

  test "the contract's table of cases is the 46 of its schema" do
    schema = @schema |> File.read!() |> Jason.decode!() |> JSV.build!()
    document = @table |> File.read!() |> Jason.decode!()

    assert {:ok, _document} = JSV.validate(document, schema, cast: false)
    assert length(@cases) == 46
  end

  for %{"name" => name} = case <- @cases do
    @case case
    test "the contract's case: #{name}" do
      others =
        for %{"key" => key, "state" => state} <- @case["other_candidates"],
            do: %{id: :other, key: key, keys_unique: @case["keys_unique"], open: state == "open"}

      ticket = %{
        id: :ticket,
        key: @case["key"],
        keys_unique: @case["keys_unique"],
        open: @case["ticket_state"] == "open"
      }

      matched = KeyMatch.matches([@case["title"] | @case["texts"]], [ticket | others])
      assert ticket in matched == @case["match"]
    end
  end

  defp candidate(key, fields \\ []),
    do: Map.merge(%{key: key, keys_unique: true, open: true}, Map.new(fields))

  test "two keys in one text each match, and a ticket with no key matches none" do
    assert [one, two] = [candidate("SHOP-12"), candidate("SHOP-13")]
    texts = ["SHOP-12 and SHOP-13"]
    assert Enum.sort(KeyMatch.matches(texts, [one, two, candidate(nil)])) == [one, two]
  end

  test "a key of a source without unique keys still ends the match of the other's" do
    other = candidate("shop-12", keys_unique: false)
    assert KeyMatch.matches(["SHOP-12"], [candidate("SHOP-12"), other]) == []
  end

  test "a match after an occurrence that is part of a word is found" do
    key = candidate("AAxAA")
    assert KeyMatch.matches(["AAxAAxAA"], [key]) == []
    assert KeyMatch.matches(["XAAxAA aaXaa"], [key]) == [key]
  end

  test "each code point folds to one code point, by the simple mapping of its case" do
    codes = Enum.concat(0..0xD7FF, 0xE000..0x10FFFF)
    assert Enum.all?(codes, &(byte_size(KeyMatch.fold(<<&1::utf8>>)) == 4))

    for {text, folded} <- [
          {"ẞ", "ß"},
          {"ᾈ", "ᾀ"},
          {"ᾯ", "ᾧ"},
          {"ᾼ", "ᾳ"},
          {"ῼ", "ῳ"},
          {"ΐ", "ΐ"},
          {"ΰ", "ΰ"},
          {"ſt", "st"},
          {"ŉ", "ŉ"},
          {"İ", "İ"}
        ] do
      assert KeyMatch.fold(text) == KeyMatch.fold(folded), text
    end

    refute KeyMatch.fold("ß") == KeyMatch.fold("s")
  end

  # `Apiary.ChangeRequests.Matching.after_take_in/1` searches for an ASCII key in SQL with
  # these two.
  test "two code points outside ASCII fold to an ASCII one" do
    assert for(
             code <- Enum.concat(128..0xD7FF, 0xE000..0x10FFFF),
             <<folded::utf32>> = KeyMatch.fold(<<code::utf8>>),
             folded < 128,
             do: {code, folded}
           ) == [{0x017F, ?s}, {0x212A, ?k}]
  end
end
