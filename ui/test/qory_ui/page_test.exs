defmodule QoryUI.PageTest do
  use ExUnit.Case, async: true

  import Phoenix.Component
  import Phoenix.LiveViewTest
  import QoryUI.Page

  test "a page's header has its title, and only the parts it is given" do
    assigns = %{}
    html = rendered_to_string(~H|<.page_header title="Members" />|)

    assert html =~ ~r/<h1 id="page-header-title"[^>]*>Members</
    refute html =~ "page-header-description"
    refute html =~ "page-header-actions"

    html =
      rendered_to_string(~H"""
      <.page_header id="people" title="Members">
        <:badge>New</:badge>
        <:description>Who can open it.</:description>
        <:actions>Invite</:actions>
      </.page_header>
      """)

    for part <- ["New", ~s(id="people-description"), "Who can open it.", ~s(id="people-actions")],
        do: assert(html =~ part)
  end

  test "the main column has the width it is given" do
    assigns = %{}
    html = rendered_to_string(~H|<.content width="read">Text</.content>|)

    assert html =~ ~s(<main id="main")
    assert html =~ ~s(class="q-page q-page-read")
  end

  test "the theme's script carries the host's nonce, and none without it" do
    assigns = %{}

    html = rendered_to_string(~H|<.theme_script nonce="abc" />|)
    assert html =~ ~s(<script nonce="abc">)
    assert html =~ ~s({light: "qory", dark: "qory-dark"})

    assert rendered_to_string(~H|<.theme_script />|) =~ "<script>"
  end
end
