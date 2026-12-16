defmodule ApiaryWeb.ChangeRequestComponentsTest do
  # A work item's change requests in Details (`change_requests/1`): the heading in both
  # catalogues; each state's icon in the software domain and in a domain with the
  # general icons; the hint's lines and the link's label in both catalogues; the groups
  # and the lines in the order given; a line with no ref; nothing for an empty list; and a
  # member's acts: the button and its form, the menu, the confirmation and the note.
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest, only: [render_component: 2]

  alias Apiary.Organisations.Workspace
  alias ApiaryWeb.ChangeRequestComponents

  @software %Workspace{domain: "software"}
  @example %Workspace{domain: "example"}
  @url "https://code.example.com/example/shop/pull/31"

  defp line(overrides) do
    Map.merge(
      %{
        id: "cr_0000000000000001",
        ref: "#31",
        url: @url,
        linked_by: :run,
        state: :open,
        checks: nil,
        behind: false
      },
      Map.new(overrides)
    )
  end

  defp render(groups, opts \\ []) do
    locale = Keyword.get(opts, :locale, "en")

    Gettext.with_locale(ApiaryWeb.Gettext, locale, fn ->
      render_component(
        &ChangeRequestComponents.change_requests/1,
        [
          id: "work-item-details",
          groups: groups,
          noun: Keyword.get(opts, :noun),
          workspace: Keyword.get(opts, :workspace, @example)
        ] ++ Keyword.take(opts, [:may_act, :linkable, :open, :unlinked, :focus])
      )
    end)
  end

  defp one(overrides, opts \\ []),
    do: render([%{heading: "example/shop", lines: [line(overrides)]}], opts)

  defp doc(html), do: LazyHTML.from_fragment(html)
  defp query(html, selector), do: html |> doc() |> LazyHTML.query(selector)
  defp attr(html, selector, name), do: html |> query(selector) |> LazyHTML.attribute(name)
  defp count(html, selector), do: html |> query(selector) |> Enum.count()

  # The words that a screen reader reads for each line: its ref, then its hint's lines.
  defp words(html), do: texts(html, ".q-cr-line .q-wi-tkr > bdi + .sr-only")

  defp texts(html, selector) do
    html
    |> query(selector)
    |> Enum.map(&(&1 |> LazyHTML.text() |> String.replace(~r/\s+/, " ") |> String.trim()))
  end

  # The classes of the icons and the dot of the one line, in the order drawn, with the
  # link's place among them.
  defp marks(html) do
    html
    |> query(".q-cr-tip > *")
    |> Enum.map(fn node ->
      case LazyHTML.attribute(node, "class") do
        [class] -> if class =~ "q-ext-link", do: :link, else: class
        [] -> :link
      end
    end)
  end

  test "nothing for an empty list" do
    assert String.trim(render([])) == ""
  end

  test "the heading says Change requests in both catalogues, whatever the noun" do
    noun = %{one: "pull request", other: "pull requests"}

    for {locale, workspace} <- [{"en", @example}, {"en@software", @software}] do
      html = one([], locale: locale, workspace: workspace, noun: noun)
      assert texts(html, "dt") == ["Change requests"]
      assert count(html, "dd#work-item-details-change-requests") == 1
    end
  end

  test "the groups and the lines in the order given, each group under its heading" do
    html =
      render([
        %{
          heading: "example/shop",
          lines: [
            line(id: "cr_0000000000000001", ref: "#31", state: :conflicts),
            line(id: "cr_0000000000000002", ref: "#24", state: :accepted)
          ]
        },
        %{
          heading: nil,
          lines: [line(id: "cr_0000000000000003", ref: "#8", state: :closed)]
        }
      ])

    assert texts(html, ".q-cr-group > .q-cr-place") == ["example/shop"]
    assert count(html, ".q-cr-group") == 2
    assert count(html, ".q-cr-group:first-child .q-cr-line") == 2

    assert texts(html, ".q-cr-line a bdi") == ["#31", "#24", "#8"]

    assert attr(html, ".q-cr-line", "id") == [
             "work-item-details-cr-cr_0000000000000001",
             "work-item-details-cr-cr_0000000000000002",
             "work-item-details-cr-cr_0000000000000003"
           ]

    # The link is the line's one tab stop.
    assert count(html, "[tabindex]") == 0
  end

  test "the link opens the change request in a new tab" do
    html = one([])
    assert attr(html, ".q-cr-line a", "href") == [@url]
    assert attr(html, ".q-cr-line a", "target") == ["_blank"]
    assert attr(html, ".q-cr-line a", "aria-label") == []
    assert attr(html, ".q-cr-line a > bdi", "aria-hidden") == ["true"]

    # What a screen reader reads: the hidden ref is not read.
    assert texts(html, ".q-cr-line a") ==
             ["#31 #31: Open, not handed over for review yet (opens in a new tab)"]
  end

  test "a url that may not be a link is text, with the same words for a screen reader" do
    html = one(url: "javascript:alert(1)")
    assert count(html, ".q-cr-line a") == 0
    assert texts(html, ".q-cr-line .q-wi-tkr > bdi[aria-hidden=true]") == ["#31"]
    assert words(html) == ["#31: Open, not handed over for review yet"]
  end

  test "a ref is shown as sent, with no invisible character" do
    html = one(ref: "#3\u202E1")
    assert texts(html, ".q-cr-line a bdi") == ["#31"]

    assert words(html) == [
             "#31: Open, not handed over for review yet"
           ]
  end

  test "a line with no ref is the integration's word, or Change request" do
    noun = %{one: "pull request", other: "pull requests"}
    html = one([ref: nil, state: :accepted], locale: "en@software", noun: noun)
    assert texts(html, ".q-cr-line a bdi") == ["Pull request"]
    assert words(html) == ["Pull request: Merged"]

    html = one(ref: nil, state: :accepted)
    assert texts(html, ".q-cr-line a bdi") == ["Change request"]
    assert words(html) == ["Change request: Accepted"]
  end

  describe "the icons" do
    for {state, general, software, colour} <- [
          {:open, "hero-ellipsis-horizontal-circle-micro", "lucide-git-pull-request-draft",
           "text-faint"},
          {:handed_over, "hero-paper-airplane-micro", "lucide-git-pull-request", "text-success"},
          {:conflicts, "hero-exclamation-triangle-micro", "lucide-git-merge-conflict",
           "text-caution"},
          {:accepted, "hero-check-circle-micro", "lucide-git-merge", "text-accepted"},
          {:closed, "hero-x-circle-micro", "lucide-git-pull-request-closed", "text-error"}
        ] do
      test "#{state}: the general icon, and the software domain's" do
        state = unquote(state)

        assert marks(one(state: state)) ==
                 ["#{unquote(general)} size-4 flex-none #{unquote(colour)}", :link]

        assert marks(one([state: state], workspace: @software)) ==
                 ["#{unquote(software)} size-4 flex-none #{unquote(colour)}", :link]
      end
    end

    test "the state, the link, the checks, then behind its base" do
      assert marks(one(state: :handed_over, checks: :failing, behind: true)) == [
               "hero-paper-airplane-micro size-4 flex-none text-success",
               :link,
               "hero-x-mark-micro size-4 flex-none text-error",
               "hero-backward-micro size-4 flex-none text-muted"
             ]

      assert marks(
               one([state: :handed_over, checks: :failing, behind: true], workspace: @software)
             ) == [
               "lucide-git-pull-request size-4 flex-none text-success",
               :link,
               "hero-x-mark-micro size-4 flex-none text-error",
               "lucide-git-compare-arrows size-4 flex-none text-muted"
             ]
    end

    test "running checks are a dot, in every domain" do
      for workspace <- [@example, @software] do
        assert marks(one([checks: :running], workspace: workspace)) |> Enum.at(2) ==
                 "q-cr-dot text-caution"
      end
    end
  end

  describe "the hint, and the same words in the link" do
    for {slots, general, software} <- [
          {[state: :open], "Open, not handed over for review yet",
           "Open, not handed over for review yet"},
          {[state: :handed_over], "Open and handed over for review",
           "Open and handed over for review"},
          {[state: :conflicts], "Has conflicts with its base",
           "Has conflicts with its base branch"},
          {[state: :accepted], "Accepted", "Merged"},
          {[state: :closed], "Closed without being accepted", "Closed without merging"}
        ] do
      test "#{inspect(slots)}" do
        for {locale, words} <- [{"en", unquote(general)}, {"en@software", unquote(software)}] do
          html = one(unquote(slots), locale: locale)
          assert attr(html, ".q-cr-tip", "data-tip") == [words]
          assert words(html) == ["#31: " <> words]
        end
      end
    end

    test "one line for each icon, in the icons' order" do
      slots = [state: :handed_over, checks: :running, behind: true]

      html = one(slots)

      assert attr(html, ".q-cr-tip", "data-tip") ==
               ["Open and handed over for review\nChecks are running\nBehind its base"]

      assert words(html) ==
               ["#31: Open and handed over for review. Checks are running. Behind its base"]

      html = one(slots, locale: "en@software")

      assert attr(html, ".q-cr-tip", "data-tip") ==
               ["Open and handed over for review\nChecks are running\nBehind its base branch"]

      assert words(html) ==
               [
                 "#31: Open and handed over for review. Checks are running. Behind its base branch"
               ]
    end

    test "failing checks, in both catalogues" do
      for locale <- ["en", "en@software"] do
        html = one([state: :open, checks: :failing], locale: locale)

        assert attr(html, ".q-cr-tip", "data-tip") ==
                 ["Open, not handed over for review yet\nChecks are failing"]
      end
    end
  end

  describe "a member's acts" do
    @id "cr_0000000000000001"
    @d "#work-item-details-cr"
    @noun %{one: "pull request", other: "pull requests"}

    test "a reader sees neither the button nor a menu" do
      html = one([linked_by: :member], linkable: true)
      assert count(html, "button") == 0
      assert count(html, "form") == 0
      assert render([], linkable: true) |> String.trim() == ""
    end

    test "the button is last, under the list, in both catalogues" do
      for {locale, workspace} <- [{"en", @example}, {"en@software", @software}] do
        html = one([], may_act: true, locale: locale, workspace: workspace, noun: @noun)
        assert texts(html, "dd > :last-child") == ["Link a change request"]
        assert attr(html, @d <> "-link", "phx-click") == ["link_change"]
      end
    end

    test "an empty list: the heading and the button alone, where one can be linked" do
      html = render([], may_act: true, linkable: true)
      assert texts(html, "dt") == ["Change requests"]
      assert texts(html, "dd > *") == ["Link a change request"]
      assert render([], may_act: true) |> String.trim() == ""
    end

    test "the menu is on a line linked by evidence or by a member, never on a run's" do
      lines = [
        line(id: "cr_1", ref: "#31", linked_by: :run),
        line(id: "cr_2", ref: "#8", linked_by: :evidence),
        line(id: "cr_3", ref: "#9", linked_by: :member)
      ]

      html = render([%{heading: "example/shop", lines: lines}], may_act: true)

      assert attr(html, ".q-cr-line .q-rowmenu", "id") ==
               ["work-item-details-cr-cr_2-more", "work-item-details-cr-cr_3-more"]

      assert attr(html, ".q-rowmenu-btn", "aria-label") == ["More for #8", "More for #9"]
      assert texts(html, "[role=menuitem]") == ["Remove link", "Remove link"]
      assert attr(html, "[role=menuitem]", "phx-value-change") == ["cr_2", "cr_3"]
    end

    test "the form takes the button's place, and the focus" do
      html = one([], may_act: true, open: {:link, %{value: "", error: nil}})
      assert count(html, @d <> "-link") == 0
      assert texts(html, "form label") == ["Change request address"]
      assert attr(html, "form label", "for") == attr(html, "form input", "id")
      assert [mounted] = attr(html, "form input", "phx-mounted")
      assert mounted =~ "focus"
      assert texts(html, "form button") == ["Link", "Cancel"]
      assert attr(html, "form input", "aria-invalid") == []
      assert count(html, ".q-cr-error") == 0

      html = render([], may_act: true, linkable: true, open: {:link, %{value: "", error: nil}})
      assert count(html, "form") == 1
    end

    test "the form's error is under the field, which keeps the address" do
      html = one([], may_act: true, open: {:link, %{value: "x", error: "Already linked."}})
      assert texts(html, "form p") == ["Already linked."]
      assert attr(html, "form input", "value") == ["x"]
      assert attr(html, "form input", "aria-invalid") == ["true"]
      assert attr(html, "form input", "aria-describedby") == attr(html, "form p", "id")
    end

    test "the confirmation takes the line's place" do
      html = one([linked_by: :member], may_act: true, open: {:remove, @id})
      assert count(html, ".q-cr-line") == 0
      assert texts(html, @d <> "-remove-question") == ["Remove the link to #31?"]
      assert texts(html, @d <> "-remove button") == ["Remove link", "Cancel"]
      assert count(html, @d <> "-remove-go.btn-error") == 1
      assert count(html, @d <> "-remove-sub") == 0

      html = one([linked_by: :member, ref: nil], may_act: true, open: {:remove, @id}, noun: @noun)
      assert texts(html, @d <> "-remove-question") == ["Remove the link to Pull request?"]
    end

    test "the note after a removal, until the change request is in the list again" do
      unlinked = %{id: "cr_2", ref: "#8"}
      html = one([], may_act: true, unlinked: unlinked)
      assert texts(html, "dd > p[role=status]") == ["Link to #8 removed."]
      assert count(one([id: "cr_2"], may_act: true, unlinked: unlinked), "dd > p") == 0

      html = render([], may_act: true, linkable: true, unlinked: unlinked)
      assert texts(html, "dt") == ["Change requests"]
      assert texts(html, "dd > *") == ["Link to #8 removed.", "Link a change request"]
    end

    test "the focus goes to the element named" do
      html = one([], may_act: true, focus: {2, "link"})
      assert [mounted] = attr(html, @d <> "-focus-2[hidden]", "phx-mounted")
      assert mounted =~ @d <> "-link"
      assert count(one([], may_act: true), "[hidden]") == 0
    end
  end
end
