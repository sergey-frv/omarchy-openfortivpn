// Tests for model/Check.js: the check of one name or address.
import { test } from "node:test"
import assert from "node:assert/strict"
import { CLI, MARKUP, run } from "../fixtures.mjs"
import { loadModel } from "../load-model.mjs"

const Check = loadModel("Check")
const Strings = loadModel("Strings")

test("argv of check: the typed text is one argument after --", () => {
  assert.deepEqual(Check.checkArgv(CLI, "work", " git.example.com "),
    [CLI, "check", "--profile", "work", "--json", "--", "git.example.com"])

  for (const typed of ["--json", "--profile", "-x", "--", "$(id)", "a; rm -rf b", "`id`", "'x' \"y\"", "*", MARKUP]) {
    const argv = Check.checkArgv(CLI, "work", typed)
    assert.equal(argv.indexOf("--"), argv.length - 2, typed)
    assert.ok(typed.startsWith(argv.at(-1)), typed)
    assert.ok(!argv.includes("sh") && !argv.includes("bash") && !argv.includes("-c"))
  }
  const argv = Check.checkArgv(CLI, "work", "https://login:secret@git.example.com/secret?secret")
  assert.doesNotMatch(argv.join(" "), /login|secret/)
})

test("argv of check is empty without anything to run", () => {
  for (const profile of ["", "-x", "--json", "a b", MARKUP, null]) assert.deepEqual(Check.checkArgv(CLI, profile, "git.example.com"), [])
  for (const blank of ["", "  ", null, undefined]) assert.deepEqual(Check.checkArgv(CLI, "work", blank), [])
  assert.deepEqual(Check.checkArgv("", "work", "git.example.com"), [])
})

// What `fortivpn check --json` prints
function checkJson(change = c => c) {
  const check = {
    target: "git.example.com:443", host: "git.example.com", port: 443,
    dns: { status: "NOERROR", servers: ["192.0.2.53", "192.0.2.54"], addresses: ["192.0.2.10"] },
    tcp: { ok: true, address: "192.0.2.10", error: null },
    path: "direct", listed: true, fix: "apply"
  }
  return JSON.stringify(change(check) ?? check)
}

test("parseCheck accepts the CLI contract, null becomes an empty text", () => {
  assert.deepEqual(Check.parseCheck(checkJson()), {
    ok: true, port: 443,
    dns: { status: "NOERROR", addresses: ["192.0.2.10"] },
    tcp: { ok: true, address: "192.0.2.10", error: "" },
    path: "direct", listed: true, fix: "apply"
  })
  // NXDOMAIN: nothing to connect to
  const unknown = Check.parseCheck(checkJson(c => {
    c.dns = { status: "NXDOMAIN", servers: ["192.0.2.53"], addresses: [] }
    c.tcp = { ok: false, address: null, error: "No address to connect to" }
    c.path = null
  }))
  assert.deepEqual(unknown.tcp, { ok: false, address: "", error: "No address to connect to" })
  assert.equal(unknown.path, "")
  // An IPv4 address is not asked for in DNS
  const address = Check.parseCheck(checkJson(c => {
    c.host = "192.0.2.10"
    c.dns = { status: null, servers: [], addresses: [] }
    c.tcp = { ok: false, address: "192.0.2.10", error: "Connection refused" }
    c.path = "vpn"
    c.listed = null
    c.fix = null
  }))
  assert.equal(address.ok, true)
  assert.equal(address.dns.status, "")
  assert.equal(address.path, "vpn")
  assert.equal(address.listed, null)
  assert.equal(address.fix, "")
})

test("parseCheck rejects what is not the contract and bounds the reason of a failure", () => {
  const bad = [undefined, "", "{", "[]", "null", "42", "Error: VPN is not connected",
    checkJson(c => { c.more = "x".repeat(70000) })]
  for (const port of [null, "443", 0, 65536, 1.5, -1]) bad.push(checkJson(c => { c.port = port }))
  for (const dns of [null, [], "x"]) bad.push(checkJson(c => { c.dns = dns }))
  for (const status of [MARKUP, "", 5, "x".repeat(40)]) bad.push(checkJson(c => { c.dns.status = status }))
  for (const list of [null, "192.0.2.53", [MARKUP], [5]]) {
    bad.push(checkJson(c => { c.dns.addresses = list }))
  }
  for (const tcp of [null, [], { ok: "true", address: null, error: null }, { ok: true, address: null, error: null },
    { ok: false, address: MARKUP, error: "x" }]) {
    bad.push(checkJson(c => { c.tcp = tcp }))
  }
  for (const path of ["", "both", MARKUP, 1]) bad.push(checkJson(c => { c.path = path }))
  for (const listed of [undefined, "", "true", 1]) bad.push(checkJson(c => { c.listed = listed }))
  for (const fix of [undefined, "", "remove", MARKUP]) bad.push(checkJson(c => { c.fix = fix }))
  for (const raw of bad) assert.equal(Check.parseCheck(raw).ok, false, String(raw).slice(0, 300))

  const long = Check.parseCheck(checkJson(c => { c.tcp = { ok: false, address: "192.0.2.10", error: "a\nb\u001b[31m" + "x".repeat(1000) } }))
  assert.ok(long.tcp.error.length <= Strings.MAX_MESSAGE)
  assert.doesNotMatch(long.tcp.error, /[\n\u001b]/)
})

test("checkOutcome: any output is a result, also one without a connection", () => {
  const good = Check.checkOutcome(run({ exitCode: 1, output: checkJson(), errors: "Warning: IPv6\n" }))
  assert.equal(good.error, "")
  assert.equal(good.result.path, "direct")
  assert.deepEqual(good.result.warnings, ["IPv6"])
  assert.deepEqual(Check.checkOutcome(run({ exitCode: 1, output: "\n", errors: "Error: VPN is not connected\n" })),
    { result: null, error: "VPN is not connected", log: "" })
  assert.equal(Check.checkOutcome(run({ exitCode: 15, timedOut: true })).error, "fortivpn did not answer in time")
  const unreadable = Check.checkOutcome(run({ output: "{}" }))
  assert.equal(unreadable.result, null)
  assert.equal(unreadable.error, "fortivpn printed an answer the panel cannot read")
  assert.notEqual(unreadable.log, "")
})

function checkRows(dns, tcp, path, listed = null, fix = "") {
  return Check.checkRows({ ok: true, port: 443, dns, tcp, path, listed, fix, warnings: [] })
}

test("checkRows: DNS, TCP and the route, each in words", () => {
  const dns = { status: "NOERROR", servers: ["198.51.100.1"], addresses: ["192.0.2.10", "192.0.2.11"] }
  assert.deepEqual(checkRows(dns, { ok: true, address: "192.0.2.10", error: "" }, "vpn"), [
    { label: "DNS", text: "192.0.2.10, 192.0.2.11", tone: "normal" },
    { label: "TCP", text: "connected to 192.0.2.10:443", tone: "normal" },
    { label: "Route", text: "through the VPN", tone: "normal" }
  ])
  assert.deepEqual(checkRows(dns, { ok: false, address: "192.0.2.11", error: "Connection refused" }, "direct"), [
    { label: "DNS", text: "192.0.2.10, 192.0.2.11", tone: "normal" },
    { label: "TCP", text: "no connection to 192.0.2.11:443: Connection refused", tone: "error" },
    { label: "Route", text: "direct, not through the VPN", tone: "normal" }
  ])
  const route = (...args) => checkRows(dns, { ok: true, address: "192.0.2.10", error: "" }, ...args)[2]
  assert.deepEqual(route("vpn", true), { label: "Route", text: "through the VPN", tone: "normal" })
  // The connection of the check works, that of an application does not
  assert.deepEqual(route("vpn", false, "add"), {
    label: "Route", text: "through the VPN, but applications ask another DNS for the name: the applied list does not cover it", tone: "error"
  })
  assert.deepEqual(route("vpn", false, "apply"), {
    label: "Route", text: "through the VPN, but applications ask another DNS for the name: the tunnel does not use it yet", tone: "error"
  })
  assert.deepEqual(route("direct", true, "apply"),
    { label: "Route", text: "direct: it is on the list, but the tunnel does not use this address yet", tone: "normal" })
  assert.equal(route("direct", false, "add").text, "direct, not through the VPN")
})

test("checkRows: an address has no DNS row, a name without an address no route", () => {
  const address = checkRows({ status: "", servers: [], addresses: [] }, { ok: true, address: "192.0.2.10", error: "" }, "direct")
  assert.deepEqual(address.map(row => row.label), ["TCP", "Route"])
  for (const [status, text] of [["NXDOMAIN", "no such name (NXDOMAIN)"], ["TIMEOUT", "the DNS server of the VPN did not answer"],
    ["SERVFAIL", "error SERVFAIL"], ["NOERROR", "the name has no IPv4 address"]]) {
    const rows = checkRows({ status, servers: ["198.51.100.1"], addresses: [] }, { ok: false, address: "", error: "No address to connect to" }, "")
    assert.deepEqual(rows, [
      { label: "DNS", text, tone: "error" },
      { label: "TCP", text: "no address to connect to", tone: "error" }
    ])
  }
  assert.deepEqual(Check.checkRows(null), [])
})

test("checkRows: text of the CLI cannot act as a placeholder or a replacement pattern", () => {
  const rows = checkRows({ status: "", servers: [], addresses: [] }, { ok: false, address: "192.0.2.10", error: "%1 $& %2" }, "")
  assert.equal(rows[0].text, "no connection to 192.0.2.10:443: %1 $& %2")
})
