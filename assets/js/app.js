// If you want to use Phoenix channels, run `mix help phx.gen.channel`
// to get started and then uncomment the line below.
// import "./user_socket.js"

// You can include dependencies in two ways.
//
// The simplest option is to put them in assets/vendor and
// import them using relative paths:
//
//     import "../vendor/some-package.js"
//
// Alternatively, you can `npm install some-package --prefix assets` and import
// them using a path starting with the package name:
//
//     import "some-package"
//
// If you have dependencies that try to import CSS, esbuild will generate a separate `app.css` file.
// To load it, simply add a second `<link>` to your `root.html.heex` file.

// Include phoenix_html to handle method=PUT/DELETE in forms and buttons.
import "phoenix_html"
// Establish Phoenix Socket and LiveView configuration.
import {Socket} from "phoenix"
import {LiveSocket} from "phoenix_live_view"
import {hooks as colocatedHooks} from "phoenix-colocated/apiary"
import {draftNumbers, keepDraftButton} from "./draft_numbers.js"
// The console's hooks, in one collection another bundle can import too (hooks.js).
import {hooks} from "./hooks.js"
// What the shared look does on every page (ui/priv/js/page.js).
import {
  startBusyButtons, startLoadingBar, startThemeButtons, startTitleFocus, startToasts, startTooltips,
} from "lib/qory_ui/priv/js/page.js"
import {tryWebSocket} from "./transport.js"

const csrfToken = document.querySelector("meta[name='csrf-token']").getAttribute("content")
tryWebSocket(window.sessionStorage)
const liveSocket = new LiveSocket("/live", Socket, {
  longPollFallbackMs: 2500,
  params: {_csrf_token: csrfToken},
  hooks: {...colocatedHooks, ...hooks},
  dom: {
    // showModal() sets `open` on the client; keep it across patches.
    onBeforeElUpdated(from, to) {
      if (from.tagName === "DIALOG" && from.open) to.setAttribute("open", "")
      keepDraftButton(from, to, document.activeElement)
    },
  },
})

draftNumbers(document)

startToasts(liveSocket)
startBusyButtons()
startTooltips()
startThemeButtons()

// Preferences' Keyboard shortcuts switch; the root layout's script owns the preference,
// this keeps `aria-checked` honest.
const syncShortcuts = () => {
  const on = document.documentElement.getAttribute("data-shortcuts") !== "off"
  document.querySelectorAll('[data-pref="shortcuts"]').forEach(b => b.setAttribute("aria-checked", String(on)))
}
window.addEventListener("DOMContentLoaded", syncShortcuts)
window.addEventListener("phx:set-shortcuts", () => setTimeout(syncShortcuts, 0))
window.addEventListener("storage", e => e.key === "qory:shortcuts" && setTimeout(syncShortcuts, 0))
window.addEventListener("phx:page-loading-stop", syncShortcuts)

startLoadingBar()
startTitleFocus()

// connect if there are any LiveViews on the page
liveSocket.connect()

// expose liveSocket on window for web console debug logs and latency simulation:
// >> liveSocket.enableDebug()
// >> liveSocket.enableLatencySim(1000)  // enabled for duration of browser session
// >> liveSocket.disableLatencySim()
window.liveSocket = liveSocket

// The lines below enable quality of life phoenix_live_reload
// development features:
//
//     1. stream server logs to the browser console
//     2. click on elements to jump to their definitions in your code editor
//
if (process.env.NODE_ENV === "development") {
  window.addEventListener("phx:live_reload:attached", ({detail: reloader}) => {
    // Enable server log streaming to client.
    // Disable with reloader.disableServerLogs()
    reloader.enableServerLogs()

    // Open configured PLUG_EDITOR at file:line of the clicked element's HEEx component
    //
    //   * click with "c" key pressed to open at caller location
    //   * click with "d" key pressed to open at function component definition location
    let keyDown
    window.addEventListener("keydown", e => keyDown = e.key)
    window.addEventListener("keyup", _e => keyDown = null)
    window.addEventListener("click", e => {
      if(keyDown === "c"){
        e.preventDefault()
        e.stopImmediatePropagation()
        reloader.openEditorAtCaller(e.target)
      } else if(keyDown === "d"){
        e.preventDefault()
        e.stopImmediatePropagation()
        reloader.openEditorAtDef(e.target)
      }
    }, true)

    window.liveReloader = reloader
  })
}

