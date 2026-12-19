// Full screen for a mockup of pages (`ApiaryWeb.ArtifactComponents.view/1`), on its
// `<figure>`: the frame and, at its foot, the bar of the screens, the seen count and Close.
// The Full screen button is in the mockup's header, outside the figure, and names the
// figure in `data-full-screen`; the hook hears its click on the document, so a button
// drawn again still works. Full screen asks the browser to show the figure alone, as a
// film's Full screen does (`artifact_player.js`); Escape leaves, and so does Close. A
// browser with no full screen (`document.fullscreenEnabled`) hides the button, and a
// refused request changes nothing.
//
// While the figure is the full screen, the bar fades out after `HIDE_AFTER` ms with no
// pointer move, as a film's controls do: the hook sets `data-bar-hidden` on the figure,
// which the page keeps across a patch (`JS.ignore_attributes/1`), and the stylesheet makes
// the bar transparent and lets the pointer through it. The bar stays in the page and in
// the tab order, so Tab reaches its links and Close, and the focus moving into it shows it
// again. The frame runs no script, so a move over the screen reaches no listener; the bar
// shows again when the pointer enters the frame, moves over the figure's edge or the bar,
// and stays while the pointer or the focus is in it.

export const HIDE_AFTER = 2500

export const MockupFullScreen = {
  mounted() {
    const box = this.el
    this.close = box.querySelector("[data-close]")
    this.bar = box.querySelector("[data-bar]")
    this.frame = box.querySelector("iframe")
    this.supported = !!document.fullscreenEnabled && typeof box.requestFullscreen === "function"
    this.hideButton()
    if (!this.supported) return

    this.onClick = event => {
      if (event.target?.closest?.(`[data-full-screen="${box.id}"]`)) {
        Promise.resolve(box.requestFullscreen()).catch(() => {})
      }
    }
    this.onClose = () => {
      if (document.fullscreenElement === box) Promise.resolve(document.exitFullscreen()).catch(() => {})
    }
    this.onChange = () => {
      if (document.fullscreenElement === box) this.showBar()
      else this.stop()
    }
    this.onMove = () => {
      if (document.fullscreenElement === box) this.showBar()
    }

    document.addEventListener("click", this.onClick)
    this.close?.addEventListener("click", this.onClose)
    box.addEventListener("pointermove", this.onMove)
    this.frame?.addEventListener("pointerenter", this.onMove)
    this.frame?.addEventListener("pointerover", this.onMove)
    this.bar?.addEventListener("focusin", this.onMove)
    document.addEventListener("fullscreenchange", this.onChange)
  },

  updated() {
    this.hideButton()
  },

  // A browser with no full screen has no Full screen button.
  hideButton() {
    if (this.supported) return
    const full = document.querySelector?.(`[data-full-screen="${this.el.id}"]`)
    if (full) full.hidden = true
  },

  // Shows the bar, and hides it again after `HIDE_AFTER` ms unless the pointer or the focus
  // is in it.
  showBar() {
    delete this.el.dataset.barHidden
    clearTimeout(this.timer)
    this.timer = setTimeout(() => {
      const held = this.bar?.matches?.(":hover, :focus-within")
      if (held) this.showBar()
      else this.el.dataset.barHidden = "true"
    }, HIDE_AFTER)
  },

  stop() {
    clearTimeout(this.timer)
    delete this.el.dataset.barHidden
  },

  destroyed() {
    clearTimeout(this.timer)
    if (!this.supported) return
    document.removeEventListener("click", this.onClick)
    this.close?.removeEventListener("click", this.onClose)
    this.el.removeEventListener("pointermove", this.onMove)
    this.frame?.removeEventListener("pointerenter", this.onMove)
    this.frame?.removeEventListener("pointerover", this.onMove)
    this.bar?.removeEventListener("focusin", this.onMove)
    document.removeEventListener("fullscreenchange", this.onChange)
  },
}
