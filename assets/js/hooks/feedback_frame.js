// Comments on the sentences of an output's text, on the frame of an output
// (`ApiaryWeb.WorkItemLive.Feedback`). A click or a tap on a sentence opens the comment's
// field there. The hook adds nothing to the text: it paints the sentences with the CSS custom
// highlight API, and puts each comment's number in the frame's right margin, level with its
// sentence.
//
// The margin also has one button, Comment, on the sentence under the pointer. It is the way
// with the keyboard: one stop for Tab, the arrow keys, Home and End go from sentence to
// sentence, and Enter or Space opens the field.
//
// `data-version` is the version the text is of, with none where the person cannot comment
// now; `data-label`, the button's name with `{}` for the sentence; `data-sentences`, the
// comments as `{marks: [{n, at}], writing}`, `at` and `writing` a sentence's words. The
// words are how a comment finds its sentence, so one whose words the output has twice has
// those of the text around it: a cell's row, a sentence's paragraph (`told`).
// shortcut: two such sentences in one row or paragraph, or in two that are equal, still have
// the same words, and the first has the mark. Replace it when a comment's place counts.
// `feedback:show` brings a comment's place into view.

const TEXT = ".q-written"
const BLOCKS = "p, li, h1, h2, h3, h4, h5, h6, dt, dd, th, td, blockquote"
const SKIP = "svg, pre, button, .sr-only"
// `Apiary.WorkItems.Spot` refuses a longer one.
const LONGEST = 2000

const segmenter = globalThis.Intl?.Segmenter && new Intl.Segmenter(undefined, {granularity: "sentence"})

export const words = text => text.replace(/\s+/g, " ").trim()

// The sentences of `text`, each with where it starts and ends in it. A line break in the
// source is a space on the page, and the segmenter ends a sentence at one.
export const sentences = text => {
  if (!segmenter) return []
  return [...segmenter.segment(text.replace(/\s/g, " "))].flatMap(({segment, index}) => {
    const inner = segment.trim()
    if (!inner || [...words(inner)].length > LONGEST) return []
    const from = index + segment.indexOf(inner)
    return [{text: words(inner), from, to: from + inner.length}]
  })
}

// The sentence the key moves to, of `count` from `at`; null for another key.
export const step = (key, at, count) => {
  const last = count - 1
  if (key === "ArrowDown" || key === "ArrowRight") return Math.min(at + 1, last)
  if (key === "ArrowUp" || key === "ArrowLeft") return Math.max(at - 1, 0)
  if (key === "Home") return 0
  if (key === "End") return last
  return null
}

// The words of each of `texts`, the output's sentences in order: its own where no other
// sentence has them, else the first of `around(i)`, texts from the smallest, that `whole`,
// the output's text, has once.
export const told = (texts, whole, around) => {
  const count = new Map()
  for (const text of texts) count.set(text, (count.get(text) || 0) + 1)
  const once = text => [...text].length <= LONGEST && whole.split(text).length === 2
  return texts.map((text, i) => (count.get(text) > 1 && around(i).find(once)) || text)
}

// The text nodes of a block, not of a block in it, by its lines: a <br> ends one.
const lines = block => {
  const walker = document.createTreeWalker(block, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT)
  const all = [[]]
  while (walker.nextNode()) {
    const node = walker.currentNode
    if (node.nodeName === "BR") all.push([])
    const parent = node.parentElement
    if (node.nodeType === Node.TEXT_NODE && parent.closest(BLOCKS) === block && !parent.closest(SKIP))
      all.at(-1).push(node)
  }
  return all.filter(nodes => nodes.length)
}

// The words of an element and the blocks in it.
const said = element =>
  words(
    [element, ...element.querySelectorAll(BLOCKS)]
      .flatMap(lines)
      .map(nodes => nodes.map(node => node.data).join(""))
      .join(" "),
  )

// The words of the blocks and rows around a sentence, from the smallest.
const around = block => {
  const all = []
  for (let at = block; at; at = at.parentElement.closest(`${BLOCKS}, tr, ${TEXT}`)) {
    if (at.matches(TEXT)) break
    all.push(said(at))
  }
  return all
}

const ranges = block =>
  lines(block).flatMap(nodes => {
    const at = offset => {
      for (const node of nodes) {
        if (offset <= node.length) return [node, offset]
        offset -= node.length
      }
      return [nodes.at(-1), nodes.at(-1).length]
    }
    return sentences(nodes.map(node => node.data).join("")).map(({text, from, to}) => {
      const range = new Range()
      range.setStart(...at(from))
      range.setEnd(...at(to))
      return {text, range, block}
    })
  })

const holds = (range, x, y) =>
  [...range.getClientRects()].some(r => x >= r.left - 2 && x <= r.right + 2 && y >= r.top - 3 && y <= r.bottom + 3)

// The ranges painted, by highlight and frame: a highlight has the ranges of every frame.
const painted = {"q-fb-said": new Map(), "q-fb-over": new Map()}
const paint = (name, frame, all) => {
  if (!globalThis.CSS?.highlights) return
  painted[name].set(frame, all)
  CSS.highlights.set(name, new Highlight(...[...painted[name].values()].flat()))
}

export const FeedbackFrame = {
  mounted() {
    this.at = 0
    this.on = {
      pointermove: event => event.pointerType === "mouse" && this.over(event),
      pointerleave: () => this.point(null),
      click: event => this.click(event),
      // An opened fold shows more sentences. `toggle` does not bubble.
      toggle: () => this.mark(),
    }
    for (const [name, on] of Object.entries(this.on)) this.el.addEventListener(name, on, name === "toggle")
    this.size = new ResizeObserver(() => this.mark())
    this.size.observe(this.el)
    this.handleEvent("feedback:show", ({id, target, quote}) => id === this.el.id && this.reveal(target, quote))
    this.mark()
  },

  updated() {
    this.mark()
  },

  destroyed() {
    this.size.disconnect()
    for (const name of Object.keys(painted)) paint(name, this.el.id, [])
  },

  margin() {
    return document.getElementById(`${this.el.id}-marks`)
  },

  all() {
    const texts = [...this.el.querySelectorAll(TEXT)]
    const found = texts.flatMap(text => [...text.querySelectorAll(BLOCKS)]).flatMap(ranges)
    const all = told(found.map(({text}) => text), texts.map(said).join("\n"), i => around(found[i].block))
    return found.map((sentence, i) => ({...sentence, text: all[i]}))
  },

  seen() {
    return this.all().filter(({range}) => range.getClientRects().length)
  },

  top(range) {
    return range.getClientRects()[0].top - this.el.getBoundingClientRect().top - this.el.clientTop
  },

  // The numbers and the button, drawn again: the text or the comments changed, or its lines
  // broke elsewhere.
  mark() {
    const margin = this.margin()
    if (!margin) return
    const {marks = [], writing = null} = JSON.parse(this.el.dataset.sentences || "{}")
    const seen = this.seen()
    this.said = marks.flatMap(mark => {
      const found = seen.find(({text}) => text === mark.at)
      return found ? [{...mark, ...found}] : []
    })
    const open = seen.find(({text}) => text === writing)
    paint("q-fb-said", this.el.id, [...this.said, ...(open ? [open] : [])].map(({range}) => range))

    margin.querySelectorAll(".q-fb-n").forEach(number => number.remove())
    const places = new Map()
    for (const {n, at, range} of this.said) {
      const number = document.createElement("span")
      const before = places.get(at) || 0
      number.className = "q-fb-n"
      number.textContent = n
      number.style.top = `${this.top(range)}px`
      number.style.right = `${15 + 22 * before}px`
      places.set(at, before + 1)
      margin.append(number)
    }
    this.places = places
    this.button(seen)
  },

  // The button Comment, where the person can comment and the text has a sentence.
  button(seen) {
    let button = document.getElementById(`${this.el.id}-pick`)
    if (!this.el.dataset.version || !seen.length) {
      this.point(null)
      return button?.remove()
    }
    if (!button) {
      button = document.createElement("button")
      button.id = `${this.el.id}-pick`
      button.type = "button"
      button.className = "q-fb-btn"
      button.innerHTML = '<span class="hero-chat-bubble-left-ellipsis size-4" aria-hidden="true"></span>'
      button.addEventListener("focus", () => this.go(this.at))
      button.addEventListener("blur", () => this.point(null))
      button.addEventListener("keydown", event => {
        const to = step(event.key, this.at, this.seen().length)
        if (to === null) return
        event.preventDefault()
        this.go(to, true)
      })
      this.margin().prepend(button)
    }
    this.at = Math.min(this.at, seen.length - 1)
    if (document.activeElement === button) this.go(this.at)
    else if (!this.pointed) this.name(button, seen[this.at])
  },

  name(button, {text}) {
    const label = this.el.dataset.label.replace("{}", () => `“${text}”`)
    if (button.getAttribute("aria-label") !== label) button.setAttribute("aria-label", label)
  },

  // The sentence `at` for the keyboard, scrolled into sight where `scroll`.
  go(at, scroll = false) {
    const sentence = this.seen()[at]
    if (!sentence) return
    this.at = at
    this.point(sentence)
    if (!scroll) return
    const {top, bottom} = sentence.range.getBoundingClientRect()
    const [from, to] = [120, innerHeight - 80]
    if (top < from) scrollBy({top: top - from})
    else if (bottom > to) scrollBy({top: Math.min(bottom - to, top - from)})
  },

  over(event) {
    const button = document.getElementById(`${this.el.id}-pick`)
    if (!button || event.target.closest(`#${CSS.escape(button.id)}`)) return
    if (this.pointed && holds(this.pointed.range, event.clientX, event.clientY)) return
    const hit = this.hit(event)
    if (hit) this.at = hit.at
    // The button stays while the pointer crosses the margin to it.
    const {top, bottom} = button.getBoundingClientRect()
    if (hit || event.clientY < top - 4 || event.clientY > bottom + 4) this.point(hit)
  },

  // The sentence under a click or the pointer, with its number, `at`; none on a link or a
  // control in the text.
  hit(event) {
    if (!this.el.dataset.version) return null
    if (!event.target.closest(TEXT) || event.target.closest(`a, summary, input, ${SKIP}`)) return null
    const block = event.target.closest(BLOCKS)
    const seen = this.seen()
    const at = seen.findIndex(found => found.block === block && holds(found.range, event.clientX, event.clientY))
    return at < 0 ? null : {...seen[at], at}
  },

  point(sentence) {
    this.pointed = sentence
    paint("q-fb-over", this.el.id, sentence ? [sentence.range] : [])
    const button = document.getElementById(`${this.el.id}-pick`)
    if (!button) return
    button.classList.toggle("q-fb-on", !!sentence)
    if (!sentence) return
    button.style.top = `${this.top(sentence.range)}px`
    button.style.right = `${12 + 22 * (this.places.get(sentence.text) || 0)}px`
    this.name(button, sentence)
  },

  click(event) {
    if (event.target.closest(`#${CSS.escape(this.el.id)}-pick`)) {
      const sentence = this.pointed || this.seen()[this.at]
      if (!sentence) return
      const rect = [...sentence.range.getClientRects()].at(-1)
      return this.open(sentence, rect.right, rect.bottom - 8)
    }
    // A selection is for a copy.
    if (!getSelection().isCollapsed) return
    const hit = this.hit(event)
    if (!hit) return
    this.at = hit.at
    this.open(hit, event.clientX, event.clientY)
  },

  open({text}, x, y) {
    const box = this.el.getBoundingClientRect()
    this.pushEvent("feedback_open", {
      kind: "sentence",
      version: this.el.dataset.version,
      frame: this.el.id,
      target: text,
      x: Math.round(x - box.left),
      y: Math.round(y - box.top),
    })
  },

  // The frame's fold and those in it around the sentence open, and the place comes into view:
  // the sentence `quote`, else the element `target`, else the frame.
  reveal(target, quote) {
    const opened = element => {
      for (let fold = element?.closest("details"); fold; fold = fold.parentElement.closest("details")) fold.open = true
    }
    const fold = this.el.querySelector(":scope > details")
    if (fold) fold.open = true
    opened(this.el)
    const sentence = quote && this.all().find(({text}) => text === quote)
    const element = document.getElementById(target)
    opened(sentence ? sentence.range.startContainer.parentElement : element)
    requestAnimationFrame(() => {
      this.mark()
      const {top} = (sentence?.range || element || this.el).getBoundingClientRect()
      const still = matchMedia("(prefers-reduced-motion: reduce)").matches
      const under = sentence || element ? innerHeight / 3 : 106
      scrollTo({top: scrollY + top - under, behavior: still ? "auto" : "smooth"})
    })
  },
}
