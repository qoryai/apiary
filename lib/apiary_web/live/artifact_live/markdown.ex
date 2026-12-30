defmodule ApiaryWeb.ArtifactLive.Markdown do
  # The Markdown of a document artifact (`Apiary.Artifacts.Type`, base view `document`),
  # as its view shows it (`ApiaryWeb.ArtifactComponents.view/1`). An artifact is untrusted
  # data: a run or a person wrote it, so nothing of it reaches the page as markup.
  #
  # `render/2` takes the file's text and the version's images, and returns
  # `{:html, safe}`, `{:as_written, text}` or `:too_large`:
  #
  #   * The text is parsed as GitHub Flavored Markdown: tables, strikethrough, autolinks
  #     and task lists. Raw HTML is never rendered (`unsafe: false`), and its blocks and
  #     inline tags are dropped from the parsed document, so `<script>` is no element and
  #     no text. A short text (`render/4` with `:text`, and `inline/1`) keeps them as text,
  #     escaped, as `<name>` in a sentence is a word of it.
  #   * In a short text, the stars and underscores of a glob, a path, a name or a product,
  #     such as `lib/**/*.ex`, `src/__tests__/a.ts`, `__init__` and `2*3*4`, stay as
  #     written (`unmarked/2`), where Markdown would read them as marks.
  #   * The words of the document, its text, code and an image's alt text, are shown as
  #     an external system's text of several lines is (`Apiary.ExternalText.lines/1`).
  #   * A link keeps its address only where it is an absolute `http` or `https` URL with a
  #     host and no user name or password, a `mailto:` address, or a page of this Qory
  #     Apiary (`site_path/1`); any other link is its text, unlinked. A link's title is
  #     dropped. A link to another site opens in a new tab with
  #     `rel="nofollow noopener noreferrer"` and an icon that says so. A link to a page of
  #     this Qory Apiary is a plain link to its path, with no icon, in the same tab.
  #   * An image of the version is shown: `render/2` takes `images`, a map (or a list of
  #     pairs) from a filename of a proposal version's images to its download address, or
  #     nil for a text of no such version. An image whose URL,
  #     one leading `./` stripped, equals one of those filenames byte for byte, with no
  #     `/`, is `<img src="<address>" alt="<alt>">`, both escaped; its alt is the
  #     filename where it has none (`Apiary.ExternalText.present_lines/1`). The renderer
  #     writes a placeholder of a random token per render in its place and swaps it for
  #     the `<img>` after sanitising, so no markup of the document reaches the page.
  #   * A target's id (`tg_…`) in a text or in inline code is the target's name, as
  #     `ApiaryWeb.RunComponents.target_name/1` writes it, where `render/3` takes the
  #     target in `targets` (`targets/2`); any other such id stays as written. As for an
  #     image, a placeholder stands in its place until after sanitising.
  #   * Any other image is never loaded. It is a link to its URL, where the URL may be a
  #     link, whose words are "Image: <alt>", or "Image" with no alt text. Where `images`
  #     is not nil, even empty, a filename of none of them (no `/` and no `:`) is the
  #     words "Image not in this version: <alt>", the filename where it has no alt text.
  #   * Headings move down two levels, so the document's `#` is an `h3` under the page's
  #     `h1` and `h2`.
  #   * A code block whose language is `mermaid` becomes
  #     `<pre class="q-mermaid-source"><code>…</code></pre>`, its text escaped; the
  #     Mermaid hook draws it in the browser (`assets/js/hooks/mermaid.js`).
  #   * A code block whose language is `diff` is the diff box of the harness update page
  #     (`q-diffbox`, in `diff_box/1`): a bar with the path of the block's `+++` header
  #     (the `---` header for a file with none, `a/` and `b/` stripped) and the number of
  #     changed lines, then the lines, without the header lines. In each run of `+` and
  #     `-` lines, the larger of the two counts is the number of changed lines. A block
  #     with the headers of more than one file is one box, with an empty path. What is a
  #     header is set at `diff_rows/2`. The renderer writes a placeholder text in the
  #     block's place, with the same random token per render as an image's, and the box
  #     replaces it after sanitising. Every line is escaped.
  #
  # The HTML is sanitised last, on the server, by an allowlist of tags, attributes and
  # classes, with `http`, `https` and `mailto` the only URL schemes and no relative URL.
  # The path of a page of this Qory Apiary goes through it as an `https` address of a host
  # the renderer makes up per render (`@site`), and takes its path back after sanitising.
  #
  # The work is bounded by the input and by a budget. A text over `max_bytes/0` bytes is
  # `:too_large`, and is not read at all (`ApiaryWeb.ArtifactLive.Load.content/4`). Every
  # other step runs in another process within `budget/0` (`Apiary.Kinds.Budget`): a heap
  # of at most 64 MiB, 100,000,000 reductions and 10 s. There, a text with more table
  # cells than `max_cells/0`, nested deeper than `max_depth/0`, or not valid UTF-8 is
  # converted as written (`Apiary.ExternalText.lines/1`) to `{:as_written, text}`, which
  # a page interpolates, so HEEx escapes it; any other text is parsed, walked and written
  # as HTML. A render that passes the budget, in either step, is `:too_large`. The rows of a
  # diff block can make the output up to about 16 times the input's size. Measured on
  # OTP 29: 384 KiB of prose with links, emphasis and code fits; 512 KiB of it needs more
  # heap, and so do 262,144 headings of one letter (about 600 MiB), 524,288 nested quote
  # marks, and the conversion as written of 1 MiB of control characters (over 500 MiB); at
  # 256 KiB, the headings and the control characters still pass it.
  #
  # `inline/1` is a text for a place of one line, as rich text; it has no block, no link
  # and no image.
  #
  # Left out of the documentation at `/docs` (`@moduledoc false`), as the work items are.
  @moduledoc false

  use Gettext, backend: ApiaryWeb.Gettext

  import Phoenix.Component, only: [sigil_H: 2]

  alias Apiary.Accounts.Scope
  alias ApiaryWeb.Format

  # 256 KiB: MDEx allocates outside the heap that the budget checks, so one budgeted render
  # of 1 MiB still raised the VM's peak by 149 to 183 MiB.
  @max_bytes 262_144
  @max_cells 50_000
  @max_depth 128

  # What one render may take (`Apiary.Kinds.Budget`): 64 MiB of heap, in 8-byte words.
  @budget [heap_words: 8_388_608, reductions: 100_000_000, ms: 10_000]

  @parse_options [
    # `inline_code_attributes` would drop a `{…}` that touches inline code.
    extension: [
      table: true,
      strikethrough: true,
      autolink: true,
      tasklist: true,
      inline_code_attributes: false
    ],
    render: [unsafe: false],
    syntax_highlight: nil
  ]

  # What the renderer writes, with `unsafe` off, for a task box and a Mermaid block: no
  # text of the document can write a `<` there, so these are the renderer's alone.
  @box_done ~s(<input type="checkbox" checked="" disabled="" /> )
  @box_open ~s(<input type="checkbox" disabled="" /> )
  @mermaid_open ~s(<pre><code class="language-mermaid">)
  # The host that stands for this Qory Apiary while the HTML is sanitised: with the
  # render's token, so no text of a document can write one.
  @site "https://qint"
  @site_host_end ".invalid"
  @diff_context_header ~w(diff index new deleted similarity rename old copy Binary)
  # A target's id (`Apiary.PublicId`), not inside a longer word.
  @target_id ~r/(?<![0-9A-Za-z_])tg_[0-9a-hjkmnp-tv-z]{16}(?![0-9A-Za-z_])/

  @sanitize [
    tags: ~w(a blockquote br code del em h3 h4 h5 h6 hr li ol p pre span strong table
             tbody td th thead tr ul),
    clean_content_tags: ~w(script style),
    tag_attributes: %{
      "a" => ~w(href),
      "ol" => ~w(start),
      "td" => ~w(align),
      "th" => ~w(align)
    },
    tag_attribute_values: %{"span" => %{"aria-hidden" => ["true"]}},
    set_tag_attribute_values: %{
      "a" => %{"target" => "_blank"},
      "th" => %{"scope" => "col"}
    },
    allowed_classes: %{
      "pre" => ~w(q-mermaid-source),
      "span" => ~w(sr-only q-task-mark q-ticket-ext hero-arrow-top-right-on-square-micro)
    },
    generic_attributes: [],
    generic_attribute_prefixes: [],
    url_schemes: ~w(http https mailto),
    url_relative: :deny,
    link_rel: "nofollow noopener noreferrer",
    strip_comments: true
  ]

  # max_bytes/0 is the largest text, in bytes, that `render/1` formats.
  @doc false
  @spec max_bytes() :: pos_integer
  def max_bytes, do: @max_bytes

  # max_cells/0 is the most table cells a text that `render/1` formats may ask for.
  @doc false
  @spec max_cells() :: pos_integer
  def max_cells, do: @max_cells

  # max_depth/0 is how deep the blocks and inlines of a text that `render/1` formats may
  # nest.
  @doc false
  @spec max_depth() :: pos_integer
  def max_depth, do: @max_depth

  # render/4 is the document `text` as the view shows it, with `images`, a map or a list
  # of pairs from a filename of a proposal version's images to its download address, or
  # nil for a text of no such version, and `targets`, the targets whose ids it names
  # (`targets/2`): `{:html, safe}`; `{:as_written, text}` for a text it does not format;
  # or `:too_large` for a text over `max_bytes/0` bytes or one whose render passes the
  # budget. `raw` is what raw HTML becomes: `:drop`, nothing, for a document, or `:text`,
  # its text, for a short text. `render/1` is `render(text, nil, %{}, :drop)`.
  @doc false
  @spec render(binary, Enumerable.t() | nil, map, :drop | :text) ::
          {:html, Phoenix.HTML.safe()} | {:as_written, String.t()} | :too_large
  def render(text, images \\ nil, targets \\ %{}, raw \\ :drop)

  def render(text, _images, _targets, _raw) when is_binary(text) and byte_size(text) > @max_bytes,
    do: :too_large

  def render(text, images, targets, raw) when is_binary(text) do
    images = if images == nil, do: nil, else: Map.new(images)

    case budgeted(fn -> formatted(text, images, targets, raw) end) do
      {:ok, {:html, html}} -> {:html, Phoenix.HTML.raw(html)}
      {:ok, {:as_written, written}} -> {:as_written, written}
      {:error, _passed} -> :too_large
    end
  end

  # inline/1 is `text` for a place of one line, such as a label, a link or a table's cell,
  # as rich text (`ApiaryWeb.RichText`), whose `plain_text/1` is its words without marks,
  # for a tooltip or an `aria-label`. Bold, emphasis, code and strikethrough stay; a link is
  # its words, an image its alt text, raw HTML its text; blocks and line breaks are one
  # line, a numbered list's numbers kept. A text it does not format, or with nothing to
  # show, is as written; nil for nil.
  @doc false
  @spec inline(String.t() | nil) :: term
  def inline(nil), do: nil
  def inline(text) when is_binary(text) and byte_size(text) > @max_bytes, do: text

  def inline(text) when is_binary(text) do
    case budgeted(fn -> one_line(text) end) do
      {:ok, line} -> line
      {:error, _passed} -> text
    end
  end

  defp one_line(text) do
    line = if formattable?(text), do: text |> parse(:text) |> Map.fetch!(:nodes) |> spaced(1)

    if String.trim(ApiaryWeb.RichText.plain_text(line)) == "",
      do: Apiary.ExternalText.lines(text),
      else: line
  catch
    :too_deep -> Apiary.ExternalText.lines(text)
  end

  # Blocks side by side, on one line.
  defp spaced(nodes, depth), do: nodes |> pieces(depth) |> Enum.intersperse(" ")

  defp pieces(_nodes, depth) when depth > @max_depth, do: throw(:too_deep)
  defp pieces(nodes, depth), do: nodes |> unmarked() |> Enum.map(&piece(&1, depth + 1))

  defp piece(%MDEx.Strong{nodes: nodes}, depth), do: {:b, pieces(nodes, depth)}
  defp piece(%MDEx.Emph{nodes: nodes}, depth), do: {:i, pieces(nodes, depth)}
  defp piece(%MDEx.Strikethrough{nodes: nodes}, depth), do: {:s, pieces(nodes, depth)}

  defp piece(%type{literal: literal}, _depth) when type in [MDEx.Code, MDEx.CodeBlock],
    do: {:code, literal |> String.trim() |> unbroken(), "q-md-code"}

  defp piece(%type{}, _depth) when type in [MDEx.SoftBreak, MDEx.LineBreak], do: " "

  defp piece(%MDEx.List{list_type: :ordered, nodes: nodes, start: start}, depth) do
    nodes
    |> pieces(depth)
    |> Enum.with_index(start)
    |> Enum.map(fn {item, number} -> ["#{number}. ", item] end)
    |> Enum.intersperse(" ")
  end

  defp piece(%type{nodes: nodes}, depth)
       when type in [
              MDEx.List,
              MDEx.ListItem,
              MDEx.TaskItem,
              MDEx.BlockQuote,
              MDEx.Table,
              MDEx.TableRow
            ],
       do: spaced(nodes, depth)

  defp piece(%{literal: literal}, _depth) when is_binary(literal), do: unbroken(literal)
  defp piece(%{nodes: nodes}, depth) when is_list(nodes), do: pieces(nodes, depth)
  defp piece(_node, _depth), do: nil

  defp unbroken(text),
    do: text |> Apiary.ExternalText.lines() |> String.replace(~r/[\t\r\n]+/, " ")

  # `nodes` of a short text, each pair of marks that is part of a glob, a path, a name or a
  # product as text (`as_text?/4`), and any other `__` pair bold; `before` is the node
  # before them.
  defp unmarked(nodes, before \\ nil)

  defp unmarked([%type{nodes: inner} = node | rest], before)
       when type in [MDEx.Strong, MDEx.Emph, MDEx.Underline] do
    cond do
      as_text?(node, before, rest) ->
        mark = %MDEx.Text{
          literal: %{MDEx.Strong => "**", MDEx.Emph => "*", MDEx.Underline => "__"}[type]
        }

        [mark | unmarked(inner)] ++ [mark | unmarked(rest, mark)]

      type == MDEx.Underline ->
        [%MDEx.Strong{nodes: inner, sourcepos: node.sourcepos} | unmarked(rest, node)]

      true ->
        [node | unmarked(rest, node)]
    end
  end

  defp unmarked([node | rest], _before), do: [node | unmarked(rest, node)]
  defp unmarked([], _before), do: []

  # A `__` pair is text where it touches a `/`, or a `.` with a word character after it, as
  # in `__tests__/a.ts` and `__init__.py`, and around one word, as in `__init__`.
  defp as_text?(%MDEx.Underline{nodes: inner}, before, rest) do
    literal(before) =~ ~r/\/\z/ or literal(List.first(rest)) =~ ~r/\A(?:\/|\.\w)/ or
      (Enum.all?(inner, &is_struct(&1, MDEx.Text)) and
         plain_text(inner) =~ ~r/\A[\p{L}\p{N}_]+\z/u)
  end

  # Markdown reads the stars of `**/*.ex and lib/**/*.ex` and of `lib/*.ex, test/*.ex` as a
  # pair of marks. A pair is a glob's where the text goes on as a path after it, and the
  # marked words start or end as part of a path; and a product's, as `2*3*4`, where word
  # characters touch it on both sides.
  defp as_text?(%{nodes: inner}, before, rest) do
    marked = plain_text(inner)
    next = plain_text(Enum.take(rest, 1))

    marked =~ ~r/\A[,;)]/ or
      (next =~ ~r/\A(?:[\/_]|\.[\w{*])/ and marked =~ ~r/\A[\/._{]|\/\z/) or
      (literal(before) =~ ~r/\w\z/ and literal(List.first(rest)) =~ ~r/\A\w/)
  end

  defp literal(%MDEx.Text{literal: literal}), do: literal
  defp literal(_node), do: ""

  # The words the HTML adds, such as "Not done", are in the reader's language and domain:
  # the process takes the caller's Gettext locale, as `ApiaryWeb.Async` does.
  defp budgeted(render) do
    locale = Gettext.get_locale()

    Apiary.Kinds.Budget.run(
      fn ->
        Gettext.put_locale(locale)
        render.()
      end,
      @budget
    )
  end

  # targets/2 is the targets of the scope's workspace whose ids (`tg_…`) `texts` name, a
  # text or a list of the texts of one page, as `render/3` takes them: a map from a
  # target's id to its `system`, its `path` and the workspace's paths on more than one
  # system (`shared`), in two reads for them all. A text that `render/3` does not format
  # for its size, and anything but a text, names none; `%{}` where none names one.
  @doc false
  @spec targets(Scope.t(), term) :: %{String.t() => map}
  def targets(%Scope{} = scope, texts) do
    ids =
      for text <- List.wrap(texts),
          is_binary(text) and byte_size(text) <= @max_bytes,
          id <- @target_id |> Regex.scan(text) |> List.flatten(),
          uniq: true,
          do: id

    case ids do
      [] ->
        %{}

      ids ->
        found = Apiary.Targets.get_by_public_ids(scope, ids)
        shared = Apiary.Runs.shared_paths(scope, Enum.map(found, & &1.path))
        Map.new(found, &{&1.public_id, %{system: &1.system, path: &1.path, shared: shared}})
    end
  end

  # The text as HTML, or as written where it is not formatted; run within the budget.
  defp formatted(text, images, targets, raw) do
    with true <- formattable?(text),
         {:ok, html} <- markdown(text, images, targets, raw) do
      {:html, html}
    else
      _not -> {:as_written, Apiary.ExternalText.lines(text)}
    end
  end

  # budget/0 is what one render may take (`Apiary.Kinds.Budget`).
  @doc false
  @spec budget() :: Apiary.Kinds.Budget.budget()
  def budget, do: @budget

  # formattable?/1 is whether `render/2` formats `text` as Markdown: valid UTF-8 whose
  # tables could have at most `max_cells/0` cells. Call it before `MDEx.parse_document!/2`:
  # the parser builds every cell in native memory, outside the budget.
  @doc false
  @spec formattable?(binary) :: boolean
  def formattable?(text), do: String.valid?(text) and table_cells(text) <= @max_cells

  # The most cells a table of the text could have: a row is a line, and has as many
  # cells as the line with the most `|` has, plus one. With no `|`, there is no table.
  # One pass over the bytes that builds no list: the text runs in the page's process,
  # outside the budget, and a list of its lines would take more memory than the text.
  defp table_cells(text) do
    case scan(text, 0, 0, 1) do
      {0, _lines} -> 0
      {pipes, lines} -> (pipes + 1) * lines
    end
  end

  # The most `|` on one line, and the lines, by `\r\n`, `\r` or `\n`.
  defp scan(<<"\r\n", rest::binary>>, here, most, lines),
    do: scan(rest, 0, max(here, most), lines + 1)

  defp scan(<<byte, rest::binary>>, here, most, lines) when byte in [?\r, ?\n],
    do: scan(rest, 0, max(here, most), lines + 1)

  defp scan(<<?|, rest::binary>>, here, most, lines), do: scan(rest, here + 1, most, lines)
  defp scan(<<_byte, rest::binary>>, here, most, lines), do: scan(rest, here, most, lines)
  defp scan(<<>>, here, most, lines), do: {max(here, most), lines}

  # In a short text, `__` makes an `MDEx.Underline`, which tells it from `**`
  # (`unmarked/2`).
  defp parse(text, raw) do
    options = put_in(@parse_options, [:extension, :underline], raw == :text)
    MDEx.parse_document!(text, options)
  end

  defp markdown(text, images, targets, raw) do
    document = parse(text, raw)
    # The placeholders' token: random per render, so no document can write one.
    token = 16 |> :crypto.strong_rand_bytes() |> Base.encode16(case: :lower)
    context = %{in_link: false, images: images, targets: targets, token: token, raw: raw}

    case walk_document(document.nodes, context) do
      {:ok, nodes} ->
        {:ok,
         document
         |> Map.put(:nodes, nodes)
         |> html(token)
         |> images(context)
         |> target_names(context)
         |> diffs(context)}

      :too_deep ->
        :too_deep
    end
  end

  defp walk_document(nodes, context) do
    {:ok, walk(nodes, context, 1)}
  catch
    :too_deep -> :too_deep
  end

  # An image of the version is the text `QIMG<token><filename>X<alt>Z`, filename and alt
  # in lowercase hexadecimal, which the renderer and the sanitiser leave as it is.
  defp placeholder(token, filename, alt),
    do:
      "QIMG" <>
        token <>
        Base.encode16(filename, case: :lower) <> "X" <> Base.encode16(alt, case: :lower) <> "Z"

  # Each placeholder, after sanitising, as its `<img>`: the address of a filename of
  # `images` and the alt, both escaped.
  defp images(html, %{images: images, token: token})
       when is_map(images) and map_size(images) > 0 do
    Regex.replace(~r/QIMG#{token}([0-9a-f]*)X([0-9a-f]*)Z/, html, fn whole, name, alt ->
      with {:ok, filename} <- Base.decode16(name, case: :lower),
           {:ok, path} when is_binary(path) <- Map.fetch(images, filename),
           {:ok, alt} <- Base.decode16(alt, case: :lower) do
        ~s(<img src="#{escape(path)}" alt="#{escape(alt)}">)
      else
        _not -> whole
      end
    end)
  end

  defp images(html, _context), do: html

  # In `text`, each id of a target of `targets` is the text `QTGT<token><id>Z`, the id in
  # lowercase hexadecimal, which the renderer and the sanitiser leave as it is.
  defp target_ids(text, %{targets: targets, token: token}) when map_size(targets) > 0 do
    Regex.replace(@target_id, text, fn id ->
      if Map.has_key?(targets, id),
        do: "QTGT" <> token <> Base.encode16(id, case: :lower) <> "Z",
        else: id
    end)
  end

  defp target_ids(text, _context), do: text

  # Each target placeholder, after sanitising, as the target's name (`target_name/1`).
  defp target_names(html, %{targets: targets, token: token}) when map_size(targets) > 0 do
    Regex.replace(~r/QTGT#{token}([0-9a-f]*)Z/, html, fn whole, hex ->
      with {:ok, id} <- Base.decode16(hex, case: :lower),
           %{} = target <- targets[id] do
        target_name(target)
      else
        _not -> whole
      end
    end)
  end

  defp target_names(html, _context), do: html

  defp target_name(target) do
    assigns = %{target: target}

    ~H"""
    <ApiaryWeb.RunComponents.target_name
      path={@target.path}
      system={@target.system}
      shared={@target.shared}
    />
    """
    |> Phoenix.HTML.Safe.to_iodata()
    |> IO.iodata_to_binary()
    |> String.trim()
  end

  # A diff block is the text `QDIFF<token><text>Z` in a paragraph, the text in lowercase
  # hexadecimal, which the renderer and the sanitiser leave as it is.
  defp diff_placeholder(token, text),
    do: "QDIFF" <> token <> Base.encode16(text, case: :lower) <> "Z"

  # Each placeholder, after sanitising, as its diff box.
  defp diffs(html, %{token: token}) do
    Regex.replace(~r{(?:<p>)?QDIFF#{token}([0-9a-f]*)Z(?:</p>)?}, html, fn whole, hex ->
      case Base.decode16(hex, case: :lower) do
        {:ok, text} -> diff_box(text)
        :error -> whole
      end
    end)
  end

  # diff_box/1 is `text`, a unified diff, as the box of the harness update page, in the
  # markup of its panel: the path and the number of changed lines in the bar, then a row
  # per line. A line of `+` or `-` is an added or a removed line, a hunk header (`@@`) and
  # a header line (`diff_rows/2`) are no row, and another line is context, with its one
  # leading space left out. A block is one box: the count is over all its files, and the
  # path is empty when the block has the headers of more than one file.
  defp diff_box(text) do
    state = diff_rows(String.split(text, ~r/\r\n|\r|\n/), diff_state())
    path = if state.files > 1, do: nil, else: diff_path(state.new) || diff_path(state.old)
    rows = state.rows |> Enum.reverse() |> drop_last_empty()
    changed = changed_lines(rows)

    count =
      ngettext("%{number} line changed", "%{number} lines changed", changed,
        number: Format.number(changed)
      )

    lines = rows |> Enum.reject(&match?({:hunk, _line}, &1)) |> Enum.map_join(&diff_row/1)

    ~s(<div class="q-diffbox q-diffbox-flat"><div class="q-dpanel">) <>
      ~s(<div><span>#{escape(path || "")}</span><span>#{escape(count)}</span></div>) <>
      ~s(<div class="q-dlines" tabindex="0">#{lines}</div></div></div>)
  end

  # The changed lines: in each run of added and removed lines, which a context line or a
  # hunk header ends, the larger of the two counts, so a replaced line is one line changed.
  defp changed_lines(rows) do
    rows
    |> Enum.chunk_by(&(elem(&1, 0) in [:ctx, :hunk]))
    |> Enum.reject(&match?([{kind, _line} | _] when kind in [:ctx, :hunk], &1))
    |> Enum.sum_by(fn run ->
      added = Enum.count(run, &match?({:add, _line}, &1))
      max(added, length(run) - added)
    end)
  end

  defp diff_row({:add, line}), do: ~s(<div class="q-add"><i>+</i>#{escape(line)}</div>)
  defp diff_row({:del, line}), do: ~s(<div class="q-del"><i>-</i>#{escape(line)}</div>)
  defp diff_row({:ctx, line}), do: ~s(<div class="q-ctx"><i></i>#{escape(line)}</div>)

  # The state of the walk over the lines: the `---` and `+++` texts of the first file
  # header, the number of files, the rows so far (last first, a `{:hunk, nil}` for each
  # hunk header) and `head`, whether the line before was a `diff `, `index ` or like header.
  defp diff_state, do: %{old: nil, new: nil, files: 0, rows: [], head: false}

  # What is a header line, and so no row, in one rule:
  #
  #   * A `diff ` or `index ` line is a header anywhere.
  #   * A `---` line directly followed by a `+++` line is a file header, and a lone `+++`
  #     line is one, only before the first row. A pair is also a header right after a
  #     header line (`diff `, `index ` or one of `@diff_context_header`). Anywhere else
  #     `--- drop` and `+++ add` are a removed and an added line.
  #   * A line of `@diff_context_header` (`new file mode`, `rename from`, ...) is a header
  #     before the first row or right after a header line.
  #   * A `@@` line is a hunk header anywhere. It ends a run of changed lines, so `-a`,
  #     `@@`, `+b` is two changed lines, and a row after it is never a file header.
  #   * Of the lines that start with `\`, only `\ No newline at end of file` is dropped.
  #
  # `files` is the number of `diff ` lines, and of file headers that are right after none
  # of the header lines. The empty line that a text ends with is no row.
  defp diff_rows([], state), do: state

  defp diff_rows(["diff " <> _rest | lines], state),
    do: diff_rows(lines, %{state | files: state.files + 1, head: true})

  defp diff_rows(["index " <> _rest | lines], state), do: diff_rows(lines, %{state | head: true})

  defp diff_rows(["--- " <> old, "+++ " <> new | lines], state)
       when state.rows == [] or state.head,
       do: diff_rows(lines, file_header(state, old, new))

  defp diff_rows(["+++ " <> new | lines], %{rows: []} = state),
    do: diff_rows(lines, file_header(state, nil, new))

  defp diff_rows(["@@" <> _hunk | lines], state),
    do: diff_rows(lines, %{state | rows: [{:hunk, nil} | state.rows], head: false})

  defp diff_rows(["\\ No newline at end of file" | lines], state), do: diff_rows(lines, state)

  defp diff_rows(["+" <> line | lines], state), do: diff_rows(lines, row(state, {:add, line}))
  defp diff_rows(["-" <> line | lines], state), do: diff_rows(lines, row(state, {:del, line}))
  defp diff_rows([" " <> line | lines], state), do: diff_rows(lines, row(state, {:ctx, line}))

  defp diff_rows([line | lines], state) do
    if diff_header?(line) and (state.rows == [] or state.head),
      do: diff_rows(lines, %{state | head: true}),
      else: diff_rows(lines, row(state, {:ctx, line}))
  end

  defp row(state, row), do: %{state | rows: [row | state.rows], head: false}

  defp file_header(state, old, new) do
    files = if state.head, do: state.files, else: state.files + 1
    %{state | old: state.old || old, new: state.new || new, files: files, head: false}
  end

  defp diff_header?(line) do
    case String.split(line, " ", parts: 2) do
      [word, _rest] -> word in @diff_context_header
      _one -> false
    end
  end

  defp drop_last_empty([]), do: []

  defp drop_last_empty(rows) do
    case List.last(rows) do
      {:ctx, ""} -> Enum.drop(rows, -1)
      _row -> rows
    end
  end

  # The path of a `---` or `+++` header: with no timestamp after a tab, no double quotes
  # around it (git writes them for a name with a space), no `a/` or `b/`, and nil for
  # none or `/dev/null`.
  defp diff_path(nil), do: nil

  defp diff_path(header) do
    path = header |> String.split("\t", parts: 2) |> hd() |> String.trim() |> unquote_path()

    case path do
      "" -> nil
      "/dev/null" -> nil
      "a/" <> rest when rest != "" -> rest
      "b/" <> rest when rest != "" -> rest
      other -> other
    end
  end

  defp unquote_path(~s(") <> rest = path) do
    if String.ends_with?(rest, ~s(")), do: String.slice(rest, 0..-2//1), else: path
  end

  defp unquote_path(path), do: path

  defp html(document, token) do
    site = @site <> token <> @site_host_end

    document
    |> MDEx.to_html!()
    |> String.replace(@box_done, box("☑", gettext("Done")))
    |> String.replace(@box_open, box("☐", gettext("Not done")))
    |> String.replace(@mermaid_open, ~s(<pre class="q-mermaid-source"><code>))
    |> link_ends(site)
    |> MDEx.safe_html(sanitize: sanitize(), escape: [content: false, curly_braces_in_code: false])
    |> site_links(site)
  end

  # Each link of another site ends with the icon and the words for a screen reader. A link
  # of this Qory Apiary, whose address starts with `site`, ends as it is. Links never
  # nest, and the text between the tags is escaped, so the first `</a>` ends the link.
  defp link_ends(html, site) do
    Regex.replace(~r{<a href="([^"]*)"[^>]*>.*?</a>}s, html, fn whole, href ->
      if String.starts_with?(href, site),
        do: whole,
        else: String.replace_suffix(whole, "</a>", link_end())
    end)
  end

  # Each link of this Qory Apiary, sanitised, with its path as the address and nothing
  # else: no `target` and no `rel`, so it opens in the same tab.
  defp site_links(html, site) do
    Regex.replace(~r{<a href="#{Regex.escape(site)}(/[^"]*)"[^>]*>}, html, ~s(<a href="\\1">))
  end

  defp sanitize do
    table = %{"aria-label" => gettext("Table in the document")}
    update_in(@sanitize[:set_tag_attribute_values], &Map.put(&1, "table", table))
  end

  defp box(mark, words) do
    ~s(<span class="q-task-mark" aria-hidden="true">#{mark}</span>) <>
      ~s(<span class="sr-only">#{escape(words)}</span> )
  end

  defp link_end do
    icon = "q-ticket-ext hero-arrow-top-right-on-square-micro"
    words = escape(gettext("(opens in a new tab)"))

    ~s(<span class="#{icon}" aria-hidden="true"></span>) <>
      ~s(<span class="sr-only"> #{words}</span></a>)
  end

  defp escape(text), do: text |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()

  # Each node, and those under it, as the view shows them: a list, as a link may become
  # its words and raw HTML nothing. `context` has the version's `images`, the `targets`,
  # the placeholders' `token`, what `raw` HTML becomes, and `in_link`: under a link, an
  # image that is not of the version is its words, so no link is ever inside another. Past `@max_depth`, it
  # throws `:too_deep`.
  defp walk(_nodes, _context, depth) when depth > @max_depth, do: throw(:too_deep)

  defp walk(nodes, context, depth) do
    nodes = if context.raw == :text, do: unmarked(nodes), else: nodes
    Enum.flat_map(nodes, &shown(&1, context, depth))
  end

  defp shown(%MDEx.HtmlBlock{} = block, %{raw: :text} = context, depth) do
    text = %MDEx.Text{literal: String.trim(block.literal)}
    shown(%MDEx.Paragraph{nodes: [text], sourcepos: block.sourcepos}, context, depth)
  end

  defp shown(%MDEx.HtmlInline{literal: literal, sourcepos: at}, %{raw: :text} = context, depth),
    do: shown(%MDEx.Text{literal: literal, sourcepos: at}, context, depth)

  defp shown(%MDEx.HtmlBlock{}, _context, _depth), do: []
  defp shown(%MDEx.HtmlInline{}, _context, _depth), do: []
  defp shown(%MDEx.Raw{}, _context, _depth), do: []

  defp shown(%MDEx.Heading{} = heading, context, depth) do
    level = min(heading.level + 2, 6)
    [%{heading | level: level, nodes: walk(heading.nodes, context, depth + 1)}]
  end

  defp shown(%MDEx.Link{url: url} = link, context, depth) do
    nodes = fn -> walk(link.nodes, %{context | in_link: true}, depth + 1) end

    cond do
      context.in_link ->
        walk(link.nodes, context, depth + 1)

      path = site_path(url) ->
        site = @site <> context.token <> @site_host_end
        [%{link | url: site <> path, title: "", nodes: nodes.()}]

      link?(url) ->
        [%{link | title: "", nodes: nodes.()}]

      true ->
        walk(link.nodes, context, depth + 1)
    end
  end

  defp shown(%MDEx.Image{url: url} = image, context, _depth) do
    alt = image.nodes |> plain_text() |> Apiary.ExternalText.present_lines()
    at = image.sourcepos
    filename = filename(url)
    # The words for the image: its alt text, else its filename as an external text.
    label = alt || (filename && Apiary.ExternalText.present_lines(filename))

    cond do
      filename != nil and is_map(context.images) and Map.has_key?(context.images, filename) ->
        literal = placeholder(context.token, filename, label || "")
        [%MDEx.Text{literal: literal, sourcepos: at}]

      label != nil and filename != nil and is_map(context.images) and
          not String.contains?(filename, ":") ->
        words = gettext("Image not in this version: %{alt}", alt: label)
        [%MDEx.Text{literal: words, sourcepos: at}]

      true ->
        words =
          if alt == nil,
            do: gettext("Image"),
            else: gettext("Image: %{alt}", alt: alt)

        text = [%MDEx.Text{literal: words, sourcepos: at}]

        if link?(url) and not context.in_link,
          do: [%MDEx.Link{url: url, title: "", nodes: text, sourcepos: at}],
          else: text
    end
  end

  # A code block keeps only the first word of its info string, so its class is
  # `language-<word>` and a Mermaid block's is `language-mermaid` exactly. A `diff` block
  # is a placeholder for its box.
  defp shown(%MDEx.CodeBlock{literal: literal, info: info} = block, context, _depth) do
    language = info |> to_string() |> String.split(~r/\s/, parts: 2) |> hd()
    text = Apiary.ExternalText.lines(literal)

    if language == "diff" do
      placeholder = %MDEx.Text{literal: diff_placeholder(context.token, text)}
      [%MDEx.Paragraph{nodes: [placeholder], sourcepos: block.sourcepos}]
    else
      [%{block | literal: text, info: if(language == "mermaid", do: "mermaid", else: "")}]
    end
  end

  defp shown(%{nodes: nodes} = node, context, depth) when is_list(nodes),
    do: [%{node | nodes: walk(nodes, context, depth + 1)}]

  defp shown(%type{literal: literal} = node, context, _depth)
       when type in [MDEx.Text, MDEx.Code] and is_binary(literal),
       do: [%{node | literal: literal |> Apiary.ExternalText.lines() |> target_ids(context)}]

  defp shown(%{literal: literal} = node, _context, _depth) when is_binary(literal),
    do: [%{node | literal: Apiary.ExternalText.lines(literal)}]

  defp shown(node, _context, _depth), do: [node]

  # The filename an image's URL refers to, one leading `./` stripped: nil where it is
  # empty or has a `/`, so an address of another path is none.
  defp filename(url) when is_binary(url) do
    name =
      case url do
        "./" <> rest -> rest
        url -> url
      end

    if name == "" or String.contains?(name, "/"), do: nil, else: name
  end

  defp filename(_url), do: nil

  defp plain_text(nodes) do
    nodes
    |> Enum.map(fn
      %MDEx.HtmlInline{} -> ""
      %{literal: literal} when is_binary(literal) -> literal
      %{nodes: nodes} when is_list(nodes) -> plain_text(nodes)
      %MDEx.SoftBreak{} -> " "
      %MDEx.LineBreak{} -> " "
      _other -> ""
    end)
    |> Enum.join()
  end

  # link?/1 is whether `url` may be a link of a document: an absolute `http` or `https`
  # URL with a host and no user name or password, or a `mailto:` address with something
  # after the colon. Anything else, nil included, is false.
  @doc false
  @spec link?(term) :: boolean
  def link?(url) when is_binary(url) do
    case URI.new(url) do
      {:ok, %URI{scheme: scheme, host: host, userinfo: nil}} when is_binary(scheme) ->
        case String.downcase(scheme) do
          web when web in ["http", "https"] -> is_binary(host) and host != ""
          "mailto" -> String.length(url) > 7 and not String.contains?(url, ["\\", " "])
          _other -> false
        end

      _not ->
        false
    end
  end

  def link?(_url), do: false

  # site_path/1 is the path, with its query and fragment, of `url` where it is a page of
  # this Qory Apiary, else nil: a path that starts with one `/` and has only the characters
  # of a URL path, or an absolute `http` or `https` URL of the host and port of
  # `ApiaryWeb.Endpoint` (no user name or password) with such a path. Anything else, such
  # as `//host/x`, `/./x`, `/\host`, `x`, `?q`, `#f`, `javascript:` or `data:`, is nil.
  @doc false
  @spec site_path(term) :: String.t() | nil
  def site_path("/" <> _rest = url), do: if(site_path?(url), do: url)

  def site_path(url) when is_binary(url) do
    with {:ok, %URI{scheme: scheme, host: host, userinfo: nil} = uri} <- URI.new(url),
         true <- is_binary(scheme) and String.downcase(scheme) in ["http", "https"],
         true <- is_binary(host) and own_host?(uri) do
      path = (uri.path || "/") <> if(uri.query, do: "?" <> uri.query, else: "")
      path = if uri.fragment, do: path <> "#" <> uri.fragment, else: path
      if site_path?(path), do: path
    else
      _not -> nil
    end
  end

  def site_path(_url), do: nil

  # What a path of this Qory Apiary may have: no `//` start, no backslash, no whitespace
  # or control character (a browser removes a tab or a line break from an address, and
  # reads `\` as `/`), no `<`, `>` or quote, no encoded `/` or `\` (`%2F`, `%5C`), and no
  # `.` or `..` segment, also as `%2E` (a browser resolves them, so `/.//host` is
  # `//host`).
  defp site_path?(path) do
    Regex.match?(~r{\A/(?!/)[A-Za-z0-9\-._~!$&()*+,;=:@%/?#]*\z}, path) and
      not Regex.match?(~r{%2f|%5c}i, path) and not dot_segment?(path)
  end

  defp dot_segment?(path) do
    [before | _query] = String.split(path, ["?", "#"], parts: 2)

    before
    |> String.split("/")
    |> Enum.any?(&(String.replace(&1, ~r{%2e}i, ".") in [".", ".."]))
  end

  defp own_host?(%URI{host: host, port: port}) do
    own = ApiaryWeb.Endpoint.struct_url()
    String.downcase(host) == String.downcase(own.host || "") and port == own.port
  end
end
