// tryWebSocket/1 makes a page load try the WebSocket first, whatever the tab used before.
// Phoenix's socket falls back to long polling after `longPollFallbackMs` and then keeps to
// it, under this key, until the tab closes: one slow page load would slow every later one.
export const tryWebSocket = storage => storage.removeItem("phx:fallback:LongPoll")
