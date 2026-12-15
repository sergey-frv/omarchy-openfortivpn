// Tests for Panel.qml as text: what it uses of the service and how it shows texts.
import { test } from "node:test"
import assert from "node:assert/strict"
import { source } from "./fixtures.mjs"

test("panel: everything it uses of the service exists there and in its stand-in", () => {
  const panel = source("Panel.qml")
  const start = panel.indexOf("id: pendingService")
  const pending = panel.slice(start, panel.indexOf("\n  }\n", start))
  const declares = (text, name) => new RegExp(`(property \\w+|function) ${name}\\b`).test(text)
  const used = new Set([...panel.matchAll(/\bvpn\.(\w+)/g)].map(match => match[1]))
  assert.ok(used.size > 20, "the uses are found")
  for (const name of used) {
    assert.ok(declares(source("Service.qml"), name), `Service.qml: ${name}`)
    assert.ok(declares(pending, name), `pendingService: ${name}`)
  }
})

test("panel: its own texts are plain text", () => {
  const blocks = [...source("Panel.qml").matchAll(/\bText \{([^{}]*)/g)]
  assert.ok(blocks.length >= 3, "the texts are found")
  for (const [block] of blocks) assert.match(block, /textFormat: Text\.PlainText/)
})
