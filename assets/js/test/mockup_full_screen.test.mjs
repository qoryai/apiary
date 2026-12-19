// Full screen for a mockup of pages (assets/js/hooks/mockup_full_screen.js): the figure
// alone, Close leaves it, and the bar fades while the pointer stays still and comes back
// on a move, on entering the frame, or when the focus moves into it.
// `node --test 'assets/js/test/*.test.mjs'` (no npm).

import {test, beforeEach, afterEach, mock} from "node:test"
import assert from "node:assert/strict"

import {HIDE_AFTER, MockupFullScreen} from "../hooks/mockup_full_screen.js"

// An element that takes listeners and fires them.
const target = extra => {
  const listeners = {}
  return {
    listeners,
    addEventListener: (type, fn) => (listeners[type] = fn),
    removeEventListener: (type, fn) => {
      if (listeners[type] === fn) delete listeners[type]
    },
    fire: (type, event = {}) => listeners[type]?.(event),
    ...extra,
  }
}

const ID = "view-figure"
const BUTTON = `[data-full-screen="${ID}"]`

const mount = ({fullscreen = true} = {}) => {
  // The button is outside the figure, in the header, and names the figure.
  const full = {hidden: false, closest: selector => (selector === BUTTON ? full : null)}
  const close = target()
  const bar = target({matches: () => false})
  const frame = target()
  const box = target({
    id: ID,
    dataset: {},
    querySelector: selector =>
      ({"[data-close]": close, "[data-bar]": bar, iframe: frame})[selector] ?? null,
  })
  document.querySelector = selector => (selector === BUTTON ? full : null)
  if (fullscreen) box.requestFullscreen = () => (globalThis.document.fullscreenElement = box)
  const hook = Object.create(MockupFullScreen)
  hook.el = box
  hook.mounted()
  return {hook, box, full, close, bar, frame}
}

const enter = box => {
  box.requestFullscreen()
  document.fire("fullscreenchange")
}

beforeEach(() => {
  mock.timers.enable({apis: ["setTimeout"]})
  globalThis.document = target({
    fullscreenEnabled: true,
    fullscreenElement: null,
    exitFullscreen: () => {
      globalThis.document.fullscreenElement = null
    },
  })
})

afterEach(() => mock.timers.reset())

test("Full screen, in the header, shows the figure, and Close leaves it", async () => {
  const {box, full, close} = mount()
  document.fire("click", {target: full})
  await Promise.resolve()
  assert.equal(document.fullscreenElement, box)

  close.fire("click")
  await Promise.resolve()
  assert.equal(document.fullscreenElement, null)
})

test("a click elsewhere on the page does not show the full screen", async () => {
  mount()
  document.fire("click", {target: {closest: () => null}})
  await Promise.resolve()
  assert.equal(document.fullscreenElement, null)
})

test("the bar hides after the pointer stays still, and shows again on a move", () => {
  const {box} = mount()
  enter(box)
  assert.equal(box.dataset.barHidden, undefined)

  mock.timers.tick(HIDE_AFTER)
  assert.equal(box.dataset.barHidden, "true")

  box.fire("pointermove")
  assert.equal(box.dataset.barHidden, undefined)

  // Out of full screen, the bar is not hidden and no timer runs.
  document.exitFullscreen()
  document.fire("fullscreenchange")
  mock.timers.tick(HIDE_AFTER)
  assert.equal(box.dataset.barHidden, undefined)
})

test("the bar shows again when the pointer enters the frame", () => {
  const {box, frame} = mount()
  enter(box)
  mock.timers.tick(HIDE_AFTER)
  frame.fire("pointerenter")
  assert.equal(box.dataset.barHidden, undefined)

  mock.timers.tick(HIDE_AFTER)
  frame.fire("pointerover")
  assert.equal(box.dataset.barHidden, undefined)
})

test("a hidden bar shows again when the focus moves into it, and stays while it is there", () => {
  const {box, bar} = mount()
  enter(box)
  mock.timers.tick(HIDE_AFTER)
  assert.equal(box.dataset.barHidden, "true")

  bar.matches = () => true
  bar.fire("focusin")
  assert.equal(box.dataset.barHidden, undefined)
  mock.timers.tick(HIDE_AFTER * 2)
  assert.equal(box.dataset.barHidden, undefined)

  bar.matches = () => false
  mock.timers.tick(HIDE_AFTER)
  assert.equal(box.dataset.barHidden, "true")
})

test("a browser with no full screen hides the button", () => {
  globalThis.document.fullscreenEnabled = false
  const {full} = mount({fullscreen: false})
  assert.equal(full.hidden, true)
})
