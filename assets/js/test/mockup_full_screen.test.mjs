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

// A frame at an address, which keeps the addresses the page gives it.
const place = src => {
  const went = []
  return {src, went, contentWindow: {location: {replace: url => went.push(String(url))}}}
}

const mount = ({current = null, name = FRAME, mode} = {}) => {
  const attributes = new Map()
  const full = element(BUTTON)
  const leave = element("[data-leave]")
  const link = element("a")
  const frame = element("iframe", {tagName: "IFRAME", name, ...place("/m/t/home.html")})
  const inside = [leave, link, frame]
  const box = {
    ...target(),
    id: ID,
    current,
    dataset: {version: "av_1", ...(mode && {mode})},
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
  const replies = []
  hook.pushEvent = (name, payload, reply) => {
    if (reply) replies.push(reply)
    else sent.push([name, payload])
  }
  const events = {}
  hook.handleEvent = (name, handler) => (events[name] = handler)
  hook.mounted()
  return {sent, replies, hook, box, attributes, full, leave, link, frame, events}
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

const HOST = "https://qory.test"

test("on a page that takes comments a switch changes the fragment of the frame's address", () => {
  globalThis.location = {href: `${HOST}/work/1`}
  const {hook, box, frame, replies} = mount({mode: "areas"})
  box.dataset.mode = "comment"
  hook.updated()
  hook.updated()
  assert.deepEqual(frame.went, [`${HOST}/m/t/home.html#q-mk-comment`])

  // The person follows a link in the frame: the server knows where it leads, and the switch
  // that is on holds there too.
  box.fire("load", {target: frame})
  box.dataset.mode = "plain"
  hook.updated()
  assert.equal(frame.went.length, 1)
  box.dataset.shown = "/m/t/cart.html?at=1"
  box.dataset.shownMode = "areas"
  box.dataset.shownLoad = "1"
  replies[0]()
  assert.equal(frame.went[1], `${HOST}/m/t/cart.html?at=1#q-mk-plain`)

  // An event with no load, as after a click: the frame has the mode it was given.
  box.fire("load", {target: frame})
  box.dataset.mode = "areas"
  replies[1]()
  assert.equal(frame.went[2], `${HOST}/m/t/cart.html?at=1#q-mk-areas`)

  // Served in the mode: nothing to change.
  box.fire("load", {target: frame})
  Object.assign(box.dataset, {mode: "plain", shownMode: "plain", shownLoad: "2"})
  replies[2]()
  assert.equal(frame.went.length, 3)
  hook.destroyed()
})

test("the answer for a load before the last one is not used", () => {
  globalThis.location = {href: `${HOST}/work/1`}
  const {hook, box, frame, replies} = mount({mode: "comment"})
  box.fire("load", {target: frame})
  box.fire("load", {target: frame})
  Object.assign(box.dataset, {shown: "/m/t/home.html", shownMode: "areas", shownLoad: "1"})
  replies[0]()
  assert.deepEqual(frame.went, [])
  replies[1]()
  assert.deepEqual(frame.went, [`${HOST}/m/t/home.html#q-mk-comment`])
  hook.destroyed()
})

test("the address holds over a lost connection, and is asked for after a load in it", () => {
  globalThis.location = {href: `${HOST}/work/1`}
  const {hook, box, frame, replies} = mount({mode: "comment"})
  box.fire("load", {target: frame})
  Object.assign(box.dataset, {shown: "/m/t/cart.html", shownMode: "comment", shownLoad: "1"})
  replies[0]()

  // The page starts again, with Comment off and no address.
  for (const name of ["shown", "shownMode", "shownLoad"]) delete box.dataset[name]
  box.dataset.mode = "areas"
  hook.disconnected()
  hook.updated()
  hook.reconnected()
  assert.deepEqual(frame.went, [`${HOST}/m/t/cart.html#q-mk-areas`])
  assert.equal(replies.length, 1)

  hook.disconnected()
  box.fire("load", {target: frame})
  hook.reconnected()
  assert.equal(replies.length, 3)
  hook.destroyed()
})

test("a frame of another version starts at its address, in the mode it is served in", () => {
  globalThis.location = {href: `${HOST}/work/1`}
  const {hook, box} = mount({mode: "comment"})
  const next = place("/m/t2/home.html?mode=comment")
  const query = box.querySelector
  box.querySelector = selector => (selector === "iframe" ? next : query(selector))
  hook.updated()
  assert.deepEqual(next.went, [])
  box.dataset.mode = "areas"
  hook.updated()
  assert.deepEqual(next.went, [`${HOST}/m/t2/home.html?mode=comment#q-mk-areas`])
  hook.destroyed()
})

test("on a page that takes no comments a load and a switch send the frame nothing", () => {
  const {hook, box, frame, replies} = mount()
  box.fire("load", {target: frame})
  hook.updated()
  assert.deepEqual([frame.went, replies], [[], []])
  hook.destroyed()
})
