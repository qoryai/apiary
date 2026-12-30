// The side menu. Below 768 px it is a drawer: focus moves in and back out, the top bar and
// the page behind are inert and do not scroll, Escape and navigation close it. From 768 px
// it folds to icons and back, by its fold button or, where the application gives the button
// one (aria-keyshortcuts), a key outside a field; the fold is a reading preference in
// localStorage, which the root layout applies before the first paint. While it is folded each
// item's name is its title, and the fold button is named for what it does then, in the words
// the server put on it (data-label, data-label-folded).
const KEY = "qory:sidebar"

export const NavDrawer = {
  mounted() {
    const toggle = this.el.querySelector(".drawer-toggle")
    const wide = matchMedia("(min-width: 768px)")
    const sync = focus => {
      const open = toggle.checked && !wide.matches
      for (const behind of this.el.querySelectorAll(".drawer-content, #top-bar")) {
        behind.toggleAttribute("inert", open)
      }
      // Skip to content sits before the shell: inert too, or Tab leaves the drawer by it.
      document.getElementById("skip-to-content")?.toggleAttribute("inert", open)
      // Open, the drawer is a modal dialog, named as the sidebar is.
      const sidebar = this.el.querySelector("#sidebar")
      if (open) {
        sidebar?.setAttribute("role", "dialog")
        sidebar?.setAttribute("aria-modal", "true")
      } else {
        sidebar?.removeAttribute("role")
        sidebar?.removeAttribute("aria-modal")
      }
      document.documentElement.style.overflow = open ? "hidden" : ""
      this.el.querySelector("[data-drawer-open]")?.setAttribute("aria-expanded", String(open))
      if (focus) {
        // The drawer is still hidden in this frame; focus once it shows.
        const target = this.el.querySelector(open ? "[data-drawer-close]" : "[data-drawer-open]")
        let tries = 0
        const go = () => {
          target?.focus()
          if (document.activeElement !== target && tries++ < 30) requestAnimationFrame(go)
        }
        go()
      }
    }
    const set = (open, focus = true) => {
      if (!toggle || toggle.checked === open) return
      toggle.checked = open
      sync(focus)
    }
    this.el.addEventListener("click", e => {
      if (e.target.closest("[data-drawer-open]")) set(true)
      else if (e.target.closest("[data-drawer-close]")) set(false)
      // A chevron of the drawer's head: the drawer closes, and its menu opens under the bar
      // (the Switcher hook), which takes the focus.
      else if (e.target.closest("#sidebar [data-switcher-open]")) set(false, false)
      else if (e.target.closest("[data-sidebar-collapse]")) this.fold(!this.folded())
    })
    toggle?.addEventListener("change", () => sync(true))
    this.onKey = e => {
      if (e.key === "Escape" && toggle?.checked && !wide.matches && !e.defaultPrevented) {
        set(false)
      } else if (
        this.isShortcut(e.key) &&
        wide.matches &&
        !e.metaKey && !e.ctrlKey && !e.altKey &&
        !e.target.closest?.("input, textarea, select, [contenteditable]")
      ) {
        this.fold(!this.folded())
      }
    }
    document.addEventListener("keydown", this.onKey)
    this.onNav = () => set(false, false)
    window.addEventListener("phx:page-loading-stop", this.onNav)
    this.onWide = () => wide.matches && set(false, false)
    wide.addEventListener("change", this.onWide)
    this.wide = wide
    this.titles()
  },

  updated() {
    this.titles()
  },

  destroyed() {
    window.removeEventListener("phx:page-loading-stop", this.onNav)
    document.removeEventListener("keydown", this.onKey)
    this.wide.removeEventListener("change", this.onWide)
    document.documentElement.style.overflow = ""
  },

  // The fold button's key, while the reader has the single-key shortcuts on
  // (`QoryUI.Page.theme_script/1`).
  isShortcut(key) {
    const fold = this.el.querySelector("[data-sidebar-collapse]")
    return fold?.getAttribute("aria-keyshortcuts") === key &&
      document.documentElement.getAttribute("data-shortcuts") !== "off"
  },

  folded() {
    return document.documentElement.dataset.sidebar === "collapsed"
  },

  fold(folded) {
    if (folded) document.documentElement.dataset.sidebar = "collapsed"
    else delete document.documentElement.dataset.sidebar
    try {
      folded ? localStorage.setItem(KEY, "collapsed") : localStorage.removeItem(KEY)
    } catch (_e) {}
    this.titles()
  },

  // While folded, an item shows no words: its name is its title. An item with words from the
  // server for it (data-title) has them as its title, folded or not.
  titles() {
    const folded = this.folded()
    for (const item of this.el.querySelectorAll("#sidebar .q-nav-item")) {
      const text = item.querySelector(".q-nav-text")?.textContent.trim()
      if (item.dataset.title) item.setAttribute("title", item.dataset.title)
      else if (folded && text) item.setAttribute("title", text)
      else item.removeAttribute("title")
    }
    const fold = this.el.querySelector("[data-sidebar-collapse]")
    const label = fold?.dataset[folded ? "labelFolded" : "label"]
    if (label) {
      fold.setAttribute("aria-label", label)
      fold.dataset.tip = label
    }
  },
}
