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
end
