defmodule Apiary.WorkItems.Spot do
  # Spot is the place in one version of an output that a comment is on: the members that a
  # review comment's `on` has beside `artifact`, `name` and `version`
  # (`priv/schemas/artifacts/review-comments.schema.json`, `$defs/output`). A spot is a map
  # with string keys, one of:
  #
  #   * `%{"screen" => id}`: a screen of a mockup;
  #   * `%{"screen" => id, "element" => %{"words" => words, "selector" => selector}}`: an
  #     element of that screen. The page fills `words` for an element with none, such as a
  #     picture: its accessible name, else its kind, such as Image;
  #   * `%{"quote" => sentence}`: a sentence of the output;
  #   * `%{"criterion" => id}`: an acceptance criterion, `ac-4`;
  #   * `%{"file" => name}`: a file of the output, such as one of its pictures.
  #
  # `cast/1` is the shape and the bounds, `check/2` whether the version has the place, and
  # `on/2` the `on` of the review comment. `words` and `quote` come from the page and are
  # kept as `line/1` makes them. Longer `words` are cut; a longer `quote` is refused, as
  # the comment is on all of it.
  #
  # A selector is the path of the element from the page's `body`, each step the place among
  # its parent's elements, with or without its tag: `body > main:nth-child(1) >
  # :nth-child(3)`. No other selector is taken: a person sends it, and the time of a selector
  # with descendant steps grows with a power of the page's size.
  @moduledoc false

  alias Apiary.{Artifacts, Names}
  alias Apiary.Artifacts.{Mockup, Version}
  alias Apiary.Stages.Artifacts, as: Stored
  alias Apiary.Stages.NoteCriteria

  @max_words 200
  @max_selector 1000
  @max_quote 2000

  @selector ~r/\Abody(?:\s*>\s*(?:[a-z][a-z0-9]*)?:nth-child\([1-9][0-9]{0,4}\))*\z/i

  @typedoc "A place in a version of an output."
  @type t :: %{String.t() => String.t() | %{String.t() => String.t()}}

  @typedoc "Why a spot is refused."
  @type refusal :: {:invalid, :spot} | {:invalid, %{quote: {:too_long, pos_integer}}}

  # cast/1 is `spot`, as a page sends it, checked and cleaned (the moduledoc); nil stays nil.
  @doc false
  @spec cast(term) :: {:ok, t | nil} | {:error, refusal}
  def cast(nil), do: {:ok, nil}

  def cast(%{"screen" => screen, "element" => element} = spot) when map_size(spot) == 2 do
    with true <- is_binary(screen),
         %{"words" => words, "selector" => selector} when map_size(element) == 2 <- element,
         true <- is_binary(words) and selector?(selector),
         words when words != "" <- words |> line() |> cut() do
      {:ok, %{"screen" => screen, "element" => %{"words" => words, "selector" => selector}}}
    else
      _other -> {:error, {:invalid, :spot}}
    end
  end

  def cast(%{"quote" => quote} = spot) when map_size(spot) == 1 and is_binary(quote) do
    case line(quote) do
      "" ->
        {:error, {:invalid, :spot}}

      quote ->
        if length(String.codepoints(quote)) <= @max_quote,
          do: {:ok, %{"quote" => quote}},
          else: {:error, {:invalid, %{quote: {:too_long, @max_quote}}}}
    end
  end

  def cast(%{"screen" => id} = spot) when map_size(spot) == 1 and is_binary(id), do: {:ok, spot}

  def cast(%{"criterion" => id} = spot) when map_size(spot) == 1 and is_binary(id),
    do: {:ok, spot}

  def cast(%{"file" => name} = spot) when map_size(spot) == 1 and is_binary(name), do: {:ok, spot}

  def cast(_spot), do: {:error, {:invalid, :spot}}

  # check/2 is whether `version`, with its artifact and its files, has the place `spot`: a
  # screen and its element are in the mockup, a criterion is a live one of the
  # acceptance criteria, and a file is one of the version's. A sentence is not looked up: the page shows the output's text in
  # another form than the file has it.
  @doc false
  @spec check(t | nil, Version.t() | nil) ::
          :ok | {:error, {:invalid, :spot} | :store_unavailable}
  def check(nil, _version), do: :ok
  def check(_spot, nil), do: {:error, {:invalid, :spot}}
  def check(%{"quote" => _sentence}, %Version{}), do: :ok

  def check(%{"file" => name}, %Version{files: files}),
    do: found(Enum.any?(files, &(&1.filename == name)))

  def check(%{"criterion" => id}, %Version{artifact: %{type: "acceptance-criteria"}} = version) do
    with {:ok, document} <- Stored.stored_json(version),
         do: found(Enum.any?(NoteCriteria.live(document), &(&1.id == id)))
  end

  def check(%{"screen" => id} = spot, %Version{artifact: %{type: "mockup"}} = version) do
    with {:ok, index} <- file(version, Mockup.index_name()),
         {:ok, %{screens: screens}} <- Mockup.index(index),
         %{file: name} <- Enum.find(screens, &(&1.id == id)) do
      element(spot["element"], version, name)
    else
      {:error, :store_unavailable} = refused -> refused
      _none -> {:error, {:invalid, :spot}}
    end
  end

  def check(_spot, %Version{}), do: {:error, {:invalid, :spot}}

  # on/2 is the `on` of a review comment on the place `spot` of `version`, nil for the whole
  # version, with the artifact's `name` where it is not `main`.
  @doc false
  @spec on(Version.t(), t | nil) :: map
  def on(%Version{number: number, artifact: %{type: type, name: name}}, spot) do
    on = Map.merge(%{"artifact" => type, "version" => number}, spot || %{})
    if name == "main", do: on, else: Map.put(on, "name", name)
  end

  # in_page?/2 is whether `selector`, a path as the moduledoc has it, is an element of the
  # HTML page `page`; false for a selector of another form.
  @doc false
  @spec in_page?(binary, term) :: boolean
  def in_page?(page, selector) when is_binary(page) do
    selector?(selector) and
      page |> LazyHTML.from_document() |> LazyHTML.query(selector) |> Enum.any?()
  end

  defp selector?(selector),
    do:
      is_binary(selector) and String.length(selector) <= @max_selector and
        selector =~ @selector

  defp element(nil, _version, _name), do: :ok

  defp element(%{"selector" => selector}, version, name) do
    with {:ok, page} <- file(version, name) do
      found(in_page?(page, selector))
    end
  end

  defp found(true), do: :ok
  defp found(false), do: {:error, {:invalid, :spot}}

  # The bytes of the version's file `name`: a push checked the size of each of a mockup's
  # files (`Apiary.Artifacts.Mockup.check_version/1`). `:error` for no such file.
  defp file(%Version{files: files}, name) do
    case Enum.find(files, &(&1.filename == name)) do
      nil ->
        :error

      file ->
        with {:ok, source} <- Artifacts.open_file(file),
             {:ok, bytes} <- bytes(source) do
          {:ok, bytes}
        else
          _error -> {:error, :store_unavailable}
        end
    end
  end

  defp bytes(path) when is_binary(path), do: File.read(path)
  defp bytes(stream), do: {:ok, stream |> Enum.to_list() |> IO.iodata_to_binary()}

  # line/1 is `text`, taken from a page, as `words` and `quote` are kept: on one line, each
  # run of white space one space, without the characters that `$defs/line` and `$defs/text`
  # refuse, such as a soft hyphen or a direction mark; empty where it is not UTF-8 text.
  @doc false
  @spec line(binary) :: String.t()
  def line(text) when is_binary(text) do
    if String.valid?(text) do
      text
      |> String.codepoints()
      |> Enum.reject(&(Names.refused?(&1) and String.trim(&1) != ""))
      |> Enum.join()
      |> String.split()
      |> Enum.join(" ")
    else
      ""
    end
  end

  defp cut(text),
    do: text |> String.codepoints() |> Enum.take(@max_words) |> Enum.join() |> String.trim()
end
