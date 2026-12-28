// The lengths of the bar at the foot of a small window (assets/js/hooks/foot_bar.js).
// `node --test 'assets/js/test/*.test.mjs'` (no npm).

import {test} from "node:test"
import assert from "node:assert/strict"

import {lengths} from "../hooks/foot_bar.js"

const view = {width: 390, height: 844}
const whole = {height: 844, offsetTop: 0, scale: 1}

test("the bar spans the page's column, beside a sidebar too", () => {
  assert.deepEqual(lengths({left: 16, right: 374}, 129, view, whole), {left: 16, right: 16, height: 129, keys: 0})
  assert.deepEqual(lengths({left: 264, right: 876}, 129, {width: 900, height: 700}, {...whole, height: 700}), {
    left: 264,
    right: 24,
    height: 129,
    keys: 0,
  })
})

test("the bar stands above a phone's keyboard, and a zoom is no keyboard", () => {
  const keys = visible => lengths({left: 16, right: 374}, 129, view, visible).keys
  assert.equal(keys({height: 508, offsetTop: 0, scale: 1}), 336)
  // The browser moved the visible part down.
  assert.equal(keys({height: 508, offsetTop: 100, scale: 1}), 236)
  assert.equal(keys({height: 422, offsetTop: 0, scale: 2}), 0)
  assert.equal(keys(undefined), 0)
})
