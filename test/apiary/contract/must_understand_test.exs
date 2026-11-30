defmodule Apiary.Contract.MustUnderstandTest do
  use ExUnit.Case, async: true

  alias Apiary.Contract.MustUnderstand

  @reads [["offers"], ["offers", :index], ["offers", :index, "arch"], ["time"]]

  test "an absent list, an empty list and a list of the reader's pointers pass" do
    assert MustUnderstand.check(:absent, @reads) == :ok
    assert MustUnderstand.check([], @reads) == :ok

    assert MustUnderstand.check(
             ["/offers", "/offers/0", "/offers/12/arch", "/offers/7", "/time"],
             @reads
           ) == :ok
  end

  test "a pointer the reader does not read is refused, and so is a list that is not one" do
    for value <- [
          ["/zz"],
          ["/must_understand"],
          ["/Time"],
          ["time"],
          [""],
          ["/"],
          ["/time/"],
          ["/offers/01"],
          ["/offers/-1"],
          ["/offers/x"],
          ["/offers/0/vcpus"],
          ["/offers/0/arch/0"],
          ["/t~1ime"],
          [nil],
          [1],
          nil,
          "x",
          "/time",
          %{"0" => "/time"}
        ] do
      assert MustUnderstand.check(value, @reads) == :error, inspect(value)
    end
  end

  test "the bounds hold before any entry is compared" do
    many = Enum.map(0..32, &"/offers/#{&1}")
    assert MustUnderstand.check(Enum.take(many, 32), @reads) == :ok
    assert MustUnderstand.check(many, @reads) == :error
    assert MustUnderstand.check(["/time", "/time"], @reads) == :error
    assert MustUnderstand.check(["/time\n"], @reads) == :error
    assert MustUnderstand.check(["/time~2"], @reads) == :error
    assert MustUnderstand.check(["/time~"], @reads) == :error
    assert MustUnderstand.check(["/offers/" <> String.duplicate("1", 248)], @reads) == :ok
    assert MustUnderstand.check(["/offers/" <> String.duplicate("1", 249)], @reads) == :error
  end

  test "a pointer is written with an index in place of :index" do
    assert MustUnderstand.write(["offers", :index, "arch"]) == "/offers/0/arch"
    assert MustUnderstand.write(["offers", :index], "#") == "/offers/#"
  end
end
