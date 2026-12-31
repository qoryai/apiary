defmodule QoryUI.CoreTest do
  use ExUnit.Case, async: true

  import Phoenix.Component
  import Phoenix.LiveViewTest
  import QoryUI.Core

  test "a brand shows the name it is given beside the mark" do
    assigns = %{}
    html = rendered_to_string(~H|<.brand name="Example" href="/home" />|)

    assert html =~ ~s(href="/home")
    assert html =~ ~s(title="Example")
    assert html =~ "<svg"
  end

  test "a button with a path is a link, and a disabled one a button" do
    assigns = %{}

    assert rendered_to_string(~H|<.button navigate="/a">Go</.button>|) =~ "<a "

    disabled = rendered_to_string(~H|<.button navigate="/a" disabled>Go</.button>|)
    assert disabled =~ "<button"
    refute disabled =~ "/a"
  end

  test "a button keeps its words and its gerund, which shows while it is busy" do
    assigns = %{}
    html = rendered_to_string(~H|<.button variant="primary" loading_text="Saving">Save</.button>|)

    assert html =~ "btn-primary"
    assert html =~ ~s(<span class="btn-label">Save</span>)
    assert html =~ "Saving"
  end

  test "a flash of two sentences has a title and a second line" do
    assigns = %{flash: %{"info" => "Saved. The page is up to date."}}
    html = rendered_to_string(~H|<.flash kind={:info} flash={@flash} />|)

    assert html =~ ~s(<p class="font-medium">Saved.</p>)
    assert html =~ ~s(<p class="text-muted">The page is up to date.</p>)
    assert html =~ ~s(phx-hook="Toast")
    assert html =~ ~s(aria-label="Dismiss")
  end

  test "the flash group shows an error, and holds the lines of a lost connection" do
    assigns = %{flash: %{"error" => "Not saved."}}
    html = rendered_to_string(~H|<.flash_group flash={@flash} />|)

    assert html =~ "Not saved."
    refute html =~ ~s(id="flash-info")
    assert html =~ "Connection lost."
    assert html =~ "Something went wrong on our side."
  end

  test "a notice is an alert only when it is an error" do
    assigns = %{}

    assert rendered_to_string(~H|<.notice>Note</.notice>|) =~ ~s(role="note")
    assert rendered_to_string(~H|<.notice kind={:error}>No</.notice>|) =~ ~s(role="alert")
  end

  test "a tooltip has its words and its side" do
    assigns = %{}
    html = rendered_to_string(~H|<.tooltip tip="Close" placement="left">x</.tooltip>|)

    assert html =~ ~s(data-tip="Close")
    assert html =~ "tooltip-left"
  end

  test "the theme menu has the three themes, driven by the Menu hook" do
    assigns = %{}
    html = rendered_to_string(~H|<.theme_menu tooltip="tooltip-bottom" />|)

    assert html =~ ~s(phx-hook="Menu")
    assert html =~ "tooltip-bottom"

    for theme <- ~w(system light dark), do: assert(html =~ ~s(data-phx-theme="#{theme}"))
  end

  test "a text is the package's English in a locale it has no catalogue for" do
    Gettext.put_locale("en@software")
    assigns = %{}
    assert rendered_to_string(~H|<.theme_menu />|) =~ ~s(aria-label="Theme")
  end

  test "an avatar with an address stands for the person, and says who the reader is" do
    assigns = %{}

    html = rendered_to_string(~H|<.avatar email="ada@example.com" />|)
    assert html =~ ~s(aria-label="ada@example.com")
    assert html =~ ~s(tabindex="0")

    html = rendered_to_string(~H|<.avatar email="a@b.co" reader="a@b.co" in_link />|)
    assert html =~ ~s(data-tip="a@b.co (you\))
    refute html =~ "tabindex"

    assert rendered_to_string(~H|<.avatar email={nil} />|) == ""
  end

  test "a copy button copies a text or what an element shows" do
    assigns = %{}

    html = rendered_to_string(~H|<.copy_button id="c" text="abc" />|)
    assert html =~ ~s(phx-hook="CopyToClipboard")
    assert html =~ ~s(data-copy="abc")
    assert html =~ "Copied"

    assert rendered_to_string(~H|<.copy_button id="c" target="#k" label="Key" icon_only />|) =~
             ~s(data-copy-target="#k")

    assert rendered_to_string(~H|<.command_line id="c" command=" ls " />|) =~ ~r/>ls<.code>/
  end

  test "a block of code escapes it, and marks its keys" do
    assigns = %{}
    html = rendered_to_string(~H|<.code_block id="y" code="name: <b>" />|)

    assert html =~ ~s(<span class="code-key">name</span>: &lt;b&gt;)
    assert html =~ ~s(id="y-copy")
    refute rendered_to_string(~H|<.code_block code="a" />|) =~ "Copy block"
  end

  test "only an address with a host and no password is a link out" do
    assigns = %{}

    html =
      rendered_to_string(~H|<.external_link href="https://example.com">Site</.external_link>|)

    assert html =~ ~s(rel="noopener noreferrer nofollow")
    assert html =~ "(opens in a new tab)"

    for url <- [nil, "javascript:alert(1)", "/a", "https://u:p@example.com"],
        do: refute(external_url?(url))

    refute rendered_to_string(~H|<.external_link href="/a">Site</.external_link>|) =~ "<a"
  end

  test "steps say which are done, and which is the current one" do
    assigns = %{}

    html =
      rendered_to_string(~H"""
      <.steps current={2}>
        <:step title="First">One.</:step>
        <:step title="Second">Two.</:step>
        <:step title="Third">Three.</:step>
      </.steps>
      """)

    assert length(Regex.scan(~r/Done:/, html)) == 1
    assert html =~ ~r/q-step-current[^>]*aria-current="step"/
  end

  test "a card and an empty state have only the parts they are given" do
    assigns = %{}

    card = rendered_to_string(~H|<.card>Text</.card>|)
    refute card =~ "<h2"

    empty =
      rendered_to_string(~H"""
      <.empty_state title="No members" icon={nil}>
        Invite one.
        <:actions>Invite</:actions>
      </.empty_state>
      """)

    assert empty =~ ~r/<h2[^>]*>\s*No members/
    refute empty =~ "hex-tile"

    assert rendered_to_string(~H|<.stats><.stat label="Members" value={3} /></.stats>|) =~
             "stat-value"

    assert rendered_to_string(~H|<.badge color="error" dot>Failed</.badge>|) =~ "badge-dot"
  end
end
