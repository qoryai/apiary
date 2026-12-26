// The transport a page load starts with (assets/js/transport.js), with Phoenix's own socket:
// the WebSocket, also in a tab that fell back to long polling, which stays the fallback.
// `node --test 'assets/js/test/*.test.mjs'` (no npm).

import {test} from "node:test"
import assert from "node:assert/strict"
import {readFileSync} from "node:fs"

import {tryWebSocket} from "../transport.js"

// A tab's sessionStorage.
const tab = () => {
  const items = new Map()
  return {
    getItem: key => items.get(key) ?? null,
    setItem: (key, value) => items.set(key, value),
    removeItem: key => items.delete(key),
  }
}

// A page load in `tab`: the transports its socket opens, in order. The WebSocket never
// opens, as in a network without it.
const load = async storage => {
  const opened = []
  globalThis.WebSocket = class {
    constructor() { opened.push("WebSocket"); this.readyState = 0 }
    close() {}
  }
  const {Socket, LongPoll} = await import("../../../deps/phoenix/priv/static/phoenix.mjs")
  const socket = new Socket("/live", {longPollFallbackMs: 5, sessionStorage: storage})
  socket.transportConnect = () => {
    if (socket.transport === LongPoll) { opened.push("LongPoll"); socket.onConnOpen() }
    else socket.conn = new WebSocket()
  }
  socket.resetHeartbeat = () => {}
  socket.connect()
  while (!opened.includes("LongPoll")) await new Promise(resolve => setTimeout(resolve, 5))
  return opened
}

test("a tab that fell back to long polling tries the WebSocket on its next page load", async () => {
  const storage = tab()
  assert.deepEqual(await load(storage), ["WebSocket", "LongPoll"])
  // Phoenix alone keeps the tab on long polling.
  assert.deepEqual(await load(storage), ["LongPoll"])

  tryWebSocket(storage)
  assert.deepEqual(await load(storage), ["WebSocket", "LongPoll"])
})

test("the app does so before it makes its socket", () => {
  const app = readFileSync(new URL("../app.js", import.meta.url), "utf8")
  const call = app.indexOf("tryWebSocket(window.sessionStorage)")
  assert.ok(call > 0 && call < app.indexOf("new LiveSocket("))
})
