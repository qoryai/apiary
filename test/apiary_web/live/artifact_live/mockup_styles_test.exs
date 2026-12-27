defmodule ApiaryWeb.ArtifactLive.MockupStylesTest do
  # Which elements of a screen scroll, stay or move their fixed content, by its CSS
  # (`ApiaryWeb.ArtifactLive.MockupStyles`).
  use ExUnit.Case, async: true

  alias Apiary.Kinds.Budget
  alias ApiaryWeb.ArtifactLive.MockupStyles

  # The ids of the elements of each kind.
  defp read(css, html) do
    [{"html", _, [_head, body]}] =
      "<html><head></head><body>#{html}</body></html>"
      |> LazyHTML.from_document()
      |> LazyHTML.to_tree()

    for {kind, paths} <- MockupStyles.read(body, [css], 71), Enum.any?(paths), into: %{} do
      {kind, paths |> Enum.map(&id(body, Enum.reverse(&1))) |> Enum.sort()}
    end
  end

  defp id({_tag, attributes, _children}, []), do: Map.new(attributes)["id"]

  defp id({_tag, _attributes, children}, [at | path]),
    do: children |> Enum.filter(&is_tuple/1) |> Enum.at(at - 1) |> id(path)

  @page ~s(<main id="m" class="shell wide"><div id="a" class="list"><p id="p" data-x="1">x</p>) <>
          ~s(<p id="q">y</p></div><div id="b" class="w-1/2"><p id="r">z</p></div></main>)

  test "reads each kind from a rule and from a style attribute" do
    assert read(".list{overflow:auto}", @page) == %{scroll: ["a"]}
    assert read(".list{overflow-y : SCROLL !important}", @page) == %{scroll: ["a"]}
    assert read(".list{overflow:hidden;overflow:visible}", @page) == %{}
    assert read("p{position:sticky;top:0}", @page) == %{sticky: ["p", "q", "r"]}

    assert read(".list{position:fixed}#b{position:absolute}", @page) ==
             %{fixed: ["a"], absolute: ["b"]}

    assert read(".list{transform:translate(-50%)}", @page) == %{moved: ["a"]}
    assert read(".list{transform:none;filter:none}", @page) == %{}
    assert read(".list{will-change:transform}#b{contain:paint}", @page) == %{moved: ["a", "b"]}
    assert read("", ~s(<div id="s" style="color:red;overflow:auto">x</div>)) == %{scroll: ["s"]}
  end

  test "matches a selector as a browser does" do
    for {selector, ids} <- [
          {"p", ["p", "q", "r"]},
          {".shell p", ["p", "q", "r"]},
          {".shell > p", []},
          {".shell>.list>p", ["p", "q"]},
          {"main.shell.wide .list > p + p", ["q"]},
          {".list ~ div p", ["r"]},
          {"p ~ p", ["q"]},
          {"#a, #b", ["a", "b"]},
          {".w-1\\/2", ["b"]},
          {"[data-x]", ["p"]},
          {"[data-x=\"1\"]", ["p"]},
          {"p:first-child", ["p", "r"]},
          {"p:last-child", ["q", "r"]},
          {"main *", ["a", "b", "p", "q", "r"]},
          {"p:hover", []},
          {"p::before", []},
          {"p:hover, #a", ["a"]},
          {"/* a, */ #a", ["a"]},
          {"> p", []},
          {"#a >", []}
        ] do
      expected = if ids == [], do: %{}, else: %{scroll: ids}
      assert {selector, read("#{selector}{overflow:auto}", @page)} == {selector, expected}
    end
  end

  test "reads the rules in a condition and in another rule, and none in a keyframe" do
    assert read("@media (max-width:600px){.list{overflow:auto}}", @page) == %{scroll: ["a"]}
    assert read("@layer x{@supports (a:b){.list{overflow:auto}}}", @page) == %{scroll: ["a"]}
    assert read(".list{color:red;p{overflow:auto}}", @page) == %{scroll: ["p", "q"]}
    assert read("p{&:first-child{overflow:auto}}", @page) == %{scroll: ["p", "r"]}
    assert read(".list{@media print{overflow:auto}}", @page) == %{scroll: ["a"]}
    assert read("@keyframes p{from{transform:scale(2)}}", @page) == %{}
    assert read("@font-face{font-family:p}.list{overflow:auto}", @page) == %{scroll: ["a"]}
  end

  test "reads a sheet that is broken, up to where it can" do
    assert read(".list{overflow:auto", @page) == %{scroll: ["a"]}
    assert read("}}.list{overflow:auto}", @page) == %{scroll: ["a"]}
    assert read("p{overflow", @page) == %{}
    assert read("{overflow:auto}", @page) == %{}
  end

  test "reads what is on both sides of a font or a picture in the CSS" do
    font = "@font-face{src:url(data:font/woff2;base64,QUJD+/==)}"

    assert read("p{overflow:auto}#{font}#a{overflow:auto}", @page) == %{
             scroll: ["a", "p", "q", "r"]
           }
  end

  # The work as `Apiary.Kinds.Budget` counts it, which stops one that grows with a power of
  # the page. `LazyHTML.query/2` takes minutes for the first of these.
  test "takes work in proportion to the page and the rules" do
    many = &String.duplicate/2
    nested = many.("<div>", 400) <> ~s(<b id="x">x</b>)
    flat = many.(~s(<p class="a">x</p>), 5_000)
    around = Enum.map_join(1..5, ",", fn _selector -> many.("div ", 12) end)
    font = many.("QUJD", 200_000)

    for {css, html, reductions, mib} <- [
          {many.("p div div div div b{overflow:auto}", 5_000), nested, 10_000_000, 64},
          {"#{around}{#{many.("&{overflow:auto}", 100)}}", nested, 10_000_000, 64},
          {many.(".a", 50_000) <> "{overflow:auto}", flat, 10_000_000, 64},
          {many.("a,", 20_000) <> "a{" <> many.("@media{overflow:auto}", 20_000) <> "}", "x",
           20_000_000, 64},
          {many.("@media{a{overflow:auto}", 20_000), "x", 20_000_000, 64},
          {"@font-face{src:url(data:font/woff2;base64,#{font})}", "x", 1_000_000, 8}
        ] do
      budget = [reductions: reductions, heap_words: mib * 131_072, ms: 30_000]

      assert {:ok, _found} = Budget.run(fn -> read(css, html) end, budget)
    end
  end
end
