// The scroll to the row a link points at (assets/js/hooks/reveal_row.js): to its top, held
// while the page's height changes, until the reader's first input, 10 seconds, or the
// list's end, and not at all with no marked row.
// `node --test 'assets/js/test/*.test.mjs'` (no npm).

import {beforeEach, mock, test} from "node:test"
import assert from "node:assert/strict"

import {RevealRow} from "../hooks/reveal_row.js"

let observers
beforeEach(() => {
  observers = new Set()
  globalThis.window = new EventTarget()
  globalThis.document = {body: {}}
  globalThis.ResizeObserver = class {
    constructor(changed) {
      this.changed = changed
    }
    observe(el) {
      assert.equal(el, document.body)
      observers.add(this)
      this.changed()
    }
    disconnect() {
      observers.delete(this)
    }
  }
})

const grow = () => observers.forEach(observer => observer.changed())

const mount = () => {
  const scrolled = []
  const row = {scrollIntoView: options => scrolled.push(options)}
  const hook = Object.create(RevealRow)
  hook.el = {querySelector: selector => (selector === "[aria-current]" ? row : null)}
  hook.mounted()
  return {hook, scrolled}
}

test("scrolls to the row's top, and again as the page grows", () => {
  const {hook, scrolled} = mount()
  assert.deepEqual(scrolled, [{block: "start", behavior: "auto"}])
  grow()
  assert.equal(scrolled.length, 2)
  hook.destroyed()
})

for (const input of ["wheel", "touchstart", "pointerdown", "keydown"]) {
  test(`stops at the reader's ${input}`, () => {
    const {scrolled} = mount()
    window.dispatchEvent(new Event(input))
    grow()
    assert.equal(scrolled.length, 1)
  })
}

test("stops after 10 seconds, and when the list leaves the page", () => {
  mock.timers.enable({apis: ["setTimeout"]})
  const late = mount()
  mock.timers.tick(10_000)
  grow()
  assert.equal(late.scrolled.length, 1)
  mock.timers.reset()

  const gone = mount()
  gone.hook.destroyed()
  grow()
  assert.equal(gone.scrolled.length, 1)
})

test("a list with no marked row does nothing", () => {
  const hook = Object.create(RevealRow)
  hook.el = {querySelector: () => null}
  hook.mounted()
  hook.destroyed()
  assert.equal(observers.size, 0)
})
