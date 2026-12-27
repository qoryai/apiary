// The field of a comment over a mockup's frame, at the click (the slot `spot` of
// `ApiaryWeb.ArtifactComponents.view/1`). `data-x` and `data-y` are the click's place in the
// frame's window. The field is under the click, or over it where there is no room under it,
// and always inside the browser's window; with no `data-x`, for an element opened with the
// keyboard, it is in the middle of the frame. The hook sets the places as custom properties
// (`--q-spot-…`), which the page keeps across a patch, and the stylesheet reads them.
//
// The focus goes to the field. It also leaves the frame by that: while the clicked link has
// it, the wheel does not scroll the mockup's inner containers. Escape clicks the field's
// `[data-cancel]`, and does not leave the mockup's full screen.

const GAP = 14
const EDGE = 8
const FIELDS = "textarea, input:not([type=hidden])"

// The field's place from the frame's top left corner: `at`, the click there; `frame`, the
// frame's box in the window; `field`, the field's size; `view`, the window's size.
export const place = (at, frame, field, view) => {
  const wide = frame.width >= field.width + 2 * EDGE
  const from = Math.max(EDGE, wide ? frame.left + EDGE : 0)
  const to = Math.min(view.width, wide ? frame.right : view.width) - EDGE - field.width
  const x = at.x ?? (frame.width - field.width) / 2 + 24
  const left = Math.max(Math.min(frame.left + x - 24, to), from)

  const y = frame.top + (at.y ?? 0)
  const bottom = Math.min(view.height, frame.bottom) - EDGE
  const under = y + GAP + field.height <= bottom
  const top = under ? y + GAP : y - GAP - field.height
  const lowest = view.height - EDGE - field.height
  return {left: left - frame.left, top: Math.max(Math.min(top, lowest), EDGE) - frame.top}
}

const number = text => (text ? Number(text) : null)

export const MockupSpot = {
  mounted() {
    this.field = this.el.querySelector(".q-mockup-field")
    this.onResize = () => this.put()
    window.addEventListener("resize", this.onResize)
    this.size = new ResizeObserver(this.onResize)
    this.size.observe(this.field)
    this.onKey = event => {
      if (event.key !== "Escape") return
      event.preventDefault()
      event.stopPropagation()
      this.el.querySelector("[data-cancel]")?.click()
    }
    this.el.addEventListener("keydown", this.onKey)
    this.put()
    const first = this.el.querySelector("[autofocus]") || this.el.querySelector(FIELDS)
    first?.focus({preventScroll: true})
  },

  updated() {
    this.put()
  },

  destroyed() {
    window.removeEventListener("resize", this.onResize)
    this.size.disconnect()
  },

  put() {
    const iframe = this.el.parentElement.querySelector("iframe")
    const box = iframe.getBoundingClientRect()
    const at = {x: number(this.el.dataset.x), y: number(this.el.dataset.y)}
    // The frame's window starts inside its border.
    for (const [axis, border] of [["x", iframe.clientLeft], ["y", iframe.clientTop]])
      if (at[axis] !== null) at[axis] += border
    const field = {width: this.field.offsetWidth, height: this.field.offsetHeight}
    const {left, top} = place(at, box, field, {width: innerWidth, height: innerHeight})
    const set = (name, value) => this.el.style.setProperty(`--q-spot-${name}`, `${value}px`)
    set("x", at.x ?? 0)
    set("y", at.y ?? 0)
    set("left", left)
    set("top", top)
  },
}
