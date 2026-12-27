defmodule ApiaryWeb.ArtifactLive.MockupStyles do
  # MockupStyles reads from the CSS of a mockup's screen, its `<style>` elements and
  # `style` attributes, which elements the comment layer
  # (`ApiaryWeb.ArtifactLive.MockupLayer`) treats apart:
  #
  #   * `:scroll`, `overflow` with `auto` or `scroll`: the wheel scrolls its content;
  #   * `:sticky`, `:fixed` and `:absolute`, by `position`;
  #   * `:moved`, with a `transform`, a `filter` or another property that makes a fixed
  #     element inside it move with it.
  #
  # `read/3` takes a `<body>`, the texts of the page's `<style>` elements and how deep the
  # layer goes, and is a map from each kind to the set of its elements, each by its path: the
  # place of the element among its parent's elements, from 1, and the places of the elements
  # around it, the innermost first, up to the body's child.
  #
  # The rules are read as a reader needs them, not as a browser applies them: a rule
  # inside `@media` counts, and no rule wins over another, so a kind can have an element too
  # many. A selector with another part than `tests/3` reads, such as `:has()`, is missed, and
  # so are a rule nested deeper than in one other rule and what is over the bounds below. The
  # page's elements are matched here and not with
  # `LazyHTML.query/2`, whose time grows with a power of the page's depth for a selector
  # with several descendant steps. Here the work is at most the bounds below times the page's
  # elements.
  @moduledoc false

  import Bitwise

  alias Apiary.Artifacts.Mockup

  @typedoc "An element's path: its place among its parent's elements first."
  @type path :: [pos_integer]
  @type kind :: :scroll | :sticky | :fixed | :absolute | :moved

  # The bounds of what is matched, more than a page needs, so that a page of nothing but
  # rules takes no long time: the selectors with one of the kinds, and again those around
  # them; the steps of one and the tests of a step; the bytes of a name or a value in a test;
  # and the selectors of a rule with another one nested in it.
  @max_selectors 100
  @max_steps 12
  @max_tests 12
  @max_name 200
  @max_around 5

  @kinds [:scroll, :sticky, :fixed, :absolute, :moved]
  @groups ~w(media supports layer container starting-style)
  @overflow ~w(overflow overflow-x overflow-y overflow-block overflow-inline)
  @moving ~w(transform translate rotate scale perspective filter)

  @doc false
  @spec read({String.t(), list, list}, [String.t()], pos_integer) :: %{kind => MapSet.t(path)}
  def read({"body", _attributes, _children} = body, sheets, depth) do
    body = element(body, [], {1, 1}, depth)

    styled =
      for {path, style} <- styles(body, []),
          kind <- style |> tokens() |> declarations(),
          do: {kind, path}

    {ruled, _outer} =
      sheets
      |> Stream.flat_map(&rules(tokens(&1)))
      |> Stream.flat_map(fn {selectors, kinds} -> Stream.map(selectors, &{&1, kinds}) end)
      |> Enum.take(@max_selectors)
      |> Enum.flat_map_reduce(%{}, fn {selector, kinds}, outer ->
        {selector, outer} = with_outer(selector, body, outer)
        {for(path <- matching(selector, body), kind <- kinds, do: {kind, path}), outer}
      end)

    found = Enum.group_by(styled ++ ruled, &elem(&1, 0), &elem(&1, 1))
    Map.new(@kinds, &{&1, MapSet.new(Map.get(found, &1, []))})
  end

  # An element with the elements inside it, down to `depth` around them, as the tests read it.
  defp element({tag, attributes, children}, path, place, depth) do
    attributes = Map.new(attributes)
    children = if depth > 0, do: children, else: []
    inner = Enum.filter(children, &match?({name, _, _} when is_binary(name), &1))
    count = length(inner)

    %{
      path: path,
      tag: String.downcase(tag),
      attributes: attributes,
      classes: MapSet.new(String.split(attributes["class"] || "")),
      place: place,
      inner:
        for(
          {child, at} <- Enum.with_index(inner, 1),
          do: element(child, [at | path], {at, count}, depth - 1)
        )
    }
  end

  # The `style` attributes, each with its element's path.
  defp styles(element, found) do
    found =
      case element.attributes do
        %{"style" => style} -> [{element.path, style} | found]
        _none -> found
      end

    Enum.reduce(element.inner, found, &styles/2)
  end

  ## The rules

  # The tokens of a CSS text without its base64: a font or a picture in the CSS says nothing
  # here and takes many times its size in memory as a token.
  defp tokens(css),
    do: ~r"base64,[\w+/=-]++" |> Regex.replace(css, "") |> Mockup.css_tokens()

  # The rules of a sheet's tokens that have one of the kinds, `{selectors, kinds}`.
  defp rules([]), do: []

  defp rules(tokens) do
    # A `}` too many ends no block: the rules after it count.
    {found, _kinds, rest} = block(tokens, nil, [], [])
    found ++ rules(rest)
  end

  defp declarations(tokens) do
    {_found, kinds, _rest} = block(tokens, {:element, []}, [], [])
    kinds
  end

  # The rest of a block, up to its `}`: the rules in it before those in `found`, the kinds
  # its declarations have and what follows. `rule` is the rule the block is of, nil outside a
  # rule: its selectors, with `:rule`, or `:nested` for one in another rule.
  defp block(tokens, rule, found, kinds) do
    case until(tokens, [], 0) do
      {text, :lbrace, rest} ->
        {found, rest} = inner(text, rest, rule, found)
        block(rest, rule, found, kinds)

      {text, :semicolon, rest} ->
        block(rest, rule, found, kinds(rule, text) ++ kinds)

      {text, _end, rest} ->
        {found, Enum.uniq(kinds(rule, text) ++ kinds), rest}
    end
  end

  # The tokens up to a `{`, a `;` or a `}` outside brackets, without the comments.
  defp until([], text, _depth), do: {Enum.reverse(text), :end, []}

  defp until([token | rest], text, 0) when token in [:lbrace, :semicolon, :rbrace],
    do: {Enum.reverse(text), token, rest}

  defp until([{:comment, _left, _after} | rest], text, depth), do: until(rest, text, depth)

  defp until([token | rest], text, depth) do
    until(rest, [token | text], depth(token, depth))
  end

  defp depth(token, depth) when token in [:lparen, :lbracket], do: depth + 1
  defp depth({:function, _name}, depth), do: depth + 1
  defp depth(token, depth) when token in [:rparen, :rbracket], do: max(depth - 1, 0)
  defp depth(_token, depth), do: depth

  # The rules of a block that starts after `text`, before those in `found`, and what follows
  # the block. The rules found go through every block, so none is copied for each one around it.
  defp inner(text, rest, rule, found) do
    case Enum.drop_while(text, &(&1 == :ws)) do
      [{:at, name} | _condition] ->
        if String.downcase(name) in @groups do
          {found, kinds, rest} = block(rest, rule, found, [])
          {with_kinds(rule, kinds, found), rest}
        else
          {_found, _kinds, rest} = block(rest, rule, [], [])
          {found, rest}
        end

      text ->
        rule = rule(text, rule)
        {found, kinds, rest} = block(rest, rule, found, [])
        {with_kinds(rule, kinds, found), rest}
    end
  end

  defp rule(text, nil), do: {:rule, selectors(text, nil)}
  defp rule(text, {:rule, around}), do: {:nested, selectors(text, Enum.take(around, @max_around))}
  defp rule(_text, _deeper), do: {:nested, []}

  defp with_kinds(_rule, [], found), do: found
  defp with_kinds(nil, _kinds, found), do: found
  defp with_kinds({_level, []}, _kinds, found), do: found
  defp with_kinds({_level, selectors}, kinds, found), do: [{selectors, kinds} | found]

  defp kinds(nil, _text), do: []

  defp kinds(_rule, text) do
    with [{:ident, name} | rest] <- Enum.reject(text, &(&1 == :ws)),
         [:colon | value] <- rest do
      words = Enum.map(value, &word/1)
      kinds_of(String.downcase(name), words)
    else
      _other -> []
    end
  end

  defp word({kind, name}) when kind in [:ident, :function], do: String.downcase(name)
  defp word(_token), do: nil

  defp kinds_of(name, words) when name in @overflow,
    do: if("auto" in words or "scroll" in words, do: [:scroll], else: [])

  defp kinds_of("position", words) do
    cond do
      "sticky" in words or "-webkit-sticky" in words -> [:sticky]
      "fixed" in words -> [:fixed]
      "absolute" in words -> [:absolute]
      true -> []
    end
  end

  defp kinds_of(name, words) when name in @moving,
    do: if("none" in words, do: [], else: [:moved])

  defp kinds_of("contain", words),
    do: if(Enum.any?(~w(paint layout strict content), &(&1 in words)), do: [:moved], else: [])

  defp kinds_of("will-change", words),
    do: if(Enum.any?(@moving, &(&1 in words)), do: [:moved], else: [])

  defp kinds_of(_name, _words), do: []

  ## The selectors

  # A rule's selectors, each a list of steps `{combinator, tests}`, the first with `:any`; one
  # with a part `tests/3` does not read is left out. `around` is the selectors of the rule
  # this one is nested in, else nil: `&` is one of its elements, and a selector without `&`
  # is of the elements inside one.
  defp selectors(text, around) do
    text
    |> split_commas()
    |> Enum.flat_map(fn text ->
      text = Enum.drop_while(text, &(&1 == :ws))
      ands = Enum.count(text, &(&1 == {:delim, "&"}))
      text = if around != nil and ands == 0, do: [{:delim, "&"}, :ws | text], else: text

      with true <- ands <= 1,
           {:ok, steps} when length(steps) <= @max_steps <- selector(text, around),
           true <- Enum.all?(steps, fn {_combinator, tests} -> bounded?(tests) end) do
        [steps]
      else
        _other -> []
      end
    end)
  end

  defp bounded?(tests) do
    Enum.count_until(tests, @max_tests + 1) <= @max_tests and
      Enum.all?(tests, fn
        {kind, name} when kind in [:tag, :class, :has] -> byte_size(name) <= @max_name
        {:is, name, value} -> max(byte_size(name), byte_size(value)) <= @max_name
        _test -> true
      end)
  end

  defp split_commas(text) do
    {parts, last, _depth} =
      Enum.reduce(text, {[], [], 0}, fn
        :comma, {parts, part, 0} -> {[Enum.reverse(part) | parts], [], 0}
        token, {parts, part, depth} -> {parts, [token | part], depth(token, depth)}
      end)

    Enum.reverse([Enum.reverse(last) | parts])
  end

  defp selector(text, around) do
    text
    |> Enum.chunk_by(&(&1 == :ws or combinator(&1) != nil))
    |> Enum.reduce_while({:ok, [], :any}, fn part, {:ok, steps, combinator} ->
      case Enum.find_value(part, &combinator/1) do
        nil when hd(part) == :ws ->
          {:cont, {:ok, steps, if(steps == [], do: :any, else: :inside)}}

        nil ->
          case tests(part, around, []) do
            {:ok, tests} -> {:cont, {:ok, [{combinator, tests} | steps], :none}}
            :error -> {:halt, :error}
          end

        found when steps != [] ->
          {:cont, {:ok, steps, found}}

        _leading ->
          {:halt, :error}
      end
    end)
    |> case do
      {:ok, [_ | _] = steps, combinator} when combinator in [:none, :inside] ->
        {:ok, Enum.reverse(steps)}

      _other ->
        :error
    end
  end

  defp combinator({:delim, ">"}), do: :child
  defp combinator({:delim, "+"}), do: :next
  defp combinator({:delim, "~"}), do: :after
  defp combinator(_token), do: nil

  # The tests of one step: a type, `*`, a class, an id, an attribute, `&`, and
  # `:first-child` and `:last-child`.
  defp tests([], _around, tests), do: {:ok, tests}

  defp tests([{:delim, "."}, {:ident, name} | rest], around, tests),
    do: tests(rest, around, [{:class, name} | tests])

  defp tests([{:hash, name} | rest], around, tests),
    do: tests(rest, around, [{:is, "id", name} | tests])

  defp tests([{:delim, "*"} | rest], around, tests), do: tests(rest, around, tests)

  defp tests([{:delim, "&"} | rest], around, tests) when is_list(around),
    do: tests(rest, around, [{:around, around} | tests])

  defp tests([{:ident, name} | rest], around, tests),
    do: tests(rest, around, [{:tag, String.downcase(name)} | tests])

  defp tests([:colon, {:ident, "first-child"} | rest], around, tests),
    do: tests(rest, around, [:first | tests])

  defp tests([:colon, {:ident, "last-child"} | rest], around, tests),
    do: tests(rest, around, [:last | tests])

  defp tests([:lbracket, {:ident, name}, :rbracket | rest], around, tests),
    do: tests(rest, around, [{:has, name} | tests])

  defp tests([:lbracket, {:ident, name}, {:delim, "="}, value, :rbracket | rest], around, tests) do
    case value do
      {:ident, value} -> tests(rest, around, [{:is, name, value} | tests])
      {:string, value, _quote, _closed?} -> tests(rest, around, [{:is, name, value} | tests])
      _other -> :error
    end
  end

  defp tests(_text, _around, _tests), do: :error

  ## The elements a rule matches

  # The selector with the elements of the ones around it in place of `{:around, selectors}`.
  # `outer` has those already matched, since many rules can be nested in one.
  defp with_outer(steps, body, outer) do
    Enum.map_reduce(steps, outer, fn {combinator, tests}, outer ->
      {tests, outer} =
        Enum.map_reduce(tests, outer, fn
          {:around, selectors}, outer ->
            {found, outer} = Enum.map_reduce(selectors, outer, &outer(&1, body, &2))
            {{:in, found}, outer}

          test, outer ->
            {test, outer}
        end)

      {{combinator, tests}, outer}
    end)
  end

  defp outer(selector, body, outer) do
    case outer do
      %{^selector => found} ->
        {found, outer}

      _new when map_size(outer) < @max_selectors ->
        found = MapSet.new(matching(selector, body))
        {found, Map.put(outer, selector, found)}

      _full ->
        {MapSet.new(), outer}
    end
  end

  # The steps that end at an element, that end at it or at one around it, and that end at it
  # or at one before it, each a bit of a number.
  @nothing %{here: 0, inside: 0, after: 0}

  # The paths of the elements that the selector `steps` matches, in one pass: for each
  # element, the steps that end at it, from those that end at its parent, at an element around
  # it and at one before it.
  defp matching(steps, body) do
    steps =
      for {{combinator, tests}, at} <- Enum.with_index(steps), do: {1 <<< at, combinator, tests}

    last = 1 <<< (length(steps) - 1)
    {_ends, found} = matching(body, @nothing, @nothing, {steps, last}, [])
    found
  end

  defp matching(element, parent, before, {steps, last} = selector, found) do
    here =
      Enum.reduce(steps, 0, fn {step, combinator, tests}, here ->
        if follows?(combinator, step >>> 1, parent, before) and
             Enum.all?(tests, &test(&1, element)),
           do: here ||| step,
           else: here
      end)

    ends = %{here: here, inside: here ||| parent.inside, after: here ||| before.after}

    found =
      if (here &&& last) != 0 and element.path != [], do: [element.path | found], else: found

    {_last, found} =
      Enum.reduce(element.inner, {@nothing, found}, fn child, {before, found} ->
        matching(child, ends, before, selector, found)
      end)

    {ends, found}
  end

  defp follows?(:any, _step, _parent, _before), do: true
  defp follows?(:child, step, parent, _before), do: (parent.here &&& step) != 0
  defp follows?(:inside, step, parent, _before), do: (parent.inside &&& step) != 0
  defp follows?(:next, step, _parent, before), do: (before.here &&& step) != 0
  defp follows?(:after, step, _parent, before), do: (before.after &&& step) != 0

  defp test({:tag, name}, element), do: element.tag == name
  defp test({:class, name}, element), do: MapSet.member?(element.classes, name)
  defp test({:has, name}, element), do: Map.has_key?(element.attributes, name)
  defp test({:is, name, value}, element), do: element.attributes[name] == value
  defp test({:in, found}, element), do: Enum.any?(found, &MapSet.member?(&1, element.path))
  defp test(:first, %{place: {at, _count}}), do: at == 1
  defp test(:last, %{place: {at, count}}), do: at == count
end
