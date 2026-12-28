// What a person does on a work item that waits for them (`ApiaryWeb.WorkItemLive.Feedback.column/1`,
// `bar`), which the stylesheet keeps at the foot of a window under 1007 px. The hook gives it
// what the stylesheet cannot know, as custom properties of the page, which a patch keeps:
// `--q-foot-left` and `--q-foot-right`, the edges of the page's column, `--q-foot-height`, the
// room that the end of the page leaves free for it, and `--q-foot-keys`, the height of a
// phone's keyboard, which lies over the window and does not make it smaller.
const NAMES = ["left", "right", "height", "keys"]

// The four lengths from the column's box, the bar's height, and the window and its visible part.
export const lengths = (column, height, view, visible) => ({
  left: Math.max(0, column.left),
  right: Math.max(0, view.width - column.right),
  height,
  // The part moves with a zoom too, and then no keyboard is there.
  keys: visible && visible.scale === 1 ? Math.max(0, view.height - visible.height - visible.offsetTop) : 0,
})

export const FootBar = {
  mounted() {
    const root = document.documentElement
    this.set = () => {
      const column = this.el.closest(".q-wi")
      if (!column) return
      const view = {width: root.clientWidth, height: window.innerHeight}
      const now = lengths(column.getBoundingClientRect(), this.el.offsetHeight, view, window.visualViewport)
      for (const name of NAMES) root.style.setProperty(`--q-foot-${name}`, `${Math.round(now[name])}px`)
    }
    this.sizes = new ResizeObserver(this.set)
    this.sizes.observe(this.el)
    this.sizes.observe(document.body)
    window.visualViewport?.addEventListener("resize", this.set)
    window.visualViewport?.addEventListener("scroll", this.set)
  },

  destroyed() {
    this.sizes.disconnect()
    window.visualViewport?.removeEventListener("resize", this.set)
    window.visualViewport?.removeEventListener("scroll", this.set)
    for (const name of NAMES) document.documentElement.style.removeProperty(`--q-foot-${name}`)
  },
}
