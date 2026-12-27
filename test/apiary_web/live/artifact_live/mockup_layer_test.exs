defmodule ApiaryWeb.ArtifactLive.MockupLayerTest do
  # What the frame's route adds to a mockup's screen for comments
  # (`ApiaryWeb.ArtifactLive.MockupLayer`): the links over the elements, their places and
  # words, and the pins.
  use ExUnit.Case, async: true

  alias Apiary.WorkItems.Spot
  alias ApiaryWeb.ArtifactLive.MockupLayer

  defp screen(body, css \\ ""),
    do:
      ~s(<!doctype html><html lang="en"><head><meta charset="utf-8"><title>T</title>) <>
        "<style>#{css}</style></head><body>#{body}</body></html>"

  defp page(bytes, opts \\ []) do
    [screen: "home", comments: true, mode: :comment, areas: "", pins: [], at: nil]
    |> Keyword.merge(opts)
    |> then(&MockupLayer.page(bytes, &1))
    |> then(fn {:ok, page} -> page end)
  end

  # The places of the links of `class` in `within`, in the page's order.
  defp places(page, selector) do
    page
    |> LazyHTML.from_document()
    |> LazyHTML.query(selector)
    |> LazyHTML.attribute("href")
    |> Enum.map(fn "~" <> address ->
      [place, "home.html" <> _unplaced] = String.split(address, "~")
      place
    end)
  end

  defp words(body, place) do
    assert {:ok, %{words: words}} = MockupLayer.element(screen(body), place)
    words
  end

  describe "the links" do
    test "are over the elements with a text, the pictures, the fields and the empty ones" do
      body =
        ~s(<main><h1>Title</h1><div><p>One <b>two</b></p><img src="x"></div>) <>
          ~s(<button type="button"><span>Go</span></button><input type="text">) <>
          ~s(<input type="hidden"><svg><path d="M0 0"/></svg><i></i><br><script>x</script></main>)

      page = body |> screen() |> page()

      assert places(page, "a.q-mk") ==
               ~w(1.1 1.2.1 1.2.1.1 1.2.2 1.3 1.4 1.6 1.7)

      assert places(page, "a.q-mk-all") == ["0"]
    end

    test "each lead to a selector that finds the same element in the page as pushed" do
      body =
        ~s(text<table><tr><td>A</td><td>B<br><small>C</small></td></table>) <>
          ~s(<ul><li>D<li>E</ul><p>F<div>G</div><svg></svg><p>H <a href="b.html">I</a>)

      pushed = screen(body)
      page = page(pushed)
      places = places(page, "a.q-mk")
      assert length(places) == 10

      for place <- places do
        assert {:ok, %{selector: selector}} = MockupLayer.element(pushed, place)
        assert MockupLayer.place(selector) == {:ok, place}

        [before] = pushed |> LazyHTML.from_document() |> LazyHTML.query(selector) |> tree()
        [layered] = page |> LazyHTML.from_document() |> LazyHTML.query(selector) |> tree()
        assert layered == before
      end
    end

    test "each lead to an element that a comment can keep, words and selector" do
      body =
        """
        text<header class="top"><h1>Book\u00ADings\u200E</h1><svg><title>Logo</title></svg></header>
        <main class="s"><table><tr><td>A<td>&nbsp;</table><ul><li>D<li>E <b>f</b></ul>
        <form><label>Name <input></label><textarea></textarea><button><i></i></button></form>
        <div class="s"><p>#{String.duplicate("long ", 80)}</p><img src="data:,"></div></main>
        <aside class="d"><div class="s"><p>g</div></aside><nav class="t"><a href="b.html">h</a></nav>
        """

      css =
        ".s{overflow:auto}.top{position:sticky}.d{position:fixed}.t{transform:scale(1)}" <>
          ".s>:last-child{color:red}"

      pushed = screen(body, css)
      places = pushed |> page() |> places("a.q-mk")
      assert length(places) == 15

      for place <- places do
        {:ok, %{words: words, selector: selector}} = MockupLayer.element(pushed, place)
        spot = %{"screen" => "home", "element" => %{"words" => words, "selector" => selector}}
        # As it is: nothing left to clean or to cut.
        assert Spot.cast(spot) == {:ok, spot}
        assert Spot.in_page?(pushed, selector)
      end
    end

    test "are of no element whose selector has over 1,000 characters" do
      deep = String.duplicate("<div>", 200) <> "<b>deep</b>"
      page = deep |> screen() |> page()
      assert places(page, "a.q-mk") == []

      deep = String.duplicate("<div>t", 200)
      places = deep |> screen() |> page() |> places("a.q-mk")
      assert length(places) == 71
      longest = places |> List.last() |> MockupLayer.selector()
      assert byte_size(longest) == 998
      assert {:ok, _place} = MockupLayer.place(longest)
      assert MockupLayer.place(longest <> ">:nth-child(1)") == :error
    end

    test "are the last children of a scroll container, the first of them behind the others" do
      body = ~s(<h1>T</h1><div class="s"><p>a</p><p>b</p></div><p>c</p>)
      page = body |> screen(".s{overflow:auto}") |> page()

      assert places(page, "body > q-mk > a.q-mk") == ["1", "3"]
      assert places(page, ".s > q-mk > a.q-mk.q-mk-in") == ["2.1", "2.2"]
      assert places(page, ".s > q-mk > a.q-mk-gap.q-mk-in") == ["0"]
      assert page =~ ":where(body>:nth-child(2)){position:relative}"
      # The last element of the container has both names in one rule.
      assert page =~
               "body>:nth-child(2)>:nth-child(2){anchor-name:--q-mk-end-2,--q-mk-2-2 !important}"
    end

    test "go to the nearest container, and its text to the container itself" do
      body = ~s(<div class="s"><p>a</p><div class="s">t<p>b</p></div></div>)
      page = body |> screen(".s{overflow:auto}") |> page()

      assert places(page, "body > .s > q-mk > a") == ["0", "1.1"]
      assert places(page, "body > .s > .s > q-mk > a") == ["1.2", "1.2.1"]
    end

    test "of a sticky or fixed element are outside the container and over the others" do
      body =
        ~s(<div class="s"><header><b>h</b></header><p>a</p></div><nav>n</nav>) <>
          ~s(<aside><div class="s"><p>c</p></div><p>d</p></aside>)

      css = ".s{overflow:auto}header{position:sticky}nav,aside{position:fixed}"
      page = body |> screen(css) |> page()

      assert places(page, "body > q-mk > a.q-mk-over") == ["1.1.1", "2", "3.2"]
      assert places(page, "body > .s > q-mk > a.q-mk") == ["1.2"]
      assert places(page, "aside > .s > q-mk > a.q-mk") == ["3.1.1"]
      # A fixed element with a container in it is over the other links.
      assert page =~ "body>:nth-child(3){z-index:2147483646 !important}"
      refute page =~ "body>:nth-child(2){z-index"
    end

    test "of an element that moves its fixed content are in it, and send no place" do
      body =
        ~s(<h1>T</h1><div class="t"><header>h</header><div class="s"><p>a</p></div></div>)

      css = ".t{transform:scale(1)}header{position:sticky}.s{overflow:auto}"
      page = body |> screen(css) |> page(pins: [{1, "2.1"}, {2, "1"}])

      assert places(page, "body > q-mk > a.q-mk") == ["1"]
      assert places(page, ".t > q-mk > a.q-mk") == ["2.1"]
      assert places(page, ".s > q-mk > a.q-mk") == ["2.2.1"]

      document = LazyHTML.from_document(page)
      links = LazyHTML.query(document, ".t a")
      assert Enum.all?(LazyHTML.attribute(links, "href"), &String.ends_with?(&1, "?-"))
      assert Enum.empty?(LazyHTML.query(document, ".t a img"))
      assert document |> LazyHTML.query(".t > q-mk > .q-mk-pin") |> LazyHTML.text() == "1"
      assert document |> LazyHTML.query("body > q-mk > .q-mk-pin") |> LazyHTML.text() == "2"

      # So are the pins without the links.
      page = body |> screen(css) |> page(comments: false, pins: [{1, "2.2.1"}])
      document = LazyHTML.from_document(page)
      assert document |> LazyHTML.query(".t > q-mk > .q-mk-pin") |> LazyHTML.text() == "1"
    end

    test "an absolute element with a container in it is over the others" do
      body = ~s(<div class="d"><div class="s"><p>a</p></div></div><div class="d">b</div>)
      page = body |> screen(".d{position:absolute}.s{overflow:auto}") |> page()

      assert page =~ "body>:nth-child(1){z-index:2147483646 !important}"
      refute page =~ "body>:nth-child(2){z-index"
    end

    test "of a container in a link or in a table are outside it" do
      for {body, css} <- [
            {~s(<a href="b.html"><div class="s"><p>a</p></div></a>), ".s{overflow:auto}"},
            {~s(<table><tbody class="s"><tr><td>a</td></tr></tbody></table>),
             ".s{overflow:auto}"},
            {~s(<pre class="s">a</pre>), ".s{overflow:auto}"}
          ] do
        page = body |> screen(css) |> page()
        assert places(page, ".s a") == []
        assert [_place] = places(page, "body > q-mk > a.q-mk")
      end
    end
  end

  describe "the page" do
    test "is as pushed with nothing to add" do
      pushed = screen("<p>a")
      assert page(pushed, comments: false) == pushed
    end

    test "keeps its doctype, its texts and its attributes, escaped" do
      body =
        ~s(<p title="&quot;&gt;&lt;script&gt;" class="a&amp;b">&lt;script&gt;x&lt;/script&gt;</p>) <>
          "<pre>\n\n two</pre><textarea>\n\n&lt;/textarea&gt;</textarea>"

      pushed = "<!-- c -->\n" <> screen(body, "p::after{content:'<b>'}")
      page = page(pushed)

      assert String.starts_with?(page, "<!doctype html><!-- c -->") or
               String.starts_with?(page, "<!doctype html><html")

      before = pushed |> LazyHTML.from_document()
      layered = page |> LazyHTML.from_document()

      for selector <- ["p", "pre", "textarea", "head > style"] do
        assert layered |> LazyHTML.query(selector) |> tree() ==
                 before |> LazyHTML.query(selector) |> tree()
      end

      refute page =~ "<script"
    end

    test "has nothing of the screen's texts and names in what is added" do
      hostile = ~s|</style><script>alert(1)</script>" onload="x|
      escaped = hostile |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()

      body =
        ~s(<div id="#{escaped}" class="#{escaped}" style="overflow:auto">#{escaped}<b>x</b></div>)

      page = body |> screen() |> page(pins: [{1, "1.1"}], at: "1.1", y: 5)
      [_pushed, added] = String.split(page, "</html>")

      refute added =~ "alert"
      refute added =~ "onload"
      refute page =~ "<script"
      document = LazyHTML.from_document(page)
      assert Enum.empty?(LazyHTML.query(document, "script, [onload]"))
      assert document |> LazyHTML.query("body > div") |> LazyHTML.attribute("id") == [hostile]
    end

    test "opens at an element, by the id it has or one it is given" do
      pushed = screen(~s(<p>a</p><p id="mine">b</p>))

      assert MockupLayer.target(pushed, "1") == {:ok, "q-mk-at"}
      page = page(pushed, comments: false, at: "1", y: 40)
      assert page =~ ~s(<p id="q-mk-at">a</p>)
      assert page =~ "body>:nth-child(1){scroll-margin-top:40px !important}"

      assert MockupLayer.target(pushed, "2") == {:ok, "mine"}
      page = page(pushed, comments: false, at: "2", y: 40)
      assert page =~ ~s(<p id="mine">b</p>)
      refute page =~ "q-mk-at"

      assert MockupLayer.target(pushed, "3") == :error
      refute page(pushed, comments: false, at: "3") =~ "scroll-margin-top"
    end
  end

  test "the pins are on their elements, side by side on one, and none for one not there" do
    pushed = screen("<p>a</p><p>b</p>")

    page =
      page(pushed, comments: false, pins: [{1, "2"}, {2, "0"}, {4, "2"}, {5, "9"}, {6, "x"}])

    pins = page |> LazyHTML.from_document() |> LazyHTML.query(".q-mk-pin")
    assert Enum.map(pins, &LazyHTML.text/1) == ["1", "4", "2"]

    assert LazyHTML.attribute(pins, "style") == [
             "position-anchor:--q-mk-2;margin-left:-0px",
             "position-anchor:--q-mk-2;margin-left:-18px",
             "margin-right:0px"
           ]

    assert page =~ "body>:nth-child(2){anchor-name:--q-mk-2 !important}"
    # On a page that takes no comments there are no links.
    refute page =~ "ismap"
    refute page =~ "body :not"
  end

  test "a selector of another form has no place" do
    for selector <- [
          "p",
          "body",
          "body p",
          "body>p",
          "body>:nth-child(0)",
          "body>:nth-child(1) p",
          "body>:nth-child(1){}",
          ""
        ] do
      assert MockupLayer.place(selector) == :error
    end

    assert MockupLayer.place(nil) == {:ok, "0"}
    assert MockupLayer.selector("0") == nil
  end

  describe "the words" do
    test "are the element's text on one line" do
      assert words("<p>One\n  <b>t</b>wo<br>three</p>", "1") == "One two three"
      assert words("<td>x</td><div><p>Wed</p><p>15:00</p></div>", "1") == "Wed 15:00"
      assert words("<div>a<style>b{}</style><span hidden>c</span></div>", "1") == "a"
      assert words(~s(<button aria-label="Other"><span>Go</span></button>), "1") == "Go"
    end

    test "are else its accessible name" do
      assert words(~s(<img src="x" alt="Room plan">), "1") == "Room plan"
      assert words(~s(<button aria-label="Close"><svg></svg></button>), "1") == "Close"
      assert words(~s(<b id="n">By name</b><i aria-labelledby="n"></i>), "2") == "By name"
      assert words(~s(<svg><title>Chart</title><text>5</text></svg>), "1") == "Chart"
      assert words(~s(<a href="b.html" title="Home"><svg></svg></a>), "1.1") == "Home"
      assert words(~s(<label for="f">From</label><input id="f" value="4">), "2") == "From"
      assert words(~s(<label><input type="checkbox">Birch</label>), "1.1") == "Birch"
      assert words(~s(<input placeholder="Search">), "1") == "Search"
      assert words(~s(<input value="4 May">), "1") == "4 May"
    end

    test "are else its kind" do
      assert words(~s(<img src="x" alt="">), "1") == "Image"
      assert words("<svg></svg>", "1") == "Image"
      assert words("<button><svg></svg></button>", "1") == "Button"
      assert words(~s(<input type="checkbox" value="on">), "1") == "Field"
      assert words("<div></div>", "1") == "Area"
    end

    test "have at most 200 characters, counted as the schema counts them" do
      words = words("<p>#{String.duplicate("👩‍👩‍👧 ", 100)}</p>", "1")
      assert length(String.codepoints(words)) <= 200
      assert String.ends_with?(words, "…")

      assert words("<p>#{String.duplicate("a", 200)}</p>", "1") == String.duplicate("a", 200)
    end

    # The schema of the comments refuses these (`$defs/line`).
    test "have no invisible character, and one with nothing else has no words" do
      assert words("<p>Buch&shy;ung&#x200B;en \u202Ex\u2066</p>", "1") == "Buchungen x"
      assert words("<p>a&#x2028;b&#x2029;c</p>", "1") == "a b c"
      assert words(~s(<p>&shy;&#x200B;&nbsp;</p>), "1") == "Area"
      assert words(~s(<p title="Name">&shy;</p>), "1") == "Name"
      assert words("<p>&zwj;</p>", "1") == "Area"

      # The selector is of the page as pushed.
      pushed = screen("<p>&shy;</p><p>Buch&shy;ung</p>")
      assert {:ok, %{selector: selector}} = MockupLayer.element(pushed, "2")

      assert pushed |> LazyHTML.from_document() |> LazyHTML.query(selector) |> LazyHTML.text() ==
               "Buch\u00ADung"
    end

    test "are of no element for a place the page does not have" do
      pushed = screen("<p>a</p>")
      assert MockupLayer.element(pushed, "0") == {:ok, nil}

      for place <- [
            "2",
            "1.1",
            "",
            "a",
            "1.",
            "-1",
            "01",
            "1.0",
            String.duplicate("1.", 80) <> "1"
          ],
          do: assert(MockupLayer.element(pushed, place) == :error)
    end
  end

  defp tree(lazy_html), do: LazyHTML.to_tree(lazy_html)

  describe "the modes" do
    test "are all in the page, and the fragment of its address picks one" do
      pushed = screen(~s(<div class="s"><p>a</p></div>), ".s{overflow:auto}")
      plain = page(pushed, mode: :plain, areas: "<style>AREAS</style>")
      document = LazyHTML.from_document(plain)

      assert document |> LazyHTML.query("body > q-mk > b.q-mk-mode") |> LazyHTML.attribute("id") ==
               ["q-mk-comment", "q-mk-areas", "q-mk-plain"]

      assert plain =~ "AREAS"

      # The links and every rule for the screen itself hold in one mode alone.
      on = MockupLayer.within(:comment, :plain) <> "{"
      assert on == ":where(:root:has(#q-mk-comment:target)){"
      assert [always, comment] = String.split(plain, on)
      assert always =~ "q-mk>a:not(#q#q#q){display:none !important}"
      refute always =~ "pointer-events:none !important"
      refute always =~ "position:relative"
      assert comment =~ "body,body :not(#q#q){pointer-events:none !important}"
      assert comment =~ ":where(body>:nth-child(1)){position:relative}"

      # Served in the mode, it is on until the fragment names another.
      comment = page(pushed)
      assert comment =~ ":where(:root:not(:has(:is(#q-mk-areas,#q-mk-plain):target))){"
    end

    test "are not in a page that takes no comments" do
      page = page(screen("<p>a</p>"), comments: false, pins: [{1, "1"}])
      refute page =~ "q-mk-mode"
      refute page =~ "ismap"
    end
  end

  describe "the screen's rules by the last child" do
    # The CSS of the screen in the page with the layer.
    defp css(css) do
      [style | _layer] =
        "<p>a</p>"
        |> screen(css)
        |> page()
        |> LazyHTML.from_document()
        |> LazyHTML.query("style")
        |> Enum.to_list()

      LazyHTML.text(style)
    end

    test "count without the layer" do
      left = "of :not(:where(q-mk)))"

      assert css(".s>p:last-child{a:b}") == ".s>p:nth-last-child(1 #{left}{a:b}"
      assert css("p:not(:LAST-CHILD) i{a:b}") == "p:not(:nth-last-child(1 #{left}) i{a:b}"
      assert css("p:nth-last-child(2n + 1){a:b}") == "p:nth-last-child(2n + 1 #{left}{a:b}"

      assert css("p:only-child{a:b}") ==
               "p:nth-last-child(1 #{left}:where(:first-child){a:b}"
    end

    test "are as they were in a string and a comment, and where they do not count from the end" do
      for css <- [
            ~s(p::after{content:":last-child"}),
            ~s(p::after{content:'\\':last-child'}),
            "/* :last-child */p{a:b}",
            "/**/p{a:b}/* * / ** :last-child **/",
            "p{a:b}/* :last-child",
            ~s(p::after{content:":last-child),
            "p:first-child,p:last-of-type,p:nth-child(2){a:b}",
            "p:nth-last-child(2 of .row){a:b}"
          ] do
        assert css(css) == css
      end
    end
  end

  # Each of these pages passes the check of a push. The layer's work has a limit of reductions
  # and memory, and `:error` is over it, so a function whose work grows faster than the page
  # fails here soon, on any machine.
  describe "a page made to cost much work" do
    defp many(text, times), do: String.duplicate(text, times)

    test "is read only as far as the words of an element go" do
      text = ~s(<div id="a">#{many("x", 400_000)}</div>)
      expected = many("x", 199) <> "…"

      assert words(~s(#{text}<i aria-labelledby="#{many("a ", 100)}"></i>), "2") == expected
      assert words(~s(<input id="i"><label for="i">#{text}</label>), "1") == expected
      assert words(many("<div>", 2_000) <> many("x", 900_000), "1") == expected
      assert words(~s(<input placeholder="#{many("x", 900_000)}">), "1") == expected
      assert words(~s(<p>#{many("\u00AD", 400_000)}Save</p>), "1") == "Save"
    end

    test "has at most ten ids read of an aria-labelledby" do
      names = for n <- 1..11, do: ~s(<b id="b#{n}">#{n}</b>)
      ids = Enum.map_join(1..11, " ", &"b#{&1}")
      assert words(~s(#{names}<i aria-labelledby="#{ids}"></i>), "12") == "1 2 3 4 5 6 7 8 9 10"
      assert words(~s(<i aria-labelledby="#{many("z ", 300_000)}"></i>), "1") == "Area"
    end

    test "has its styles read once, with a comment or a string left open" do
      for css <- [
            many("/* ", 300_000),
            many(~S(\"), 300_000),
            many(~S(\'), 300_000),
            many(":nth-last-child(", 60_000)
          ] do
        assert places(page(screen("<p>a</p>", css)), "a.q-mk") == ["1"]
      end
    end

    test "has the comments before its doctype read once" do
      page = many("<!-- - -->", 90_000) <> screen("<p>a</p>")
      assert "<!doctype html><html" <> _rest = page(page)
    end

    # They are the cost, in native code that no limit counts: 11 µs for each one written.
    test "has no comment written, and the same places" do
      comments = many("<!>", 30_000)

      body =
        ~s(#{comments}<main>#{comments}<p>One<!-- a -->two</p>#{comments}</main>) <>
          "<pre><!-- a -->\n\nx</pre>#{comments}"

      page = page(screen(body))
      refute page =~ "<!--"
      assert page =~ ">Onetwo<"
      assert places(page, "a.q-mk") == ["1.1", "2"]

      assert page |> LazyHTML.from_document() |> LazyHTML.query("pre") |> LazyHTML.text() ==
               "\n\nx"
    end

    test "has the rules matched no deeper than the links go" do
      around = Enum.map_join(1..5, ",", fn _selector -> many("div ", 12) end)
      css = "#{around}{#{many("&{overflow:auto}", 100)}}"
      page = page(screen(many("<div>", 4_000) <> "a", css))
      assert length(places(page, "a.q-mk-gap")) > 50
    end

    test "gives no address an id that is too long for one" do
      id = many("x", 1_001)
      pushed = screen(~s(<p id="#{id}">a</p>))
      assert MockupLayer.target(pushed, "1") == {:ok, "q-mk-at"}
      assert page(pushed, at: "1") =~ ~s(<p id="q-mk-at">)
    end

    test "has no layer where the work is over the limit" do
      body = many(many("<div>", 69) <> many("</div>", 69), 140)
      around = Enum.map_join(1..5, ",", fn _selector -> many("div ", 12) end)
      pushed = screen(body, "#{around}{#{many("&{overflow:auto}", 100)}}")
      opts = [screen: "home", comments: true, mode: :comment, areas: "", pins: [], at: nil]
      assert MockupLayer.page(pushed, opts) == :error

      text = ~s(<div id="a">#{many("\u00AD", 400_000)}</div>)
      pushed = screen(~s(#{text}<i aria-labelledby="#{many("a ", 10)}"></i>))
      assert MockupLayer.element(pushed, "2") == :error
    end
  end
end
