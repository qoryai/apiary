// The side menu's hook (priv/js/hooks/nav_drawer.js): the drawer, the narrow menu and its
// key, on a page of stand-ins for the elements it asks for.
// `node --test 'test/js/*.test.mjs'` (no npm).

import {test} from "node:test"
import assert from "node:assert/strict"

import {NavDrawer} from "../../priv/js/hooks/nav_drawer.js"

class Element extends EventTarget {
  constructor(attributes = {}) {
    super()
    this.attributes = {...attributes}
    this.dataset = {}
    this.style = {}
  }
  getAttribute(name) { return this.attributes[name] ?? null }
  setAttribute(name, value) { this.attributes[name] = value }
  removeAttribute(name) { delete this.attributes[name] }
  toggleAttribute(name, on) { on ? (this.attributes[name] = "") : delete this.attributes[name] }
  focus() { document.activeElement = this }
}

const item = (text, title) => {
  const el = new Element()
  if (title) el.dataset.title = title
  el.querySelector = () => ({textContent: ` ${text} `})
  return el
}

// The hook on a page `wide` or not, with the fold button's key, and the choice kept before.
const mount = ({wide = true, key = "[", kept} = {}) => {
  const root = new Element()
  const store = new Map(kept ? [["qory:sidebar", kept]] : [])
  if (kept) root.dataset.sidebar = kept
  const parts = {
    ".drawer-toggle": Object.assign(new Element(), {checked: false}),
    "#sidebar": new Element(),
    "[data-drawer-open]": new Element({"aria-expanded": "false"}),
    "[data-drawer-close]": new Element(),
    "[data-sidebar-collapse]": new Element(key ? {"aria-keyshortcuts": key} : {}),
    "#shell-content": new Element(),
    "#top-bar": new Element(),
    skip: new Element(),
  }
  Object.assign(parts["[data-sidebar-collapse]"].dataset, {label: "Collapse", labelFolded: "Expand"})
  const items = [item("Home"), item("Runs", "Runs of example")]
  const media = Object.assign(new EventTarget(), {matches: wide})
  globalThis.document = Object.assign(new EventTarget(), {
    documentElement: root,
    activeElement: null,
    getElementById: () => parts.skip,
  })
  globalThis.window = new EventTarget()
  globalThis.matchMedia = () => media
  globalThis.localStorage = {
    setItem: (name, value) => store.set(name, value),
    removeItem: name => store.delete(name),
  }
  const el = new Element()
  el.querySelector = selector => parts[selector]
  el.querySelectorAll = selector =>
    selector.includes("q-nav-item") ? items : [parts["#shell-content"], parts["#top-bar"]]
  const hook = Object.assign(Object.create(NavDrawer), {el})
  hook.mounted()

  // An event as the browser sends it, from the part a selector names.
  const send = (target, type, on, {taken, ...fields} = {}) => {
    const event = new Event(type, {cancelable: true})
    const from = {closest: selector => (selector === on ? parts[on] ?? {} : null)}
    Object.defineProperty(event, "target", {value: from})
    if (taken) event.preventDefault()
    target.dispatchEvent(Object.assign(event, fields))
  }
  return {
    hook, items, media, parts, root, store,
    click: on => send(el, "click", on),
    press: (key, fields, on) => send(document, "keydown", on, {key, ...fields}),
    open: () => parts[".drawer-toggle"].checked,
    folded: () => root.dataset.sidebar === "collapsed",
  }
}

test("the drawer opens as a dialog over an inert page, and closes back to its button", () => {
  const page = mount({wide: false})
  const {parts, root} = page
  const inert = () => ["#shell-content", "#top-bar", "skip"].map(p => "inert" in parts[p].attributes)

  page.click("[data-drawer-open]")
  assert.equal(page.open(), true)
  assert.deepEqual(inert(), [true, true, true])
  assert.equal(parts["#sidebar"].getAttribute("role"), "dialog")
  assert.equal(parts["#sidebar"].getAttribute("aria-modal"), "true")
  assert.equal(parts["[data-drawer-open]"].getAttribute("aria-expanded"), "true")
  assert.equal(root.style.overflow, "hidden")
  assert.equal(document.activeElement, parts["[data-drawer-close]"])

  page.click("[data-drawer-close]")
  assert.equal(page.open(), false)
  assert.deepEqual(inert(), [false, false, false])
  assert.equal(parts["#sidebar"].getAttribute("role"), null)
  assert.equal(parts["[data-drawer-open]"].getAttribute("aria-expanded"), "false")
  assert.equal(root.style.overflow, "")
  assert.equal(document.activeElement, parts["[data-drawer-open]"])
})

test("Escape closes the drawer, unless something in it took the key", () => {
  const page = mount({wide: false})
  page.click("[data-drawer-open]")
  page.press("Escape", {taken: true})
  page.press("a")
  assert.equal(page.open(), true)
  page.press("Escape")
  assert.equal(page.open(), false)
})

test("a navigation, a wide window and a menu of the drawer's head close it, and leave the focus", () => {
  const closes = {
    navigation: () => window.dispatchEvent(new Event("phx:page-loading-stop")),
    wide: ({media}) => {
      media.matches = true
      media.dispatchEvent(new Event("change"))
    },
    menu: page => page.click("#sidebar [data-switcher-open]"),
  }
  for (const [name, close] of Object.entries(closes)) {
    const page = mount({wide: false})
    page.click("[data-drawer-open]")
    const held = document.activeElement
    close(page)
    assert.equal(page.open(), false, name)
    assert.equal(document.activeElement, held, name)
  }
})

test("the button makes the menu narrow and wide, and the browser keeps the choice", () => {
  const page = mount()
  const button = page.parts["[data-sidebar-collapse]"]

  page.click("[data-sidebar-collapse]")
  assert.equal(page.folded(), true)
  assert.equal(page.store.get("qory:sidebar"), "collapsed")
  assert.deepEqual([button.getAttribute("aria-label"), button.dataset.tip], ["Expand", "Expand"])

  page.click("[data-sidebar-collapse]")
  assert.equal(page.folded(), false)
  assert.equal(page.store.has("qory:sidebar"), false)
  assert.equal(button.getAttribute("aria-label"), "Collapse")
})

test("narrow, an item's title is its name; the server's words for it stay either way", () => {
  const page = mount({kept: "collapsed"})
  const titles = () => page.items.map(i => i.getAttribute("title"))
  assert.deepEqual(titles(), ["Home", "Runs of example"])

  page.click("[data-sidebar-collapse]")
  assert.deepEqual(titles(), [null, "Runs of example"])
})

test("the key works only where the button has one, in a wide window, outside a field", () => {
  const page = mount()
  page.press("[")
  assert.equal(page.folded(), true)
  page.press("[")
  assert.equal(page.folded(), false)

  page.press("]")
  page.press("[", {metaKey: true})
  page.press("[", {}, "input, textarea, select, [contenteditable]")
  page.root.setAttribute("data-shortcuts", "off")
  page.press("[")
  assert.equal(page.folded(), false)

  for (const options of [{key: null}, {wide: false}]) {
    const other = mount(options)
    other.press("[")
    assert.equal(other.folded(), false)
  }
})

test("a hook that is gone hears nothing", () => {
  const page = mount()
  page.hook.destroyed()
  page.press("[")
  assert.equal(page.folded(), false)
})
