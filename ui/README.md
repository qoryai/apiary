# QoryUI

Qory's look as a package for Phoenix LiveView: colours, fonts, light and dark, and the shared
components. It has no scope, route, right or product name: the application gives them as
attributes and slots. `QoryUI.Core` has the mark, messages, buttons, badges and icons;
`QoryUI.Form` the fields; `QoryUI.Lists` a table, its menus and its search; `QoryUI.Page` a
header, tabs and form page; `QoryUI.Frame` the frame of a page: the top bar with its menus, and
the side menu; `QoryUI.RichText` marked-up sentences.

## Use it in an application

1. Add the package to `mix.exs`: here `{:qory_ui, path: "ui"}`, in another repository at a full
   commit id of this one:

   ```elixir
   {:qory_ui, github: "qoryai/apiary", ref: "<commit>", sparse: "/ui", depth: 1}
   ```

   Both bring daisyUI and Heroicons. The application adds `tailwind` (4.3) and `esbuild`.
2. Let both tools find the package, in `config/config.exs`, under each profile:

   ```elixir
   env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
   ```

   Compile before the assets: `"assets.build": ["compile", "tailwind my_app", "esbuild my_app"]`.
3. Import the styles in `app.css`, after Tailwind:

   ```css
   @import "tailwindcss" source(none);
   @import "lib/qory_ui/priv/css/qory_ui.css";
   @source "../../lib/my_app_web";
   ```
4. Add the hooks and start the page's scripts in `app.js`:

   ```js
   import "phoenix_html"
   import {hooks} from "lib/qory_ui/priv/js/hooks.js"
   import * as page from "lib/qory_ui/priv/js/page.js"

   const liveSocket = new LiveSocket("/live", Socket, {hooks, params: {_csrf_token: csrfToken}})
   page.startToasts(liveSocket); page.startBusyButtons(); page.startTooltips()
   page.startThemeButtons(); page.startLoadingBar(); page.startTitleFocus()
   ```
5. Serve the fonts, in the endpoint, before the application's `Plug.Static`:

   ```elixir
   plug Plug.Static, at: "/qory_ui", from: {:qory_ui, "priv/static"}, only: ~w(fonts),
     cache_control_for_etags: "public, max-age=31536000, immutable"
   ```

   Browsers keep a font for a year, so a changed font gets a new file name.
6. Put `<QoryUI.Page.theme_script nonce={@csp_nonce} />` in the root layout's `<head>`, and
   import `QoryUI.Core`, `QoryUI.Form`, `QoryUI.Lists` and `QoryUI.Page` in the pages' helpers.
7. Start with the frame. `QoryUI.Frame.shell` takes the bar (`top_bar`, with `drawer`) and the
   side menu (`side_menu`), whose groups and entries are lists of maps; the page goes inside:

   ```heex
   <QoryUI.Frame.shell width="list">
     <:bar><QoryUI.Frame.top_bar drawer crumbs={@crumbs}>…</QoryUI.Frame.top_bar></:bar>
     <:side>
       <QoryUI.Frame.side_menu label="Main menu" groups={@groups} foot={@foot}>
         <:brand><QoryUI.Frame.brand_menu name="My app" direction="up" /></:brand>
       </QoryUI.Frame.side_menu>
     </:side>
     {render_slot(@inner_block)}
   </QoryUI.Frame.shell>
   ```

   An entry with `external: true` leads to another application: it has an arrow and opens in the
   same tab. The documentation of `QoryUI.Frame` has the whole, with a page under an entry.

## Change it

In `ui/`: `mix format`, `mix compile --warnings-as-errors`, `mix test`, `mix gettext.extract` and
`node --test 'test/js/*.test.mjs'`. It runs on `../mix.lock`: never `mix deps.unlock --unused` here.

The fonts are Geist, under [OFL.txt](priv/static/fonts/OFL.txt). The rest is under
[LICENSE](LICENSE); the mark is a trademark
([NOTICE](NOTICE), [its rules](https://github.com/qoryai/apiary/blob/main/TRADEMARKS.md)).
