defmodule ApiaryWeb.OutputComponentsTest do
  # The output frame and the output block (`ApiaryWeb.OutputComponents`), drawn from rows as
  # `Apiary.OutputVersions` returns them: one widget for each primitive, the Delivered row with
  # each result, the Applied table, and the sentence for a version that was not sent.
  use ApiaryWeb.ConnCase, async: true

  import Phoenix.Component, only: [sigil_H: 2]
  import Phoenix.LiveViewTest

  alias ApiaryWeb.OutputComponents

  @commit String.duplicate("a1", 20)

  defp row(entries, overrides \\ %{}) do
    Map.merge(
      %{
        id: "av_1",
        number: 1,
        type: "reply",
        run: 2,
        attempt: 3,
        run_id: "rn_1",
        workspace_id: "ws",
        stage_id: "st_1",
        at: ~U[2026-11-20 04:33:51Z],
        approved: false,
        rows: entries,
        target: "northwind/returns",
        system: "help.example.com",
        delivery: nil,
        delivery_adapter_id: nil,
        unsent: false,
        path: nil
      },
      overrides
    )
  end

  defp entry(title, primitive, value), do: %{title: title, primitive: primitive, value: value}

  defp block(row, opts \\ []) do
    render_component(&OutputComponents.block/1,
      id: "out",
      row: row,
      type: "reply",
      names: Keyword.get(opts, :names, %{}),
      titles: Keyword.get(opts, :titles, %{}),
      stage_names: Keyword.get(opts, :stage_names, %{}),
      qory: Keyword.get(opts, :qory, false)
    )
  end

  defp text(html),
    do: html |> LazyHTML.from_fragment() |> LazyHTML.text() |> String.replace(~r/\s+/, " ")

  defp reference(label, path \\ nil),
    do: %{label: label, collection: "northwind/returns", path: path}

  test "the heading is the type's words and the version's number" do
    html = block(row([]))
    assert text(html) =~ "Reply v1"
  end

  test "each primitive has a widget under the member's title" do
    entries = [
      entry("Queue", :reference, reference("northwind/returns")),
      entry(
        "Conversation",
        :reference,
        reference("https://help.example.com/c/1", "https://help.example.com/c/1")
      ),
      entry("Title", :title, "Parcel not delivered"),
      entry("Reply", :text, "Hello **Ines**"),
      entry("Price", :amount, %{value: "0.85", currency: "EUR", unit: nil}),
      entry("Weight", :amount, %{value: "12.50", currency: nil, unit: "kg"}),
      entry("Urgent", :boolean, true),
      entry("Checked", :boolean, false),
      entry("Branch", :branch, "qory/wi_1"),
      entry("Page", :link, "https://example.com/page"),
      entry("Count", :plain, 3),
      entry("Broken", :amount, {:other, %{"value" => 1}})
    ]

    html = block(row(entries))
    words = text(html)

    for title <- ~w(Queue Conversation Title Reply Price Weight Urgent Checked Branch Page Count) do
      assert words =~ title
    end

    assert words =~ "northwind/returns"
    assert words =~ "Parcel not delivered"
    assert words =~ "€0.85"
    assert words =~ "12.5 kg"
    assert words =~ "Urgent Yes"
    assert words =~ "Checked No"
    assert html =~ "<strong>Ines</strong>"
    # A text is a written output.
    assert html |> LazyHTML.from_fragment() |> LazyHTML.query(".q-written strong") |> Enum.count() ==
             1

    assert html =~ ~s(href="https://help.example.com/c/1")
    assert html =~ ~s(href="https://example.com/page")
    refute html =~ ~s(href="northwind/returns")
    assert words =~ ~s({"value":1})
  end

  test "a list of objects is a table with a headed column for each member" do
    table = %{
      columns: [
        %{title: "Keyword or campaign", primitive: :reference},
        %{title: "New bid or budget", primitive: :amount}
      ],
      rows: [
        [reference("garden-furniture/teak-bench"), %{value: "1.20", currency: "EUR", unit: nil}],
        [reference("outdoor-lighting"), %{value: "45.00", currency: "EUR", unit: nil}]
      ]
    }

    html = block(row([entry("Changes", :table, table)]))
    document = LazyHTML.from_fragment(html)

    headers =
      document |> LazyHTML.query("th") |> Enum.map(&(&1 |> LazyHTML.text() |> String.trim()))

    assert headers == ["Keyword or campaign", "New bid or budget"]
    assert text(html) =~ "garden-furniture/teak-bench €1.20 outdoor-lighting €45.00"
    assert html =~ "text-right"
  end

  test "a stored string is text, never markup, and a link is only an https address" do
    evil = "<script>alert(1)</script>"

    html =
      block(
        row([
          entry("Title", :title, evil),
          entry(
            "Conversation",
            :reference,
            reference("javascript:alert(1)", "javascript:alert(1)")
          )
        ])
      )

    refute html =~ "<script>alert(1)"
    refute html =~ "href=\"javascript:"
  end

  describe "a value of the wrong shape" do
    # The text of the member at `place` of the block's row.
    defp member_text(html, place \\ 0),
      do:
        html
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("#out-row-m#{place}")
        |> LazyHTML.text()

    test "a list of 5,000 members shows at most 1,024 characters and not the last member" do
      members = for n <- 1..5000, do: "member-#{n}-" <> String.duplicate("y", 100)
      shown = member_text(block(row([entry("Notes", :plain, {:other, members})])))

      assert shown =~ "member-1-"
      refute shown =~ "member-5000"
      assert String.length(String.trim(shown)) == 1024
    end

    test "a string of 5,000 characters is cut at 1,024 characters" do
      long = String.duplicate("x", 5000)
      shown = member_text(block(row([entry("Notes", :plain, {:other, long})])))

      assert String.length(String.trim(shown)) == 1024
    end

    test "a member stored as null shows no row and no word null" do
      entries = [entry("Summary", :text, {:other, nil}), entry("Title", :title, "Parcel")]
      html = block(row(entries))

      assert html |> LazyHTML.from_fragment() |> LazyHTML.query("dd") |> Enum.count() == 1
      refute text(html) =~ "Summary"
      refute text(html) =~ "null"
      assert text(html) =~ "Title Parcel"
    end

    test "a cell of a table shows as text" do
      table = %{
        columns: [
          %{title: "Keyword", primitive: :reference},
          %{title: "Bid", primitive: :amount}
        ],
        rows: [[{:other, "teak bench"}, {:other, %{"value" => 1}}]]
      }

      html = block(row([entry("Changes", :table, table)]))
      assert text(html) =~ "teak bench"
      assert text(html) =~ ~s({"value":1})
    end
  end

  describe "the Approved badge" do
    test "shows for a version a gate approved" do
      assert text(block(row([], %{approved: true}))) =~ "Approved"
    end

    test "does not show for a version no gate approved" do
      refute text(block(row([], %{approved: false}))) =~ "Approved"
    end
  end

  describe "the Commits entry" do
    defp commits(overrides \\ %{}) do
      Map.merge(
        %{
          count: 140,
          earlier: 40,
          head: @commit,
          base: %{commit: String.duplicate("9f", 20), line: {:head, 4}},
          entries: [
            %{
              commit: String.duplicate("4c", 20),
              step: {:change, "d-2", "Show the dates"},
              head: false
            },
            %{commit: String.duplicate("7e", 20), step: {:fix, "f1"}, head: false},
            %{commit: @commit, step: nil, head: true}
          ]
        },
        overrides
      )
    end

    test "shows the count, the base, the earlier commits, the steps and the head" do
      html = block(row([entry("Commits", :commits, commits())]), [])
      words = text(html)

      assert words =~ "140 commits"
      assert words =~ "9f9f9f9 Builds on: the head of attempt 4"
      assert words =~ "40 earlier commits"
      assert words =~ "4c4c4c4 d-2 · Show the dates"
      assert words =~ "Fix of review finding f1"
      assert words =~ "a1a1a1a Head"
      refute html =~ "<a href"
    end

    test "has no earlier line when no commit is left out" do
      words = text(block(row([entry("Commits", :commits, commits(%{count: 3, earlier: 0}))])))
      refute words =~ "earlier"
    end

    test "says where the work starts and leaves out the line of an unknown base" do
      start = commits(%{base: %{commit: String.duplicate("9f", 20), line: :start}})

      assert text(block(row([entry("Commits", :commits, start)]))) =~
               "Builds on: where the branch starts"

      unknown = commits(%{base: %{commit: String.duplicate("9f", 20), line: :unknown}})
      words = text(block(row([entry("Commits", :commits, unknown)])))
      assert words =~ "9f9f9f9"
      refute words =~ "Builds on:"
    end
  end

  describe "the Delivered row" do
    defp delivered(delivery, opts \\ []), do: row([], %{delivery: delivery}) |> block(opts)

    test "is absent where nothing was delivered" do
      refute text(delivered(nil)) =~ "Delivered"
    end

    test "sent" do
      assert text(delivered(:sent)) =~ "Delivered Sent, waiting for the destination"
    end

    test "delivered shows the action alone, with no integration, reference or link" do
      reply = %{action: "created", applied: []}
      html = delivered({:delivered, reply}, names: %{"av_1" => "Tracker"})

      assert text(html) =~ "Delivered Created"
      refute text(html) =~ "Tracker"
      refute html =~ "<a "
      assert text(delivered({:delivered, %{reply | action: "updated"}})) =~ "Delivered Updated"
    end

    test "delivered with no action that has words shows no row" do
      for action <- [nil, "kept"] do
        refute text(delivered({:delivered, %{action: action, applied: []}})) =~ "Delivered"
      end
    end

    defp failed_html(row, opts \\ []) do
      render_component(&OutputComponents.frame/1,
        id: "f",
        type: "reply",
        rows: [row],
        names: Keyword.get(opts, :names, %{}),
        stage_names: Keyword.get(opts, :stage_names, %{"st_1" => "Answer"}),
        qory: Keyword.get(opts, :qory, false)
      )
    end

    defp failed(reason, failure, opts \\ []) do
      failure = Map.merge(%{member: nil, destination: "northwind/returns", detail: nil}, failure)

      row([], %{delivery: {:failed, reason, failure}}) |> failed_html(opts) |> text()
    end

    @invalid_other "If it fails again, ask whoever manages the workspace's harness to fix the output type."

    test "invalid names the member, or the ticket's title for a pointer at the title" do
      assert failed(:invalid, %{member: "Reason"}) =~
               "Not delivered: Reason does not meet the delivery rules. " <> @invalid_other

      assert failed(:invalid, %{title_pointer: true}) =~
               "Not delivered: the ticket's title does not meet the delivery rules. " <>
                 @invalid_other
    end

    test "invalid with no titled member says the version does not meet the rules" do
      assert failed(:invalid, %{}) =~
               "Not delivered: the version does not meet the delivery rules."
    end

    test "invalid on the Qory harness sends the reader to support" do
      words = failed(:invalid, %{member: "Reason"}, qory: true)

      assert words =~
               "Not delivered: Reason does not meet the delivery rules. If it fails again, contact support."

      refute words =~ "harness"
    end

    test "refused and too long show the reason the destination gave under the cause" do
      for {reason, cause} <- [
            refused: "Not delivered: the destination refused it",
            too_long: "Not delivered: it is too long for the destination"
          ] do
        failure = %{member: nil, destination: nil, detail: "Body is blocked"}
        html = failed_html(row([], %{delivery: {:failed, reason, failure}}))

        assert html =~ ~s(class="block">#{cause}</span>)
        assert html =~ ~s(<bdi phx-r>Body is blocked</bdi></span>)
      end
    end

    test "the reason the destination gave is text on one line, in a bdi" do
      failure = %{member: nil, destination: nil, detail: "<b>x</b>\nnext"}
      html = failed_html(row([], %{delivery: {:failed, :refused, failure}}))

      assert html =~ ~s(<bdi phx-r>&lt;b&gt;x&lt;/b&gt;\u{FFFD}next</bdi></span>)
      refute html =~ "<b>"
    end

    test "refused and too long show only the cause where there is no detail" do
      for detail <- [nil, "  "] do
        assert failed(:refused, %{detail: detail}) =~
                 "Delivered Not delivered: the destination refused it"

        words = failed(:too_long, %{detail: detail})
        assert words =~ "Delivered Not delivered: it is too long for the destination"
        refute words =~ "blocked"
      end
    end

    test "unreachable says what to check and what to run again" do
      assert failed(:unreachable, %{}, names: %{"av_1" => "Helpdesk"}) =~
               "Not delivered. Check that Helpdesk can reach the destination, then run Answer again. The destination did not answer."
    end

    test "unreachable reads Not delivered yet while it is sent again, and as before after" do
      assert failed(:unreachable, %{resending: true}) =~ "Delivered Not delivered yet"
      refute failed(:unreachable, %{resending: true}) =~ "Check that"

      assert failed(:unreachable, %{resending: false}) =~
               "Not delivered. Check that help.example.com can reach the destination"
    end

    test "unreachable falls back to the target's system, then to words" do
      assert failed(:unreachable, %{}) =~ "Check that help.example.com can reach the destination"

      failure = %{member: nil, destination: nil}

      html =
        failed_html(row([], %{system: nil, delivery: {:failed, :unreachable, failure}}),
          stage_names: %{}
        )

      assert text(html) =~
               "Check that the integration can reach the destination, then run the stage again."
    end

    test "target gone names the target" do
      failure = %{member: nil, destination: "northwind/returns"}

      assert text(delivered({:failed, :target_gone, failure})) =~
               "Not delivered: northwind/returns no longer exists at the destination."

      refute text(delivered({:failed, :target_gone, %{member: nil, destination: nil}})) =~
               "Delivered"
    end

    test "not permitted names the integration, the target and the stage to run again" do
      failure = %{member: nil, destination: "northwind/returns"}

      html =
        delivered({:failed, :not_permitted, failure},
          names: %{"av_1" => "Helpdesk"},
          stage_names: %{"st_1" => "Answer"}
        )

      assert text(html) =~
               "Not delivered: the integration may not write there. Give Helpdesk write access to northwind/returns, then run Answer again."
    end

    test "not permitted reads Not delivered yet while it is sent again, and as before after" do
      failure = %{member: nil, destination: "northwind/returns"}
      opts = [names: %{"av_1" => "Helpdesk"}, stage_names: %{"st_1" => "Answer"}]

      html = delivered({:failed, :not_permitted, Map.put(failure, :resending, true)}, opts)

      assert text(html) =~
               "Delivered Not delivered yet. Give Helpdesk write access to northwind/returns."

      refute text(html) =~ "run Answer again"

      html = delivered({:failed, :not_permitted, Map.put(failure, :resending, false)}, opts)

      assert text(html) =~
               "Not delivered: the integration may not write there. Give Helpdesk write access to northwind/returns, then run Answer again."
    end

    test "not permitted falls back to the target's system for the integration" do
      failure = %{member: nil, destination: "northwind/returns"}
      html = delivered({:failed, :not_permitted, failure}, stage_names: %{"st_1" => "Answer"})
      assert text(html) =~ "Give help.example.com write access"

      assert refute_row(delivered({:failed, :not_permitted, failure}))
    end

    test "target removed says the destination was removed" do
      assert text(delivered({:failed, :target_removed, %{member: nil, destination: nil}})) =~
               "Delivered Not delivered: the destination was removed."
    end

    defp refute_row(html), do: not (text(html) =~ "Delivered")
  end

  describe "the Applied table" do
    defp entries,
      do: [
        %{
          item: reference("garden-furniture/teak-bench"),
          before: %{value: "1.60", currency: "EUR", unit: nil},
          now: %{value: "1.20", currency: "EUR", unit: nil}
        },
        %{item: reference("outdoor-lighting"), before: nil, now: "paused"}
      ]

    defp applied(delivery, opts \\ []),
      do: row([], %{type: "bid-changes", delivery: delivery}) |> block(opts)

    test "lists each thing the adapter applied under its title, with Before and Now" do
      html =
        applied({:delivered, %{action: "updated", applied: entries()}},
          titles: %{"av_1" => "Keyword or campaign"}
        )

      words = text(html)
      assert words =~ "Delivered Updated Applied Keyword or campaign Before Now"
      assert words =~ "garden-furniture/teak-bench €1.60 €1.20"
      assert words =~ "outdoor-lighting paused"
    end

    test "has the first column Item where the adapter declares no title" do
      html = applied({:delivered, %{action: "updated", applied: entries()}})
      assert text(html) =~ "Applied Item Before Now"
    end

    test "is absent where the adapter applied nothing, and for a failed delivery" do
      refute text(applied({:delivered, %{action: "created", applied: []}})) =~ "Applied"

      refute text(applied({:failed, :invalid, %{member: "Reason", destination: nil}})) =~
               "Applied"
    end
  end

  test "the run page's block sends an invalid version to support on the Qory harness" do
    row = row([], %{delivery: {:failed, :invalid, %{member: "Reason", destination: nil}}})
    stages = %{"st_1" => "Answer"}

    assert text(block(row, stage_names: stages, qory: true)) =~
             "Not delivered: Reason does not meet the delivery rules. If it fails again, contact support."

    assert text(block(row, stage_names: stages)) =~ "ask whoever manages the workspace's harness"
  end

  test "a version whose review did not pass says it was not sent" do
    assert text(block(row([], %{unsent: true}))) =~
             "Not sent, because the review of this version did not pass."

    refute text(block(row([], %{unsent: true, run: nil}))) =~ "review did not pass"
    refute text(block(row([]))) =~ "review did not pass"
  end

  test "the frame is headed with the type's words and links a row to its run" do
    assigns = %{rows: [row([], %{path: "/northwind/care/runs/2"})]}

    html =
      rendered_to_string(~H"""
      <OutputComponents.frame id="f" type="pull-request" rows={@rows} />
      """)

    words = text(html)
    assert words =~ "Pull request"
    assert words =~ "Newest first"
    assert words =~ "Attempt 3"
    refute words =~ "Run 2"
    assert html =~ ~s(href="/northwind/care/runs/2")
  end

  describe "an older row of the frame" do
    defp frame(rows) do
      assigns = %{rows: rows}

      ~H"""
      <OutputComponents.frame
        id="f"
        type="pull-request"
        rows={@rows}
        stage_names={%{"st_1" => "Build"}}
        now={~U[2026-11-21 04:33:51Z]}
      />
      """
      |> rendered_to_string()
      |> LazyHTML.from_fragment()
    end

    defp words(html, selector),
      do: html |> LazyHTML.query(selector) |> text_of()

    defp text_of(html),
      do: html |> LazyHTML.text() |> String.replace(~r/\s+/, " ") |> String.trim()

    defp count(html, selector), do: html |> LazyHTML.query(selector) |> Enum.count()

    defp older(overrides \\ %{}) do
      commits = %{
        count: 1,
        earlier: 0,
        head: @commit,
        base: nil,
        entries: [%{commit: @commit, step: nil, head: true}]
      }

      row(
        [entry("Title", :title, "Parcel not delivered"), entry("Commits", :commits, commits)],
        Map.merge(%{id: "av_0", attempt: 2, path: "/northwind/care/runs/1"}, overrides)
      )
    end

    test "is a closed line with its words, and opens on all of the row" do
      html = frame([row([], %{path: "/northwind/care/runs/2"}), older(%{approved: true})])

      assert count(html, "#f-av_0 > details#f-av_0-fold.q-sub-fold:not([open])") == 1
      assert words(html, "#f-av_0-fold > summary") =~ ~r/^Attempt 2 Build · .+ Approved$/
      assert count(html, "#f-av_0-fold > summary > .q-sub-chev") == 1
      assert words(html, "#f-av_0-fold > :not(summary)") =~ "Title Parcel not delivered"
      assert count(html, "#f-av_0-fold #f-av_0-m1-fold[open]") == 1

      [mounted] = html |> LazyHTML.query("#f-av_0-fold") |> LazyHTML.attribute("phx-mounted")
      assert mounted =~ "ignore_attrs"
      assert mounted =~ "open"
    end

    test "has the link to its run beside the summary, not inside it" do
      html = frame([row([]), older()])

      assert words(html, ~s(#f-av_0 > details + div > a[href="/northwind/care/runs/1"])) ==
               "Attempt 2"

      assert count(html, "#f-av_0 summary a") == 0
      assert count(html, "#f-av_0 a[href='/northwind/care/runs/1']") == 1
    end

    test "has its words and no link where the reader may not read runs" do
      html = frame([row([]), older(%{path: nil})])

      assert words(html, "#f-av_0-fold > summary") =~ "Attempt 2"
      assert count(html, "#f-av_0 a[href^='/northwind']") == 0
      assert count(html, "#f-av_0 .opacity-0") == 0
    end

    test "has a newer one for the same target, and its line has the target where there are two" do
      html =
        frame([
          row([], %{id: "av_4", attempt: 4, target: "northwind/storefront"}),
          row([], %{id: "av_3", attempt: 3, target: "northwind/warehouse"}),
          row([], %{id: "av_2", attempt: 2, target: "northwind/<b>warehouse"}),
          row([], %{id: "av_1", attempt: 1, target: "northwind/warehouse"}),
          row([], %{id: "av_0", attempt: 1, target: "northwind/storefront"})
        ])

      for id <- ~w(av_4 av_3 av_2), do: assert(count(html, "#f-#{id}-fold") == 0)
      assert words(html, "#f-av_3 > div") =~ ~r/^Attempt 3 Build · /

      assert words(html, "#f-av_1-fold:not([open]) > summary") =~
               ~r/^Attempt 1 northwind\/warehouse Build · /

      assert words(html, "#f-av_0-fold:not([open]) > summary") =~
               ~r/^Attempt 1 northwind\/storefront Build · /
    end

    test "is of one target with the other rows that have none" do
      html =
        frame([
          row([], %{id: "av_2", target: nil}),
          row([], %{id: "av_1", target: "northwind/<b>warehouse"}),
          row([], %{id: "av_0", target: nil}),
          row([], %{id: "av_9", attempt: 1, target: "northwind/<b>warehouse"})
        ])

      assert count(html, "#f-av_2-fold, #f-av_1-fold") == 0
      assert words(html, "#f-av_0-fold > summary") =~ ~r/^Attempt 3 Build · /
      # The target is text, never markup.
      assert words(html, "#f-av_9-fold > summary") =~ "northwind/<b>warehouse"
    end

    test "leaves the newest row with no fold around it" do
      html = frame([row([], %{path: "/northwind/care/runs/2"}), older()])

      assert count(html, "#f-av_1-fold") == 0
      assert words(html, ~s(#f-av_1 a[href="/northwind/care/runs/2"])) == "Attempt 3"
    end
  end

  test "a row whose version no run wrote an attempt for is an earlier attempt" do
    html = failed_html(row([], %{attempt: nil, run: nil}))
    assert text(html) =~ "An earlier attempt"
  end
end
