defmodule ApiaryWeb.ArtifactLive.MockupLayer do
  # MockupLayer is what the frame's route (`ApiaryWeb.ArtifactMockupController`) adds to a
  # mockup's screen for comments: numbered pins, and, on a page that takes comments, a link
  # over each element, so that a click on an element is a request to Qory Apiary. The frame
  # runs no script and keeps its policy and its opaque origin; the version's file stays as
  # the run pushed it.
  #
  # A place is an element of a screen, by its path from the `<body>`: `2.5.1` is the first
  # element in the fifth element in the second element of the body; `0` is the screen as a
  # whole. `selector/1` is the same path as a CSS selector, `body>:nth-child(2)>…`, the form a
  # comment keeps (`Apiary.WorkItems.Spot`), at most
  # `@max_selector` characters. It is of the page as the run pushed it: the layer is the last
  # child of an element, so the paths stay.
  #
  # ## The click
  #
  # Each element is a CSS anchor, and its link is laid over it by anchor positioning, so the
  # link follows it. In the link is a clear `<img ismap>` as large as the frame's window,
  # clipped to the link: a click requests `~<place>~<screen>.html?<x>,<y>`, with the place of
  # the click in the frame's window. An element with a text of its own, a picture, a
  # field, a button and an element with nothing in it has a link; a click anywhere else is on
  # the screen as a whole.
  #
  # The form is the one that works in Chromium, WebKit and Firefox:
  #
  #   * The picture has no `opacity: 0`: WebKit then loses `x` and `y`. It is clear anyway.
  #   * The links of the elements in a scroll container are at its end, and their
  #     pictures absolute: the wheel follows the containing blocks. The picture is fixed while
  #     the link is pressed or has the focus, so `x` and `y` are the place in the window;
  #     Chromium and WebKit need `:active`, Firefox `:focus`.
  #   * A link behind the others in each container takes a click between its elements, and the
  #     wheel there.
  #   * The screen takes no pointer, so its links and buttons never win over the layer.
  #   * The links outside a container are fixed: an absolute one adds height to the screen.
  #   * The links of a sticky or fixed element are outside the scroll containers and over the
  #     other links: the content under it would win otherwise. A fixed or absolute element
  #     with a container in it, such as a dialog, is lifted, so that the links in it are over
  #     the others too.
  #   * An element with a `transform`, or another property that moves the fixed content in it,
  #     is a container too, also of its pins: Firefox lays a link outside it where the
  #     element would be without the transform. No picture in it can be as large as the window,
  #     so its links have none, and a click there is known without `x` and `y`: its address
  #     ends in `?-`.
  #   * The layer's rules have the weight of three ids and start from `all: initial`, so a
  #     rule of the screen for its links and pictures does not reach the layer's.
  #
  # The containers and the positions come from the screen's CSS
  # (`ApiaryWeb.ArtifactLive.MockupStyles`). An element that is none where a container was
  # found keeps its clicks. A scroll container that is missed keeps its clicks too, and the
  # wheel does not work in it: so it is for one inside a link, which cannot contain another,
  # and for a part of a table.
  #
  # ## The modes
  #
  # A page that takes comments shows the screen in one of three modes: `:comment`, with the
  # links; `:areas`, with the clickable areas; or `:plain`. All are in the page from the
  # start, and the fragment of its address picks one, `#q-mk-comment`, `#q-mk-areas` or
  # `#q-mk-plain`; with another fragment, or none, the page has the mode it was served in.
  # A change of the fragment alone loads nothing and scrolls nothing, since the elements with
  # these ids are fixed, so the person keeps their place. In a mode without the links they are
  # `display: none`, and none of their rules for the screen holds.
  #
  # ## The screen's rules
  #
  # Everything the layer adds to an element is in one `<q-mk>`, its last child, with no box.
  # A rule of the screen for the last child would then find that one, so `:last-child`,
  # `:only-child` and `:nth-last-child()` in its `<style>` leave `<q-mk>` out of the count,
  # with the same weight. The other rules by position find what they did: no element of the
  # screen has that name, and none comes after it.
  #
  # ## Safety
  #
  # The screen's content is untrusted. The page is parsed and written again by LazyHTML,
  # which escapes every text and attribute. What the layer adds to it, and its CSS, is made
  # of the numbers of places, of the comments' numbers and of the screen's id alone: none of
  # the screen's texts, ids or classes is in it. The words of an element (`element/2`) go to
  # the person's page as a text.
  #
  # The layer relies on the check of a push (`Apiary.Artifacts.Mockup.check_version/1`) for
  # the page's links and its size: a page that passed it has no link but to a screen, so none
  # that is a click, and no more tags than the parse takes in a short time. Neither the layer
  # nor the route checks that again.
  #
  # Such a page can still be made to cost much work, so each function that reads a page does
  # it in a process with a limit of work and memory (`@budget`). Over it there is no layer:
  # the frame shows the screen as the run pushed it, and a person comments on the whole mockup
  # with the output's button.
  @moduledoc false

  use Gettext, backend: ApiaryWeb.Gettext

  alias Apiary.Kinds.Budget
  alias Apiary.WorkItems.Spot
  alias ApiaryWeb.ArtifactLive.MockupStyles

  @typedoc "An element of a screen, or the screen: `2.5.1`, or `0`."
  @type place :: String.t()

  @typedoc "What the frame shows with the screen."
  @type mode :: :comment | :areas | :plain

  @typedoc """
  The work crashed, with the exception's module, or `:exit` or `:throw`: nothing of the page is
  in it.
  """
  @type crash :: {:error, {:crashed, module}}

  @typedoc "A comment's pin: its number, and its element's selector, nil for the screen."
  @type pin :: {pos_integer, String.t() | nil}

  @max_selector 1000
  @max_words 200
  # The most elements around one with a link: each is a step of `>:nth-child(1)` or more in
  # the selector.
  @max_depth div(@max_selector - byte_size("body"), byte_size(">:nth-child(1)"))
  # The ids read of an `aria-labelledby`, and the bytes of an id that an address can end in.
  @max_labels 10
  @max_id 1000
  @screen "0"
  @modes [:comment, :areas, :plain]

  # What the work on one page may take (`Apiary.Kinds.Budget`): 50,000,000 reductions and
  # 128 MiB of heap, in 8-byte words. The time is only for a parse, which counts few
  # reductions. Measured on OTP 29: ordinary screens of 4 to 6 KiB take 160,000 reductions,
  # 2 MiB and 5 ms at most, and one of 435 KiB, with 5,000 elements and 300 KB of CSS,
  # 7,700,000 reductions, 64 MiB and 0.2 s.
  @budget [reductions: 50_000_000, heap_words: 16_777_216, ms: 10_000]

  # The bytes of a text read at a time.
  @part 500

  # Elements that are one thing to a reader, whatever is in them.
  @leaves ~w(img picture svg input textarea button progress meter)
  @pictures ~w(img picture svg)
  @fields ~w(input textarea)
  # Elements that show nothing.
  @left_out ~w(script style br wbr hr source title defs col colgroup meta)
  # Elements that a link cannot be put in: an HTML parser puts it elsewhere.
  @no_link_in ~w(table thead tbody tfoot tr a)
  # Elements that break no word: `<b>S</b>ave` is "Save".
  @in_word ~w(a abbr b code em i mark s small strong sub sup u wbr)

  @clear "data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7"

  @pin_css """
  q-mk:not(#q#q#q){display:contents !important}
  .q-mk-pin:not(#q#q#q){all:initial;position:fixed;position-visibility:anchors-visible;\
  top:calc(anchor(top) - 14px);left:calc(anchor(right) - 9px);z-index:2147483646;\
  box-sizing:border-box;width:22px;height:22px;border:2px solid #fff;border-radius:50%;\
  background:#f0b03f;color:#1d1503;font:700 11px/18px system-ui,sans-serif;text-align:center;\
  box-shadow:0 1px 4px rgb(0 0 0/.4);pointer-events:none}
  .q-mk-pin.q-mk-screen:not(#q#q#q){top:8px;left:auto;right:8px}
  """

  @mode_css """
  .q-mk-mode:not(#q#q#q){all:initial;position:fixed;top:0;left:0}
  q-mk>a:not(#q#q#q){display:none !important}
  """

  # The rules of the mode `:comment`.
  @link_css """
  q-mk>a:not(#q#q#q#q){display:block !important}
  body,body :not(#q#q){pointer-events:none !important}
  :where(.q-mk,.q-mk-all,.q-mk-gap,.q-mk>img,.q-mk-all>img,.q-mk-gap>img):not(#q#q#q)\
  {all:initial;cursor:crosshair;pointer-events:auto !important}
  .q-mk-all:not(#q#q#q){position:fixed;inset:0;z-index:-1}
  .q-mk:not(#q#q#q){position:fixed;top:anchor(top,-9999px);left:anchor(left,-9999px);\
  width:anchor-size(width,0px);height:anchor-size(height,0px);clip-path:inset(-3px);\
  z-index:2147483645;border-radius:4px;position-visibility:anchors-visible}
  .q-mk-over:not(#q#q#q){z-index:2147483646}
  .q-mk:is(:hover,:focus-visible):not(#q#q#q){background:rgb(240 176 63/.18);\
  box-shadow:0 0 0 2px #d98e12}
  :is(.q-mk,.q-mk-all)>img:not(#q#q#q){position:fixed;inset:0;width:100vw;height:100vh}
  .q-mk.q-mk-in:not(#q#q#q){position:absolute}
  .q-mk-gap:not(#q#q#q){position:absolute;top:0;left:0;z-index:0}
  .q-mk-in>img:not(#q#q#q){position:absolute;inset:0;width:100%;height:100%}
  .q-mk-in:is(:active,:focus)>img:not(#q#q#q){position:fixed;inset:0;width:100vw;height:100vh}
  :is(.q-mk,.q-mk-all,.q-mk-gap):not(#q#q#q)::before,\
  :is(.q-mk,.q-mk-all,.q-mk-gap):not(#q#q#q)::after{content:none !important}
  """

  # place/1 is the place of a selector of `selector/1`, the screen's for nil; `:error` for
  # any other selector.
  @doc false
  @spec place(String.t() | nil) :: {:ok, place} | :error
  def place(nil), do: {:ok, @screen}

  def place("body" <> steps = selector) when byte_size(selector) <= @max_selector do
    case Regex.scan(~r/>:nth-child\(([1-9][0-9]{0,4})\)/, steps, capture: :all_but_first) do
      [_ | _] = found ->
        place = Enum.map_join(found, ".", &hd/1)
        if selector(place) == selector, do: {:ok, place}, else: :error

      [] ->
        :error
    end
  end

  def place(_selector), do: :error

  # selector/1 is the CSS selector of a place, nil for the screen.
  @doc false
  @spec selector(place) :: String.t() | nil
  def selector(@screen), do: nil

  def selector(place),
    do: "body" <> (place |> String.split(".") |> Enum.map_join(&">:nth-child(#{&1})"))

  # element/2 is the element of a screen's page at `place`: `{:ok, %{words: words, selector:
  # selector}}`, `{:ok, nil}` for the screen as a whole, or `:error` for none.
  #
  # `:error` too where the page is over the limit.
  #
  # The words are what the comment's list shows for the element: its text on one line, else
  # its accessible name, else its kind, such as "Image", cut to `@max_words` characters.
  # They are as the comment keeps them (`Apiary.WorkItems.Spot.line/1`), without invisible
  # characters.
  @doc false
  @spec element(binary, term) ::
          {:ok, %{words: String.t(), selector: String.t()} | nil} | :error | crash
  def element(_bytes, @screen), do: {:ok, nil}

  def element(bytes, place) do
    within_budget(bytes, fn bytes ->
      with {:ok, path} <- path(place),
           {:ok, body} <- body(tree(bytes)),
           {:ok, [element | around]} <- find(body, path, []) do
        {:ok, %{words: words(element, around, body), selector: selector(place)}}
      end
    end)
  end

  # target/2 is the id that an address shows the element at `place` by, `#<id>`: the
  # element's, or the one `page/2` gives it; `:error` for no element, or over the limit.
  @doc false
  @spec target(binary, term) :: {:ok, String.t()} | :error | crash
  def target(bytes, place) do
    within_budget(bytes, fn bytes ->
      with {:ok, path} <- path(place),
           {:ok, body} <- body(tree(bytes)),
           {:ok, [{_tag, attributes, _children} | _around]} <- find(body, path, []) do
        {:ok, id(attributes) || "q-mk-at"}
      end
    end)
  end

  # page/2 is `{:ok, page}`, the screen's page `bytes` with the layer, or `:error` where it is
  # over the limit:
  #
  #   * `:screen`, the screen's id;
  #   * `:comments`, whether the elements have links;
  #   * `:mode`, the mode the page has while its address names none, with `:comments`;
  #   * `:areas`, the `<style>` of the clickable areas, with `:comments`;
  #   * `:pins`, `[{number, place}]`: one whose element the page does not show is left out;
  #   * `:at`, the place the page opens at (`target/2`), or nil, and `:y`, how far from
  #     the top of the window.
  #
  # The page as it is where there is nothing to add.
  @doc false
  @spec page(binary, keyword) :: {:ok, binary} | :error | crash
  def page(bytes, opts) do
    if opts[:comments] or opts[:pins] != [] or opts[:at] != nil,
      do: within_budget(bytes, &{:ok, layered(&1, opts)}),
      else: {:ok, bytes}
  end

  # What `fun` makes of the page, `:error` over `@budget`, or `t:crash/0`. The process takes
  # the caller's locale, which the layer's words are in, and a copy of the page.
  defp within_budget(bytes, fun) do
    locale = Gettext.get_locale()

    work = fn ->
      Gettext.put_locale(locale)
      caught(fn -> fun.(:binary.copy(bytes)) end)
    end

    case Budget.run(work, @budget) do
      {:ok, result} -> result
      {:error, _passed} -> :error
    end
  end

  defp caught(fun) do
    fun.()
  catch
    :error, reason ->
      {:error, {:crashed, Exception.normalize(:error, reason, __STACKTRACE__).__struct__}}

    kind, _reason ->
      {:error, {:crashed, kind}}
  end

  # within/2 is a selector, of no weight, of the page in `mode`, where it was served in
  # `served`.
  @doc false
  @spec within(mode, mode) :: String.t()
  def within(mode, mode) do
    others = for other <- @modes, other != mode, do: "#q-mk-#{other}"
    ":where(:root:not(:has(:is(#{Enum.join(others, ",")}):target)))"
  end

  def within(mode, _served), do: ":where(:root:has(#q-mk-#{mode}:target))"

  defp layered(bytes, opts) do
    tree = tree(bytes)
    {:ok, body} = body(tree)
    at = if opts[:at] != @screen and known?(body, opts[:at]), do: opts[:at]
    body = if at, do: put_target(body, at), else: body
    {pins, screen_pins} = pins(opts[:pins])

    {body, added, found} =
      marked(body, %{
        styles: MockupStyles.read(body, sheets(tree), @max_depth),
        page: opts[:screen] <> ".html",
        comments?: opts[:comments] == true,
        pins: pins,
        over?: false,
        in_link?: false,
        placed?: true
      })

    at_rule = if at, do: "#{selector(at)}{scroll-margin-top:#{opts[:y] || 0}px !important}"

    IO.iodata_to_binary([
      doctype(bytes),
      tree |> put_body(body) |> counted() |> html(),
      ["<q-mk><style>", @pin_css, anchors(found.names), at_rule || [], "</style>"],
      if(opts[:comments], do: modes(opts[:mode], found.rules, opts[:areas]), else: []),
      html(added ++ screen_pins),
      "</q-mk>"
    ])
  end

  # The elements the fragment of the address names, and what each mode shows.
  defp modes(served, rules, areas) do
    [
      for(mode <- @modes, do: ~s(<b class="q-mk-mode" id="q-mk-#{mode}"></b>)),
      ["<style>", @mode_css, within(:comment, served), "{", @link_css, rules, "}</style>"],
      areas
    ]
  end

  # In a comment or a string, which stay as they are, or a pseudo-class that counts from the
  # end. A comment or a string with no end is one too, else each later `/*` or quote would be
  # looked at to the end of the text again.
  @from_end ~r"""
  /\*[^*]*+(?:\*(?!/)[^*]*+)*+(?:\*/)?|
  "[^"\\\n]*+(?:\\.[^"\\\n]*+)*+"?|'[^'\\\n]*+(?:\\.[^'\\\n]*+)*+'?|
  :(?:last|only)-child(?![\w-])|:nth-last-child\([^()]*\)
  """isx

  # The page with the layer's elements out of the count of the screen's rules.
  defp counted(nodes) do
    Enum.map(nodes, fn
      {"style", attributes, children} ->
        {"style", attributes, Enum.map(children, &if(is_binary(&1), do: count(&1), else: &1))}

      {tag, attributes, children} ->
        {tag, attributes, counted(children)}

      node ->
        node
    end)
  end

  defp count(css) do
    Regex.replace(@from_end, css, fn found ->
      case String.downcase(found) do
        ":last-child" -> from_end("1")
        ":only-child" -> from_end("1") <> ":where(:first-child)"
        ":nth-last-child(" <> _rest -> nth_from_end(found)
        _comment_or_string -> found
      end
    end)
  end

  # One that names what it counts, `2 of .row`, leaves the layer out already.
  defp nth_from_end(found) do
    if found =~ ~r/\sof\s/i,
      do: found,
      else: found |> binary_part(16, byte_size(found) - 17) |> from_end()
  end

  defp from_end(which), do: ":nth-last-child(#{which} of :not(:where(q-mk)))"

  # The rules that name the anchors: one rule for all the names of an element, since a
  # second would replace the first.
  defp anchors(names) do
    for {place, names} <- Enum.group_by(names, &elem(&1, 0), &elem(&1, 1)) do
      [selector(place), "{anchor-name:", names |> Enum.uniq() |> Enum.join(","), " !important}"]
    end
  end

  # The name of the anchor of an element.
  defp name(place), do: "--q-mk-" <> String.replace(place, ".", "-")

  # The pins of the elements, by place, and those of the screen, each beside the one before
  # it on the same element.
  defp pins(pins) do
    {screen, pins} =
      pins |> Enum.group_by(&elem(&1, 1), &elem(&1, 0)) |> Map.pop(@screen, [])

    placed =
      Map.new(pins, fn {place, numbers} ->
        {place, pins(numbers, "q-mk-pin", "position-anchor:#{name(place)};margin-left:-")}
      end)

    {placed, pins(screen, "q-mk-pin q-mk-screen", "margin-right:")}
  end

  defp pins(numbers, class, style) do
    for {number, at} <- Enum.with_index(numbers),
        do:
          {"i", [{"class", class}, {"style", "#{style}#{at * 18}px"}],
           [Integer.to_string(number)]}
  end

  ## The page

  defp tree(bytes),
    do: bytes |> LazyHTML.from_document() |> LazyHTML.to_tree() |> without_comments()

  # An HTML comment shows nothing. `LazyHTML.from_tree/1` takes about 11 µs for each, in
  # native code that `@budget` cannot stop, and a page can have hundreds of thousands.
  defp without_comments(nodes) do
    for node <- nodes, not match?({:comment, _text}, node) do
      case node do
        {tag, attributes, children} -> {tag, attributes, without_comments(children)}
        text -> text
      end
    end
  end

  defp body(tree) do
    with {"html", _attributes, html} <- Enum.find(tree, &match?({"html", _, _}, &1)),
         {"body", _attributes, _children} = body <- Enum.find(html, &match?({"body", _, _}, &1)) do
      {:ok, body}
    else
      _none -> :error
    end
  end

  defp put_body(tree, body) do
    Enum.map(tree, fn
      {"html", attributes, html} ->
        {"html", attributes, Enum.map(html, &if(match?({"body", _, _}, &1), do: body, else: &1))}

      node ->
        node
    end)
  end

  # The tree has no doctype, and a page without one is laid out in another mode.
  defp doctype(bytes) do
    case Regex.run(~r/\A(?:\s++|<!--(?:[^-]++|-(?!->))*+-->)*+(<!doctype[^>]*+>)/i, bytes) do
      [_all, doctype] -> doctype
      nil -> ""
    end
  end

  defp html(nodes),
    do: nodes |> Enum.map(&first_line/1) |> LazyHTML.from_tree() |> LazyHTML.to_html()

  # An HTML parser drops a line feed at the start of these two, so one that the text has is
  # written twice.
  defp first_line({tag, attributes, ["\n" <> _ = text | rest]}) when tag in ~w(pre textarea),
    do: {tag, attributes, ["\n" <> text | Enum.map(rest, &first_line/1)]}

  defp first_line({tag, attributes, children}),
    do: {tag, attributes, Enum.map(children, &first_line/1)}

  defp first_line(node), do: node

  defp path(place) when is_binary(place) and byte_size(place) <= @max_selector do
    if place =~ ~r/\A[1-9][0-9]{0,4}(\.[1-9][0-9]{0,4})*\z/ and
         byte_size(selector(place)) <= @max_selector,
       do: {:ok, place |> String.split(".") |> Enum.map(&String.to_integer/1)},
       else: :error
  end

  defp path(_place), do: :error

  # The element at a path, with the elements around it, the innermost first.
  defp find(element, [], around), do: {:ok, [element | around]}

  defp find({_tag, _attributes, children} = element, [at | path], around) do
    case Enum.at(Enum.filter(children, &element?/1), at - 1) do
      nil -> :error
      child -> find(child, path, [element | around])
    end
  end

  defp known?(_body, @screen), do: true

  defp known?(body, place) do
    with {:ok, path} <- path(place), {:ok, _found} <- find(body, path, []) do
      true
    else
      :error -> false
    end
  end

  defp element?({tag, _attributes, _children}) when is_binary(tag), do: true
  defp element?(_node), do: false

  defp id(attributes) do
    case List.keyfind(attributes, "id", 0) do
      {"id", id} when id != "" and byte_size(id) <= @max_id -> id
      _none -> nil
    end
  end

  defp put_target(body, place) do
    {:ok, path} = path(place)

    update(body, path, fn {tag, attributes, children} ->
      if id(attributes),
        do: {tag, attributes, children},
        else: {tag, List.keystore(attributes, "id", 0, {"id", "q-mk-at"}), children}
    end)
  end

  defp update(element, [], fun), do: fun.(element)

  defp update({tag, attributes, children}, [at | path], fun) do
    {children, _count} =
      Enum.map_reduce(children, 1, fn child, n ->
        cond do
          not element?(child) -> {child, n}
          n == at -> {update(child, path, fun), n + 1}
          true -> {child, n + 1}
        end
      end)

    {tag, attributes, children}
  end

  ## The links and the pins

  # The body with the links and the pins of its containers; those outside them, in order; and
  # what is found in it.
  defp marked({"body", attributes, children}, context) do
    {children, found} = walk(children, [], context)
    all = if context.comments?, do: [link(@screen, "q-mk-all", nil, context)], else: []
    added = all ++ Enum.reverse(found.outside ++ found.near) ++ found.pins
    {{"body", attributes, children}, added, found}
  end

  defp sheets(nodes) do
    Enum.flat_map(nodes, fn
      {"style", _attributes, children} -> [children |> Enum.filter(&is_binary/1) |> Enum.join()]
      {tag, _attributes, children} when is_binary(tag) -> sheets(children)
      _node -> []
    end)
  end

  # What is found in elements: `near`, the links that go into the nearest container around
  # them; `outside`, those that go outside the scroll containers, both the last first; the
  # pins; the anchors' names, `{place, name}`; the rules; and whether a container is among
  # them.
  @nothing %{near: [], outside: [], pins: [], names: [], rules: [], container?: false}

  # The elements of `children`, with the links in the containers among them, and what is
  # found in them.
  defp walk(children, parent, context) do
    {children, {_at, found}} =
      Enum.map_reduce(children, {1, @nothing}, fn child, {at, found} ->
        if element?(child) do
          {child, more} = one([at | parent], child, context)
          {child, {at + 1, Map.merge(found, more, &both/3)}}
        else
          {child, {at, found}}
        end
      end)

    {children, found}
  end

  defp both(:container?, before, more), do: before or more
  defp both(_parts, before, more), do: more ++ before

  defp one(path, {tag, _attributes, _children} = element, context) do
    place = path |> Enum.reverse() |> Enum.join(".")

    if tag in @left_out or byte_size(selector(place)) > @max_selector,
      do: {element, @nothing},
      else: one(path, place, element, context)
  end

  defp one(path, place, {tag, attributes, children} = element, context) do
    room? = holds_links?(element) and not context.in_link?
    moved? = room? and kind?(context, :moved, path)
    container? = moved? or (room? and kind?(context, :scroll, path))
    fixed? = kind?(context, :fixed, path)
    over? = context.over? or fixed? or kind?(context, :sticky, path)

    inner = %{
      context
      | over?: over? and not container?,
        in_link?: context.in_link? or tag == "a",
        placed?: context.placed? and not moved?
    }

    {children, found} =
      if tag in @leaves, do: {children, @nothing}, else: walk(children, path, inner)

    listed? = context.comments? and listed?(element)

    {children, found} =
      cond do
        container? and context.comments? ->
          behind = if listed?, do: place, else: @screen
          contained(children, found, place, behind, moved?, inner)

        moved? ->
          {in_layer(children, found.pins), %{found | pins: []}}

        listed? ->
          {children, with_link(found, place, over?, context)}

        true ->
          {children, found}
      end

    lifted? = found.container? and (fixed? or kind?(context, :absolute, path))
    lift = [selector(place), "{z-index:2147483646 !important}"]
    found = if lifted?, do: %{found | rules: [lift | found.rules]}, else: found
    {{tag, attributes, children}, with_pins(found, place, context)}
  end

  defp with_pins(found, place, context) do
    case context.pins do
      %{^place => pins} ->
        %{found | pins: pins ++ found.pins, names: [{place, name(place)} | found.names]}

      _none ->
        found
    end
  end

  defp kind?(context, kind, path), do: MapSet.member?(context.styles[kind], path)

  defp holds_links?({tag, _attributes, children}),
    do: tag not in @leaves and tag not in @no_link_in and Enum.any?(children, &element?/1)

  # An element a person comments on: one thing to a reader, or with a text in it beside its
  # elements, or with nothing in it.
  defp listed?({"input", attributes, _children}),
    do: String.downcase(attribute(attributes, "type") || "") != "hidden"

  defp listed?({tag, _attributes, _children}) when tag in @leaves, do: true

  defp listed?({_tag, _attributes, children}) do
    Enum.any?(children, &(is_binary(&1) and seen?(&1))) or
      not Enum.any?(children, &element?/1)
  end

  # The element's link before those of the elements in it, which are over it then.
  defp with_link(found, place, over?, context) do
    {links, class} = if over?, do: {:outside, "q-mk q-mk-over"}, else: {:near, "q-mk"}
    link = link(place, class, "position-anchor:#{name(place)}", context)

    found
    |> Map.update!(links, &(&1 ++ [link]))
    |> Map.update!(:names, &[{place, name(place)} | &1])
  end

  # A container's elements with its links after them: first the one behind the others, as
  # large as the content, down to the end of the last element. That link is of the container
  # where the container has a text beside its elements, else of the screen. One that moves its
  # content has every link and pin in it.
  defp contained(children, found, place, behind, moved?, context) do
    last = "#{place}.#{Enum.count(children, &element?/1)}"
    ends = "--q-mk-end-" <> String.replace(place, ".", "-")
    style = "bottom:min(0px,anchor(#{ends} bottom,0px));right:min(0px,anchor(#{ends} right,0px))"

    links = if moved?, do: found.outside ++ found.near, else: found.near
    links = [link(behind, "q-mk-gap", style, context) | Enum.reverse(links)]

    {pins, found} =
      if moved?, do: {found.pins, %{found | outside: [], pins: []}}, else: {[], found}

    # No weight, so that a position the screen sets for the container wins.
    rule = [":where(", selector(place), "){position:relative}"]

    {in_layer(children, Enum.map(links, &in_container/1) ++ pins),
     %{
       found
       | near: [],
         names: [{last, ends} | found.names],
         rules: [rule | found.rules],
         container?: true
     }}
  end

  defp in_layer(children, []), do: children
  defp in_layer(children, added), do: children ++ [{"q-mk", [], added}]

  defp in_container({"a", [{"class", class} | attributes], picture}),
    do: {"a", [{"class", class <> " q-mk-in"} | attributes], picture}

  defp link(place, class, style, context) do
    style = if style, do: [{"style", style}], else: []
    attributes = [{"class", class}, {"aria-label", gettext("Comment")}] ++ style
    address = "~#{place}~#{context.page}"

    if context.placed?,
      do:
        {"a", attributes ++ [{"href", address}],
         [{"img", [{"ismap", ""}, {"alt", ""}, {"src", @clear}], []}]},
      else: {"a", attributes ++ [{"href", address <> "?-"}], []}
  end

  ## The words

  defp words({tag, attributes, _children} = element, around, body) do
    (if(tag in ["svg" | @fields], do: nil, else: line(element)) ||
       named(element, body) ||
       if(tag in @fields, do: label(attributes, around, body)) ||
       line(attribute(attributes, "placeholder")) ||
       line(element) ||
       value(element) ||
       link_name(around) ||
       kind(tag))
    |> cut()
  end

  # The name an element has for a reader of the screen, by its attributes.
  defp named({tag, attributes, children}, body) do
    labelled = attribute(attributes, "aria-labelledby") || ""
    title = tag == "svg" && Enum.find(children, &match?({"title", _, _}, &1))

    labels = labelled |> String.split() |> Enum.take(@max_labels)

    line(for id <- labels, do: [by(body, "id", id), " "]) ||
      line(attribute(attributes, "aria-label")) ||
      line(attribute(attributes, "alt")) ||
      if(title, do: line(elem(title, 2))) ||
      line(attribute(attributes, "title"))
  end

  # A field's label: the one for its id, or the one around it.
  defp label(attributes, around, body) do
    id = id(attributes)
    line(id && by(body, "for", id)) || line(List.keyfind(around, "label", 0))
  end

  # The value a field shows.
  defp value({"input", attributes, _children}) do
    type = String.downcase(attribute(attributes, "type") || "text")
    if type not in ~w(checkbox radio range color), do: line(attribute(attributes, "value"))
  end

  defp value(_element), do: nil

  # The name of the link around an element that has none, such as an icon's.
  defp link_name(around) do
    case List.keyfind(around, "a", 0) do
      {"a", attributes, _children} ->
        line(attribute(attributes, "aria-label")) || line(attribute(attributes, "title"))

      nil ->
        nil
    end
  end

  defp kind(tag) when tag in @pictures, do: gettext("Image")
  defp kind(tag) when tag in @fields, do: gettext("Field")
  defp kind("button"), do: gettext("Button")
  defp kind(_tag), do: gettext("Area")

  # The first element whose attribute `name` is `value`, or nil.
  defp by({_tag, attributes, children} = element, name, value) do
    if attribute(attributes, name) == value,
      do: element,
      else: children |> Enum.filter(&element?/1) |> Enum.find_value(&by(&1, name, value))
  end

  defp attribute(attributes, name) do
    case List.keyfind(attributes, name, 0) do
      {^name, value} -> value
      nil -> nil
    end
  end

  # The text a reader sees of a text, an element or a list of them, on one line; nil where
  # there is nothing to see. It is read only until it is longer than a comment keeps
  # (`cut/1`).
  defp line(nil), do: nil

  defp line(nodes) do
    {characters, _left} = read(nodes, {[], @max_words + 1})
    line = characters |> Enum.reverse() |> List.to_string() |> Spot.line()
    if String.replace(line, ["\u200C", "\u200D"], "") in ["", " "], do: nil, else: line
  end

  defp seen?(text), do: match?({_characters, 0}, read(text, {[], 1}))

  # The characters of `nodes` before the ones read, `{characters, left}`, the last first,
  # until as many as are left can be seen; with a space between two blocks.
  defp read(_nodes, {_characters, 0} = read), do: read
  defp read(nil, read), do: read
  defp read(nodes, read) when is_list(nodes), do: Enum.reduce(nodes, read, &read/2)

  defp read({tag, attributes, children}, read) when is_binary(tag) do
    cond do
      tag in ["br", "hr"] -> space(read)
      tag in @left_out or attribute(attributes, "hidden") != nil -> read
      tag in @in_word -> read(children, read)
      true -> space(read(children, space(read)))
    end
  end

  defp read(<<character, rest::binary>>, {characters, left}) when character in ?!..?~,
    do: read(rest, {[character | characters], left - 1})

  # Other text a part at a time, as `Spot.line/1` keeps it: between two dots, so that the part
  # keeps a space at its ends.
  defp read(text, read) when is_binary(text) and text != "" do
    {part, rest} = split(text, @part)
    # A no-break space is a space to a reader, and an element with that alone is empty.
    line = Spot.line("." <> String.replace(part, ~r/\p{Zs}/u, " ") <> ".")
    kept = line |> binary_part(1, byte_size(line) - 2) |> String.to_charlist()

    read(rest, Enum.reduce(kept, read, &kept/2))
  end

  defp read(_other, read), do: read

  defp kept(?\s, read), do: space(read)
  # The joiners show nothing alone.
  defp kept(joiner, {kept, left}) when joiner in [0x200C, 0x200D], do: {[joiner | kept], left}
  defp kept(character, {kept, left}), do: {[character | kept], max(left - 1, 0)}

  # The first `size` bytes of a text or a few more, up to the end of a character, and the rest.
  defp split(text, size) do
    case text do
      <<_part::binary-size(^size), next, _rest::binary>> when next in 0x80..0xBF ->
        split(text, size + 1)

      <<part::binary-size(^size), rest::binary>> ->
        {part, rest}

      _short ->
        {text, ""}
    end
  end

  defp space({[?\s | _characters], _left} = read), do: read
  defp space({characters, left}), do: {[?\s | characters], left}

  # The schema counts code points.
  defp cut(words) do
    points = String.codepoints(words)

    if length(points) > @max_words,
      do: (points |> Enum.take(@max_words - 1) |> Enum.join() |> String.trim()) <> "…",
      else: words
  end
end
