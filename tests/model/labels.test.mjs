// Tests for model/Labels.js: the icon, the texts and the time.
import { test } from "node:test"
import assert from "node:assert/strict"
import { MARKUP } from "../fixtures.mjs"
import { loadModel } from "../load-model.mjs"

const Labels = loadModel("Labels")

test("icon and labels per state", () => {
  assert.deepEqual(Labels.iconSpec("down").tone, "dim")
  assert.deepEqual(Labels.iconSpec("missing").tone, "dim")
  assert.deepEqual(Labels.iconSpec("up"), { glyph: "\u{F0498}", tone: "normal", pulse: false })
  assert.equal(Labels.iconSpec("connecting").pulse, true)
  assert.equal(Labels.iconSpec("connecting").tone, "accent")
  assert.equal(Labels.iconSpec("failed").tone, "error")
  assert.equal(Labels.tooltipText("up", "work"), "VPN: work — connected")
  assert.equal(Labels.tooltipText("down", ""), "VPN: disconnected")
  assert.equal(Labels.tooltipText("up", MARKUP), "VPN: connected")
  // A translator that reorders placeholders still gets both values.
  const tr = (key, en) => (key === "tooltip.withProfile" ? "%2 (%1)" : en)
  assert.equal(Labels.tooltipText("connecting", "work", tr), "connecting (work)")
  // "$&" in a value is not treated as a replacement pattern.
  const tr2 = (key, en) => (key === "state.up" ? "$&$1" : en)
  assert.equal(Labels.tooltipText("up", "work", tr2), "VPN: work — $&$1")
})

test("uptime for the panel header", () => {
  assert.equal(Labels.formatUptime(0), "0:00")
  assert.equal(Labels.formatUptime(59), "0:59")
  assert.equal(Labels.formatUptime(61), "1:01")
  assert.equal(Labels.formatUptime(3723), "1:02:03")
  assert.equal(Labels.formatUptime(36000), "10:00:00")
  assert.equal(Labels.formatUptime(-5), "")
  assert.equal(Labels.uptimeText(1000, 4723), "1:02:03")
  assert.equal(Labels.uptimeText(1000, 1060), "1:00")
  assert.equal(Labels.uptimeText(0, 1060), "")
  // A clock behind the start time shows no uptime rather than a negative one.
  assert.equal(Labels.uptimeText(2000, 1000), "")
  assert.equal(Labels.uptimeText(1000, undefined), "")
})
