// The scroll to the row a link points at (assets/js/hooks/reveal_row.js): to its top, held
// while the page's height changes, until the reader's first input, 10 seconds, or the
// list's end, and not at all for a list that comes later; and the same scroll to the picture that the
// address names.
// `node --test 'assets/js/test/*.test.mjs'` (no npm).

import {beforeEach, mock, test} from "node:test"
import assert from "node:assert/strict"

import {RevealPicture, RevealRow} from "../hooks/reveal_row.js"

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
  hook.el = {
    dataset: {reveal: "true"},
    querySelector: selector => (selector === "[aria-current]" ? row : null),
  }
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

test("a list with a marked row that comes after the page opened does nothing", () => {
  const hook = Object.create(RevealRow)
  hook.el = {dataset: {}, querySelector: () => assert.fail("scrolls")}
  hook.mounted()
  hook.destroyed()
  assert.equal(observers.size, 0)
})

test("the picture that the address names, once the address has it, and none for no name", () => {
  const scrolled = []
  const picture = {scrollIntoView: options => scrolled.push(options)}
  document.getElementById = id => (id === "picture-2" ? picture : null)
  window.location = {hash: ""}
  const hook = Object.create(RevealPicture)
  hook.mounted()
  assert.equal(scrolled.length, 0)

  window.location.hash = "#picture-2"
  grow()
  assert.deepEqual(scrolled, [{block: "start", behavior: "auto"}])
  hook.destroyed()
  assert.equal(observers.size, 0)
})
