// The scroll to the row a link points at (assets/js/hooks/reveal_row.js): once, when the
// list comes onto the page, without motion, and not at all with no marked row.
// `node --test 'assets/js/test/*.test.mjs'` (no npm).

import {test} from "node:test"
import assert from "node:assert/strict"

import {RevealRow} from "../hooks/reveal_row.js"

globalThis.requestAnimationFrame = fn => fn()

const list = row => {
  const hook = Object.create(RevealRow)
  hook.el = {querySelector: selector => (selector === "[aria-current]" ? row : null)}
  return hook
}

test("scrolls the marked row to the centre once, and an update does not scroll", () => {
  const scrolled = []
  const hook = list({scrollIntoView: options => scrolled.push(options)})
  hook.mounted()
  hook.updated?.()
  assert.deepEqual(scrolled, [{block: "center", behavior: "auto"}])
})

test("a list with no marked row stays where it is", () => {
  list(null).mounted()
})
