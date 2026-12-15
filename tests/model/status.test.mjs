// Tests for model/Status.js: the state of the tunnel and its transitions.
import { test } from "node:test"
import assert from "node:assert/strict"
import { MARKUP, status } from "../fixtures.mjs"
import { loadModel } from "../load-model.mjs"

const Status = loadModel("Status")
const Strings = loadModel("Strings")

test("parseStatus accepts the CLI contract", () => {
  const r = Status.parseStatus(status({ profile: "work", state: "up", url: null, message: null }))
  assert.deepEqual(r, { ok: true, state: "up", profile: "work", url: "", message: "", ip: "", since: 0, mode: "" })
  const down = Status.parseStatus(status({ profile: null, state: "down", url: null, message: null }))
  assert.equal(down.ok, true)
  assert.equal(down.profile, "")
})

test("bad JSON and unknown shapes are rejected so the last state is kept", () => {
  for (const raw of ["", "   ", "{", "not json", "[]", "null", "42", '"up"', status({ state: "exploded" }), status({ profile: "x" }), "x".repeat(70000)]) {
    assert.equal(Status.parseStatus(raw).ok, false, raw.slice(0, 40))
  }
  assert.equal(Status.parseStatus(undefined).ok, false)
  // A garbled line between two good ones leaves the good state and does not
  // count as a transition.
  const { last, notices } = track(
    { s: { profile: "work", state: "up" } },
    "{garbage",
    { s: { profile: "work", state: "up" } }
  )
  assert.equal(last.state, "up")
  assert.deepEqual(notices, [])
})

test("status message is bounded and flattened", () => {
  const r = Status.parseStatus(status({ profile: "work", state: "failed", message: "a\nb" + "x".repeat(1000) }))
  assert.ok(r.message.length <= Strings.MAX_MESSAGE)
  assert.doesNotMatch(r.message, /\n/)
  assert.equal(Status.parseStatus(status({ state: "failed", message: { toString: 1 } })).message, "")
})

test("tunnel mode: only for an up tunnel, and only the two the CLI knows", () => {
  const mode = obj => Status.parseStatus(status({ profile: "work", ...obj })).mode
  assert.equal(mode({ state: "up", mode: "full" }), "full")
  assert.equal(mode({ state: "up", mode: "split" }), "split")
  assert.equal(mode({ state: "connecting", mode: "split" }), "")
  for (const bad of [null, undefined, "", "legacy", "SPLIT", true, 1, ["split"], MARKUP]) {
    assert.equal(mode({ state: "up", mode: bad }), "", String(bad))
  }
})

test("sameTunnel: only an up tunnel of the same profile goes on, not a new connection of it", () => {
  const up = { state: "up", profile: "work", since: 1700000000 }
  assert.equal(Status.sameTunnel(up, { ...up }), true)
  assert.equal(Status.sameTunnel(null, up), false)
  assert.equal(Status.sameTunnel(up, { ...up, profile: "lab" }), false)
  // A reconnect between two polls
  assert.equal(Status.sameTunnel(up, { ...up, since: up.since + 5 }), false)
  assert.equal(Status.sameTunnel(up, { ...up, state: "connecting" }), false)
  assert.equal(Status.sameTunnel({ ...up, state: "connecting" }, up), false)
  assert.equal(Status.sameTunnel({ state: "down", profile: "" }, { state: "down", profile: "" }), false)
})

function track(...lines) {
  // Feeds status lines as the service does: a bad one is skipped, each good one
  // is compared with the last good one.
  let last = null
  const notices = []
  for (const line of lines) {
    const parsed = Status.parseStatus(typeof line === "string" ? line : status(line.s))
    if (!parsed.ok) continue
    const notice = Status.transitionNotice(last, parsed, line.expectingDrop === true)
    last = parsed
    if (notice) notices.push(notice)
  }
  return { last, notices }
}

test("transitions: down → connecting → up notifies connected once", () => {
  const { notices } = track(
    { s: { profile: null, state: "down" } },
    { s: { profile: "work", state: "connecting", url: "https://vpn.example.com/" } },
    { s: { profile: "work", state: "up" } },
    { s: { profile: "work", state: "up" } }
  )
  assert.deepEqual(notices, [{ kind: "connected", profile: "work" }])
})

test("transitions: the first status after start is silent", () => {
  assert.deepEqual(track({ s: { profile: "work", state: "up" } }).notices, [])
  assert.deepEqual(track({ s: { profile: "work", state: "failed", message: "x" } }).notices, [])
})

test("transitions: → failed notifies with the message, once", () => {
  const { notices } = track(
    { s: { profile: "work", state: "connecting" } },
    { s: { profile: "work", state: "failed", message: "SAML timeout" } },
    { s: { profile: "work", state: "failed", message: "SAML timeout" } }
  )
  assert.deepEqual(notices, [{ kind: "failed", profile: "work", message: "SAML timeout" }])
})

test("transitions: an unexpected drop from up notifies disconnected", () => {
  const { notices } = track({ s: { profile: "work", state: "up" } }, { s: { profile: null, state: "down" } })
  assert.deepEqual(notices, [{ kind: "disconnected", profile: "work" }])
})

test("transitions: up → failed is one failed notice carrying the message", () => {
  const { notices } = track({ s: { profile: "work", state: "up" } }, { s: { profile: null, state: "failed", message: "peer reset" } })
  assert.deepEqual(notices, [{ kind: "failed", profile: "work", message: "peer reset" }])
})

test("transitions: the user's own Disconnect does not notify", () => {
  const { notices } = track({ s: { profile: "work", state: "up" } }, { s: { profile: null, state: "down" }, expectingDrop: true })
  assert.deepEqual(notices, [])
  const failedOnDown = track({ s: { profile: "work", state: "up" } }, { s: { profile: "work", state: "failed" }, expectingDrop: true })
  assert.deepEqual(failedOnDown.notices, [])
})

test("transitions: switching profiles notifies the new one", () => {
  const { notices } = track({ s: { profile: "a", state: "up" } }, { s: { profile: "b", state: "up" } })
  assert.deepEqual(notices, [{ kind: "connected", profile: "b" }])
})

test("transitions: connecting → down (login abandoned) is silent", () => {
  assert.deepEqual(track({ s: { profile: "a", state: "connecting" } }, { s: { profile: null, state: "down" } }).notices, [])
})

test("toggleAction disconnects an up or connecting tunnel and connects otherwise", () => {
  assert.equal(Status.toggleAction("up"), "down")
  assert.equal(Status.toggleAction("connecting"), "down")
  assert.equal(Status.toggleAction("down"), "up")
  assert.equal(Status.toggleAction("failed"), "up")
  assert.equal(Status.toggleAction("missing"), "up")
})

test("poll interval: 3 s while connecting or right after an action", () => {
  assert.equal(Status.pollIntervalMs("connecting", 15, 0), 3000)
  assert.equal(Status.pollIntervalMs("down", 15, 3), 3000)
  assert.equal(Status.pollIntervalMs("up", 15, 0), 15000)
})
