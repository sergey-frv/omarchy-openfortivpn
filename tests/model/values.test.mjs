// Tests for model/Values.js: the validation of single values.
import { test } from "node:test"
import assert from "node:assert/strict"
import { MARKUP, status } from "../fixtures.mjs"
import { loadModel } from "../load-model.mjs"

const Status = loadModel("Status")
const Values = loadModel("Values")

test("profile names are validated before reaching argv", () => {
  assert.equal(Values.validProfile("work"), "work")
  assert.equal(Values.validProfile("work_2-eu"), "work_2-eu")
  for (const bad of ["", "-rf", "--help", "a b", "a;b", "$(id)", "../x", MARKUP, "x".repeat(65), null, 5, {}]) {
    assert.equal(Values.validProfile(bad), "", String(bad))
  }
  assert.equal(Values.validProfile("x".repeat(64)), "x".repeat(64))
  const r = Status.parseStatus(status({ profile: MARKUP, state: "up" }))
  assert.equal(r.ok, true)
  assert.equal(r.profile, "")
})

test("only https login URLs with a plain host are opened", () => {
  assert.equal(Values.isSafeLoginUrl("https://vpn.example.com/remote/saml/start?redirect=1"), true)
  assert.equal(Values.isSafeLoginUrl("https://vpn.example.com:10443/x"), true)
  assert.equal(Values.isSafeLoginUrl("https://127.0.0.1:8020"), true)
  for (const bad of [
    "http://vpn.example.com/",
    "javascript:alert(1)",
    "file:///etc/passwd",
    "HTTPS://vpn.example.com",
    "https://",
    "https://good.example@evil.example/",
    "https://vpn.example.com/a b",
    "https://vpn.example.com/\nx",
    " https://vpn.example.com/",
    "--new-window",
    "https://" + "a".repeat(3000),
    MARKUP,
    null,
    42
  ]) {
    assert.equal(Values.isSafeLoginUrl(bad), false, String(bad))
    assert.deepEqual(Values.browserArgv(bad), [])
  }
  assert.deepEqual(Values.browserArgv("https://vpn.example.com/x"), ["omarchy-launch-browser", "https://vpn.example.com/x"])
  // A non-https url in status is dropped, not passed on.
  const r = Status.parseStatus(status({ profile: "work", state: "connecting", url: "http://vpn.example.com/" }))
  assert.equal(r.url, "")
})

test("tunnel address and start time: only for an up tunnel, and only when well-formed", () => {
  const up = Status.parseStatus(status({ profile: "work", state: "up", ip: "10.0.0.42", since: 1795678373 }))
  assert.equal(up.ip, "10.0.0.42")
  assert.equal(up.since, 1795678373)
  const connecting = Status.parseStatus(status({ profile: "work", state: "connecting", ip: "10.0.0.42", since: 1795678373 }))
  assert.equal(connecting.ip, "")
  assert.equal(connecting.since, 0)
  for (const ip of ["256.1.1.1", "10.0.0", "10.0.0.42 ", "::1", MARKUP, 42, null]) assert.equal(Values.validIpv4(ip), "", String(ip))
  for (const since of ["1795678373", -1, 0, 1e12, NaN, Infinity, null]) assert.equal(Values.validSince(since), 0, String(since))
})

test("copying the address: wl-copy argv for an IPv4 address only", () => {
  assert.deepEqual(Values.copyArgv("10.0.0.42"), ["wl-copy", "--", "10.0.0.42"])
  for (const ip of ["", "-x", "10.0.0.1; rm -rf /", "$(id)", MARKUP, null]) assert.deepEqual(Values.copyArgv(ip), [], String(ip))
})

test("typedTarget leaves nothing of a pasted URL but its scheme, host and port", () => {
  for (const [typed, target] of [
    ["  git.example.com\n", "git.example.com"],
    ["git.example.com:8443", "git.example.com:8443"],
    ["https://git.example.com/team/repo?token=secret#secret", "https://git.example.com"],
    ["https://login:secret@git.example.com:8443/", "https://git.example.com:8443"],
    ["https://login:sec@ret@git.example.com", "https://git.example.com"],
    ["HTTP://git.example.com?token=secret", "HTTP://git.example.com"],
    ["https://git.example.com\\@secret", "https://git.example.com"],
    ["ssh://git@git.example.com/secret", "ssh://git.example.com"],
    ["login:secret@git.example.com/secret", "git.example.com"],
    ["git.example.com/login?next=https://secret.example.com/secret", "git.example.com"],
    ["git.example.com#secret", "git.example.com"],
    ["192.0.2.10/secret/secret", "192.0.2.10"],
    ["192.0.2.10/secret", "192.0.2.10"],
    ["192.0.2.10/123456", "192.0.2.10"],
    // A subnet, and what looks like a misspelt one: the CLI says what is wrong with it
    ["10.0.0.0/16", "10.0.0.0/16"],
    ["10.0.0.0/", "10.0.0.0/"],
    ["10.0.0.0/l6", "10.0.0.0/l6"],
    ["10.0.0.0/255.255.0.0", "10.0.0.0/255.255.0.0"],
    ["[2001:db8::1]:443", "[2001:db8::1]:443"],
    ["https://", "https://"],
    ["/secret", ""]
  ]) {
    assert.equal(Values.typedTarget(typed), target, typed)
  }
  assert.ok(Values.typedTarget("a".repeat(1e6)).length <= 1000)
  for (const blank of ["", "  \n", null, undefined, 5, {}]) assert.equal(Values.typedTarget(blank), "")
})
