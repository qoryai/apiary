// The graphs of the workspace overview. The server draws them; this hook owns what only the
// browser knows: the one tooltip, over the hovered or focused day or workflow; the arrow
// keys, Home and End between the days of a graph; on a coarse pointer, the first tap that
// opens the tooltip before the second follows the link; which workflows' names fit inside
// their segments, and which fit behind the bar; and the choice of the table, which
// localStorage keeps.
//
// The tooltip element is the hook's (`phx-update="ignore"`). A name's `hidden` is set again
// after each patch, which brings back the server's.

const KEY = "qory:overview:table"
const MARK = "[data-tip]"
const coarse = () => window.matchMedia("(pointer: coarse)").matches

// The index a key leads to from day `at` of `count`, or null for a key that leads nowhere.
export const dayFor = (key, at, count) => {
  const to = {ArrowLeft: at - 1, ArrowRight: at + 1, Home: 0, End: count - 1}[key]
  return to === undefined ? null : Math.min(Math.max(to, 0), count - 1)
}

// How many of the names, of these widths with a gap between them, fit into `room` px.
export const fitting = (widths, room, gap) => {
  let used = 0, count = 0
  for (const width of widths) {
    used += width + (count ? gap : 0)
    if (used > room) break
    count++
  }
  return count
}

export const OverviewGraphs = {
  mounted() {
    this.tip = this.el.querySelector("#overview-tip")
    this.on = null
    const mark = e => e.target.closest(MARK)
    const leave = e => {
      const at = mark(e)
      if (at && !at.contains(e.relatedTarget)) this.hide()
    }
    this.el.addEventListener("mouseover", e => this.show(mark(e)))
    this.el.addEventListener("focusin", e => this.show(mark(e)))
    this.el.addEventListener("mouseout", leave)
    this.el.addEventListener("focusout", leave)
    this.el.addEventListener("keydown", e => {
      if (e.key === "Escape") return this.hide()
      const day = e.target.closest(".q-vit-day")
      if (!day) return
      const days = [...day.parentElement.children]
      const to = dayFor(e.key, days.indexOf(day), days.length)
      if (to === null) return
      e.preventDefault()
      days[to].focus()
    })
    // A tap focuses what it hits before it clicks, so the click asks what was open when the
    // finger came down.
    this.el.addEventListener("pointerdown", () => { this.before = this.on }, true)
    this.el.addEventListener("click", e => {
      const at = mark(e)
      if (!at || !coarse() || e.detail === 0 || this.before === at) return
      e.preventDefault()
      e.stopPropagation()
      this.show(at)
    }, true)

    // The choice wins over the server's default, once, at mount.
    let stored = null
    try { stored = localStorage.getItem(KEY) } catch (_e) {}
    if (stored === "true" && this.el.dataset.table !== "true") this.pushEvent("table", {on: true})

    this.sized = new ResizeObserver(() => this.fit())
    this.sized.observe(this.el)
    document.fonts.ready.then(() => this.fit())
  },

  updated() {
    try { localStorage.setItem(KEY, this.el.dataset.table) } catch (_e) {}
    if (this.on?.isConnected) this.on.setAttribute("data-on", "")
    else this.hide()
    this.fit()
  },

  destroyed() { this.sized.disconnect() },

  // Each workflow's name once: inside its segment where it fits, else behind the bar, or
  // under a bar that leaves no room behind it, as many as fit.
  fit() {
    const phone = this.el.clientWidth <= 560
    for (const line of this.el.querySelectorAll(".q-wk-line")) {
      const tail = line.querySelector(".q-wk-tail")
      if (!tail) continue
      const names = [...tail.children]
      const left = [...line.querySelectorAll(".q-wk-seg")].map((seg, i) => {
        const words = seg.firstElementChild
        words.hidden = false
        words.hidden = words.offsetWidth + 15 > seg.offsetWidth
        names[i].hidden = !words.hidden
        return words.hidden ? names[i] : null
      }).filter(Boolean)
      line.removeAttribute("data-below")
      const widths = left.map(name => name.offsetWidth)
      const bar = line.querySelector(".q-wk-bar"), sum = line.querySelector(".q-wk-sum")
      const behind = line.clientWidth - (bar ? bar.offsetWidth + 10 : 0) - sum.offsetWidth - 18
      const below = !phone && left.length > 0 && behind < widths[0]
      line.toggleAttribute("data-below", below)
      // On a phone the names have two lines of their own.
      const room = phone ? line.clientWidth * 2 - 40 : below ? line.clientWidth : behind
      const shown = fitting(widths, room, 14)
      left.forEach((name, i) => { name.hidden = i >= shown })
    }
  },

  show(at) {
    if (!at || at === this.on) return
    this.hide()
    this.on = at
    at.setAttribute("data-on", "")
    const [name, lines] = JSON.parse(at.dataset.tip)
    const head = document.createElement("b")
    head.textContent = name
    this.tip.replaceChildren(head, ...lines.map(([text, colour]) => {
      const line = document.createElement("span")
      if (colour) {
        const key = document.createElement("i")
        key.className = `q-fill-${colour}`
        line.append(key)
      }
      line.append(text)
      return line
    }))
    this.tip.classList.add("q-on")
    const box = this.el.getBoundingClientRect()
    const mark = (at.querySelector(".q-vit-col") || at).getBoundingClientRect()
    const width = this.tip.offsetWidth
    const left = Math.min(Math.max(0, mark.left - box.left + mark.width / 2 - width / 2), box.width - width)
    this.tip.style.left = `${Math.round(left)}px`
    this.tip.style.top = `${Math.round(mark.top - box.top - this.tip.offsetHeight - 6)}px`
  },

  hide() {
    if (this.on) this.on.removeAttribute("data-on")
    this.on = null
    this.tip.classList.remove("q-on")
  },
}
