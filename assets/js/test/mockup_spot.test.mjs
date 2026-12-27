// The field of a comment over a mockup's frame (assets/js/hooks/mockup_spot.js): its place at
// the click, inside the window; the focus; and Escape, which closes the field alone.
// `node --test 'assets/js/test/*.test.mjs'` (no npm).

import {test, beforeEach, afterEach} from "node:test"
import assert from "node:assert/strict"

import {MockupSpot, place} from "../hooks/mockup_spot.js"

const box = (left, top, width, height) => ({left, top, width, height, right: left + width, bottom: top + height})
const FIELD = {width: 300, height: 150}
const VIEW = {width: 1400, height: 900}
const FRAME = box(200, 100, 800, 700)

test("the field is under the click, a little to the left", () => {
  assert.deepEqual(place({x: 400, y: 50}, FRAME, FIELD, VIEW), {left: 376, top: 64})
})

test("it is over the click where the frame or the window ends", () => {
  assert.equal(place({x: 400, y: 600}, FRAME, FIELD, VIEW).top, 600 - 14 - 150)
  const tall = box(200, 100, 800, 2000)
  assert.equal(place({x: 400, y: 700}, tall, FIELD, VIEW).top, 700 - 14 - 150)
})

test("it stays inside the frame at its sides", () => {
  assert.equal(place({x: 2, y: 50}, FRAME, FIELD, VIEW).left, 8)
  assert.equal(place({x: 798, y: 50}, FRAME, FIELD, VIEW).left, 800 - 8 - 300)
})

test("it stays inside the window where the frame does not", () => {
  // The frame's top is over the window's, and there is no room under or over the click.
  const over = box(200, -500, 800, 2000)
  const {top} = place({x: 400, y: 560}, over, FIELD, {width: 1400, height: 200})
  assert.equal(over.top + top, 8)
  // A frame narrower than the field: the window bounds it.
  const narrow = box(20, 100, 250, 700)
  const {left} = place({x: 200, y: 50}, narrow, FIELD, {width: 360, height: 700})
  assert.equal(narrow.left + left, 360 - 8 - 300)
})

test("with no click it is in the middle of the frame", () => {
  assert.equal(place({x: null, y: 200}, FRAME, FIELD, VIEW).left, 250)
  assert.equal(place({x: null, y: null}, FRAME, FIELD, VIEW).top, 14)
})

const saved = {}
const names = ["window", "document", "requestAnimationFrame", "ResizeObserver", "innerWidth", "innerHeight"]

beforeEach(() => {
  for (const name of names) saved[name] = globalThis[name]
  globalThis.window = {listeners: {}, addEventListener: (t, f) => (window.listeners[t] = f), removeEventListener: t => delete window.listeners[t]}
  globalThis.document = {elements: {}, getElementById: id => document.elements[id] || null}
  document.activeElement = document.body = {}
  globalThis.requestAnimationFrame = then => then()
  globalThis.ResizeObserver = class {
    observe() {}
    disconnect() {
      ResizeObserver.off = true
    }
  }
  globalThis.innerWidth = VIEW.width
  globalThis.innerHeight = VIEW.height
})

afterEach(() => {
  for (const name of names) globalThis[name] = saved[name]
})

const mount = (dataset, {frame = true, field = true, late = false, back} = {}) => {
  const styles = {}
  const focused = []
  let cancelled = 0
  const listeners = {}
  const text = {focus: options => focused.push(options), value: "Shorter", setSelectionRange: at => (text.caret = at)}
  const iframe = {getBoundingClientRect: () => FRAME, clientLeft: 1, clientTop: 1}
  const found = {
    ".q-mockup-field": field && {offsetWidth: 300, offsetHeight: 150},
    "[data-back]": back && {dataset: {back}},
    "[data-cancel]": {click: () => cancelled++},
    "textarea, input:not([type=hidden])": !late && text,
  }
  const hook = Object.create(MockupSpot)
  hook.el = {
    dataset,
    parentElement: {querySelector: () => (frame ? iframe : null), getBoundingClientRect: () => FRAME},
    querySelector: selector => found[selector] || null,
    addEventListener: (type, listener) => (listeners[type] = listener),
    style: {setProperty: (name, value) => (styles[name] = value)},
  }
  hook.mounted()
  return {hook, styles, focused, listeners, found, text, cancelled: () => cancelled}
}

test("the hook places the field inside the frame's border and moves the focus to it", () => {
  const {hook, styles, focused} = mount({x: "400", y: "50"})
  assert.deepEqual(styles, {
    "--q-spot-x": "401px",
    "--q-spot-y": "51px",
    "--q-spot-left": "377px",
    "--q-spot-top": "65px",
  })
  assert.deepEqual(focused, [{preventScroll: true}])

  // A patch of the page places it again.
  hook.el.dataset.y = "60"
  hook.updated()
  assert.equal(styles["--q-spot-y"], "61px")
  assert.equal(focused.length, 1)

  hook.destroyed()
  assert.deepEqual(window.listeners, {})
  assert.equal(ResizeObserver.off, true)
})

test("text that comes after its form, as a page connects again, takes the focus then, once", () => {
  const {hook, focused, found, text} = mount({x: "1", y: "1"}, {late: true})
  assert.deepEqual(focused, [])
  found["textarea, input:not([type=hidden])"] = text
  hook.onResize()
  hook.onResize()
  assert.equal(focused.length, 1)
  assert.equal(text.caret, "Shorter".length)
})

test("Escape cancels the field and reaches nothing else, another key is the field's", () => {
  const {listeners, cancelled} = mount({x: "400", y: "50"})
  const press = key => {
    const event = {key, stopped: 0, preventDefault: () => event.stopped++, stopPropagation: () => event.stopped++}
    listeners.keydown(event)
    return event.stopped
  }
  assert.equal(press("a"), 0)
  assert.equal(cancelled(), 0)
  assert.equal(press("Escape"), 2)
  assert.equal(cancelled(), 1)
})

test("over an output that is no frame the place is in the output, with no border", () => {
  const {styles} = mount({x: "400", y: "50"}, {frame: false})
  assert.equal(styles["--q-spot-x"], "400px")
  assert.equal(styles["--q-spot-y"], "50px")
})

test("with the button that opened it, the field is at the button", () => {
  document.elements.row = {getBoundingClientRect: () => box(900, 300, 20, 20)}
  const {styles} = mount({by: "row"}, {frame: false})
  assert.equal(styles["--q-spot-x"], "710px")
  assert.equal(styles["--q-spot-y"], "210px")
})

test("the form in the column takes the focus and has no place", () => {
  const {styles, focused} = mount({}, {field: false})
  assert.deepEqual(styles, {})
  assert.equal(focused.length, 1)
})

test("when the field goes the focus goes back, but not from where the person moved it", () => {
  let back = 0
  document.elements.row = {focus: () => back++, getBoundingClientRect: () => FRAME}
  mount({x: "1", y: "1"}, {back: "row"}).hook.destroyed()
  assert.equal(back, 1)
  document.activeElement = {}
  mount({x: "1", y: "1"}, {back: "row"}).hook.destroyed()
  assert.equal(back, 1)
})
