// A list with the row the page's address points at, which the server marks with
// `aria-current`: scrolls to the row's top when the list comes onto the page with
// `data-reveal`, which it has while the page opens the address (`holdInView`).
const INPUTS = ["wheel", "touchstart", "pointerdown", "keydown"]
const SETTLES_MS = 10_000

// Scrolls to the top of the element that `find` returns, and again each time the page's
// height changes, since what is above it can load later. It stops at the reader's first
// input or after 10 seconds, so a later update leaves them where they are. Returns the
// function that stops it.
export function holdInView(find) {
  // An observer also reports once when it starts: that is the first scroll.
  const sizes = new ResizeObserver(() => find()?.scrollIntoView({block: "start", behavior: "auto"}))
  sizes.observe(document.body)
  const stop = () => {
    sizes.disconnect()
    clearTimeout(timer)
    for (const input of INPUTS) window.removeEventListener(input, stop)
  }
  for (const input of INPUTS) window.addEventListener(input, stop, {passive: true})
  const timer = setTimeout(stop, SETTLES_MS)
  return stop
}

// The pictures of a version's page: brings the one that the address names, `#picture-2`,
// into view. The page's change of address comes after its elements.
export const RevealPicture = {
  mounted() {
    this.stop = holdInView(() => document.getElementById(window.location.hash.slice(1)))
  },

  destroyed() {
    this.stop()
  },
}

export const RevealRow = {
  mounted() {
    if (!this.el.dataset.reveal) return
    this.stop = holdInView(() => this.el.querySelector("[aria-current]"))
  },

  destroyed() {
    this.stop?.()
  },
}
