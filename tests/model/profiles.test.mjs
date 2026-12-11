// Tests for model/Profiles.js: the list of profiles.
import { test } from "node:test"
import assert from "node:assert/strict"
import { MARKUP } from "../fixtures.mjs"
import { loadModel } from "../load-model.mjs"

const Profiles = loadModel("Profiles")

test("parseProfiles drops invalid names, folds duplicates and bounds the list", () => {
  const r = Profiles.parseProfiles(JSON.stringify(["work", "work", MARKUP, "-x", 7, null, "test"]))
  assert.deepEqual(r, { ok: true, profiles: ["work", "test"] })
  assert.equal(Profiles.parseProfiles("{").ok, false)
  assert.equal(Profiles.parseProfiles('{"a":1}').ok, false)
  const many = Array.from({ length: 500 }, (_, i) => "p" + i)
  assert.equal(Profiles.parseProfiles(JSON.stringify(many)).profiles.length, 100)
})

test("displayProfiles adds the current profile when the list lags", () => {
  assert.deepEqual(Profiles.displayProfiles(["a", "b"], "c"), ["c", "a", "b"])
  assert.deepEqual(Profiles.displayProfiles(["a", "b"], "a"), ["a", "b"])
  assert.deepEqual(Profiles.displayProfiles(null, ""), [])
})
