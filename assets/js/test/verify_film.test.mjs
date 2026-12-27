// The film of a verification and its list (assets/js/hooks/verify_film.js): a moment's
// button plays the film from there and marks its row, a link to a criterion does it when the
// page opens, and the line under the film shows its captions, which the film itself shows
// only in full screen. `node --test 'assets/js/test/*.test.mjs'` (no npm).

import {beforeEach, test} from "node:test"
import assert from "node:assert/strict"

import {VerifyFilm} from "../hooks/verify_film.js"

let observers, films
beforeEach(() => {
  observers = new Set()
  globalThis.window = new EventTarget()
  globalThis.document = Object.assign(new EventTarget(), {
    body: {},
    fullscreenElement: null,
    querySelectorAll: () => films,
  })
  films = []
  globalThis.ResizeObserver = class {
    constructor(changed) {
      this.changed = changed
    }
    observe() {
      observers.add(this)
      this.changed()
    }
    disconnect() {
      observers.delete(this)
    }
  }
})

// A film whose length is known, with captions and the figure around it, unless `film` says
// otherwise.
const film = ({readyState = 1, captions = true, plays = () => Promise.resolve()} = {}) => {
  const track = Object.assign(new EventTarget(), {mode: "disabled", activeCues: []})
  const file = new EventTarget()
  const figure = {scrolled: [], scrollIntoView: options => figure.scrolled.push(options)}
  const video = Object.assign(new EventTarget(), {
    readyState,
    currentTime: 0,
    played: 0,
    paused: 0,
    pause: () => (video.paused += 1),
    play: () => {
      video.played += 1
      return plays()
    },
    textTracks: Object.assign(new EventTarget(), captions ? {0: track} : {}),
    querySelector: () => (captions ? file : null),
    closest: () => figure,
  })
  films.push(video)
  return {video, track, file, figure, line: captions ? {textContent: ""} : null}
}

const cue = text => ({getCueAsHTML: () => ({textContent: text})})

// The hook on a film and two rows, the first marked, each with one moment.
const mount = (shown = film(), {openAt} = {}) => {
  const rows = [new Set(["aria-current", "q-ruled"]), new Set()]
  const el = Object.assign(new EventTarget(), {
    shown,
    dataset: openAt === undefined ? {} : {openAt},
    querySelector: selector => (selector === "video" ? el.shown.video : el.shown.line),
    querySelectorAll: () => rows.filter(row => row.has("aria-current")),
  })
  const hook = Object.create(VerifyFilm)
  hook.el = el
  hook.js = () => ({
    setAttribute: (row, name) => row.add(name),
    addClass: (row, name) => row.add(name),
    removeAttribute: (row, name) => row.delete(name),
    removeClass: (row, name) => row.delete(name),
  })
  hook.mounted()

  const click = (at, row) => {
    const event = new Event("click")
    const button = {dataset: {at}, closest: () => row}
    Object.defineProperty(event, "target", {value: {closest: () => (at === null ? null : button)}})
    el.dispatchEvent(event)
  }
  return {hook, el, rows, click}
}

test("a moment's button plays the film from there, brings it into view and marks its row", () => {
  const shown = film()
  const {rows, click} = mount(shown)
  assert.equal(shown.video.played, 0)

  click("72.4", rows[1])
  assert.equal(shown.video.currentTime, 72.4)
  assert.equal(shown.video.played, 1)
  assert.equal(shown.video.muted, undefined)
  assert.deepEqual(shown.figure.scrolled, [{block: "nearest", behavior: "auto"}])
  assert.deepEqual(rows.map(row => [...row]), [[], ["aria-current", "q-ruled"]])
})

test("a click elsewhere in the list does nothing", () => {
  const shown = film()
  const {rows, click} = mount(shown)
  click(null, rows[1])
  assert.equal(shown.video.played, 0)
  assert.equal(rows[0].has("aria-current"), true)
})

test("a link to a criterion plays from its moment, muted, held in view until the reader's input", () => {
  const shown = film()
  mount(shown, {openAt: "0"})
  assert.equal(shown.video.played, 1)
  assert.equal(shown.video.muted, true)
  assert.equal(shown.figure.scrolled.length, 1)

  window.dispatchEvent(new Event("wheel"))
  assert.equal(observers.size, 0)
})

test("a film whose length is not known yet moves once it is", () => {
  const shown = film({readyState: 0})
  mount(shown, {openAt: "72.4"})
  assert.equal(shown.video.currentTime, 0)
  shown.video.dispatchEvent(new Event("loadedmetadata"))
  assert.equal(shown.video.currentTime, 72.4)
})

test("a browser that does not let the film start leaves it at the moment", async () => {
  const shown = film({plays: () => Promise.reject(new Error("NotAllowedError"))})
  mount(shown, {openAt: "72.4"})
  await new Promise(resolve => setImmediate(resolve))
  assert.equal(shown.video.currentTime, 72.4)
})

test("the line shows the caption of the moment, as it is, and nothing between two", () => {
  const shown = film()
  mount(shown)
  assert.equal(shown.track.mode, "hidden")

  shown.track.activeCues = [cue("Scenario 2 of 4: Pay & go")]
  shown.track.dispatchEvent(new Event("cuechange"))
  assert.equal(shown.line.textContent, "Scenario 2 of 4: Pay & go")

  shown.track.activeCues = []
  shown.track.dispatchEvent(new Event("cuechange"))
  assert.equal(shown.line.textContent, "")
})

test("a caption with Markdown marks shows without them, as the page answers, and not late", async () => {
  const shown = film()
  const {hook} = mount(shown)
  const answers = []
  hook.pushEvent = (event, {text}) => {
    assert.equal(event, "film_line")
    return new Promise((resolve, reject) => answers.push({text, resolve, reject}))
  }
  const caption = text => {
    shown.track.activeCues = [cue(text)]
    shown.track.dispatchEvent(new Event("cuechange"))
  }
  const later = () => new Promise(resolve => setImmediate(resolve))

  caption("Open the **cart**")
  answers[0].resolve({text: "Open the cart"})
  await later()
  assert.equal(shown.line.textContent, "Open the cart")

  caption("Enter `SAVE10`")
  caption("Pay")
  answers[1].resolve({text: "Enter SAVE10"})
  await later()
  assert.equal(shown.line.textContent, "Pay")

  // With no answer, the caption is as written.
  caption("Read the *total*")
  answers[2].reject(new Error("disconnected"))
  await later()
  assert.equal(shown.line.textContent, "Read the *total*")
})

test("the line shows the caption that was there before the captions loaded", () => {
  const shown = film()
  mount(shown)
  shown.track.activeCues = [cue("Open the cart")]
  shown.file.dispatchEvent(new Event("load"))
  assert.equal(shown.line.textContent, "Open the cart")
})

test("the film shows its captions in full screen only, on an iPhone too", () => {
  const shown = film()
  mount(shown)

  document.fullscreenElement = shown.video
  document.dispatchEvent(new Event("fullscreenchange"))
  assert.equal(shown.track.mode, "showing")
  document.fullscreenElement = null
  document.dispatchEvent(new Event("fullscreenchange"))
  assert.equal(shown.track.mode, "hidden")

  shown.video.dispatchEvent(new Event("webkitbeginfullscreen"))
  assert.equal(shown.track.mode, "showing")
  shown.video.dispatchEvent(new Event("webkitendfullscreen"))
  assert.equal(shown.track.mode, "hidden")
})

test("captions turned off in the film's menu still feed the line", () => {
  const shown = film()
  mount(shown)
  shown.track.mode = "disabled"
  shown.video.textTracks.dispatchEvent(new Event("change"))
  assert.equal(shown.track.mode, "hidden")
})

test("a film with no captions has no line, and plays", () => {
  const shown = film({captions: false})
  const {rows, click} = mount(shown)
  document.dispatchEvent(new Event("fullscreenchange"))
  click("5", rows[1])
  assert.equal(shown.video.currentTime, 5)
})

test("a film that starts, by a moment or its controls, pauses the page's others", () => {
  const [first, second] = [film(), film()]
  mount(first)
  mount(second)
  second.video.dispatchEvent(new Event("play"))
  assert.deepEqual([first.video.paused, second.video.paused], [1, 0])
  first.video.dispatchEvent(new Event("play"))
  assert.deepEqual([first.video.paused, second.video.paused], [1, 1])
})

// The element keeps its hook with and without a film, so LiveView calls `updated` for each
// result.
test("a result with no film leaves no row marked, and the next film does not start", () => {
  const shown = film()
  const {hook, el, rows, click} = mount(shown, {openAt: "72.4"})
  delete el.dataset.openAt
  el.shown = {video: null, line: null}
  hook.updated()
  assert.deepEqual(rows.map(row => row.size), [0, 0])
  document.dispatchEvent(new Event("fullscreenchange"))
  assert.equal(shown.track.mode, "hidden")

  const next = film()
  el.shown = next
  hook.updated()
  assert.equal(next.video.played, 0)
  assert.deepEqual(next.figure.scrolled, [])
  click("9", rows[1])
  assert.equal(next.video.currentTime, 9)
})

// A second repository's first result gives the element another id: LiveView removes the one
// and mounts the other.
test("a result with no film mounts, and a film built again does not start", () => {
  const {hook} = mount({video: null, line: null})
  hook.destroyed()
  const again = film()
  mount(again)
  assert.equal(again.video.played, 0)
  assert.deepEqual(again.figure.scrolled, [])
})

test("an update of the same film keeps the marked row", () => {
  const {hook, rows, click} = mount()
  click("9", rows[1])
  hook.updated()
  assert.deepEqual(rows.map(row => row.size), [0, 2])
})

test("a newer film takes the place of the first, does not start by itself, and has no row", () => {
  const {hook, el, rows, click} = mount(film(), {openAt: "72.4"})
  const newer = film()
  el.shown = newer
  hook.updated()
  newer.video.dispatchEvent(new Event("loadedmetadata"))
  assert.deepEqual([newer.video.played, newer.video.currentTime], [0, 0])
  assert.equal(newer.track.mode, "hidden")
  assert.deepEqual(rows.map(row => row.size), [0, 0])

  click("9", rows[1])
  assert.equal(newer.video.currentTime, 9)
})

test("the hook stops listening once removed", () => {
  const shown = film()
  const {hook, rows, click} = mount(shown, {openAt: "3"})
  hook.destroyed()
  assert.equal(observers.size, 0)
  click("9", rows[1])
  assert.equal(shown.video.currentTime, 3)
})
