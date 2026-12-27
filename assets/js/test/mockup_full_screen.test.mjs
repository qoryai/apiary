// Full screen for a mockup of pages (assets/js/hooks/mockup_full_screen.js): the figure over
// the page in the browser's window, never the browser's full screen; Escape and Leave full
// screen leave it; the focus stays in it and goes back to the button; the list scrolls to the
// screen shown; and the server hears the screen shown when the page connects.
// `node --test 'assets/js/test/*.test.mjs'` (no npm).

import {test, beforeEach, afterEach, mock} from "node:test"
import assert from "node:assert/strict"

import {MockupFullScreen, noteClick} from "../hooks/mockup_full_screen.js"

// The document or the window: it takes listeners and fires them.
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

// An element that `closest` finds by one selector, and that takes the focus.
const element = (selector, extra = {}) => {
  const el = {
    isConnected: true,
    closest: wanted => (wanted === selector ? el : null),
    focus: () => {
      document.activeElement = el
      document.fire("focusin", {target: el})
    },
    ...extra,
  }
  return el
}

const FRAME = "view-frame"

const mount = ({current = null, name = FRAME} = {}) => {
  const attributes = new Map()
  const full = element(BUTTON)
  const leave = element("[data-leave]")
  const link = element("a")
  const frame = element("iframe", {tagName: "IFRAME", name})
  const inside = [leave, link, frame]
  const box = {
    id: ID,
    current,
    dataset: {version: "av_1"},
    focus: () => (document.activeElement = box),
    contains: el => el === box || inside.includes(el),
    querySelector: selector =>
      ({"[data-leave]": leave, iframe: frame, "li[aria-current]": box.current})[selector],
    hasAttribute: name => attributes.has(name),
    setAttribute: (name, value) => attributes.set(name, value),
    removeAttribute: name => attributes.delete(name),
    requestFullscreen: () => assert.fail("the browser's full screen was requested"),
  }
  document.querySelector = selector => (selector === BUTTON ? full : null)
  const hook = Object.create(MockupFullScreen)
  hook.el = box
  const sent = []
  hook.pushEvent = (name, payload) => sent.push([name, payload])
  const events = {}
  hook.handleEvent = (name, handler) => (events[name] = handler)
  hook.mounted()
  return {sent, hook, box, attributes, full, leave, link, frame, events}
}

const key = name => {
  const event = {key: name, prevented: false, preventDefault: () => (event.prevented = true)}
  document.fire("keydown", event)
  return event
}

beforeEach(() => {
  mock.timers.enable({apis: ["setTimeout", "Date"], now: 10_000})
  globalThis.window = target()
  globalThis.document = target({activeElement: null, fullscreenEnabled: true})
})

afterEach(() => mock.timers.reset())

test("Full screen lays the figure over the page, and Leave full screen leaves", () => {
  const {box, attributes, full, leave} = mount()
  document.fire("click", {target: full})
  assert.ok(box.hasAttribute("data-full"))
  assert.equal(attributes.get("role"), "dialog")
  assert.equal(attributes.get("aria-modal"), "true")
  assert.equal(document.activeElement, leave)

  document.fire("click", {target: leave})
  assert.equal(attributes.size, 0)
  assert.equal(document.activeElement, full)
})

test("a click elsewhere on the page does not show the full screen", () => {
  const {box} = mount()
  document.fire("click", {target: {closest: () => null}})
  assert.equal(box.hasAttribute("data-full"), false)
})

test("Escape leaves, and does nothing out of full screen or under an open dialog", () => {
  const {box, full} = mount()
  assert.equal(key("Escape").prevented, false)

  document.fire("click", {target: full})
  const find = document.querySelector
  document.querySelector = selector => (selector === "dialog:modal" ? {} : find(selector))
  assert.equal(key("Escape").prevented, false)
  assert.ok(box.hasAttribute("data-full"))

  document.querySelector = find
  assert.equal(key("Escape").prevented, true)
  assert.equal(box.hasAttribute("data-full"), false)
  assert.equal(document.activeElement, full)
})

test("the focus stays in the figure while it is over the page", () => {
  const {full, leave} = mount()
  const behind = element("button")
  behind.focus()
  assert.equal(document.activeElement, behind)

  document.fire("click", {target: full})
  behind.focus()
  assert.equal(document.activeElement, leave)

  document.activeElement = behind
  assert.equal(key("Tab").prevented, true)
  assert.equal(document.activeElement, leave)
})

test("what is beside the figure keeps the focus, and the figure is no modal then", () => {
  const {full, attributes} = mount()
  const card = {}
  const field = element("[data-mockup-beside]")
  const find = document.querySelector
  document.querySelector = selector => (selector === "[data-mockup-beside]" ? card : find(selector))

  document.fire("click", {target: full})
  assert.equal(attributes.get("role"), "dialog")
  assert.equal(attributes.has("aria-modal"), false)

  field.focus()
  assert.equal(document.activeElement, field)
  assert.equal(key("Tab").prevented, false)
})

test("the page opens an address in the frame of its version, in place of the one there", () => {
  const {frame, events} = mount()
  const opened = []
  frame.contentWindow = {location: {replace: url => opened.push(url.href)}}
  globalThis.location = {href: "https://apiary.example/org/work/1"}
  events["mockup:open"]({version: "av_2", url: "/other"})
  events["mockup:open"]({version: "av_1", url: "/mockup/home.html?to=1&n=2"})
  assert.deepEqual(opened, ["https://apiary.example/mockup/home.html?to=1&n=2"])
  delete globalThis.location
})

test("a click that moves the focus into the frame moves it to the figure, never to a button", () => {
  const {box, full, link, frame} = mount()
  const toFrame = () => {
    document.activeElement = frame
    window.fire("blur")
    mock.timers.tick(1)
  }
  toFrame()
  assert.equal(document.activeElement, frame)

  document.fire("click", {target: full})
  toFrame()
  assert.equal(document.activeElement, box)
  link.focus()
  toFrame()
  assert.equal(document.activeElement, box)

  // Tab moves the focus into the frame, for the links of the screen.
  key("Tab")
  toFrame()
  assert.equal(document.activeElement, frame)
})

test("the list scrolls to the screen shown, and only when it changes", () => {
  const {hook, box} = mount()
  const list = {scrollTop: 0, getBoundingClientRect: () => ({top: 100, bottom: 200})}
  const item = (id, top) => ({
    id,
    parentElement: list,
    dataset: {screen: id},
    getBoundingClientRect: () => ({top, bottom: top + 30}),
  })
  box.current = item("cart", 250)
  hook.updated()
  assert.equal(list.scrollTop, 80)
  hook.updated()
  assert.equal(list.scrollTop, 80)

  box.current = item("home", 60)
  hook.updated()
  assert.equal(list.scrollTop, 40)
})

const screen = id => ({id, dataset: {screen: id}})
const clickRow = (id, frame = FRAME) => {
  const item = screen(id)
  noteClick({target: {closest: selector => (selector === "a" ? {target: frame} : item)}})
}

test("the page's first connection sends the screen clicked before it", () => {
  clickRow("cart")
  const {sent, hook} = mount({current: screen("home")})
  assert.deepEqual(sent, [["mockup-shown", {id: "av_1", screen: "cart"}]])
  hook.destroyed()

  // Another visit starts at the start screen.
  assert.deepEqual(mount({current: screen("home")}).sent, [])
})

test("a connection back sends the screen marked before the drop, or clicked since", () => {
  const {sent, hook, box} = mount({current: screen("cart")})
  hook.disconnected()
  box.current = screen("home")
  hook.reconnected()
  assert.deepEqual(sent, [["mockup-shown", {id: "av_1", screen: "cart"}]])

  hook.disconnected()
  clickRow("offers")
  hook.disconnected()
  hook.reconnected()
  assert.deepEqual(sent[1], ["mockup-shown", {id: "av_1", screen: "offers"}])

  // The marked screen is the one shown: nothing to send.
  box.current = screen("cart")
  hook.disconnected()
  hook.reconnected()
  assert.equal(sent.length, 2)
  hook.destroyed()
})

test("a connection back sends nothing for a frame the page replaced", () => {
  const {sent, hook, box, frame} = mount({current: screen("cart")})
  hook.disconnected()
  box.current = screen("home")
  frame.name = "view-frame-of-another-version"
  hook.reconnected()
  assert.deepEqual(sent, [])
  hook.destroyed()
})

test("a figure taken off the page leaves no listener", () => {
  const {hook} = mount()
  hook.destroyed()
  assert.deepEqual([document.listeners, window.listeners], [{}, {}])
})
