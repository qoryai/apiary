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
  # `read/1` takes a `<body>` and the texts of the page's `<style>` elements, and is a map
  # from each kind to the set of its elements, each by its path: the place of the element
  # among its parent's elements, from 1, and the places of the elements around it, the
  # innermost first, up to the body's child.
  #
  # The rules are read as a reader needs them, not as a browser applies them: a rule
  # inside `@media` counts, and no rule wins over another, so a kind can have an element too
  # many. A selector with another part than `tests/3` reads, such as `:has()`, is missed, and
  # so are a rule nested deeper than in one other rule and what is over the bounds below. The
  # page's elements are matched here and not with
  # `LazyHTML.query/2`, whose time grows with a power of the page's depth for a selector
  # with several descendant steps.
  @moduledoc false

  alias Apiary.Artifacts.Mockup

  @typedoc "An element's path: its place among its parent's elements first."
  @type path :: [pos_integer]
  @type kind :: :scroll | :sticky | :fixed | :absolute | :moved

  # The bounds of what is matched, more than a page needs, so that a page of nothing but
  # rules takes no long time: the selectors with one of the kinds, the steps of one, and the
  # selectors of a rule with another one nested in it.
  @max_selectors 100
  @max_steps 12
  @max_around 5

  @kinds [:scroll, :sticky, :fixed, :absolute, :moved]
  @groups ~w(media supports layer container starting-style)
  @overflow ~w(overflow overflow-x overflow-y overflow-block overflow-inline)
  @moving ~w(transform translate rotate scale perspective filter)

  @doc false
  @spec read({String.t(), list, list}, [String.t()]) :: %{kind => MapSet.t(path)}
  def read({"body", _attributes, _children} = body, sheets) do
    elements = body |> elements([]) |> Enum.reverse()

    styled =
      for %{attributes: %{"style" => style}} = element <- elements,
          kind <- style |> Mockup.css_tokens() |> declarations(),
          do: {kind, element.path}

    ruled =
      sheets
      |> Enum.flat_map(&rules(Mockup.css_tokens(&1)))
      |> Enum.take(@max_selectors)
      |> Enum.flat_map(fn {selector, kinds} ->
        for path <- matching(selector, elements), kind <- kinds, do: {kind, path}
      end)

    found = Enum.group_by(styled ++ ruled, &elem(&1, 0), &elem(&1, 1))
    Map.new(@kinds, &{&1, MapSet.new(Map.get(found, &1, []))})
  end

  # Every element, the body first, each before the elements inside it; in reverse.
  defp elements({tag, attributes, children}, path, place \\ {1, 1}, acc \\ []) do
    attributes = Map.new(attributes)

    element = %{
      path: path,
      tag: tag,
      attributes: attributes,
      classes: String.split(attributes["class"] || ""),
      place: place
    }

    inner = Enum.filter(children, &match?({name, _, _} when is_binary(name), &1))
    count = length(inner)

    inner
    |> Enum.with_index(1)
    |> Enum.reduce([element | acc], fn {child, at}, acc ->
      elements(child, [at | path], {at, count}, acc)
    end)
  end

  ## The rules

  # The selectors of a sheet's tokens whose rule has one of the kinds, `{selector, kinds}`.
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

  # The rest of a block, up to its `}`: the rules in it, the kinds its declarations have and
  # what follows. `rule` is the rule the block is of, nil outside a rule: its selectors, with
  # `:rule`, or `:nested` for one in another rule.
  defp block(tokens, rule, found, kinds) do
    case until(tokens, [], 0) do
      {text, :lbrace, rest} ->
        {inner, rest} = inner(text, rest, rule)
        block(rest, rule, inner ++ found, kinds)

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

  # The rules of a block that starts after `text`, and what follows the block.
  defp inner(text, rest, rule) do
    case Enum.drop_while(text, &(&1 == :ws)) do
      [{:at, name} | _condition] ->
        {inner, kinds, rest} = block(rest, rule, [], [])
        group? = String.downcase(name) in @groups
        {if(group?, do: with_kinds(rule, kinds) ++ inner, else: []), rest}

      text ->
        rule = rule(text, rule)
        {inner, kinds, rest} = block(rest, rule, [], [])
        {with_kinds(rule, kinds) ++ inner, rest}
    end
  end

  defp rule(text, nil), do: {:rule, selectors(text, nil)}
  defp rule(text, {:rule, around}), do: {:nested, selectors(text, Enum.take(around, @max_around))}
  defp rule(_text, _deeper), do: {:nested, []}

  defp with_kinds(_rule, []), do: []
  defp with_kinds(nil, _kinds), do: []
  defp with_kinds({_level, selectors}, kinds), do: Enum.map(selectors, &{&1, kinds})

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
           {:ok, steps} when length(steps) <= @max_steps <- selector(text, around) do
        [steps]
      else
        _other -> []
      end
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

  # The paths of the elements that the selector `steps` matches, in one pass: for each element, the steps that end at it, from those that end at its parent,
  # at an element around it and at one before it.
  defp matching(steps, elements) do
    steps =
      steps
      |> Enum.map(fn {combinator, tests} -> {combinator, around(tests, elements)} end)
      |> Enum.with_index()

    last = length(steps) - 1

    {_ends, found} =
      Enum.reduce(elements, {%{}, []}, fn element, {ends, found} ->
        near = near(element.path, ends)

        here =
          for {{combinator, tests}, at} <- steps,
              combinator == :any or (at - 1) in Map.fetch!(near, combinator),
              Enum.all?(tests, &test(&1, element)),
              do: at

        state = %{
          here: here,
          inside: Enum.uniq(here ++ near.inside),
          before: Enum.uniq(here ++ near.after)
        }

        found = if last in here and element.path != [], do: [element.path | found], else: found
        {Map.put(ends, element.path, state), found}
      end)

    found
  end

  @nothing %{here: [], inside: [], before: []}

  # The steps that end at the element's parent, at one around it, at the element before it,
  # and at one before it.
  defp near([], _ends), do: %{child: [], inside: [], next: [], after: []}

  defp near([at | parent], ends) do
    parent_ends = Map.fetch!(ends, parent)
    before = Map.get(ends, [at - 1 | parent], @nothing)

    %{
      child: parent_ends.here,
      inside: parent_ends.inside,
      next: before.here,
      after: before.before
    }
  end

  defp around(tests, elements) do
    Enum.map(tests, fn
      {:around, selectors} -> {:in, MapSet.new(Enum.flat_map(selectors, &matching(&1, elements)))}
      test -> test
    end)
  end

  defp test({:tag, name}, element), do: String.downcase(element.tag) == name
  defp test({:class, name}, element), do: name in element.classes
  defp test({:has, name}, element), do: Map.has_key?(element.attributes, name)
  defp test({:is, name, value}, element), do: element.attributes[name] == value
  defp test({:in, paths}, element), do: MapSet.member?(paths, element.path)
  defp test(:first, %{place: {at, _count}}), do: at == 1
  defp test(:last, %{place: {at, count}}), do: at == count
end
