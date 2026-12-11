// Tests for model/Strings.js: the cleaning of texts.
import { test } from "node:test"
import assert from "node:assert/strict"
import { MARKUP } from "../fixtures.mjs"
import { loadModel } from "../load-model.mjs"

const Strings = loadModel("Strings")

test("neutralizeMarkup leaves no tags, entities or auto-links", () => {
  const out = Strings.neutralizeMarkup(MARKUP)
  assert.doesNotMatch(out, /[<>&]/)
  assert.doesNotMatch(out, /https?:\/\//)
  for (const raw of ["<b>bold</b>", "&lt;img src=x&gt;", "&amp;lt;a href=&quot;https://x&quot;&gt;", "<a href=\"https://evil.example\">ok</a>", "Tom & Jerry", "see https://evil.example/phish"]) {
    const n = Strings.neutralizeMarkup(raw)
    assert.doesNotMatch(n, /[<>&]/, raw)
    assert.doesNotMatch(n, /https?:\/\//, raw)
  }
  assert.equal(Strings.neutralizeMarkup("line1\nline2\u0007"), "line1 line2")
  assert.ok(Strings.neutralizeMarkup("x".repeat(1000)).length <= Strings.MAX_MESSAGE)
})
