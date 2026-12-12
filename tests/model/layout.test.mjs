// Tests for model/Layout.js: keys of the Russian layout.
import { test } from "node:test"
import assert from "node:assert/strict"
import { loadModel } from "../load-model.mjs"

const Layout = loadModel("Layout")

test("latinKey: a Cyrillic letter is the Latin letter of the same key", () => {
  // The vim keys, gg and G, and the letters of the panel
  for (const [cyrillic, latin] of [["о", "j"], ["л", "k"], ["р", "h"], ["д", "l"], ["п", "g"], ["П", "G"],
    ["ч", "x"], ["Ч", "X"], ["к", "r"], ["в", "d"], ["щ", "o"], ["с", "c"], ["Д", "L"]]) {
    assert.equal(Layout.latinKey(cyrillic), latin, cyrillic)
  }
  // The key of / gives a dot in the Russian layout
  assert.equal(Layout.latinKey("."), "/")
})

test("latinKey: other text stays as it is", () => {
  for (const text of ["j", "G", "/", "1", " ", "", "ab", "ж1"]) assert.equal(Layout.latinKey(text), text)
})
