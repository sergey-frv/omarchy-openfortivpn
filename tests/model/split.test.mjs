// Tests for model/Split.js: the split tunnel list and its changes.
import { test } from "node:test"
import assert from "node:assert/strict"
import { CLI, MARKUP, run, source } from "../fixtures.mjs"
import { loadModel } from "../load-model.mjs"

const Split = loadModel("Split")

test("argv of routes and split: the typed text is one argument after --", () => {
  assert.deepEqual(Split.routesArgv(CLI, "work"), [CLI, "routes", "list", "--profile", "work", "--json"])

  // setsid: the command goes on when the shell that waits for it is restarted
  const change = ["setsid", "--fork", "--wait", CLI]
  assert.deepEqual(Split.changeArgv(CLI, "work", "add", "git.example.com"),
    [...change, "routes", "add", "--profile", "work", "--", "git.example.com"])
  assert.deepEqual(Split.changeArgv(CLI, "work", "remove", "10.0.0.0/16"),
    [...change, "routes", "remove", "--profile", "work", "--", "10.0.0.0/16"])
  assert.deepEqual(Split.changeArgv(CLI, "work", "apply"), [...change, "routes", "apply", "--profile", "work"])
  assert.deepEqual(Split.changeArgv(CLI, "work", "on"), [...change, "split", "on", "--profile", "work"])
  assert.deepEqual(Split.changeArgv(CLI, "work", "off", "ignored"), [...change, "split", "off", "--profile", "work"])

  for (const typed of ["--json", "--profile", "-x", "--", "$(id)", "a; rm -rf b", "`id`", "'x' \"y\"", "*", MARKUP]) {
    const argv = Split.changeArgv(CLI, "work", "add", typed)
    assert.equal(argv.indexOf("--"), argv.length - 2, typed)
    assert.ok(typed.startsWith(argv.at(-1)), typed)
    assert.ok(!argv.includes("sh") && !argv.includes("bash") && !argv.includes("-c"))
  }
  const argv = Split.changeArgv(CLI, "work", "add", "https://login:secret@git.example.com/secret?secret")
  assert.doesNotMatch(argv.join(" "), /login|secret/)
})

test("argv of routes and split is empty without anything to run", () => {
  for (const profile of ["", "-x", "--json", "a b", MARKUP, null]) {
    assert.deepEqual(Split.routesArgv(CLI, profile), [])
    assert.deepEqual(Split.changeArgv(CLI, profile, "on"), [])
  }
  for (const action of ["", "list", "toString", "down", null]) assert.deepEqual(Split.changeArgv(CLI, "work", action, "a.example.com"), [])
  for (const blank of ["", "  ", null, undefined]) assert.deepEqual(Split.changeArgv(CLI, "work", "add", blank), [])
  // Only a value of the list is removed
  for (const value of ["", "--all", "https://git.example.com/", MARKUP, null]) assert.deepEqual(Split.changeArgv(CLI, "work", "remove", value), [])
  assert.deepEqual(Split.routesArgv("", "work"), [])
  assert.deepEqual(Split.changeArgv("", "work", "on"), [])
})

// What `fortivpn routes list --json` prints; change returns other text or changes the object
function routesJson(change = r => r) {
  const list = {
    profile: "work", split: true, pending: "",
    routes: [
      { value: "corp.example.com", kind: "name", addresses: ["192.0.2.10", "192.0.2.11"] },
      { value: "10.0.0.0/16", kind: "subnet", addresses: [] },
      { value: "192.0.2.20", kind: "address", addresses: [] }
    ]
  }
  return JSON.stringify(change(list) ?? list)
}

test("parseRoutes accepts the CLI contract", () => {
  assert.deepEqual(Split.parseRoutes(routesJson()), {
    ok: true, split: true, pending: "",
    routes: [
      { value: "corp.example.com", addresses: ["192.0.2.10", "192.0.2.11"] },
      { value: "10.0.0.0/16", addresses: [] },
      { value: "192.0.2.20", addresses: [] }
    ]
  })
  assert.deepEqual(Split.parseRoutes(routesJson(r => { r.split = false; r.pending = "reconnect"; r.routes = [] }) + "\n"),
    { ok: true, split: false, pending: "reconnect", routes: [] })
  assert.equal(Split.parseRoutes(routesJson(r => { r.pending = "apply" })).pending, "apply")
  // Only the fields of the contract get through.
  const extra = Split.parseRoutes(routesJson(r => { r.more = MARKUP; r.routes = [{ ...r.routes[1], more: MARKUP }] }))
  assert.doesNotMatch(JSON.stringify(extra), /img/)
})

test("parseRoutes rejects the whole list when any part of it is not the contract", () => {
  const bad = [undefined, "", "  ", "{", "[]", "null", "42", "Error: no such profile"]
  for (const split of [null, "true", 1]) bad.push(routesJson(r => { r.split = split }))
  for (const pending of [null, undefined, "later", MARKUP]) bad.push(routesJson(r => { r.pending = pending }))
  for (const routes of [null, {}, "x", [null], [[]], ["corp.example.com"]]) bad.push(routesJson(r => { r.routes = routes }))
  for (const value of [MARKUP, "", null, "--help", "-x.example.com", "Corp.example.com", "example", "a..example.com",
    "example.com.", "*.example.com", "10.0.0.256", "10.0.0.0/16/8", "corp.example.com\n", "c\u00f6rp.example.com",
    "a".repeat(64) + ".example.com", "a.".repeat(130) + "com"]) {
    bad.push(routesJson(r => { r.routes[0].value = value }))
  }
  for (const addresses of [null, "192.0.2.10", [MARKUP], ["192.0.2.10", 5], ["::1"]]) {
    bad.push(routesJson(r => { r.routes[0].addresses = addresses }))
  }
  for (const raw of bad) {
    const parsed = Split.parseRoutes(raw)
    assert.equal(parsed.ok, false, String(raw).slice(0, 200))
    assert.ok(parsed.error.length > 0)
  }
})

test("parseRoutes takes the longest list a profile can have and bounds the rest", () => {
  // The limit of the parser that the CLI and the root script share; the output is longer than a status may be
  const limit = Number(/^PROFILE_ROUTES_MAX=(\d+)/m.exec(source("system/openfortivpn-profiles.sh"))[1])
  const long = routesJson(r => {
    r.routes = Array.from({ length: limit }, (_, i) => ({
      value: `host-${i}.department.corp.example.com`, kind: "name", addresses: [`10.0.${i >> 8}.${i & 255}`]
    }))
  })
  assert.ok(long.length > 65536)
  assert.equal(Split.parseRoutes(long).routes.length, limit)
  // Every name with as many addresses as the root script keeps for one
  const addresses = Number(/^MAX_ADDRESSES=(\d+)/m.exec(source("system/openfortivpn-split"))[1])
  const full = routesJson(r => {
    r.routes = Array.from({ length: limit }, (_, i) => ({
      value: `host-${i}.department.corp.example.com`, kind: "name",
      addresses: Array.from({ length: addresses }, (_, j) => `100.100.100.${100 + j % 100}`)
    }))
  })
  assert.equal(Split.parseRoutes(full).routes.length, limit)
  assert.equal(Split.parseRoutes(routesJson(r => { r.more = "x".repeat(2 * full.length) })).ok, false)
  assert.equal(Split.parseRoutes(routesJson(r => { r.routes = Array.from({ length: limit + 1 }, () => r.routes[2]) })).ok, false)
})

test("routesOutcome: the list, or the last good one with the reason", () => {
  const good = Split.routesOutcome(run({ output: routesJson(), errors: "Warning: a:1: x\n" }), null)
  assert.equal(good.error, "")
  assert.equal(good.routes.routes.length, 3)
  assert.deepEqual(good.routes.warnings, ["a:1: x"])
  // A new object would rebuild the rows on the screen.
  assert.equal(Split.routesOutcome(run({ output: routesJson(), errors: "Warning: a:1: x\n" }), good.routes).routes, good.routes)
  assert.notEqual(Split.routesOutcome(run({ output: routesJson() }), good.routes).routes, good.routes)

  assert.deepEqual(Split.routesOutcome(run({ exitCode: 1, output: routesJson(), errors: "Error: no\n" }), good.routes),
    { routes: good.routes, error: "no", log: "" })
  assert.equal(Split.routesOutcome(run({ exitCode: 15, timedOut: true }), null).error, "fortivpn did not answer in time")
  const unreadable = Split.routesOutcome(run({ output: "{" }), good.routes)
  assert.equal(unreadable.routes, good.routes)
  assert.equal(unreadable.error, "fortivpn printed an answer the panel cannot read")
  assert.equal(unreadable.log, "list is not JSON")
})

test("changeOutcome: a failure is told once, on the screen or in a notification", () => {
  const refused = run({ exitCode: 1, errors: "Error: no DNS\n" })
  assert.deepEqual(Split.changeOutcome(run({ output: "Added\n", errors: "Warning: no address\n" }), "work", false),
    { error: "", warnings: ["no address"], notice: null })
  assert.deepEqual(Split.changeOutcome(refused, "work", true), { error: "no DNS", warnings: [], notice: null })
  assert.deepEqual(Split.changeOutcome(refused, "work", false),
    { error: "no DNS", warnings: [], notice: { kind: "changeFailed", profile: "work", message: "no DNS" } })
  assert.match(Split.changeOutcome(run({ exitCode: 15, timedOut: true }), "work", true).error, /more than two minutes/)
})

test("routesWarnings: those of the list and of the last change, each once", () => {
  assert.deepEqual(Split.routesWarnings(null, []), [])
  assert.deepEqual(Split.routesWarnings({ warnings: ["a"] }, ["b", "a"]), ["b", "a"])
  assert.deepEqual(Split.routesWarnings({ warnings: ["a"] }, []), ["a"])
})
