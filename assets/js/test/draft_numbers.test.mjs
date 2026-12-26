// The first click on Save after a change of a number field (assets/js/draft_numbers.js):
// a valid new number enables the draft's buttons as it is typed, and a click from a field
// with no valid number does not reach the button.
// `node --test 'assets/js/test/*.test.mjs'` (no npm).

import {beforeEach, test} from "node:test"
import assert from "node:assert/strict"

import {draftNumbers, keepDraftButton} from "../draft_numbers.js"

let listeners, buttons, field, page

beforeEach(() => {
  listeners = {}
  buttons = [{dataset: {draft: "false"}, disabled: true}]
  field = {
    value: "2",
    defaultValue: "2",
    get validity() {
      return {valid: this.value === "" || (Number(this.value) >= 1 && Number(this.value) <= 10)}
    },
    matches: selector => selector === "[data-draft-number]",
  }
  page = {
    activeElement: field,
    addEventListener: (type, listener) => (listeners[type] = listener),
    querySelectorAll: selector => (selector === "[data-draft]" ? buttons : []),
  }
  draftNumbers(page)
})

const type = value => {
  field.value = value
  listeners.input({target: field})
  return !buttons[0].disabled
}

// Whether a click on `target` gets through, after a press that moved the focus.
const click = target => {
  let through = true
  listeners.pointerdown({target})
  page.activeElement = {matches: () => false}
  listeners.click({target, stopPropagation: () => (through = false)})
  return through
}
const save = {closest: selector => selector === "[data-draft][phx-click=save]"}
const discard = {closest: selector => selector === "[data-draft]"}
const other = {closest: () => null}

test("a valid new number enables the draft's buttons, and nothing else does", () => {
  assert.equal(type("4"), true)
  assert.equal(type("2"), false)
  assert.equal(type("02"), false)
  assert.equal(type(""), false)
  assert.equal(type("1"), true)
  assert.equal(type("12"), false)
  assert.equal(type("1e1"), false)
})

test("a draft with a change keeps its buttons enabled", () => {
  buttons = [{dataset: {draft: "true"}, disabled: false}]
  for (const value of ["4", "", "12", "2"]) assert.equal(type(value), true)
})

test("another field enables nothing", () => {
  listeners.input({target: {value: "4", defaultValue: "2", matches: () => false}})
  assert.equal(buttons[0].disabled, true)
})

test("a click on Save goes through from a valid number", () => {
  type("4")
  assert.equal(click(save), true)
})

test("a click on Save from a wrong number does not, and the next one does", () => {
  type("12")
  assert.equal(click(save), false)
  assert.equal(click(save), true)
})

test("a click on Discard changes or elsewhere from a wrong number goes through", () => {
  type("12")
  assert.equal(click(discard), true)
  page.activeElement = field
  assert.equal(click(other), true)
})

test("a press on a disabled Save, which has no click, holds back no later click", () => {
  type("12")
  listeners.pointerdown({target: save})
  type("4")
  let through = true
  listeners.click({target: save, stopPropagation: () => (through = false)})
  assert.equal(through, true)
})

test("a patch while a number is typed keeps a button the number enabled", () => {
  const kept = (from, to, focused) => {
    let disabled = true
    const next = {dataset: {draft: to}, removeAttribute: () => (disabled = false)}
    keepDraftButton({dataset: {draft: from.draft}, disabled: from.disabled}, next, focused)
    return !disabled
  }
  const enabled = {draft: "false", disabled: false}
  assert.equal(kept(enabled, "false", field), true)
  assert.equal(kept({draft: "false", disabled: true}, "false", field), false)
  assert.equal(kept({draft: "true", disabled: false}, "false", field), false)
  assert.equal(kept({draft: undefined, disabled: false}, undefined, field), false)
  assert.equal(kept(enabled, "false", {matches: () => false}), false)
  assert.equal(kept(enabled, "false", null), false)
})
