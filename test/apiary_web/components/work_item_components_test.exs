defmodule ApiaryWeb.WorkItemComponentsTest do
  @moduledoc """
  A work item's page parts (`ApiaryWeb.WorkItemComponents`): the status in each state and
  its "you" form, the header, the stages, the step card and its questions, the notices
  with and without the integration, Details, the tabs, the Ticket tab, the Thread's
  events, a comment in each state, and the composer. Every DOM id, `phx-value-*` and path
  is Qory Apiary's, never the ticket's ref or its number at the source.
  """
  use ExUnit.Case, async: true

  import Phoenix.Component, only: [sigil_H: 2]
  import Phoenix.LiveViewTest

  alias ApiaryWeb.WorkItemComponents

  @now ~U[2026-10-17 12:00:00Z]
  @url "https://example.com/acme/shop/issues/1204"
  # The ticket's ref at the source: opaque, never drawn.
  @ref "123456#42"

  @dana %{id: "pr_dana", name: "Dana", email: "dana@example.com", you: true}
  @priya %{id: "pr_priya", name: "Priya", email: "priya@example.com", you: false}
  @lea %{id: "pr_lea", name: "Lea", email: "lea@example.com", you: false}

  defp ago(seconds), do: DateTime.add(@now, -seconds, :second)

  defp work_item(overrides \\ %{}) do
    Map.merge(
      %{
        number: 88,
        title: "Checkout totals are a cent off when a discount applies",
        external_ref: @ref,
        key: "#1204",
        url: @url,
        repository: "acme/shop",
        status: :confirm,
        owner: @dana,
        ended_by: nil,
        ended_at: nil,
        updated_at: ago(2 * 86_400),
        taken_in_by: @lea,
        taken_in_at: ~U[2026-10-14 11:24:00Z],
        first_instruction:
          "Check the rounding in the basket and in the order total; the tax line may round separately.",
        runs: %{
          latest: %{id: "01a97b20", number: 14, attempt: 1, path: "/8wonders/main/runs/14"},
          count: 1,
          running: 0
        },
        run: nil,
        confirmed_by: nil,
        confirmed_at: nil
      },
      overrides
    )
  end

  defp ticket(overrides \\ %{}) do
    Map.merge(
      %{
        filer: %{name: "Priya"},
        filed_at: ago(14 * 86_400),
        updated_at: ago(12 * 60),
        labels: ["bug", "checkout"],
        body: "Two items at €12.45 with the code `SAVE10`.",
        format: "markdown",
        comment_count: 6
      },
      overrides
    )
  end

  defp doc(html), do: LazyHTML.from_fragment(html)
  defp query(html, selector), do: html |> doc() |> LazyHTML.query(selector)

  defp text(html, selector) do
    html
    |> query(selector)
    |> LazyHTML.text()
    |> String.replace(~r/\s+/, " ")
    |> String.trim()
  end

  defp attr(html, selector, name), do: html |> query(selector) |> LazyHTML.attribute(name)
  defp count(html, selector), do: html |> query(selector) |> Enum.count()

  defp texts(html, selector),
    do: html |> query(selector) |> Enum.map(&(&1 |> LazyHTML.text() |> String.trim()))

  defp words(html), do: html |> doc() |> LazyHTML.text() |> String.replace(~r/\s+/, " ")

  describe "work_item_status/1" do
    for {status, owner, ended_by, words, mark} <- [
          {:queued, :dana, nil, "Explore is queued", "todo"},
          {:running, :dana, nil, "Explore is running", "run"},
          {:confirm, :dana, nil, "You approve next", "wait"},
          {:confirm, :priya, nil, "Priya approves next", "wait_other"},
          {:shape, :priya, nil, "Ready for Shape", "ready"},
          {:closed, :lea, :priya, "Closed by Priya", "closed"},
          {:closed, :lea, :dana, "Closed by you", "closed"},
          {:undone, :lea, :priya, "Undone by Priya", "closed"},
          {:undone, :lea, :dana, "Undone by you", "closed"}
        ] do
      test "#{status}, #{owner}, #{inspect(ended_by)}: #{words}" do
        people = %{dana: @dana, priya: @priya, lea: @lea}

        w =
          work_item(%{
            status: unquote(status),
            owner: people[unquote(owner)],
            ended_by: people[unquote(ended_by)]
          })

        html = render_component(&WorkItemComponents.work_item_status/1, work_item: w)
        assert text(html, ".q-wi-st") == unquote(words)
        assert_mark(html, unquote(mark))
      end
    end

    defp assert_mark(html, "run") do
      assert count(html, ".q-sdot-running > i") == 1
      assert count(html, ".q-wi-mk") == 0
      assert count(html, "[aria-hidden='true'] .q-sdot-running") == 1
    end

    defp assert_mark(html, mark) do
      assert attr(html, ".q-wi-mk", "class") == ["q-wi-mk q-wi-mk-#{mark}"]
      assert attr(html, ".q-wi-mk", "aria-hidden") == ["true"]
      assert count(html, ".q-sdot-running") == 0
    end

    test "the reader's turn is the one strong status" do
      hot = render_component(&WorkItemComponents.work_item_status/1, work_item: work_item())
      assert count(hot, ".q-wi-hot") == 1

      for w <- [work_item(%{owner: @priya}), work_item(%{status: :shape})] do
        html = render_component(&WorkItemComponents.work_item_status/1, work_item: w)
        assert count(html, ".q-wi-hot") == 0
      end
    end
  end

  defp header(w, extra \\ []) do
    render_component(
      &WorkItemComponents.work_item_header/1,
      Keyword.merge(
        [
          work_item: w,
          integration: "GitHub",
          link: "https://apiary.example.com/8wonders/main/work/88",
          can_close: true
        ],
        extra
      )
    )
  end

  describe "work_item_header/1" do
    test "the title and number, the meta line, More with Copy link and Close work item…" do
      html = header(work_item())

      assert text(html, "h1") == "Checkout totals are a cent off when a discount applies#88"
      assert text(html, "h1 .q-wi-no") == "#88"
      assert text(html, ".q-wi-meta .q-wi-st") == "You approve next"

      assert attr(html, "a.q-wi-ref", "href") == [@url]
      assert attr(html, "a.q-wi-ref", "title") == ["Open acme/shop#1204 on GitHub"]
      assert attr(html, "a.q-wi-ref", "target") == ["_blank"]
      assert text(html, "a.q-wi-ref") == "G #1204 (opens in a new tab)"
      assert html =~ "You own it"

      assert attr(html, "#work-item-head-more-button", "aria-label") == [
               "More for work item #88"
             ]

      assert attr(html, "#work-item-head-more-button", "title") == ["More"]
      assert text(html, "#work-item-head-copy") == "Copy link"
      assert attr(html, "#work-item-head-copy", "phx-hook") == ["CopyToClipboard"]

      assert attr(html, "#work-item-head-copy", "data-copy") == [
               "https://apiary.example.com/8wonders/main/work/88"
             ]

      assert text(html, "#work-item-head-close") == "Close work item…"
      assert attr(html, "#work-item-head-close", "phx-click") == ["ask_close"]
      assert attr(html, "#work-item-head-close", "phx-value-number") == ["88"]
      assert count(html, "#work-item-head-move-back") == 0
    end

    test "Move back… stands before Close, for a reader who may move the work item" do
      html = header(work_item(), can_move_back: true)
      assert text(html, "#work-item-head-move-back") == "Move back…"
      assert attr(html, "#work-item-head-move-back", "phx-click") == ["ask_move_back"]
      assert attr(html, "#work-item-head-move-back", "phx-value-number") == ["88"]
      assert count(html, "li:has(#work-item-head-move-back) + li:has(#work-item-head-close)") == 1
    end

    test "another's work item: whose it is; no Close without the right to" do
      html = header(work_item(%{owner: @priya}), can_close: false)
      assert text(html, ".q-wi-meta > span:last-child") == "Ppriya@example.com owns it"
      assert attr(html, ".q-wi-meta abbr", "data-tip") == ["priya@example.com"]
      assert attr(html, ".q-wi-meta abbr", "tabindex") == ["0"]
      assert text(html, ".q-wi-meta .q-wi-st") == "Priya approves next"
      assert count(html, "#work-item-head-close") == 0
      assert count(html, "#work-item-head-copy") == 1
    end

    test "a started process is off: Queued, Starts next., or no hint while it runs" do
      starts = [
        %{id: "a", name: "resolve-conflicts", open: :queued},
        %{id: "b", name: "fix-checks", open: :next},
        %{id: "c", name: "triage-review", open: :running},
        %{id: "d", name: "review-changes", open: nil}
      ]

      html = header(work_item(), starts: starts, seen: "build")
      assert text(html, "#work-item-head-start-a") =~ "Queued"
      assert text(html, "#work-item-head-start-b") =~ "Starts next."
      assert text(html, "#work-item-head-start-c") == "Run triage-review"
      assert text(html, "#work-item-head-start-d") == "Run review-changes"
      assert count(html, "#work-item-head-start-a[disabled]") == 1
      assert count(html, "#work-item-head-start-b[disabled]") == 1
      assert count(html, "#work-item-head-start-c[disabled]") == 1
      assert count(html, "#work-item-head-start-d[disabled]") == 0
    end

    test "an ended work item has no More" do
      for status <- [:closed, :undone] do
        html = header(work_item(%{status: status, ended_by: @priya, ended_at: ago(60)}))
        assert count(html, "#work-item-head-more") == 0
      end
    end

    test "a ticket url that may not be a link is the key as text, with its mark" do
      html = header(work_item(%{url: "http://example.com/acme/shop/issues/1204"}))
      assert count(html, "a.q-wi-ref") == 0
      assert text(html, "span.q-wi-ref") == "G #1204"
      assert attr(html, "span.q-wi-ref .q-bl-tile", "aria-label") == ["GitHub"]
    end
  end

  defp track(w), do: render_component(&WorkItemComponents.stage_track/1, work_item: w)

  defp states(html) do
    for li <- query(html, "li.q-wi-stage") do
      [class] = LazyHTML.attribute(li, "class")
      class |> String.split() |> Enum.find(&(&1 =~ ~r/^q-wi-stage-(done|now|stop|todo)$/))
    end
  end

  describe "stage_track/1" do
    test "named Stages; the current stage is the current step" do
      html = track(work_item(%{status: :queued}))
      assert attr(html, "ol", "aria-label") == ["Stages"]
      assert text(html, "li.q-wi-stage") == "1 Explore 2 Approve 3 Shape"
      assert attr(html, "[aria-current]", "id") == ["work-item-stages-explore"]
      assert attr(html, "[aria-current]", "aria-current") == ["step"]
      assert states(html) == ["q-wi-stage-now", "q-wi-stage-todo", "q-wi-stage-todo"]
      assert count(html, ".q-wi-end") == 0
    end

    test "at Confirm: Explore done, Confirm current and waiting" do
      html = track(work_item())
      assert attr(html, "[aria-current]", "id") == ["work-item-stages-confirm"]
      assert states(html) == ["q-wi-stage-done", "q-wi-stage-now", "q-wi-stage-todo"]
      assert count(html, ".q-wi-stage-wait") == 1
    end

    test "at Shape" do
      html = track(work_item(%{status: :shape}))
      assert attr(html, "[aria-current]", "id") == ["work-item-stages-shape"]
      assert states(html) == ["q-wi-stage-done", "q-wi-stage-done", "q-wi-stage-now"]
      assert count(html, ".q-wi-stage-wait") == 0
    end

    test "closed at Confirm: no current step, and the end mark Closed" do
      html = track(work_item(%{status: :closed, stage: :confirm, ended_by: @priya}))
      assert count(html, "[aria-current]") == 0
      assert states(html) == ["q-wi-stage-done", "q-wi-stage-todo", "q-wi-stage-todo"]
      assert text(html, ".q-wi-end") == "Closed"
    end

    test "undone: nothing done, no current step; the end mark Undone" do
      html = track(work_item(%{status: :undone, ended_by: @dana}))
      assert count(html, "[aria-current]") == 0
      assert states(html) == ["q-wi-stage-todo", "q-wi-stage-todo", "q-wi-stage-todo"]
      assert text(html, ".q-wi-end") == "Undone"
    end
  end

  defp card(w, extra \\ []) do
    render_component(
      &WorkItemComponents.step_card/1,
      Keyword.merge(
        [work_item: w, integration: "GitHub", can_undo: true, can_act: true, now: @now],
        extra
      )
    )
  end

  describe "step_filled?/2" do
    test "Run Explore again and Confirm are filled for a reader who may act" do
      assert WorkItemComponents.step_filled?(%{status: :lost, run: %{attempt: 1, of: 3}}, true)
      assert WorkItemComponents.step_filled?(%{status: :confirm, run: nil}, true)
      refute WorkItemComponents.step_filled?(%{status: :confirm, run: nil}, false)
      refute WorkItemComponents.step_filled?(%{status: :questions, run: nil}, true)
    end

    test "a run with no result at the run limit leaves only Close, a plain button" do
      for status <- [:no_result, :lost, :time_limit, :cancelled] do
        refute WorkItemComponents.step_filled?(%{status: status, run: %{attempt: 3, of: 3}}, true)
      end
    end
  end

  describe "step_card/1, Explore queued" do
    defp queued(by, taken_in_at),
      do:
        work_item(%{
          number: 341,
          status: :queued,
          taken_in_by: by,
          taken_in_at: taken_in_at,
          runs: nil
        })

    test "taken in by the reader: the run's icon, the Undo line and Undo" do
      html = card(queued(@dana, ago(5)) |> Map.put(:taken_in_comment, true))

      assert text(html, "h2") == "Explore"
      assert text(html, ".q-wi-badge") == "Queued"
      assert count(html, ".q-wi-icon-line .q-wi-play.hero-play-circle") == 1

      assert text(html, ".q-wi-icon-line") ==
               "When Explore starts, it reads the ticket and writes a proposal."

      assert text(html, "#work-item-step-undo-line") ==
               "You took this in just now. Until Explore starts, you can undo the take in: Qory Apiary removes its label from the ticket, and your comment stays."

      assert text(html, "#work-item-step-undo button") == "Undo take in"
      assert attr(html, "#work-item-step-undo button", "phx-click") == ["undo"]
      assert attr(html, "#work-item-step-undo button", "phx-value-number") == ["341"]
    end

    test "taken in by another member, with a comment" do
      html = card(queued(@priya, ago(20 * 60)) |> Map.put(:taken_in_comment, true))

      assert text(html, "#work-item-step-undo-line") ==
               "Priya took this in 20 minutes ago. Until Explore starts, you can undo the take in: Qory Apiary removes its label from the ticket, and the comment by Priya stays."
    end

    test "taken in without a comment: no comment in the Undo line, by the reader or another member" do
      for {by, line} <- [
            {@dana,
             "You took this in just now. Until Explore starts, you can undo the take in: Qory Apiary removes its label from the ticket."},
            {@priya,
             "Priya took this in just now. Until Explore starts, you can undo the take in: Qory Apiary removes its label from the ticket."}
          ] do
        for comment <- [false, nil] do
          html = card(queued(by, ago(5)) |> Map.put(:taken_in_comment, comment))
          assert text(html, "#work-item-step-undo-line") == line
        end
      end
    end

    test "after the uninstall: the reader's line says nothing changes on the ticket" do
      html = card(queued(@dana, ago(20 * 60)), uninstalled: true)

      assert text(html, ".q-wi-icon-line") ==
               "When Explore starts, it reads the ticket and writes a proposal."

      assert text(html, "#work-item-step-undo-line") ==
               "You took this in 20 minutes ago. Until Explore starts, you can undo the take in. GitHub is no longer connected, so the label and the comment that Qory Apiary added stay on the ticket."
    end

    test "after the uninstall, another's take in: who and when, nothing changes, and Undo" do
      html = card(queued(@priya, ago(20 * 60)), uninstalled: true)

      assert text(html, "#work-item-step-undo-line") ==
               "Priya took this in 20 minutes ago. Until Explore starts, you can undo the take in. GitHub is no longer connected, so the label and the comment that Qory Apiary added stay on the ticket."

      assert text(html, "#work-item-step-undo button") == "Undo take in"
    end

    test "without the right to undo: who and when, no sentence on undoing, and no Undo" do
      for {by, uninstalled, line} <- [
            {@dana, false, "You took this in just now."},
            {@priya, false, "Priya took this in just now."},
            {@dana, true,
             "You took this in just now. GitHub is no longer connected, so the label and the comment that Qory Apiary added stay on the ticket."},
            {@priya, true,
             "Priya took this in just now. GitHub is no longer connected, so the label and the comment that Qory Apiary added stay on the ticket."}
          ] do
        html = card(queued(by, ago(5)), can_undo: false, uninstalled: uninstalled)
        assert text(html, "#work-item-step-undo-line") == line
        refute html =~ "undo the take in"
        assert count(html, "#work-item-step-undo button") == 0
      end
    end

    test "Undo follows the right to undo, apart from the right to confirm" do
      html = card(queued(@dana, ago(5)), can_act: false)
      assert text(html, "#work-item-step-undo button") == "Undo take in"
    end
  end

  describe "step_card/1, Explore running" do
    test "a first run: what Explore reads, one line, no button" do
      run = %{
        id: "01a9e3c7",
        number: 15,
        attempt: 1,
        path: "/8wonders/main/runs/15",
        started_at: ago(6 * 60)
      }

      html = card(work_item(%{status: :running, run: run}))

      assert text(html, "h2") == "Explore"
      assert text(html, ".q-wi-badge") == "Running"

      # Orange while Explore runs, as concept A draws the card, also for a reader who
      # may not act.
      assert count(html, ".q-wi-step-ask") == 1

      assert count(
               card(work_item(%{status: :running, run: run}), can_act: false),
               ".q-wi-step-ask"
             ) == 1

      assert count(card(work_item(%{status: :queued, run: nil})), ".q-wi-step-ask") == 1

      assert text(html, "#work-item-step-line") ==
               "Explore reads the ticket and writes a proposal."

      # One line only: no start time, no run link, no run icon.
      assert count(html, "#work-item-step-run") == 0
      refute html =~ "started"
      assert count(html, ".q-wi-play") == 0
      assert count(html, "button") == 0
    end

    test "again, with a member's answers" do
      run = %{
        id: "rn_01a9e3c7",
        number: 15,
        attempt: 2,
        path: nil,
        started_at: ago(6 * 60),
        answers_by: [@priya]
      }

      html = card(work_item(%{status: :running, run: run}))

      assert text(html, "#work-item-step-line") ==
               "Explore reads the ticket and the answers of Priya, and writes a proposal."

      assert count(html, "#work-item-step-run") == 0
    end

    test "a run with no number: the same line" do
      run = %{id: "rn_01a9e3c7", number: nil, attempt: 1, path: nil, started_at: ago(6 * 60)}
      html = card(work_item(%{status: :running, run: run}))

      assert text(html, "#work-item-step-line") ==
               "Explore reads the ticket and writes a proposal."
    end
  end

  # The column of the card (`ApiaryWeb.WorkItemLive.Feedback.column/1`), with nothing written.
  defp column(overrides \\ %{}) do
    Map.merge(
      %{
        stage: "Explore",
        seen: "st_explore0001",
        questions: [],
        answered: 0,
        decisions: [],
        comments: [],
        on: true,
        text: "",
        key: 0,
        places: [],
        about: nil,
        changing: %{},
        writing: false,
        filled: :approve,
        send: %{words: "Send", disabled: true},
        unread: 0,
        error: nil
      },
      overrides
    )
  end

  describe "step_card/1, Confirm" do
    test "the reader's: Your turn, Approve, and Read the proposal" do
      html = card(work_item(), explore_path: "/acme/main/work/88/explore")

      assert text(html, "h2") == "Approve"
      assert text(html, ".q-wi-badge") == "Your turn"
      assert count(html, ".q-wi-step-ask") == 1

      assert count(html, "#work-item-step-line") == 0
      refute html =~ "Mock-up"
      assert count(html, ".q-wi-play") == 0
      assert text(html, "#work-item-step-explore") == "Read the proposal"
      assert attr(html, "#work-item-step-explore", "href") == ["/acme/main/work/88/explore"]
      assert count(html, "button") == 1
      assert text(html, "#work-item-step-go") == "Approve"
      assert attr(html, "#work-item-step-go", "phx-click") == ["confirm"]
      assert attr(html, "#work-item-step-go", "phx-value-number") == ["88"]
      assert attr(html, "#work-item-step-go", "disabled") == []
      assert attr(html, "#work-item-step-go", "aria-describedby") == []
      assert count(html, "#work-item-feedback-send") == 0
      assert count(html, "#work-item-feedback-unread") == 0
      assert count(html, "#work-item-step-error") == 0
      assert count(html, "#work-item-step-confirm") == 0
      assert count(html, "#work-item-step-change") == 0
      refute html =~ "Decline"
    end

    test "another member's: no badge, the link stays" do
      html = card(work_item(%{owner: @priya}), explore_path: "/acme/main/work/88/explore")
      assert count(html, ".q-wi-badge") == 0
      assert count(html, ".q-wi-step-ask") == 0
      assert count(html, "#work-item-step-explore") == 1
    end

    test "without the right to act: whose turn it is, no link" do
      html = card(work_item(%{owner: @priya}), can_act: false)

      assert text(html, "#work-item-step-line") == "Priya approves next"

      assert count(html, ".q-wi-play") == 0
      refute html =~ "Confirm the proposal"
      assert count(html, "button") == 0
      assert count(html, "[role=group]") == 0

      assert count(html, "#work-item-step-explore") == 0

      acts =
        card(work_item(%{owner: @priya}),
          can_act: true,
          explore_path: "/acme/main/work/88/explore"
        )

      assert count(acts, "#work-item-step-explore") == 1
    end

    test "without the right to act: the reader as you, another owner by name, escaped" do
      mine = card(work_item(), can_act: false)

      assert text(mine, "#work-item-step-line") == "You approve next"

      html =
        card(
          work_item(%{
            owner: %{id: "pr_x", name: "<b>Ana</b>", email: "<b>ana@example.com", you: false}
          }),
          can_act: false
        )

      assert html =~ "&lt;b&gt;Ana&lt;/b&gt; approves next"
      assert count(html, "#work-item-step-line b") == 0
    end

    test "without the right to act and without an owner: no line, and no buttons" do
      html = card(work_item(%{owner: nil}), can_act: false)
      assert text(html, "h2") == "Approve"
      assert count(html, "#work-item-step-line") == 0
      assert count(html, "button") == 0
    end

    test "without the right to act: no Approve, and none of its lines" do
      html =
        card(work_item(),
          can_act: false,
          changed: true,
          column: column(%{unread: 2}),
          error: "Not made."
        )

      assert count(html, "#work-item-step-go") == 0
      assert count(html, "#work-item-feedback-unread") == 0
      assert count(html, "#work-item-step-error") == 0
    end

    test "Approve waits while a changed decision is not sent, described by the list of them" do
      decision = %{number: 2, text: "Where?", answered: false, here: true, path: "#d-2"}
      html = card(work_item(), changed: true, column: column(%{decisions: [decision]}))

      assert attr(html, "#work-item-step-go", "disabled") == [""]
      described = "work-item-feedback-decisions-h"
      assert attr(html, "#work-item-step-go", "aria-describedby") == [described]
      assert text(html, "##{described}") == "Decisions"
      assert text(html, "#work-item-feedback-decision-2 a") == "2 Where?"
    end

    test "Approve waits for a track picked on Explore's tab, described by the line" do
      html = card(work_item(), picks_track: true, pick_first: true)

      assert text(html, "#work-item-step-line") ==
               "Pick a track and approve the proposal."

      assert attr(html, "#work-item-step-go", "disabled") == [""]
      assert attr(html, "#work-item-step-go", "aria-describedby") == ["work-item-step-line"]

      picked = card(work_item(), picks_track: true)
      assert attr(picked, "#work-item-step-go", "disabled") == []
    end

    test "on Explore's tab, the tracks sit right above Approve, as fields of the column's form" do
      offer = %{
        tracks: [
          %{id: "standard", name: "Standard", description: "Shape writes a spec.", hint: nil},
          %{
            id: "fast-track",
            name: "Fast track",
            description: "One session.",
            hint: "For a small change with no spec."
          }
        ],
        skipped: [],
        selected: "fast-track",
        picked: nil,
        proposed: "fast-track",
        reason: "A **small** change.",
        stage: "Explore"
      }

      html =
        card(work_item(),
          picks_track: true,
          track_offer: offer,
          column: column()
        )

      t = "#work-item-step-track"
      assert text(html, "#{t} legend") == "Track to run after you approve"
      assert attr(html, "#{t} input[type=radio]", "value") == ["standard", "fast-track"]

      assert attr(html, "#{t} input", "form") == [
               "work-item-feedback-stage",
               "work-item-feedback-stage"
             ]

      assert attr(html, "#{t}-fast-track input", "checked") == [""]

      # Each track: its name, the radio's label, and its description.
      assert text(html, "#{t}-standard .q-xp-track-name") == "Standard"
      assert attr(html, "#{t}-standard label", "for") == ["work-item-step-track-standard-radio"]
      assert text(html, "#{t}-standard .q-xp-track-text") == "Shape writes a spec."
      assert text(html, "#{t}-fast-track .q-xp-track-name") == "Fast track"
      assert text(html, "#{t}-fast-track .q-xp-track-text") == "One session."

      # The hint, behind an icon: a button outside the label, so a click picks no track.
      assert attr(html, "#{t}-fast-track-hint", "aria-label") == [
               "For a small change with no spec."
             ]

      assert attr(html, "#{t}-fast-track-hint", "type") == ["button"]

      # On a touch screen, the hint's tooltip shows as a term's does.
      assert count(html, "#{t}-fast-track .tooltip.term #{t}-fast-track-hint") == 1

      # Each radio is described by its description, and the proposed one by the badge too.
      assert attr(html, "#{t}-standard-radio", "aria-describedby") == [
               "work-item-step-track-standard-text"
             ]

      assert attr(html, "#{t}-fast-track-radio", "aria-describedby") == [
               "work-item-step-track-fast-track-text work-item-step-track-fast-track-proposed"
             ]

      assert count(html, "#{t}-fast-track label #{t}-fast-track-hint") == 0
      assert count(html, "#{t}-standard-hint") == 0

      # The reason, behind an icon on the badge, and no paragraph.
      assert text(html, "#{t}-fast-track-proposed") == "Proposed by Explore"

      assert attr(html, "#{t}-fast-track-proposed .badge #{t}-fast-track-reason", "aria-label") ==
               ["A small change."]

      refute html =~ "reason:"
      refute text(html, t) =~ "A small change."
      assert count(html, "#{t} ~ #work-item-feedback #work-item-step-go") == 1

      # A reader who may not approve has no tracks.
      assert count(card(work_item(), can_act: false, track_offer: offer), t) == 0
    end

    test "Approve says how many review comments it leaves unread" do
      one = card(work_item(), column: column(%{unread: 1}))
      unread = "work-item-feedback-unread"
      assert text(one, "##{unread}") == "Approve leaves 1 comment unread."
      assert attr(one, "#work-item-step-go", "aria-describedby") == [unread]

      two = card(work_item(), column: column(%{unread: 2}))
      assert text(two, "##{unread}") == "Approve leaves 2 comments unread."
    end

    test "why the last Approve was not made, under it" do
      html = card(work_item(), error: "Click Run Build again. 1 blocking finding is open.")

      assert text(html, "#work-item-step-error") ==
               "Click Run Build again. 1 blocking finding is open."

      assert attr(html, "#work-item-step-error", "role") == ["alert"]
    end
  end

  describe "step_card/1, Shape and ended" do
    test "Shape: who confirmed and when" do
      w =
        work_item(%{
          status: :shape,
          owner: %{name: "Mirek", email: "mirek@example.com", you: false},
          confirmed_by: %{name: "Mirek", email: "mirek@example.com", you: false},
          confirmed_at: ago(3 * 3600)
        })

      html = card(w)
      assert text(html, "h2") == "Shape"
      assert text(html, ".q-wi-badge") == "Ready"

      assert text(html, ".q-wi-step > p") ==
               "Mirek approved the proposal 3 hours ago. Shape is the plan and its acceptance criteria."

      mine = card(work_item(%{status: :shape, confirmed_by: @dana, confirmed_at: ago(3 * 3600)}))

      assert text(mine, ".q-wi-step > p") ==
               "You approved the proposal 3 hours ago. Shape is the plan and its acceptance criteria."
    end

    test "an ended work item has no card" do
      for status <- [:closed, :undone] do
        html = card(work_item(%{status: status, ended_by: @priya, ended_at: ago(60)}))
        assert String.trim(html) == ""
      end
    end
  end

  describe "the notices" do
    test "after the uninstall" do
      html =
        render_component(&WorkItemComponents.uninstalled_notice/1,
          integration: "GitHub",
          at: ~U[2026-10-17 11:58:00Z],
          now: @now
        )

      assert text(html, "p:first-of-type") ==
               "The GitHub installation ended on 17 Oct, when GitHub reported it gone."

      assert html =~
               "This work item stays in Qory Apiary. Qory no longer changes anything on the ticket, and the ticket is no longer in the Backlog."
    end

    test "the close question, and after the uninstall" do
      html = render_component(&WorkItemComponents.close_question/1, number: 88)

      assert text(html, "#work-item-close-question") == "Close work item #88?"

      assert text(html, "#work-item-close-sub") ==
               "To bring it back, use Take in again in the Backlog."

      assert text(html, "#work-item-close-go") == "Close work item"
      assert attr(html, "#work-item-close-go", "phx-click") == ["close"]
      assert attr(html, "#work-item-close-go", "phx-value-number") == ["88"]
      assert text(html, "#work-item-close-cancel") == "Cancel"

      # No line where Take in again cannot bring it back: the question alone.
      for which <- [:uninstalled, :backlog_off, :test] do
        alone =
          render_component(&WorkItemComponents.close_question/1, [{which, true}, number: 88])

        assert text(alone, "#work-item-close-question") == "Close work item #88?"
        assert text(alone, "#work-item-close-sub") == "", "#{which}"
        assert text(alone, "#work-item-close-go") == "Close work item"
        assert text(alone, "#work-item-close-cancel") == "Cancel"
      end
    end

    test "the line of the points that wait, its number with separators" do
      for {count, line} <- [{1, "Waits for you: 1 point"}, {1_234, "Waits for you: 1,234 points"}] do
        html =
          render_component(&WorkItemComponents.waits_line/1, count: count, path: "/w/explore")

        assert text(html, "#work-item-stage-waits") == line
      end
    end

    defp ended(status, by, at, extra \\ []) do
      w =
        work_item(%{
          number: 64,
          status: status,
          stage: :confirm,
          ended_by: by,
          ended_at: at
        })

      render_component(
        &WorkItemComponents.end_notice/1,
        Keyword.merge(
          [
            work_item: w,
            integration: "GitHub",
            again_path: "/8wonders/main/backlog?ticket=tk_01j9z7",
            now: @now
          ],
          extra
        )
      )
    end

    test "closed: who and on which day, the ticket's state, and Take in again" do
      html =
        ended(
          :closed,
          %{name: "Mirek", email: "mirek@example.com", you: false},
          ~U[2026-10-12 10:07:00Z]
        )

      assert text(html, "#work-item-ended-line") == "Mirek closed this work item on 12 Oct."

      assert words(html) =~
               "The ticket is still open on GitHub with the label that Qory Apiary added. To bring the work item back, use Take in again."

      assert text(html, "#work-item-ended-again") == "Take in again"

      assert attr(html, "#work-item-ended-again", "href") == [
               "/8wonders/main/backlog?ticket=tk_01j9z7"
             ]

      mine = ended(:closed, @dana, ~U[2026-10-12 10:07:00Z])
      assert text(mine, "#work-item-ended-line") == "You closed this work item on 12 Oct."
    end

    test "undone by the reader" do
      html = ended(:undone, @dana, ago(5))

      assert text(html, "#work-item-ended-line") ==
               "You undid the take in just now, before Explore started."

      assert words(html) =~
               "Qory Apiary removed its label from the ticket and left its comment. To bring the work item back, use Take in again."

      assert count(html, "#work-item-ended-again") == 1
    end

    test "undone by another member: who and when, what it left, and Take in again" do
      html = ended(:undone, @priya, ago(5))

      assert text(html, "#work-item-ended-line") ==
               "Priya undid the take in just now, before Explore started."

      assert words(html) =~
               "Qory Apiary removed its label from the ticket and left its comment. To bring the work item back, use Take in again."

      assert count(html, "#work-item-ended-again") == 1
    end

    test "after the uninstall: the first line alone, and no Take in again" do
      for {status, by, line} <- [
            {:closed, %{name: "Mirek", email: "mirek@example.com", you: false},
             "Mirek closed this work item on 12 Oct."},
            {:undone, @dana, "You undid the take in 5 days ago, before Explore started."},
            {:undone, @priya, "Priya undid the take in"}
          ] do
        html = ended(status, by, ~U[2026-10-12 10:07:00Z], uninstalled: true)
        assert text(html, "#work-item-ended-line") =~ line
        assert count(html, ".q-wi-grow > p") == 1
        assert count(html, "#work-item-ended-again") == 0
        refute html =~ "Take in again"
      end
    end

    test "while the repository keeps its tickets out of the Backlog: the first line alone, and no Take in again" do
      for {status, by, line} <- [
            {:closed, %{name: "Mirek", email: "mirek@example.com", you: false},
             "Mirek closed this work item on 12 Oct."},
            {:undone, @dana, "You undid the take in 5 days ago, before Explore started."}
          ] do
        html =
          ended(status, by, ~U[2026-10-12 10:07:00Z],
            backlog_off: true,
            again_path: "/8wonders/main/backlog?ticket=tk_01j9z7"
          )

        assert text(html, "#work-item-ended-line") =~ line
        assert count(html, ".q-wi-grow > p") == 1
        assert count(html, "#work-item-ended-again") == 0
        refute html =~ "Take in again"
      end
    end

    test "a live work item has no end notice" do
      html =
        render_component(&WorkItemComponents.end_notice/1,
          work_item: work_item(),
          integration: "GitHub"
        )

      assert String.trim(html) == ""
    end
  end

  defp details(w, extra \\ []) do
    render_component(
      &WorkItemComponents.work_item_details/1,
      Keyword.merge([work_item: w, ticket: ticket(), integration: "GitHub", now: @now], extra)
    )
  end

  describe "work_item_details/1" do
    test "the facts, the reader the owner" do
      html = details(work_item())

      assert text(html, "#work-item-details-toggle .q-wi-dtoggle-t") == "Details"

      assert text(html, "#work-item-details-toggle .q-wi-dtoggle-s") ==
               "You own it · G #1204"

      assert attr(html, "#work-item-details-toggle", "aria-expanded") == ["false"]
      assert attr(html, "#work-item-details-toggle", "aria-controls") == ["work-item-details"]
      assert text(html, "h2") == "Details"

      assert texts(html, "dt") ==
               ["Owner", "Ticket", "Collection", "Taken in", "Attempts"]

      assert text(html, "#work-item-details-owner .sr-only") == "dana@example.com (you)"
      assert text(html, "#work-item-details-owner abbr span[aria-hidden]") == "D"
      assert attr(html, "#work-item-details-owner abbr", "data-tip") == ["dana@example.com (you)"]
      assert count(html, "#work-item-details-owner abbr .bg-primary-soft") == 1
      assert text(html, "#work-item-details-owner > span[aria-hidden]") == "(you)"
      refute html =~ "Dana"
      assert text(html, "#work-item-details-ticket a") == "#1204 (opens in a new tab)"
      assert attr(html, "#work-item-details-ticket a", "href") == [@url]

      assert text(html, "#work-item-details-ticket .q-wi-sub") ==
               "On GitHub · Priya filed it 3 Oct 2026"

      assert text(html, "#work-item-details-repository") == "acme/shop"
      assert text(html, "#work-item-details-taken-in") == "14 Oct, by Lea"
      assert count(html, "#work-item-details-instruction") == 0
      refute html =~ "Check the rounding in the basket"
      assert text(html, "#work-item-details-runs") == "1 attempt · latest Attempt 1, ended"
      assert attr(html, "#work-item-details-runs a", "href") == ["/8wonders/main/runs/14"]
    end

    test "its change requests, after its ticket; none for a test work item" do
      groups = [
        %{
          heading: "example/shop",
          lines: [
            %{
              id: "cr_0000000000000001",
              ref: "#31",
              url: "https://code.example.com/example/shop/pull/31",
              state: :open,
              checks: nil,
              behind: false
            }
          ]
        }
      ]

      html = details(work_item(), change_requests: groups)

      assert texts(html, "dt") ==
               ["Owner", "Ticket", "Change requests", "Collection", "Taken in", "Attempts"]

      assert text(html, "#work-item-details-change-requests .q-cr-place") == "example/shop"
      assert text(html, "#work-item-details-change-requests a bdi") == "#31"

      html = details(work_item(%{test: true}), change_requests: groups)
      refute "Change requests" in texts(html, "dt")
    end

    test "another owner; taken in by the reader; no instruction; runs, one running" do
      w =
        work_item(%{
          owner: @priya,
          taken_in_by: @dana,
          first_instruction: nil,
          runs: %{
            latest: %{id: "01a9e3c7", number: 15, attempt: 2, path: nil},
            count: 2,
            running: 1
          }
        })

      html = details(w)
      assert text(html, "#work-item-details-owner") == "Ppriya@example.com"
      assert attr(html, "#work-item-details-owner abbr", "data-tip") == ["priya@example.com"]
      assert attr(html, "#work-item-details-toggle abbr", "tabindex") == []
      refute html =~ "(you)"

      assert text(html, "#work-item-details-toggle .q-wi-dtoggle-s") ==
               "Ppriya@example.com owns it · G #1204"

      assert text(html, "#work-item-details-taken-in") == "14 Oct, by you"
      assert text(html, "#work-item-details-runs") == "2 attempts · latest Attempt 2, 1 running"
    end

    test "Taken in and the end row are one line: the time and the words after it in one element" do
      w = work_item(%{status: :closed, ended_by: @dana, ended_at: ~U[2026-10-12 10:07:00Z]})
      html = details(w, work_item: %{w | taken_in_by: @dana})

      for {id, line} <- [
            {"#work-item-details-taken-in", "14 Oct, by you"},
            {"#work-item-details-ended", "12 Oct, by you"}
          ] do
        assert count(html, "#{id} > *") == 1, id
        assert count(html, "#{id} > span > time") == 1, id
        assert text(html, "#{id} > span") == line, id
        assert html |> query(id) |> LazyHTML.text() |> String.trim() == line, id
      end
    end

    test "has no row for a first instruction, whatever the work item has" do
      for instruction <- [nil, "", "Check the rounding."] do
        html = details(work_item(%{first_instruction: instruction}))
        refute "First instruction" in texts(html, "dt")
        assert count(html, "#work-item-details-instruction") == 0
      end
    end

    test "no runs yet" do
      html = details(work_item(%{runs: nil}))
      assert text(html, "#work-item-details-runs") == "None yet"
    end

    test "after the uninstall" do
      html = details(work_item(), uninstalled: true)

      assert text(html, "#work-item-details-ticket .q-wi-sub") ==
               "On GitHub, no longer connected · Priya filed it 3 Oct 2026"
    end

    test "ended: how, when and by whom" do
      for {status, by, row} <- [
            {:closed, %{name: "Mirek", email: "mirek@example.com", you: false},
             "Closed 12 Oct, by Mirek"},
            {:undone, @dana, "Undone 12 Oct, by you"}
          ] do
        html =
          details(work_item(%{status: status, ended_by: by, ended_at: ~U[2026-10-12 10:07:00Z]}))

        [dt | _] = html |> query("dt") |> Enum.reverse()
        assert LazyHTML.text(dt) <> " " <> text(html, "#work-item-details-ended") == row
      end
    end
  end

  describe "work_item_tabs/1" do
    test "Ticket and Thread, named for the work item, with the comments' count" do
      html =
        render_component(&WorkItemComponents.work_item_tabs/1,
          number: 88,
          current: :thread,
          ticket_path: "/8wonders/main/work/88",
          explore_path: "/8wonders/main/work/88/explore",
          thread_path: "/8wonders/main/work/88/thread",
          comment_count: 3
        )

      assert attr(html, "nav", "aria-label") == ["Work item #88"]
      assert text(html, "#work-item-tabs-ticket") == "Ticket"
      assert attr(html, "#work-item-tabs-ticket", "href") == ["/8wonders/main/work/88"]
      assert text(html, "#work-item-tabs-thread") == "Thread 3"
      assert attr(html, "#work-item-tabs-thread", "href") == ["/8wonders/main/work/88/thread"]
      assert attr(html, "#work-item-tabs-thread", "aria-current") == ["page"]

      none =
        render_component(&WorkItemComponents.work_item_tabs/1,
          number: 88,
          current: :ticket,
          ticket_path: "/8wonders/main/work/88",
          explore_path: "/8wonders/main/work/88/explore",
          thread_path: "/8wonders/main/work/88/thread"
        )

      assert text(none, "#work-item-tabs-thread") == "Thread"
    end
  end

  defp comments do
    [
      %{
        public_id: "tc_01",
        author: "Mirek",
        at: ago(86_400),
        body: "One rounding function.",
        format: "markdown"
      },
      %{
        public_id: "tc_02",
        author: "Priya",
        at: ago(12 * 60),
        body: "Round the sum.",
        format: "text"
      }
    ]
  end

  defp ticket_tab(extra \\ []) do
    render_component(
      &WorkItemComponents.ticket_tab/1,
      Keyword.merge(
        [
          work_item: work_item(),
          ticket: ticket(),
          comments: comments(),
          integration: "GitHub",
          now: @now
        ],
        extra
      )
    )
  end

  describe "ticket_tab/1" do
    test "the ticket as the integration sent it" do
      html = ticket_tab()

      assert text(html, ".q-wi-key") == "G acme/shop#1204"
      assert attr(html, ".q-wi-key span[title]", "title") == ["acme/shop#1204"]
      assert attr(html, ".q-wi-key .q-bl-tile", "aria-label") == ["GitHub"]

      assert text(html, ".q-wi-tkt-filed") ==
               "Priya filed this 3 Oct 2026 · updated 12 minutes ago"

      assert text(html, "#work-item-ticket-out") =~ "Open on GitHub"
      assert attr(html, "#work-item-ticket-out", "href") == [@url]
      assert text(html, ".q-wi-facts") == "Labels bug, checkout"
      assert text(html, "#work-item-ticket-text-show-written") == "Show as written"
      assert html =~ "SAVE10"

      assert text(html, "#work-item-ticket-comments-h") == "6 comments on the ticket"
      assert text(html, "#work-item-ticket-earlier") == "Show 4 earlier comments"
      assert attr(html, "#work-item-ticket-earlier", "phx-click") == ["show_earlier_comments"]
      assert count(html, ".q-wi-cmt") == 2
      assert text(html, "#work-item-ticket-comment-tc_02 .q-wi-who") =~ "Priya"
      assert text(html, "#work-item-ticket-comment-tc_02-text") == "Round the sum."
      assert count(html, "#work-item-ticket-stale") == 0
    end

    test "one comment, and one earlier comment" do
      one = ticket_tab(ticket: ticket(%{comment_count: 1}), comments: Enum.take(comments(), 1))
      assert text(one, "#work-item-ticket-comments-h") == "1 comment on the ticket"
      assert count(one, "#work-item-ticket-earlier") == 0

      two = ticket_tab(ticket: ticket(%{comment_count: 2}), comments: Enum.take(comments(), -1))
      assert text(two, "#work-item-ticket-comments-h") == "2 comments on the ticket"
      assert text(two, "#work-item-ticket-earlier") == "Show 1 earlier comment"
    end

    test "every comment shown: no earlier comments; no labels: no Labels" do
      html = ticket_tab(ticket: ticket(%{comment_count: 2, labels: []}))
      assert count(html, "#work-item-ticket-earlier") == 0
      assert count(html, ".q-wi-facts") == 0
    end

    test "after the uninstall: when it was last sent, and no longer kept current" do
      html = ticket_tab(uninstalled: true, ticket: ticket(%{received_at: ago(120)}))

      assert text(html, "#work-item-ticket-stale") ==
               "GitHub last sent this ticket 2 minutes ago. Qory Apiary no longer updates it."
    end
  end

  # The Thread line's words as drawn: the ref's box is inline-flex, so the space the
  # external link's markup leaves after it is not drawn before the "." that follows.
  defp line(html), do: html |> text("p:first-child") |> String.replace(~r/\s+\./, ".")

  defp event(extra) do
    render_component(
      &WorkItemComponents.thread_event/1,
      Keyword.merge(
        [id: "ev-1", at: ~U[2026-10-14 11:24:00Z], integration: "GitHub", now: @now],
        extra
      )
    )
  end

  describe "thread_event/1" do
    test "taken in, with its time, and the first instruction under it" do
      html =
        event(
          kind: :taken_in,
          actor: @lea,
          owner: @lea,
          key: "#1204",
          url: @url,
          integration: "GitHub",
          first_instruction: "Check the rounding."
        )

      assert line(html) =~ "Lea took this in from G #1204"
      assert attr(html, ".q-wi-ev-ref .q-bl-tile", "aria-label") == ["GitHub"]
      assert attr(html, ".q-wi-ev-ref a", "href") == [@url]
      assert attr(html, ".q-wi-ev-ref a", "target") == ["_blank"]
      assert attr(html, ".q-wi-ev-ref a", "rel") == ["noopener noreferrer nofollow"]
      assert text(html, ".q-wi-ev-ref a") =~ "(opens in a new tab)"
      assert text(html, ".q-wi-when") == "14 Oct, 11:24"
      assert text(html, ".q-wi-q") == "First instruction: Check the rounding."
    end

    test "taken in: a ticket url that may not be a link is the key as text" do
      html =
        event(
          kind: :taken_in,
          actor: @lea,
          owner: @lea,
          key: "#1204",
          url: "http://example.com/acme/shop/issues/1204",
          integration: "GitHub"
        )

      assert count(html, "a") == 0
      assert text(html, ".q-wi-ev-ref") == "G #1204"
    end

    test "taken in: an empty or blank first instruction is none" do
      for blank <- ["", "   ", "\n\t "] do
        html =
          event(
            kind: :taken_in,
            actor: @lea,
            owner: @lea,
            key: "#1204",
            integration: "GitHub",
            first_instruction: blank
          )

        assert count(html, ".q-wi-q") == 0
        refute html =~ "First instruction"
      end
    end

    test "taken in: the owner is another person by id, not by name" do
      taker = %{id: "pr_priya_a", name: "Priya", email: "priya@example.com", you: false}
      namesake = %{id: "pr_priya_b", name: "Priya", email: "priya@example.com", you: false}

      for {owner, expected} <- [
            {namesake, "Priya took this in from G #1204. Priya owns it"},
            {%{taker | name: "Priya A."}, "Priya took this in from G #1204"}
          ] do
        html = event(kind: :taken_in, actor: taker, owner: owner, key: "#1204")
        assert line(html) == expected <> " 14 Oct, 11:24"
      end

      same = event(kind: :taken_in, actor: taker, owner: taker, key: "#1204")
      assert line(same) == "Priya took this in from G #1204 14 Oct, 11:24"
    end

    test "taken in: every owner and reader form" do
      for {actor, owner, expected} <- [
            {@dana, @dana, "You took this in from G #1204"},
            {@lea, @dana, "Lea took this in from G #1204. You own it"},
            {@lea, @priya, "Lea took this in from G #1204. Priya owns it"},
            {@dana, @priya, "You took this in from G #1204. Priya owns it"}
          ] do
        html = event(kind: :taken_in, actor: actor, owner: owner, key: "#1204")
        assert line(html) == expected <> " 14 Oct, 11:24"
      end
    end

    test "closed and undone" do
      assert text(event(kind: :closed, actor: @priya), "p") =~ "Priya closed this work item"
      assert text(event(kind: :closed, actor: @dana), "p") =~ "You closed this work item"

      assert text(event(kind: :undone, actor: @dana), "p") =~
               "You undid the take in, before Explore started"

      assert text(event(kind: :undone, actor: @priya), "p") =~
               "Priya undid the take in, before Explore started"
    end
  end

  defp comment(author, extra \\ []) do
    render_component(
      &WorkItemComponents.thread_comment/1,
      Keyword.merge(
        [
          id: "comment-cm_01",
          comment: %{
            public_id: "cm_01",
            author: author,
            at: ~U[2026-10-14 11:34:00Z],
            body: "Wrong work item, sorry: this note was for #94.\n<b>not bold</b>"
          },
          now: @now
        ],
        extra
      )
    )
  end

  describe "thread_comment/1" do
    test "shown: who and when, its text as written, escaped; More for the reader's" do
      html = comment(@dana, can_delete: true)

      assert count(html, ".q-wi-box-h b") == 0
      assert attr(html, ".q-wi-cm > abbr", "data-tip") == ["dana@example.com (you)"]
      assert text(html, ".q-wi-cm > abbr span[aria-hidden]") == "D"
      assert text(html, ".q-wi-box-h time") == "14 Oct, 11:34"
      assert text(html, "#comment-cm_01-body") =~ "Wrong work item, sorry"
      assert html =~ "&lt;b&gt;not bold&lt;/b&gt;"
      assert attr(html, "#comment-cm_01-more-button", "aria-label") == ["More for your comment"]
      assert attr(html, "#comment-cm_01-more-button", "title") == ["More"]
      assert text(html, "#comment-cm_01-delete") == "Delete comment"
      assert attr(html, "#comment-cm_01-delete", "phx-click") == ["ask_delete_comment"]
      assert attr(html, "#comment-cm_01-delete", "phx-value-comment") == ["cm_01"]
    end

    test "another's: More names whose; without the right to delete, no More" do
      html = comment(@lea, can_delete: true)
      assert attr(html, "#comment-cm_01-more-button", "aria-label") == ["More for Lea's comment"]
      assert count(comment(@lea), "#comment-cm_01-more") == 0
    end

    test "asking: the question under the comment, in both forms" do
      mine = comment(@dana, can_delete: true, state: :asking)
      assert text(mine, "#comment-cm_01-confirm-question") == "Delete your comment?"

      assert text(mine, "#comment-cm_01-confirm-sub") ==
               "The comment leaves the Thread for everyone. A line in its place shows that you deleted it."

      assert text(mine, "#comment-cm_01-confirm-go") == "Delete comment"
      assert attr(mine, "#comment-cm_01-confirm-go", "phx-click") == ["delete_comment"]
      assert attr(mine, "#comment-cm_01-confirm-go", "phx-value-comment") == ["cm_01"]
      assert text(mine, "#comment-cm_01-confirm-cancel") == "Cancel"
      assert count(mine, "#comment-cm_01-more") == 0

      theirs = comment(@lea, can_delete: true, state: :asking)
      assert text(theirs, "#comment-cm_01-confirm-question") == "Delete Lea's comment?"
    end

    test "deleted: who deleted it and when, in its place" do
      for {by, line} <- [{@dana, "Comment deleted by you"}, {@priya, "Comment deleted by Priya"}] do
        html = comment(@dana, state: :deleted, deleted_by: by, deleted_at: ago(5))
        assert text(html, "p") == line <> " 5 seconds ago"
        refute html =~ "Wrong work item"
        assert count(html, "li#comment-cm_01") == 1
      end
    end
  end

  describe "composer/1" do
    test "its label and placeholder, its line, and Comment" do
      html =
        render_component(&WorkItemComponents.composer/1,
          number: 88,
          workspace: "Main",
          reader: "Dana"
        )

      assert attr(html, "form", "phx-submit") == ["comment"]
      assert attr(html, "form", "novalidate") != []
      assert text(html, "label") == "Comment on work item #88"
      assert attr(html, "textarea", "placeholder") == ["Comment on work item #88"]
      assert attr(html, "textarea", "name") == ["body"]
      assert html =~ "Members of Main see this. Qory Apiary posts nothing to the ticket."
      assert text(html, "button[type=submit]") == "Comment"
      assert attr(html, "textarea", "maxlength") == ["4000"]
      assert attr(html, "textarea", "aria-invalid") == []
      refute html =~ "q-xp-err"
    end

    test "a draft is kept, with the words of what was wrong with it" do
      for {error, words} <- [
            {{:too_long, 4000}, "Write at most 4,000 characters."},
            {:characters, "Remove the control or invisible characters."}
          ] do
        html =
          render_component(&WorkItemComponents.composer/1,
            number: 88,
            workspace: "Main",
            reader: "Dana",
            value: "Sam, does the\nmobile app round the same way?",
            error: error
          )

        assert text(html, "textarea") == "Sam, does the mobile app round the same way?"
        assert text(html, "#work-item-composer-error") == words
        assert attr(html, "textarea", "aria-describedby") == ["work-item-composer-error"]
        assert attr(html, "textarea", "aria-invalid") == ["true"]
      end
    end

    test "a blank text has no words" do
      html =
        render_component(&WorkItemComponents.composer/1,
          number: 88,
          workspace: "Main",
          reader: "Dana",
          error: :blank
        )

      refute html =~ "work-item-composer-error"
      assert attr(html, "textarea", "aria-invalid") == []
    end
  end

  describe "the frame and the Thread" do
    test "the rail is named for the work item" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <WorkItemComponents.work_item_frame label="Work item #88">
          <:header>
            <p>head</p>
          </:header>
          <:rail>
            <p>rail</p>
          </:rail>
          <:body>
            <WorkItemComponents.thread>
              <li>one</li>
            </WorkItemComponents.thread>
          </:body>
        </WorkItemComponents.work_item_frame>
        """)

      assert attr(html, "aside", "aria-label") == ["Work item #88"]
      assert attr(html, "ol.q-wi-tl", "aria-label") == ["Thread"]
    end
  end

  describe "the ticket's key" do
    test "is drawn beside the integration's mark wherever it is shown" do
      thread =
        event(
          kind: :taken_in,
          actor: @lea,
          owner: @lea,
          key: "#1204",
          url: @url,
          integration: "GitHub"
        )

      row =
        render_component(&ApiaryWeb.WorkItemListComponents.work_item_row/1,
          id: "work-item-88",
          work_item: work_item(),
          integration: "GitHub",
          navigate: "/8wonders/main/work/88",
          now: @now
        )

      for {where, html, selector, drawn} <- [
            {"the header", header(work_item()), "a.q-wi-ref", "G #1204"},
            {"the Details row", details(work_item()), "#work-item-details-ticket .q-wi-l1",
             "G #1204"},
            {"the Details fold", details(work_item()), ".q-wi-dtoggle-s .q-wi-refm", "G #1204"},
            {"the Ticket tab", ticket_tab(), ".q-wi-key", "G acme/shop#1204"},
            {"the Thread", thread, ".q-wi-ev-ref", "G #1204"},
            {"the list row", row, ".q-wl-tk", "G #1204"}
          ] do
        assert text(html, selector) =~ drawn, where
        assert attr(html, "#{selector} .q-bl-tile", "aria-label") == ["GitHub"], where

        keys = html |> words() |> String.split("#1204") |> length()
        marks = count(html, ".q-bl-tile")
        assert keys - 1 == marks, "#{where}: every key beside a mark"
      end
    end

    test "without a key, none is drawn, and the ref never is" do
      w = work_item(%{key: nil})

      header = header(w)
      assert text(header, "a.q-wi-ref") == "G (opens in a new tab)"
      assert attr(header, "a.q-wi-ref", "title") == ["Open acme/shop on GitHub"]

      details = details(w)
      assert text(details, "#work-item-details-toggle .q-wi-dtoggle-s") == "You own it · G"
      assert text(details, "#work-item-details-ticket .q-wi-l1") == "G"
      assert count(details, "#work-item-details-ticket a") == 0

      # The full form is the collection's title alone, as the Backlog's ticket head has it.
      tab = ticket_tab(work_item: w)
      assert text(tab, ".q-wi-key") == "G acme/shop"

      thread =
        event(kind: :taken_in, actor: @lea, owner: @lea, key: nil, url: @url)

      assert line(thread) == "Lea took this in from G 14 Oct, 11:24"
      assert count(thread, "a") == 0

      for html <- [header, details, tab, thread] do
        refute html =~ "#1204"
        refute html =~ "123456"
      end
    end

    test "the ticket's ref at the source is never in the page" do
      for w <- [work_item(), work_item(%{key: nil})] do
        html =
          Enum.join([
            header(w),
            track(w),
            card(w),
            details(w),
            ticket_tab(work_item: w),
            event(kind: :taken_in, actor: @lea, owner: @dana, key: w.key, url: @url),
            render_component(&ApiaryWeb.WorkItemListComponents.work_item_row/1,
              id: "work-item-88",
              work_item: w,
              integration: "GitHub",
              navigate: "/8wonders/main/work/88",
              now: @now
            )
          ])

        refute html =~ "123456"
        refute html =~ @ref
      end
    end

    test "is never in a DOM id, a phx-value or a path of Qory Apiary's" do
      w = work_item()
      queued = work_item(%{status: :queued, taken_in_by: @dana, taken_in_at: ago(5)})

      html =
        Enum.join([
          header(w),
          track(w),
          card(w),
          card(queued),
          render_component(&WorkItemComponents.close_question/1, number: 88),
          ended(:closed, @priya, ago(60)),
          details(w),
          ticket_tab(),
          event(
            kind: :taken_in,
            actor: @lea,
            owner: @dana,
            key: "#1204",
            url: @url,
            integration: "GitHub"
          ),
          comment(@dana, can_delete: true),
          comment(@dana, can_delete: true, state: :asking)
        ])

      nodes = query(html, "*")

      values =
        for node <- nodes,
            {name, value} <- node |> LazyHTML.attributes() |> List.first([]),
            name == "id" or name == "href" or String.starts_with?(name, "phx-value-") or
              String.starts_with?(name, "data-copy"),
            do: {name, value}

      assert Enum.any?(values, &match?({"phx-value-number", "88"}, &1))

      for {name, value} <- values do
        refute value =~ "acme/shop#1204", "#{name}=#{value}"
        refute value =~ "%231204", "#{name}=#{value}"

        if value =~ "1204",
          do: assert({name, value} == {"href", @url}, "#{name}=#{value}")
      end
    end
  end

  test "the module's docs are hidden from the documentation" do
    assert {:docs_v1, _anno, :elixir, _format, :hidden, _meta, _docs} =
             Code.fetch_docs(WorkItemComponents)

    assert {:docs_v1, _anno, :elixir, _format, :hidden, _meta, _docs} =
             Code.fetch_docs(ApiaryWeb.WorkItemListComponents)
  end

  describe "a source's words for its items" do
    # A page about one item names it by its source's word; "ticket" where it names none.
    @bug %{one: "bug", other: "bugs"}

    test "the step card and its Undo line" do
      html = card(queued(@dana, ago(5)) |> Map.put(:taken_in_comment, true), item_noun: @bug)

      assert text(html, ".q-wi-icon-line") ==
               "When Explore starts, it reads the bug and writes a proposal."

      assert text(html, "#work-item-step-undo-line") ==
               "You took this in just now. Until Explore starts, you can undo the take in: Qory Apiary removes its label from the bug, and your comment stays."
    end

    test "the notices, the close question and the end notice" do
      gone =
        render_component(&WorkItemComponents.uninstalled_notice/1,
          integration: "GitHub",
          at: ~U[2026-10-17 11:58:00Z],
          item_noun: @bug,
          now: @now
        )

      assert gone =~
               "This work item stays in Qory Apiary. Qory no longer changes anything on the bug, and the bug is no longer in the Backlog."

      ended =
        ended(
          :closed,
          %{name: "Mirek", email: "mirek@example.com", you: false},
          ~U[2026-10-12 10:07:00Z],
          item_noun: @bug
        )

      assert words(ended) =~
               "The bug is still open on GitHub with the label that Qory Apiary added. To bring the work item back, use Take in again."
    end

    test "Details names its collection by its source's word, its first letter in upper case" do
      w = Map.put(work_item(), :repository, "Shop board")
      html = details(w, collection_noun: %{one: "project", other: "projects"})

      assert texts(html, "dt") ==
               ["Owner", "Ticket", "Project", "Taken in", "Attempts"]

      assert text(html, "#work-item-details-repository") == "Shop board"
    end

    test "Details and the first tab name it by the word, its first letter in upper case" do
      assert texts(details(work_item(), item_noun: @bug), "dt") ==
               ["Owner", "Bug", "Collection", "Taken in", "Attempts"]

      tabs =
        render_component(&WorkItemComponents.work_item_tabs/1,
          number: 88,
          current: :ticket,
          ticket_path: "/8wonders/main/work/88",
          explore_path: "/8wonders/main/work/88/explore",
          thread_path: "/8wonders/main/work/88/thread",
          item_noun: %{one: "user story", other: "user stories"}
        )

      assert text(tabs, "#work-item-tabs-ticket") == "User story"
    end

    test "the Ticket tab and the composer" do
      html = ticket_tab(item_noun: @bug, ticket: ticket(%{body: nil}))
      assert text(html, "#work-item-ticket-comments-h") == "6 comments on the bug"
      assert html =~ "The bug has no description."

      stale = ticket_tab(item_noun: @bug, uninstalled: true)
      assert text(stale, "#work-item-ticket-stale") =~ "GitHub last sent this bug "

      composer =
        render_component(&WorkItemComponents.composer/1,
          number: 88,
          workspace: "Main",
          reader: "Dana",
          item_noun: @bug
        )

      assert composer =~ "Members of Main see this. Qory Apiary posts nothing to the bug."
    end
  end

  describe "a close by the instance" do
    defp by_instance(reason, extra \\ %{}) do
      work_item(
        Map.merge(
          %{
            number: 64,
            status: :closed,
            stage: :confirm,
            ended_by: nil,
            ended_reason: reason,
            ended_at: ~U[2026-10-12 10:07:00Z]
          },
          extra
        )
      )
    end

    test "when its integration was removed: the status, the end line, Details and the Thread say so" do
      w = by_instance(:adapter_removed)

      status = render_component(&WorkItemComponents.work_item_status/1, work_item: w)
      assert text(status, ".q-wi-st") == "Closed when its integration was removed"
      assert attr(status, ".q-wi-mk", "class") == ["q-wi-mk q-wi-mk-closed"]

      notice =
        render_component(&WorkItemComponents.end_notice/1,
          work_item: w,
          integration: "GitHub",
          backlog_off: true,
          now: @now
        )

      assert text(notice, "#work-item-ended-line") ==
               "Qory Apiary closed this work item on 12 Oct, when its integration was removed."

      assert count(notice, "#work-item-ended-again") == 0

      html = details(w)
      [dt | _] = html |> query("dt") |> Enum.reverse()
      assert LazyHTML.text(dt) == "Closed"

      assert text(html, "#work-item-details-ended") ==
               "Closed 12 Oct, when its integration was removed"

      thread = event(kind: :closed, actor: nil, reason: :adapter_removed)
      assert line(thread) == "Closed when its integration was removed 14 Oct, 11:24"
    end

    for {reason, words} <- [
          last_stage_done: "Every stage done",
          ticket_closed: "Closed when its ticket closed"
        ] do
      test "for #{reason}: the status, the end line, Details and the Thread say so" do
        w = by_instance(unquote(reason))
        words = unquote(words)

        status = render_component(&WorkItemComponents.work_item_status/1, work_item: w)
        assert text(status, ".q-wi-st") == words

        notice =
          render_component(&WorkItemComponents.end_notice/1,
            work_item: w,
            integration: "GitHub",
            backlog_off: true,
            now: @now
          )

        assert text(notice, "#work-item-ended-line") == words
        assert count(notice, "#work-item-ended-again") == 0

        assert text(details(w), "#work-item-details-ended") == words

        thread = event(kind: :closed, actor: nil, reason: unquote(reason))
        assert line(thread) == words <> " 14 Oct, 11:24"
      end
    end

    test "for a reason without words, or none: those parts draw nothing, and nothing fails" do
      for reason <- [nil, :unknown] do
        w = by_instance(reason)

        status = render_component(&WorkItemComponents.work_item_status/1, work_item: w)
        assert text(status, ".q-wi-st") == ""
        assert attr(status, ".q-wi-mk", "class") == ["q-wi-mk q-wi-mk-closed"]

        notice =
          render_component(&WorkItemComponents.end_notice/1,
            work_item: w,
            integration: "GitHub",
            backlog_off: true,
            now: @now
          )

        assert count(notice, "#work-item-ended") == 0

        html = details(w)
        assert count(html, "#work-item-details-ended") == 0
        refute html =~ "integration was removed"

        assert event(kind: :closed, actor: nil, reason: nil) == ""
      end
    end

    test "Details without the ticket's record: its key, and no line under it" do
      html = details(work_item(), ticket: nil)
      assert text(html, "#work-item-details-ticket a") == "#1204 (opens in a new tab)"
      assert count(html, "#work-item-details-ticket .q-wi-sub") == 0
    end
  end

  describe "a source's text, as a page shows it" do
    test "the title, the key, the collection, the filer, an author and a label: no invisible character, each isolated" do
      w =
        work_item(%{
          title: "Totals \u202Eoff\u202C by a cent",
          key: "#12\u200B04",
          repository: "acme/\u2066shop"
        })

      head = header(w)
      assert text(head, "h1") == "Totals off by a cent#88"
      assert count(head, "h1 bdi") == 1
      assert text(head, "a.q-wi-ref bdi") == "#1204"
      assert attr(head, "a.q-wi-ref", "title") == ["Open acme/shop#1204 on GitHub"]

      html = details(w, ticket: ticket(%{filer: %{name: "Pri\u202Eya"}}))
      assert text(html, "#work-item-details-repository bdi") == "acme/shop"
      assert text(html, "#work-item-details-ticket .q-wi-sub") =~ "Priya filed it"
      refute html =~ "\u202E"

      tab =
        ticket_tab(
          ticket: ticket(%{filer: %{name: "Pri\u202Eya"}, labels: ["bu\u200Bg"]}),
          comments: [hd(comments()) |> Map.put(:author, "Mi\u202Erek")]
        )

      refute tab =~ "\u202E"
      refute tab =~ "\u200B"
      assert tab =~ "Mirek"
    end

    test "a title with nothing left to show is none: the number alone" do
      html = header(work_item(%{title: "\u202E\u200B\u2066"}))
      assert text(html, "h1") == "#88"
      assert count(html, "h1 bdi") == 0
    end
  end
end
