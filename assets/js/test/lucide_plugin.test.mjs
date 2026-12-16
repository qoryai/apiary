// The Tailwind plugin of the Lucide icons (assets/vendor/lucide.js): each file in
// assets/vendor/lucide/icons/ becomes a "lucide-<name>" class, a mask in the text colour,
// scaled from Lucide's 24 px grid to the element. `node --test 'assets/js/test/*.test.mjs'`
// (no npm). Tailwind's `plugin` is not installed here, so the test puts a stand-in for it
// where `require("tailwindcss/plugin")` finds it.

import {test} from "node:test"
import assert from "node:assert/strict"
import fs from "node:fs"
import path from "node:path"
import Module, {createRequire} from "node:module"
import {fileURLToPath} from "node:url"

const here = path.dirname(fileURLToPath(import.meta.url))
const vendor = path.join(here, "../../vendor")
const require = createRequire(import.meta.url)

// The stand-in: Tailwind's `plugin(fn)` returns an object whose `handler` is `fn`.
const stub = path.join(here, "tailwindcss-plugin-stand-in.js")
const resolve = Module._resolveFilename
Module._resolveFilename = function (request, ...rest) {
  return request === "tailwindcss/plugin" ? stub : resolve.call(this, request, ...rest)
}
const standIn = new Module(stub)
standIn.exports = handler => ({handler})
standIn.loaded = true
Module._cache[stub] = standIn

// What the plugin hands to `matchComponents`: each value's rules, by the value's name.
const run = () => {
  const {handler} = require(path.join(vendor, "lucide.js"))
  let rules = {}
  handler({
    theme: key => ({"spacing.4": "1rem"})[key],
    matchComponents: (components, {values}) => {
      for (const [name, value] of Object.entries(values)) {
        rules[name] = components.lucide(value)
      }
    },
  })
  return rules
}

test("each vendored icon is a class, a mask in the text colour scaled to the element", () => {
  const rules = run()
  const files = fs.readdirSync(path.join(vendor, "lucide/icons")).map(f => path.basename(f, ".svg"))

  assert.equal(files.length, 6)
  assert.deepEqual(Object.keys(rules).sort(), files.sort())

  for (const name of files) {
    const rule = rules[name]
    const svg = fs.readFileSync(path.join(vendor, "lucide/icons", `${name}.svg`), "utf8")

    assert.equal(
      rule[`--lucide-${name}`],
      `url('data:image/svg+xml;utf8,${encodeURIComponent(svg.replace(/\r?\n|\r/g, ""))}')`,
    )
    assert.equal(rule["mask"], `var(--lucide-${name})`)
    assert.equal(rule["-webkit-mask"], `var(--lucide-${name})`)
    assert.equal(rule["mask-repeat"], "no-repeat")
    assert.equal(rule["mask-size"], "100% 100%")
    assert.equal(rule["-webkit-mask-size"], "100% 100%")
    assert.equal(rule["background-color"], "currentColor")
    assert.equal(rule["width"], "1rem")
    assert.equal(rule["height"], "1rem")
  }
})

test("the mask's size comes after the mask, which would reset it", () => {
  const keys = Object.keys(run()["git-merge"])

  assert.ok(keys.indexOf("mask-size") > keys.indexOf("mask"))
  assert.ok(keys.indexOf("-webkit-mask-size") > keys.indexOf("-webkit-mask"))
})
