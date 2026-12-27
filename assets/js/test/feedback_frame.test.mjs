// Comments on the sentences of an output's text (assets/js/hooks/feedback_frame.js): where a
// text splits, and the sentence the keyboard moves to. The marks and the clicks need a
// browser's layout. `node --test 'assets/js/test/*.test.mjs'` (no npm).

import {test} from "node:test"
import assert from "node:assert/strict"

import {sentences, step, told, words} from "../hooks/feedback_frame.js"

test("a text splits into its sentences, each with its place", () => {
  const text = "The basket keeps its items. It\n  empties after a day!  Why?"
  const found = sentences(text)
  assert.deepEqual(found.map(({text}) => text), ["The basket keeps its items.", "It empties after a day!", "Why?"])
  assert.deepEqual(found.map(({from, to}) => text.slice(from, to)), [
    "The basket keeps its items.",
    "It\n  empties after a day!",
    "Why?",
  ])
})

test("a text with no full stop is one sentence, and white space is none", () => {
  assert.deepEqual(sentences(" A heading ").map(({text}) => text), ["A heading"])
  assert.deepEqual(sentences(" \n "), [])
})

test("a sentence longer than a comment's place takes is left out", () => {
  assert.equal(sentences("a".repeat(2000)).length, 1)
  assert.equal(sentences("a".repeat(2001)).length, 0)
  // Characters count, not UTF-16 units.
  assert.equal(sentences("😀".repeat(2000)).length, 1)
})

test("words are compared with single spaces", () => {
  assert.equal(words("  It\n empties \t now "), "It empties now")
})

test("a sentence that the output has twice has the words of the text around it", () => {
  const rows = ["Basket Yes", "Coupon Yes", "Coupon Yes"]
  const texts = ["Basket", "Yes", "Coupon", "Yes", "Coupon", "Yes", "None left."]
  const around = i => [texts[i], rows[Math.floor(i / 2)]]
  assert.deepEqual(told(texts, [...rows, "None left."].join(" "), around), [
    "Basket",
    "Basket Yes",
    "Coupon",
    "Yes",
    "Coupon",
    "Yes",
    "None left.",
  ])
  // Text longer than a comment's place takes is not used.
  const long = "a".repeat(2000)
  assert.deepEqual(told(["Yes", "Yes"], `Yes ${long} Yes`, () => [`Yes ${long}`]), ["Yes", "Yes"])
})

test("the arrows, Home and End move between the sentences and stop at the ends", () => {
  assert.equal(step("ArrowDown", 0, 3), 1)
  assert.equal(step("ArrowRight", 2, 3), 2)
  assert.equal(step("ArrowUp", 0, 3), 0)
  assert.equal(step("ArrowLeft", 2, 3), 1)
  assert.equal(step("Home", 2, 3), 0)
  assert.equal(step("End", 0, 3), 2)
  assert.equal(step("Enter", 1, 3), null)
})
