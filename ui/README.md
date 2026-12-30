# QoryUI

Qory's look as a package for Phoenix LiveView: colours, fonts, light and dark, and the shared
components. It has no scope, route, right or product name: the application gives them as
attributes and slots. `QoryUI.Core` has the mark, messages, buttons, the theme choice and
icons; `QoryUI.Form` the fields and a form's foot; `QoryUI.Page` the theme's script, the main
column, the page's header and a form on a page; `QoryUI.Frame` the top bar, the breadcrumb's
switchers, the account menu and the product's menu.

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
   `import QoryUI.Core`, `QoryUI.Form` and `QoryUI.Page` in the pages' helpers. `QoryUI.Frame`
   has an example, and `QoryUI.Form` says how an application translates a field's errors.

## Change it

In `ui/`: `mix format`, `mix compile --warnings-as-errors`, `mix test`, `mix gettext.extract` and
`node --test 'test/js/*.test.mjs'`. It runs on `../mix.lock`: never `mix deps.unlock --unused` here.

The fonts are Geist, under [OFL.txt](priv/static/fonts/OFL.txt). The rest is under
[LICENSE](LICENSE); the mark is a trademark ([NOTICE](NOTICE)).
