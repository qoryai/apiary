defmodule ApiaryWeb.ArtifactLive.MockupStylesTest do
  # Which elements of a screen scroll, stay or move their fixed content, by its CSS
  # (`ApiaryWeb.ArtifactLive.MockupStyles`).
  use ExUnit.Case, async: true

  alias ApiaryWeb.ArtifactLive.MockupStyles

  # The ids of the elements of each kind.
  defp read(css, html) do
    [{"html", _, [_head, body]}] =
      "<html><head></head><body>#{html}</body></html>"
      |> LazyHTML.from_document()
      |> LazyHTML.to_tree()

    for {kind, paths} <- MockupStyles.read(body, [css]), Enum.any?(paths), into: %{} do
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

  # `LazyHTML.query/2` takes minutes for this selector on this page.
  test "takes no long time for a deep page and many steps and rules" do
    deep = String.duplicate("<div>", 400) <> ~s(<b id="x">x</b>)
    css = String.duplicate("p div div div div b{overflow:auto}", 5_000)
    {time, found} = :timer.tc(fn -> read(css, deep) end)
    assert found == %{}
    assert time < 10_000_000
  end
end
