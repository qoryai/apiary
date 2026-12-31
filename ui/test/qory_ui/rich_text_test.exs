defmodule QoryUI.RichTextTest do
  use ExUnit.Case, async: true
  use Gettext, backend: QoryUI.Gettext

  import Phoenix.Component
  import Phoenix.LiveViewTest
  import QoryUI.RichText

  test "a sentence is split at its bindings, and what they hold is no binding" do
    assert split("%{who} wrote %{what}.", who: {:b, "Ada"}, what: "%{who}") ==
             [{:b, "Ada"}, " wrote ", "%{who}", "."]

    assert split("%{other} stays", who: "Ada") == ["%{other}", " stays"]
  end

  test "each mark has its element, and every word is escaped" do
    assigns = %{
      text: [
        {:b, "bold"},
        {:code, "<a>"},
        {:link, "/people", "People"},
        {:term, "wall", "What it means"},
        {:part, :time},
        nil
      ]
    }

    html = rendered_to_string(~H|<.rich text={@text}>
  <:part name={:time}>now</:part>
</.rich>|)

    assert html =~ "<b>bold</b>"
    assert html =~ ~s(<code class="q-rule">&lt;a&gt;</code>)
    assert html =~ ~r/<a href="\/people"[^>]*class="q-link">People/
    assert html =~ ~s(data-tip="What it means")
    assert html =~ "now"
  end

  test "the words of rich text without its marks" do
    text = ["Given to ", {:b, "files"}, " by ", {:part, :rule}, {:link, "/a", " here"}]
    assert plain_text(text, %{rule: "a rule"}) == "Given to files by a rule here"
  end
end
