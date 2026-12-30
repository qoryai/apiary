// The overview's graphs (hooks/overview.js): the day a key leads to, and how many
// workflows' names fit behind a bar.

import {test} from "node:test"
import assert from "node:assert/strict"
import {readFileSync} from "node:fs"

import {OverviewGraphs, dayFor, fitting} from "../hooks/overview.js"

test("the arrow keys, Home and End lead between the days, and stop at the ends", () => {
  assert.equal(dayFor("ArrowLeft", 13, 14), 12)
  assert.equal(dayFor("ArrowRight", 13, 14), 13)
  assert.equal(dayFor("ArrowLeft", 0, 14), 0)
  assert.equal(dayFor("Home", 5, 14), 0)
  assert.equal(dayFor("End", 5, 14), 13)
  assert.equal(dayFor("Tab", 5, 14), null)
})

test("the names that fit, whole ones only, with a gap between them", () => {
  assert.equal(fitting([100, 80, 40], 234, 14), 2)
  assert.equal(fitting([100, 80, 40], 248, 14), 3)
  assert.equal(fitting([100, 40], 90, 14), 0)
  assert.equal(fitting([], 90, 14), 0)
})

test("a tooltip that is off takes no room, so its last place cannot widen the page", () => {
  const classes = new Set(["q-chart-tt", "q-on"]), mark = new Set(["data-on"])
  const hook = {
    on: {removeAttribute: name => mark.delete(name)},
    tip: {classList: {remove: name => classes.delete(name)}},
  }
  OverviewGraphs.hide.call(hook)
  assert.equal(hook.on, null)
  assert.equal(mark.size, 0)
  assert.deepEqual([...classes], ["q-chart-tt"])

  const css = readFileSync(new URL("../../css/app.css", import.meta.url), "utf8")
  assert.match(css, /\.q-chart-tt \{[^}]*display: none;/)
  assert.match(css, /\.q-chart-tt\.q-on \{[^}]*display: block;/)
})
