defmodule QoryUI.Page do
  @moduledoc """
  What every page is built from: the theme's script in the root layout's `<head>`, the main
  column and the page's header.
  """
  use Phoenix.Component

  @doc """
  The script of the root layout's `<head>`: it sets the theme, the folded sidebar and the
  single-key shortcuts before the first paint, and keeps them in the browser. A page whose
  security policy allows inline scripts by a nonce gives it (`nonce`).

      <QoryUI.Page.theme_script nonce={@csp_nonce} />
  """
  attr(:nonce, :string, default: nil)

  def theme_script(assigns) do
    ~H"""
    <script nonce={@nonce}>
      (() => {
        const names = {light: "qory", dark: "qory-dark"};
        const systemTheme = () => matchMedia("(prefers-color-scheme: dark)").matches ? "dark" : "light";

        const setTheme = (theme) => {
          if (theme === "light" || theme === "dark") {
            localStorage.setItem("phx:theme", theme);
            document.documentElement.setAttribute("data-theme", names[theme]);
            document.documentElement.setAttribute("data-theme-source", "user");
          } else {
            localStorage.removeItem("phx:theme");
            document.documentElement.setAttribute("data-theme", names[systemTheme()]);
            document.documentElement.setAttribute("data-theme-source", "system");
          }
        };
        if (!document.documentElement.hasAttribute("data-theme")) {
          setTheme(localStorage.getItem("phx:theme") || "system");
        }
        // The sidebar folded to icons, a reading preference, before the first paint.
        try {
          if (localStorage.getItem("qory:sidebar") === "collapsed") {
            document.documentElement.setAttribute("data-sidebar", "collapsed");
          }
        } catch (e) {}
        // The single-key shortcuts, on unless Preferences turned them off on this browser.
        const setShortcuts = (on) => {
          if (on) document.documentElement.removeAttribute("data-shortcuts");
          else document.documentElement.setAttribute("data-shortcuts", "off");
        };
        try { setShortcuts(localStorage.getItem("qory:shortcuts") !== "off"); } catch (e) {}
        window.addEventListener("storage", (e) => e.key === "qory:shortcuts" && setShortcuts(e.newValue !== "off"));
        window.addEventListener("phx:set-shortcuts", () => {
          const on = document.documentElement.getAttribute("data-shortcuts") === "off";
          setShortcuts(on);
          try { on ? localStorage.removeItem("qory:shortcuts") : localStorage.setItem("qory:shortcuts", "off"); } catch (e) {}
        });
        window.addEventListener("storage", (e) => e.key === "phx:theme" && setTheme(e.newValue || "system"));
        window.addEventListener("phx:set-theme", (e) => setTheme(e.target.closest("[data-phx-theme]").dataset.phxTheme));

        matchMedia("(prefers-color-scheme: dark)").addEventListener("change", () => {
          if (document.documentElement.getAttribute("data-theme-source") === "system") {
            document.documentElement.setAttribute("data-theme", names[systemTheme()]);
          }
        });
      })();
    </script>
    """
  end

  @doc """
  The main column. Every width starts at the same left edge, 32 px from what is beside
  it (24 below 1024 px, 16 below 768); nothing is centred in the space beside it. The `width` is
  `list` (up to 1680 px), `read` (forms and prose, 720 px) or `work` (all of the space).
  """
  attr(:width, :string, required: true)
  slot(:inner_block, required: true)

  def content(assigns) do
    ~H"""
    <main id="main" tabindex="-1" class="min-w-0 flex-1 outline-none">
      <div class={["q-page", "q-page-#{@width}"]}>
        <div class="grid grid-cols-[minmax(0,1fr)] gap-6">
          {render_slot(@inner_block)}
        </div>
      </div>
    </main>
    """
  end

  @doc """
  page_header/1 is a page's header: its title, the page's one `<h1>`; one line under it of
  what the page is for (`description`); and at the right at most one primary and one
  default action (`actions`), or, where the page makes two peer kinds, two default
  actions and no primary; under the title on a phone. Beside the title, a
  state or a tag (`badge`); under the description, what the page says of itself before
  its content, such as the line of a narrowed list (`inner_block`).

      <.page_header title="Members">
        <:description>The people who can open this organisation.</:description>
        <:actions>
          <.button variant="primary" navigate="/invitations/new">Invite</.button>
        </:actions>
      </.page_header>
  """
  attr(:id, :string, default: "page-header")
  attr(:title, :string, required: true)
  attr(:class, :any, default: nil)
  slot(:badge, doc: "beside the title: a state or a tag")
  slot(:description, doc: "one line: what the page is for")
  slot(:actions, doc: "at most one primary and one default action")
  slot(:inner_block, doc: "under the description, before the page's content")

  def page_header(assigns) do
    ~H"""
    <header id={@id} class={["q-page-head", @class]}>
      <div class="q-page-head-main">
        <div class="q-page-head-title">
          <h1 id={"#{@id}-title"} class="q-page-h1 outline-none" tabindex="-1">{@title}</h1>
          {render_slot(@badge)}
        </div>
        <p :if={@description != []} id={"#{@id}-description"} class="q-page-desc">
          {render_slot(@description)}
        </p>
        {render_slot(@inner_block)}
      </div>
      <div :if={@actions != []} id={"#{@id}-actions"} class="q-page-actions">
        {render_slot(@actions)}
      </div>
    </header>
    """
  end
end
