// Full screen for a mockup of pages (`ApiaryWeb.ArtifactComponents.view/1`), on its
// `<figure>`: the list of the screens and the frame. It fills the browser's window, never
// the monitor: the hook sets `data-full` on the figure, and the stylesheet lays the figure
// over the page. The page keeps what the hook sets across a patch (`JS.ignore_attributes/1`).
// The Full screen button is in the mockup's header, outside the figure, and names the figure
// in `data-full-screen`; the hook hears its click on the document, so a button drawn again
// still works. Escape and Leave full screen (`data-leave`) leave, and the focus goes back to
// the button.
//
// An element of the page with `data-mockup-beside`, such as the card with the comments, stays
// in sight beside the frame, by the stylesheet, and the figure is then no modal dialog.
//
// While the figure is over the page, the focus stays in it and in what is beside it: focus
// that lands on the page behind goes to Leave full screen. A key pressed inside the frame never reaches this page,
// Escape included, so when a click moves the focus into the frame the hook moves it to the
// figure, where Space and Enter do nothing.
// shortcut: focus that Tab moves into the frame stays there, so the links of a screen work
// from the keyboard, and Escape works again once Tab leaves the frame. Replace it when a
// frame can tell the page of a key.
//
// The server marks the screen shown, from the requests of the frame. It hears of none while
// the page is not connected, and marks the start screen when the page connects again, so
// the hook sends it the last screen it knows (`mockup-shown`): the one marked before the
// connection dropped, or the one clicked in the list since, also before the page's first
// connection.
// shortcut: a link inside the frame followed while the page is not connected is not known
// here. Replace it when the server keeps each window's screen.

// On a page that takes comments the switches load nothing, so the person keeps their place:
// the figure's `data-mode` is what the frame shows, and the hook changes the fragment of the
// frame's address alone (`#q-mk-<mode>`, `ApiaryWeb.ArtifactLive.MockupLayer`). For that it
// needs the exact address. This page cannot read it from the frame, so the server puts it in
// `data-shown`, with the mode the screen was served in, and after each load the hook sends an
// event that changes nothing and waits for its answer: `data-shown` is then of that load. A
// frame can also have a `load` event with no load, such as after a click's 204, so the server
// numbers the loads (`data-shown-load`). The hook keeps the address over a lost connection.

// `mockup:open` loads an address in the frame, such as the screen again with a new comment's
// pin (`ApiaryWeb.ArtifactLive.MockupViewer.open/5`). It replaces the frame's address, so
// Back does not go through each.

const TAB_MS = 200
const BESIDE = "[data-mockup-beside]"

let last = null

export const noteClick = event => {
  const item = event.target?.closest?.("li[data-screen]")
  const link = item && event.target.closest("a")
  if (link) last = {frame: link.target, screen: item.dataset.screen}
}
globalThis.document?.addEventListener("click", noteClick)

export const MockupFullScreen = {
  mounted() {
    const box = this.el
    this.current = this.currentScreen()
    this.sendShown()
    this.loads = 0
    this.framed()
    this.onLoad = event => event.target === this.frame && this.loaded()
    // A frame's load does not bubble.
    box.addEventListener("load", this.onLoad, true)
    this.handleEvent("mockup:open", ({version, url}) => {
      if (version !== box.dataset.version) return
      this.address = null
      this.loads++
      box.querySelector("iframe").contentWindow.location.replace(new URL(url, location.href))
    })
    this.onClick = event => {
      if (event.target?.closest?.(`[data-full-screen="${box.id}"]`)) this.enter()
      else if (this.full() && event.target?.closest?.("[data-leave]")) this.leave()
    }
    this.onKey = event => {
      // A dialog opened over the figure, such as Search or jump to, takes its keys itself.
      if (!this.full() || document.querySelector("dialog:modal")) return
      if (event.key === "Escape") {
        event.preventDefault()
        this.leave()
      } else if (event.key === "Tab") {
        this.tabbed = Date.now()
        // Safari focuses no button on a click, so Tab may start from the page itself.
        if (this.shows(document.activeElement)) return
        event.preventDefault()
        this.focusLeave()
      }
    }
    this.onFocus = event => {
      if (this.full() && !this.shows(event.target)) this.focusLeave()
    }
    // The browser moves the focus into the frame after the window's blur.
    this.onBlur = () =>
      setTimeout(() => {
        if (!this.full() || document.activeElement?.tagName !== "IFRAME") return
        if (Date.now() - (this.tabbed || 0) < TAB_MS) return
        box.focus({preventScroll: true})
      })
    document.addEventListener("click", this.onClick)
    document.addEventListener("keydown", this.onKey)
    document.addEventListener("focusin", this.onFocus)
    window.addEventListener("blur", this.onBlur)
  },

  // Keeps the screen shown in the visible part of the list, without a scroll of the page.
  updated() {
    this.framed()
    this.turn()
    const current = this.currentScreen()
    if (!current || current.id === this.current?.id) return
    this.current = current
    const list = current.parentElement
    const [item, box] = [current.getBoundingClientRect(), list.getBoundingClientRect()]
    if (item.top < box.top) list.scrollTop -= box.top - item.top
    else if (item.bottom > box.bottom) list.scrollTop += item.bottom - box.bottom
  },

  disconnected() {
    if (this.away) return
    this.away = true
    const screen = this.currentScreen()?.dataset.screen
    last = screen ? {frame: this.frameName(), screen} : null
  },

  reconnected() {
    this.away = false
    this.sendShown()
    if (!this.address) this.loaded()
  },

  destroyed() {
    last = null
    document.removeEventListener("click", this.onClick)
    document.removeEventListener("keydown", this.onKey)
    document.removeEventListener("focusin", this.onFocus)
    window.removeEventListener("blur", this.onBlur)
  },

  // The frame, which the page replaces for another version.
  framed() {
    const frame = this.el.querySelector("iframe")
    if (frame === this.frame) return
    this.frame = frame
    this.address = frame?.src
    this.mode = this.el.dataset.mode
  },

  loaded() {
    const {mode, version} = this.el.dataset
    if (!mode) return
    const load = ++this.loads
    const address = this.address
    this.address = null
    this.pushEvent("mockup-shown", {id: version, screen: ""}, () => {
      if (load !== this.loads) return
      const {shown, shownMode, shownLoad} = this.el.dataset
      this.address = shown || address || this.frame.src
      if (shownLoad !== this.shownLoad) this.mode = shownMode
      this.shownLoad = shownLoad
      this.turn()
    })
  },

  // The frame in the figure's mode, once its address is known.
  turn() {
    const {mode} = this.el.dataset
    if (!mode || !this.address || mode === this.mode) return
    this.mode = mode
    const address = new URL(this.address, location.href)
    address.hash = `q-mk-${mode}`
    this.frame.contentWindow.location.replace(address)
  },

  currentScreen() {
    return this.el.querySelector("li[aria-current]")
  },

  frameName() {
    return this.el.querySelector("iframe")?.name
  },

  // Nothing for a frame that the page replaced: it shows the screen the server marked.
  sendShown() {
    if (!last || last.frame !== this.frameName()) return
    if (last.screen === this.currentScreen()?.dataset.screen) return
    this.pushEvent("mockup-shown", {id: this.el.dataset.version, screen: last.screen})
  },

  // Whether an element is in sight in full screen: in the figure or beside it.
  shows(element) {
    return this.el.contains(element) || !!element?.closest?.(BESIDE)
  },

  full() {
    return this.el.hasAttribute("data-full")
  },

  enter() {
    this.el.setAttribute("data-full", "")
    this.el.setAttribute("role", "dialog")
    if (!document.querySelector(BESIDE)) this.el.setAttribute("aria-modal", "true")
    this.focusLeave()
  },

  leave() {
    for (const name of ["data-full", "role", "aria-modal"]) this.el.removeAttribute(name)
    document.querySelector(`[data-full-screen="${this.el.id}"]`)?.focus()
  },

  focusLeave() {
    this.el.querySelector("[data-leave]")?.focus()
  },
}
