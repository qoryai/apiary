// A list with the row the page's address points at, which the server marks with
// `aria-current`: scrolls to the row's top when the list comes onto the page, and again
// each time the page's height changes, since the pictures above it load later. It stops at
// the reader's first input or after 10 seconds, so a later update leaves them where they are.
const INPUTS = ["wheel", "touchstart", "pointerdown", "keydown"]
const SETTLES_MS = 10_000

export const RevealRow = {
  mounted() {
    if (!this.el.querySelector("[aria-current]")) return
    // An observer also reports once when it starts: that is the first scroll.
    this.sizes = new ResizeObserver(() =>
      this.el.querySelector("[aria-current]")?.scrollIntoView({block: "start", behavior: "auto"}),
    )
    this.sizes.observe(document.body)
    this.stop = () => {
      this.sizes.disconnect()
      clearTimeout(this.timer)
      for (const input of INPUTS) window.removeEventListener(input, this.stop)
    }
    for (const input of INPUTS) window.addEventListener(input, this.stop, {passive: true})
    this.timer = setTimeout(this.stop, SETTLES_MS)
  },

  destroyed() {
    this.stop?.()
  },
}
