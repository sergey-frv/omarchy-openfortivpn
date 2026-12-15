// Tests for the translations.
import { test } from "node:test"
import assert from "node:assert/strict"
import { readdirSync } from "node:fs"
import { source } from "./fixtures.mjs"

const CATALOGS = { en: JSON.parse(source("i18n/en.json")), ru: JSON.parse(source("i18n/ru.json")) }

test("i18n: both catalogs have the same keys and placeholders, and no empty text", () => {
  assert.deepEqual(Object.keys(CATALOGS.ru).sort(), Object.keys(CATALOGS.en).sort())
  for (const [key, text] of Object.entries(CATALOGS.en)) {
    assert.notEqual(text.trim(), "", key)
    assert.notEqual(CATALOGS.ru[key].trim(), "", key)
    const placeholders = value => (value.match(/%\d/g) || []).sort()
    assert.deepEqual(placeholders(CATALOGS.ru[key]), placeholders(text), key)
  }
})

test("i18n: every key in the code is in the catalogs, and every key there is in the code", () => {
  const modules = readdirSync(new URL("../model/", import.meta.url)).map(name => `model/${name}`)
  const code = ["Panel.qml", "Service.qml", ...modules].map(source).join("\n")
  const called = [...code.matchAll(/\b(?:t|tr)\("([^"]+)"/g)].map(match => match[1])
  assert.ok(called.length > 30, "the calls are found")
  for (const key of called) assert.ok(key in CATALOGS.en, key)
  for (const key of Object.keys(CATALOGS.en)) assert.ok(code.includes(`"${key}"`), key)
})
