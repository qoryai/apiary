defmodule ApiaryWeb.WorkItemLive.GateChanges do
  # What runs changed before an approval, as the work item page shows it: the mark "Changed
  # on your request" on a version that a run stored on a person's request, until an approval
  # lists it (`Apiary.Stages.unapproved_changes/2`), and, for acceptance criteria, each
  # changed, added or removed criterion with its mark and its changed words, which the tab of
  # the stage that waits shows in the criterion's row (`ApiaryWeb.WorkItemLive.GateReading`).
  #
  # The words that depend on the reader are decided when the page is read: "your request"
  # for the person who wrote the note, "sam's request" for anyone else, "a member's
  # request" where the writer's account is gone. A change after a member's answer to a
  # question reads "your answer", "sam's answer" or "a member's answer", and one after
  # the comment of Run another round "your comment", "sam's comment" or "a member's
  # comment".
  #
  # The module reference leaves out this module of the `factory` feature.
  @moduledoc false

  use ApiaryWeb, :html

  alias ApiaryWeb.ArtifactLive.Markdown
  alias ApiaryWeb.RichText
  alias ApiaryWeb.WorkItemLive.VerifyTab

  @typedoc """
  Who asked for a change, as the reader sees it: `:you`, the reader wrote the note;
  `{:name, name}`, another person, by `ApiaryWeb.People.short/1`; `:member`, a person
  whose account is gone, or no person.
  """
  @type whose :: :you | {:name, String.t()} | :member

  @typedoc """
  What a person wrote that asked for a change, by the kind of the version's `decision`
  (`of/1`): `:answer`, an answer to a run's question; `:comment`, the comment of Run
  another round; `:request`, any other note, such as a request for changes.
  """
  @type of :: :answer | :comment | :request

  ## The mark

  @doc false
  # of/1 is the kind of note that the `decision` of a changed version is: `:answer` for an
  # `an_…` id, `:comment` for an `rc_…` id, `:request` for any other.
  @spec of(String.t() | nil) :: of
  def of(decision) do
    cond do
      Apiary.PublicId.valid?("an", decision) -> :answer
      Apiary.PublicId.valid?("rc", decision) -> :comment
      true -> :request
    end
  end

  @doc false
  # mark/2 is the mark of a changed version for the reader, by what asked for it: "Changed
  # after your answer", "Changed after sam's comment", "Changed on your request", and so
  # on. Where the writer's account is gone: "Changed after a member's answer", "Changed
  # after a member's comment" or "Changed on a member's request".
  @spec mark(of, whose) :: String.t()
  def mark(:answer, :you), do: gettext("Changed after your answer")
  def mark(:answer, {:name, name}), do: gettext("Changed after %{name}'s answer", name: name)
  def mark(:answer, :member), do: gettext("Changed after a member's answer")
  def mark(:comment, :you), do: gettext("Changed after your comment")
  def mark(:comment, {:name, name}), do: gettext("Changed after %{name}'s comment", name: name)
  def mark(:comment, :member), do: gettext("Changed after a member's comment")
  def mark(_of, :you), do: gettext("Changed on your request")
  def mark(_of, {:name, name}), do: gettext("Changed on %{name}'s request", name: name)
  def mark(_of, :member), do: gettext("Changed on a member's request")

  ## The comparison

  @doc false
  # compare/2 is what changed between two acceptance criteria documents, each read as
  # `Apiary.Artifacts.Verification.criteria/1` reads one: `earlier`, the version approved
  # before the change, and `new`, the changed version. Each criterion is compared by its
  # id. `{:ok, changes}`: each changed, added or removed criterion in the order of `new`. A
  # change is `%{id:, kind:, earlier:, new:, earlier_check:, new_check:, reason:}`:
  #
  #   * `:text`: the text differs; `earlier` and `new` are the two texts, and where the
  #     check differs too, `earlier_check` and `new_check` are the two checks.
  #   * `:check`: only the check differs; `new` is the text, the same in both.
  #   * `:added`: `earlier` has no criterion with the id; `new` and `new_check`.
  #   * `:removed`: `new` marks the criterion removed and `earlier` did not; `earlier`, the
  #     text before, and `reason`.
  #
  # `:none` where the page shows the mark only: a document that is not acceptance
  # criteria, no criterion that changed, an id twice in one document, and the cases the
  # page has no text for: a criterion that `new` leaves out, a removed criterion that is
  # live again or whose removal changed, a criterion added as removed, and a check that is
  # empty where it differs.
  @spec compare(map | nil, map | nil) :: {:ok, [map]} | :none
  def compare(%{criteria: earlier}, %{criteria: new}) do
    before = Map.new(earlier, &{&1.id, &1})
    ids = MapSet.new(new, & &1.id)

    rows = Enum.map(new, &row(before[&1.id], &1))

    cond do
      map_size(before) != length(earlier) or MapSet.size(ids) != length(new) -> :none
      Enum.any?(earlier, &(not MapSet.member?(ids, &1.id))) -> :none
      :none in rows -> :none
      Enum.all?(rows, &(&1 == :unchanged)) -> :none
      true -> {:ok, Enum.reject(rows, &(&1 == :unchanged))}
    end
  end

  def compare(_earlier, _new), do: :none

  # One criterion of the new version against the criterion with its id in the earlier
  # version, nil for none.
  defp row(same, same), do: :unchanged

  defp row(nil, %{removed: nil, check: check} = new) when is_binary(check),
    do: change(new.id, :added, new: new.text, new_check: check)

  defp row(%{removed: nil} = earlier, %{removed: reason} = new) when is_binary(reason),
    do: change(new.id, :removed, earlier: earlier.text, reason: reason)

  defp row(%{removed: nil} = earlier, %{removed: nil} = new) do
    checks = earlier.check != new.check

    cond do
      checks and not (is_binary(earlier.check) and is_binary(new.check)) ->
        :none

      earlier.text != new.text and checks ->
        change(new.id, :text,
          earlier: earlier.text,
          new: new.text,
          earlier_check: earlier.check,
          new_check: new.check
        )

      earlier.text != new.text ->
        change(new.id, :text, earlier: earlier.text, new: new.text)

      true ->
        change(new.id, :check,
          new: new.text,
          earlier_check: earlier.check,
          new_check: new.check
        )
    end
  end

  defp row(_earlier, _new), do: :none

  defp change(id, kind, fields) do
    Map.merge(
      %{
        id: id,
        kind: kind,
        earlier: nil,
        new: nil,
        earlier_check: nil,
        new_check: nil,
        reason: nil
      },
      Map.new(fields)
    )
  end

  @doc false
  # marked/1 is the changes between the first and the last of `versions`, the versions of one
  # acceptance criteria artifact from the approved one on, oldest first, each `{criteria,
  # mark}`: its document as `compare/2` takes it and the mark of what it changed (`mark/2`,
  # `by_qory/0`). A change is `compare/2`'s with `mark`, that of the last version that changed
  # the criterion, and what a row shows (`words/2`): `text`, and `check`, nil where the check
  # is not part of the change. `[]` where the page shows no change (`compare/2`'s `:none`).
  @spec marked([{map | nil, String.t() | nil}]) :: [map]
  def marked([{approved, _mark} | _later] = versions) do
    read = Enum.reject(versions, &is_nil(elem(&1, 0)))

    with [_, _ | _] <- read,
         {:ok, changes} <- compare(approved, read |> List.last() |> elem(0)) do
      steps = Enum.chunk_every(read, 2, 1, :discard)

      for change <- changes do
        Map.merge(change, %{
          mark: last_mark(steps, change.id),
          text: text_words(change),
          check: check_words(change)
        })
      end
    else
      _none -> []
    end
  end

  def marked([]), do: []

  @doc false
  # by_qory/0 is the mark of a criterion that a run changed and no person asked for.
  def by_qory, do: gettext("Changed by Qory")

  defp last_mark(steps, id) do
    Enum.reduce(steps, nil, fn [{before, _}, {changed, mark}], last ->
      if criterion(before, id) == criterion(changed, id), do: last, else: mark
    end)
  end

  defp criterion(%{criteria: criteria}, id), do: Enum.find(criteria, &(&1.id == id))

  defp text_words(%{kind: :text} = change),
    do: words(Markdown.inline(change.earlier), Markdown.inline(change.new))

  defp text_words(%{kind: :removed} = change), do: [del: Markdown.inline(change.earlier)]
  defp text_words(change), do: [eq: Markdown.inline(change.new)]

  defp check_words(%{earlier_check: nil, new_check: nil}), do: nil
  defp check_words(%{earlier_check: nil, new_check: check}), do: [eq: check]
  defp check_words(change), do: words(change.earlier_check, change.new_check)

  ## The words

  # The scripts written without spaces between the words, as Unicode names them.
  @unspaced "[\\p{Han}\\p{Hiragana}\\p{Katakana}\\p{Thai}\\p{Lao}\\p{Khmer}\\p{Myanmar}]"

  @doc false
  # words/2 is what changed between two texts, each rich text of one line
  # (`Markdown.inline/1`): in the order of the text, `eq`, the words in both, `del`, those
  # only in `earlier`, and `ins`, those only in `new`. A word is what stands between white
  # space, or one character of a script that is written without spaces (`@unspaced`), and a
  # marked part, such as code, is one word. `{:rewritten, earlier, new}` where less than half
  # of the words of `earlier` stayed.
  @spec words(term, term) :: [{:eq | :del | :ins, term}] | {:rewritten, term, term}
  def words(earlier, new) do
    {before, now} = {tokens(earlier), tokens(new)}
    count = Enum.count(before, &word?/1)

    # The words in both, in any order, are at least those that stay, so a new text needs no
    # comparison of its order.
    shared = length(before -- (before -- now))

    with true <- 2 * shared >= count,
         parts = List.myers_difference(before, now),
         stayed = for({:eq, tokens} <- parts, token <- tokens, word?(token), do: token),
         true <- 2 * length(stayed) >= count do
      parts
    else
      false -> {:rewritten, earlier, new}
    end
  end

  # The words of a rich text, each with one space before it where white space stands there,
  # so a changed word takes no other with it. The first word always has it.
  defp tokens(rich) do
    [rich]
    |> List.flatten()
    |> Enum.flat_map(fn
      text when is_binary(text) ->
        ~r/\s*#{@unspaced}\p{M}*|\s*(?:(?!#{@unspaced})\S)+|\s+/u
        |> Regex.scan(text)
        |> Enum.map(fn [word] -> spaced(word) end)

      part ->
        [part]
    end)
    |> first_spaced()
  end

  defp spaced(word), do: String.replace(word, ~r/^\s+/u, " ")

  defp first_spaced([" " <> _ | _] = tokens), do: tokens
  defp first_spaced([word | rest]) when is_binary(word), do: [" " <> word | rest]
  defp first_spaced(tokens), do: tokens

  defp word?(" "), do: false
  defp word?(_token), do: true

  attr :words, :any, required: true, doc: "`words/2`"

  @doc false
  # marked_words/1 is a changed text once: the removed words struck through, the added ones
  # beside them. A text that was written anew is the new text (`earlier/1` has the other).
  def marked_words(%{words: {:rewritten, _earlier, new}} = assigns) do
    assigns = assign(assigns, :new, new)
    ~H"<.rich text={@new} />"
  end

  def marked_words(assigns) do
    assigns = assign(assigns, :parts, Enum.map(assigns.words, &part/1))

    ~H|<.marked_part :for={{kind, space, text} <- @parts} kind={kind} space={space} text={text} />|
  end

  # A space before a changed part stands outside its mark.
  defp part({:eq, text}), do: {:eq, "", text}
  defp part({kind, [" " <> word | rest]}), do: {kind, " ", [word | rest]}
  defp part({kind, text}), do: {kind, "", text}

  attr :kind, :atom, required: true
  attr :space, :string, required: true
  attr :text, :any, required: true

  defp marked_part(%{kind: :eq} = assigns), do: ~H"<.rich text={@text} />"

  defp marked_part(%{kind: :del} = assigns),
    do:
      ~H|{@space}<del class="q-word-del"><span class="sr-only">{gettext("Removed:")}{" "}</span><.rich text={
  @text
} /></del>|

  defp marked_part(%{kind: :ins} = assigns),
    do:
      ~H|{@space}<ins class="q-word-ins"><span class="sr-only">{gettext("Added:")}{" "}</span><.rich text={
  @text
} /></ins>|

  attr :id, :string, required: true
  attr :change, :map, required: true, doc: "a change of `marked/1`"

  @doc false
  # change_lines/1 is what stands under a changed criterion's text: the text before, folded,
  # where it was written anew, the mark, why it was removed, and the check where it changed
  # or the criterion is new.
  def change_lines(assigns) do
    ~H"""
    <div class="grid gap-0.5 text-[13px]/5">
      <.earlier id={"#{@id}-earlier"} words={@change.text} />
      <p id={"#{@id}-mark"} class="text-warning">
        <%= case @change.kind do %>
          <% :added -> %>
            {gettext("New")} · {@change.mark}
          <% :removed -> %>
            {gettext("Removed")} · {@change.mark}
          <% _changed -> %>
            {@change.mark}
        <% end %>
      </p>
      <p :if={@change.reason} id={"#{@id}-reason"} class="text-muted">
        <.rich text={Markdown.inline(@change.reason)} />
      </p>
      <div :if={@change.check} id={"#{@id}-check"} class="text-muted">
        <p>
          <span class="font-semibold">{gettext("Check:")}</span>
          <.marked_words words={@change.check} />
        </p>
        <.earlier id={"#{@id}-earlier-check"} words={@change.check} />
      </div>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :words, :any, required: true

  @doc false
  # earlier/1 is the text before a text that was written anew, folded; nothing for any other.
  def earlier(%{words: {:rewritten, earlier, _new}} = assigns) do
    assigns = assign(assigns, :earlier, earlier)

    ~H"""
    <details id={@id} class="q-word-earlier" phx-mounted={JS.ignore_attributes(["open"])}>
      <summary>
        <.icon name="hero-chevron-right-micro" class="q-xp-chev size-3.5" />{gettext("Earlier")}
      </summary>
      <p><.rich text={@earlier} /></p>
    </details>
    """
  end

  def earlier(assigns), do: ~H""

  ## The note

  @doc false
  # note_lines/4 is the lines of the list What Qory changed (`note/1`): one for each
  # question of `questions`, the page's questions, with a decision that a run of `runs`
  # made (`Apiary.Stages.runs_since_approval/1`) and that records a change
  # (`decision.changed`, any kind), in the questions' order. A line is `%{number:, text:,
  # path:, change:}`: the question's number; the record's sentence, the decision's
  # `reason`; `path.(question)`, the address of the decision's row, nil for none; and,
  # where the question's `about` is an item of an acceptance criteria artifact that
  # `compared` has a change of, that item's change, else nil. `compared` is the changes
  # of each acceptance criteria artifact (`marked/1`) by the artifact's
  # name, so a record about one artifact never shows a criterion of another. Nothing here
  # reads the kind's value, so a kind a module adds shows as the others do.
  @spec note_lines(
          [map],
          MapSet.t(pos_integer),
          %{String.t() => [map]},
          (map -> String.t() | nil)
        ) :: [map]
  def note_lines(questions, runs, compared, path) do
    for %{decision: %{changed: kind, run: run, reason: reason}} = question <- questions,
        is_binary(kind),
        question.state in [:decided, :answered],
        MapSet.member?(runs, run) do
      %{
        number: question.number,
        text: reason,
        path: path.(question),
        change: about_change(question, compared)
      }
    end
  end

  defp about_change(
         %{about: %{"type" => "acceptance-criteria", "name" => name, "item" => item}},
         compared
       )
       when is_binary(item),
       do: compared |> Map.get(name, []) |> Enum.find(&(&1.id == item))

  defp about_change(_question, _compared), do: nil

  attr :id, :string, required: true
  attr :lines, :list, required: true, doc: "`note_lines/4`"

  attr :row, :any,
    required: true,
    doc: "a function of a changed criterion to the address of its row, nil for none"

  @doc false
  # note/1 is the list of what runs changed since the last approval by a member, on the tab of
  # the stage that waits: one line for each change, its reason linked to the decision's row on
  # the tab of the stage whose run made it, a criterion's with a link to the criterion's row,
  # which shows what changed. Every reader sees the same list.
  def note(assigns) do
    ~H"""
    <ul id={"#{@id}-list"} class="grid gap-2">
      <li :for={line <- @lines} id={"#{@id}-#{line.number}"}>
        <.link
          :if={line.path}
          id={"#{@id}-#{line.number}-link"}
          patch={line.path}
          class="text-accent"
        >
          <.rich text={Markdown.inline(line.text)} />
        </.link>
        <span :if={!line.path}><.rich text={Markdown.inline(line.text)} /></span>
        <span :if={line.change} phx-no-format> · <a id={"#{@id}-#{line.number}-row"} href={@row.(line.change)} class="q-link">{VerifyTab.shown_id(line.change.id)}</a></span>
      </li>
    </ul>
    """
  end

  ## What runs changed since the reader last looked

  @doc false
  # since/3 is the part "Changed since ..." for the reader with the
  # account id `reader`, from `Apiary.Stages.changes_since/4`: the heading, the changes,
  # each a run's `number`, the public id of its new `version` and its `cause`, and the line
  # about the reader's approval (`yours`), nil for a reader who did not give it. The
  # heading is "Changed since you last looked" where the basis is the reader's mark or
  # approval, else it names the approved stage. `stages` are the stages of the process,
  # each with its `id` and `name`. A run with no cause (`cause/1`) has no line, and nil
  # stands for no line at all.
  @spec since(map | nil, [map], String.t()) ::
          %{heading: String.t(), changes: [map], yours: String.t() | nil} | nil
  def since(nil, _stages, _reader), do: nil

  def since(%{stage_id: stage_id, user_id: user_id, marked: marked, runs: runs}, stages, reader) do
    changes =
      for run <- runs,
          cause = cause(run),
          do: %{number: run.number, version: run.version, cause: cause}

    stage = Enum.find_value(stages, &(&1.id == stage_id && &1.name))

    yours =
      if stage && user_id == reader,
        do:
          gettext("Your approval of %{stage} stays on record for the work before the change.",
            stage: stage
          )

    cond do
      changes == [] ->
        nil

      marked or yours != nil ->
        %{heading: gettext("Changed since you last looked"), changes: changes, yours: yours}

      stage != nil ->
        %{
          heading: gettext("Changed since %{stage} was last approved", stage: stage),
          changes: changes,
          yours: nil
        }

      true ->
        nil
    end
  end

  # What changed the work in `run`, by the facts of the processes whose sessions it ran: a
  # conflict with the base, the feedback of a person, checks that failed, or with no such
  # session a merge of the base; else a process, with the process's name; nil for any
  # other.
  defp cause(%{sessions: sessions, merged: merged}) do
    facts = Enum.map(sessions, & &1.when)

    cond do
      %{"event" => "change.conflicted"} in facts -> :conflicted
      %{"feedback" => "new"} in facts -> :feedback
      %{"event" => "change.checks_failed"} in facts -> :checks_failed
      merged and sessions == [] -> :merged
      true -> Enum.find_value(sessions, &(&1.process && {:process, &1.process}))
    end
  end

  attr :id, :string, required: true
  attr :since, :map, required: true, doc: "`since/3`"

  attr :version_path, :any,
    default: nil,
    doc: "a function of a version's public id (`av_…`): its page; nil for no links"

  attr :by_person, :boolean,
    default: true,
    doc: "whether a person passes the gate, and not its change requests"

  @doc false
  # changed_since/1 is what runs changed since the reader last looked, under its heading
  # (`since/3`).
  def changed_since(assigns) do
    ~H"""
    <div id={@id} class="grid gap-1">
      <p :for={change <- @since.changes} id={"#{@id}-run-#{change.number}"}>
        <.rich text={changed_line(change, @version_path)} />
      </p>
      <p :if={@since.yours} id={"#{@id}-yours"} class="text-xs opacity-70">{@since.yours}</p>
      <p :if={@by_person} id={"#{@id}-approve"}>{gettext("Approve also covers the change.")}</p>
    </div>
    """
  end

  @doc false
  # changed_lines/2 is the lines of `changed_since/1`, with no links.
  @spec changed_lines(map, boolean) :: [String.t()]
  def changed_lines(since, by_person) do
    changes =
      for change <- since.changes, do: change |> changed_line(nil) |> RichText.plain_text()

    changes ++
      List.wrap(since.yours) ++
      if(by_person, do: [gettext("Approve also covers the change.")], else: [])
  end

  defp changed_line(%{cause: cause, number: number, version: version}, version_path) do
    words = gettext("What changed")
    what = if version_path, do: {:link, version_path.(version), words, "text-accent"}, else: words

    case cause do
      :conflicted ->
        rich_gettext("%{what_changed}: Run %{run} merged the base and resolved a conflict.",
          what_changed: what,
          run: number
        )

      :feedback ->
        rich_gettext("%{what_changed}: Run %{run} made the changes that were asked for.",
          what_changed: what,
          run: number
        )

      :checks_failed ->
        rich_gettext("%{what_changed}: Run %{run} fixed the failing checks.",
          what_changed: what,
          run: number
        )

      :merged ->
        rich_gettext("%{what_changed}: Run %{run} merged the base.",
          what_changed: what,
          run: number
        )

      {:process, process} ->
        rich_gettext("%{what_changed}: Run %{run} of %{process}.",
          what_changed: what,
          run: number,
          process: process
        )
    end
  end
end
