// Tests for Model.js and for the polkit rule, which is JavaScript too. Run: node --test tests/model.test.mjs
import { test } from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { createRequire } from "node:module"
import vm from "node:vm"

const require = createRequire(import.meta.url)
const Model = require("../Model.js")

const MARKUP = '<img src="https://example.invalid/x">'

function status(obj) {
  return JSON.stringify(obj)
}

function track(...lines) {
  // Feeds status lines through the reducer, collecting notices.
  let tracker = Model.initialTracker()
  const notices = []
  for (const line of lines) {
    const parsed = Model.parseStatus(typeof line === "string" ? line : status(line.s))
    if (!parsed.ok) continue
    const step = Model.reduceStatus(tracker, parsed, line.expectingDrop === true)
    tracker = step.tracker
    if (step.notice) notices.push(step.notice)
  }
  return { tracker, notices }
}

test("parseStatus accepts the CLI contract", () => {
  const r = Model.parseStatus(status({ profile: "work", state: "up", url: null, message: null }))
  assert.deepEqual(r, { ok: true, state: "up", profile: "work", url: "", message: "", ip: "", since: 0 })
  const down = Model.parseStatus(status({ profile: null, state: "down", url: null, message: null }))
  assert.equal(down.ok, true)
  assert.equal(down.profile, "")
})

test("bad JSON and unknown shapes are rejected so the last state is kept", () => {
  for (const raw of ["", "   ", "{", "not json", "[]", "null", "42", '"up"', status({ state: "exploded" }), status({ profile: "x" }), "x".repeat(70000)]) {
    assert.equal(Model.parseStatus(raw).ok, false, raw.slice(0, 40))
  }
  assert.equal(Model.parseStatus(undefined).ok, false)
  // A garbled line between two good ones leaves the tracker on the good state
  // and does not count as a transition.
  const { tracker, notices } = track(
    { s: { profile: "work", state: "up" } },
    "{garbage",
    { s: { profile: "work", state: "up" } }
  )
  assert.equal(tracker.last.state, "up")
  assert.deepEqual(notices, [])
})

test("profile names are validated before reaching argv", () => {
  assert.equal(Model.validProfile("work"), "work")
  assert.equal(Model.validProfile("work_2-eu"), "work_2-eu")
  for (const bad of ["", "-rf", "--help", "a b", "a;b", "$(id)", "../x", MARKUP, "x".repeat(65), null, 5, {}]) {
    assert.equal(Model.validProfile(bad), "", String(bad))
  }
  assert.equal(Model.validProfile("x".repeat(64)), "x".repeat(64))
  const r = Model.parseStatus(status({ profile: MARKUP, state: "up" }))
  assert.equal(r.ok, true)
  assert.equal(r.profile, "")
})

test("parseProfiles drops invalid names, folds duplicates and bounds the list", () => {
  const r = Model.parseProfiles(JSON.stringify(["work", "work", MARKUP, "-x", 7, null, "test"]))
  assert.deepEqual(r, { ok: true, profiles: ["work", "test"] })
  assert.equal(Model.parseProfiles("{").ok, false)
  assert.equal(Model.parseProfiles('{"a":1}').ok, false)
  const many = Array.from({ length: 500 }, (_, i) => "p" + i)
  assert.equal(Model.parseProfiles(JSON.stringify(many)).profiles.length, 100)
})

test("displayProfiles adds the current profile when the list lags", () => {
  assert.deepEqual(Model.displayProfiles(["a", "b"], "c"), ["c", "a", "b"])
  assert.deepEqual(Model.displayProfiles(["a", "b"], "a"), ["a", "b"])
  assert.deepEqual(Model.displayProfiles(null, ""), [])
})

test("only https login URLs with a plain host are opened", () => {
  assert.equal(Model.isSafeLoginUrl("https://vpn.example.com/remote/saml/start?redirect=1"), true)
  assert.equal(Model.isSafeLoginUrl("https://vpn.example.com:10443/x"), true)
  assert.equal(Model.isSafeLoginUrl("https://127.0.0.1:8020"), true)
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
    assert.equal(Model.isSafeLoginUrl(bad), false, String(bad))
    assert.deepEqual(Model.browserArgv(bad), [])
  }
  assert.deepEqual(Model.browserArgv("https://vpn.example.com/x"), ["omarchy-launch-browser", "https://vpn.example.com/x"])
  // A non-https url in status is dropped, not passed on.
  const r = Model.parseStatus(status({ profile: "work", state: "connecting", url: "http://vpn.example.com/" }))
  assert.equal(r.url, "")
})

test("neutralizeMarkup leaves no tags, entities or auto-links", () => {
  const out = Model.neutralizeMarkup(MARKUP)
  assert.doesNotMatch(out, /[<>&]/)
  assert.doesNotMatch(out, /https?:\/\//)
  for (const raw of ["<b>bold</b>", "&lt;img src=x&gt;", "&amp;lt;a href=&quot;https://x&quot;&gt;", "<a href=\"https://evil.example\">ok</a>", "Tom & Jerry", "see https://evil.example/phish"]) {
    const n = Model.neutralizeMarkup(raw)
    assert.doesNotMatch(n, /[<>&]/, raw)
    assert.doesNotMatch(n, /https?:\/\//, raw)
  }
  assert.equal(Model.neutralizeMarkup("line1\nline2\u0007"), "line1 line2")
  assert.ok(Model.neutralizeMarkup("x".repeat(1000)).length <= Model.MAX_MESSAGE)
})

test("status message is bounded and flattened", () => {
  const r = Model.parseStatus(status({ profile: "work", state: "failed", message: "a\nb" + "x".repeat(1000) }))
  assert.ok(r.message.length <= Model.MAX_MESSAGE)
  assert.doesNotMatch(r.message, /\n/)
  assert.equal(Model.parseStatus(status({ state: "failed", message: { toString: 1 } })).message, "")
})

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
  const { notices, tracker } = track(
    { s: { profile: "work", state: "connecting" } },
    { s: { profile: "work", state: "failed", message: "SAML timeout" } },
    { s: { profile: "work", state: "failed", message: "SAML timeout" } }
  )
  assert.deepEqual(notices, [{ kind: "failed", profile: "work", message: "SAML timeout" }])
  assert.equal(Model.displayState(true, tracker), "failed")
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

test("failure stays visible after the CLI falls back to down, until the user acts", () => {
  let { tracker } = track(
    { s: { profile: "work", state: "connecting" } },
    { s: { profile: "work", state: "failed", message: "bad cookie" } },
    { s: { profile: null, state: "down" } }
  )
  assert.equal(Model.displayState(true, tracker), "failed")
  assert.equal(Model.displayProfile(tracker), "work")
  assert.equal(Model.displayMessage(tracker), "bad cookie")
  tracker = Model.acknowledgeFailure(tracker)
  assert.equal(Model.displayState(true, tracker), "down")
  assert.equal(Model.displayMessage(tracker), "")
  // Coming back up clears it too.
  const back = track(
    { s: { profile: "work", state: "failed", message: "x" } },
    { s: { profile: "work", state: "up" } }
  )
  assert.equal(Model.displayState(true, back.tracker), "up")
})

test("displayState is missing when the CLI is not installed", () => {
  assert.equal(Model.displayState(false, Model.initialTracker()), "missing")
  assert.equal(Model.displayState(true, Model.initialTracker()), "down")
})

test("icon and labels per state", () => {
  assert.deepEqual(Model.iconSpec("down").tone, "dim")
  assert.deepEqual(Model.iconSpec("missing").tone, "dim")
  assert.deepEqual(Model.iconSpec("up"), { glyph: "\u{F0498}", tone: "normal", pulse: false })
  assert.equal(Model.iconSpec("connecting").pulse, true)
  assert.equal(Model.iconSpec("connecting").tone, "accent")
  assert.equal(Model.iconSpec("failed").tone, "error")
  assert.equal(Model.tooltipText("up", "work"), "VPN: work — connected")
  assert.equal(Model.tooltipText("down", ""), "VPN: disconnected")
  assert.equal(Model.tooltipText("up", MARKUP), "VPN: connected")
  // A translator that reorders placeholders still gets both values.
  const tr = (key, en) => (key === "tooltip.withProfile" ? "%2 (%1)" : en)
  assert.equal(Model.tooltipText("connecting", "work", tr), "connecting (work)")
  // "$&" in a value is not treated as a replacement pattern.
  const tr2 = (key, en) => (key === "state.up" ? "$&$1" : en)
  assert.equal(Model.tooltipText("up", "work", tr2), "VPN: work — $&$1")
})

test("notification argv: neutralized, -- before text, never a shell string", () => {
  const G = "\u{F0498}  "
  const argv = Model.noticeArgv({ kind: "failed", profile: "work", message: MARKUP + " see https://evil.example/" })
  assert.deepEqual(argv.slice(0, 4), ["notify-send", "-a", "OpenFortiVPN", "--"])
  assert.equal(argv[4], G + "VPN work failed")
  assert.doesNotMatch(argv[5], /[<>&]/)
  assert.doesNotMatch(argv[5], /https?:\/\//)
  assert.deepEqual(Model.noticeArgv({ kind: "connected", profile: "work" }), ["notify-send", "-a", "OpenFortiVPN", "--", G + "VPN work connected"])
  assert.deepEqual(Model.noticeArgv({ kind: "disconnected", profile: "" }), ["notify-send", "-a", "OpenFortiVPN", "--", G + "VPN disconnected"])
  assert.deepEqual(Model.noticeArgv({ kind: "connected", profile: MARKUP }), ["notify-send", "-a", "OpenFortiVPN", "--", G + "VPN connected"])
  assert.deepEqual(Model.noticeArgv(null), [])
  assert.deepEqual(Model.noticeArgv({ kind: "other" }), [])
  // A message that looks like an option stays after "--".
  const opt = Model.noticeArgv({ kind: "failed", profile: "a", message: "-u critical" })
  assert.equal(opt[3], "--")
  assert.equal(opt[5], "-u critical")
})

test("poll interval: 3 s while connecting or right after an action", () => {
  assert.equal(Model.pollIntervalMs("connecting", 15, 0), 3000)
  assert.equal(Model.pollIntervalMs("down", 15, 3), 3000)
  assert.equal(Model.pollIntervalMs("up", 15, 0), 15000)
  assert.equal(Model.pollIntervalMs("up", 1, 0), 5000)
  assert.equal(Model.pollIntervalMs("up", 99999, 0), 3600000)
  assert.equal(Model.pollIntervalMs("up", "junk", 0), 15000)
})

test("CLI path is absolute from HOME and the log command is quoted", () => {
  assert.equal(Model.cliPath("/home/sf"), "/home/sf/.local/bin/fortivpn")
  assert.equal(Model.cliPath("/home/sf/"), "/home/sf/.local/bin/fortivpn")
  assert.equal(Model.cliPath(""), "")
  assert.equal(Model.cliPath("relative"), "")
  assert.equal(Model.cliPath(undefined), "")
  assert.deepEqual(Model.logArgv("/home/sf/.local/bin/fortivpn"), ["omarchy-launch-floating-terminal-with-presentation", "'/home/sf/.local/bin/fortivpn' log"])
  assert.deepEqual(Model.logArgv("/home/o'brien/.local/bin/fortivpn")[1], "'/home/o'\\''brien/.local/bin/fortivpn' log")
  assert.deepEqual(Model.logArgv(""), [])
})

test("tunnel address and start time: only for an up tunnel, and only when well-formed", () => {
  const up = Model.parseStatus(status({ profile: "work", state: "up", ip: "10.0.0.42", since: 1795678373 }))
  assert.equal(up.ip, "10.0.0.42")
  assert.equal(up.since, 1795678373)
  const connecting = Model.parseStatus(status({ profile: "work", state: "connecting", ip: "10.0.0.42", since: 1795678373 }))
  assert.equal(connecting.ip, "")
  assert.equal(connecting.since, 0)
  for (const ip of ["256.1.1.1", "10.0.0", "10.0.0.42 ", "::1", MARKUP, 42, null]) assert.equal(Model.validIpv4(ip), "", String(ip))
  for (const since of ["1795678373", -1, 0, 1e12, NaN, Infinity, null]) assert.equal(Model.validSince(since), 0, String(since))
})

test("uptime for the panel header", () => {
  assert.equal(Model.formatUptime(0), "0:00")
  assert.equal(Model.formatUptime(59), "0:59")
  assert.equal(Model.formatUptime(61), "1:01")
  assert.equal(Model.formatUptime(3723), "1:02:03")
  assert.equal(Model.formatUptime(36000), "10:00:00")
  assert.equal(Model.formatUptime(-5), "")
  assert.equal(Model.uptimeText(1000, 4723), "1:02:03")
  assert.equal(Model.uptimeText(1000, 1060), "1:00")
  assert.equal(Model.uptimeText(0, 1060), "")
  // A clock behind the start time shows no uptime rather than a negative one.
  assert.equal(Model.uptimeText(2000, 1000), "")
  assert.equal(Model.uptimeText(1000, undefined), "")
})

test("copying the address: wl-copy argv for an IPv4 address only", () => {
  assert.deepEqual(Model.copyArgv("10.0.0.42"), ["wl-copy", "--", "10.0.0.42"])
  for (const ip of ["", "-x", "10.0.0.1; rm -rf /", "$(id)", MARKUP, null]) assert.deepEqual(Model.copyArgv(ip), [], String(ip))
})

test("the connected notification can be switched off; failures and drops cannot", () => {
  assert.equal(Model.wantsNotice({ kind: "connected", profile: "work" }, false), false)
  assert.equal(Model.wantsNotice({ kind: "connected", profile: "work" }, true), true)
  assert.equal(Model.wantsNotice({ kind: "failed", profile: "work", message: "x" }, false), true)
  assert.equal(Model.wantsNotice({ kind: "disconnected", profile: "work" }, false), true)
  assert.equal(Model.wantsNotice(null, true), false)
})

test("public address: parsed from Cloudflare's trace, validated, refetched after a minute", () => {
  assert.equal(Model.parseTrace("fl=1\nh=1.1.1.1\nip=203.0.113.5\nts=1\n"), "203.0.113.5")
  assert.equal(Model.parseTrace("ip=2001:db8::1\n"), "2001:db8::1")
  for (const raw of ["", "ip=\n", "ip=203.0.113.5; rm -rf /\n", "ip=" + MARKUP, "no ip here", null]) assert.equal(Model.parseTrace(raw), "", String(raw))
  assert.deepEqual(Model.publicIpArgv(), ["curl", "-fsS", "--max-time", "5", "--", "https://www.cloudflare.com/cdn-cgi/trace"])
  assert.deepEqual(Model.copyArgv("2001:db8::1"), ["wl-copy", "--", "2001:db8::1"])
  assert.equal(Model.publicIpStale(0, 1000), true)
  assert.equal(Model.publicIpStale(1000, 30000), false)
  assert.equal(Model.publicIpStale(1000, 62000), true)
  assert.equal(Model.publicIpStale(5000, 1000), true)
})

test("toggleAction disconnects an up or connecting tunnel and connects otherwise", () => {
  assert.equal(Model.toggleAction("up"), "down")
  assert.equal(Model.toggleAction("connecting"), "down")
  assert.equal(Model.toggleAction("down"), "up")
  assert.equal(Model.toggleAction("failed"), "up")
  assert.equal(Model.toggleAction("missing"), "up")
})

test("validKeyChord accepts Hyprland chords and rejects anything that could leave the Lua string", () => {
  assert.equal(Model.validKeyChord("SUPER + ALT + V"), "SUPER + ALT + V")
  assert.equal(Model.validKeyChord("super+alt+v"), "super + alt + v")
  assert.equal(Model.validKeyChord("SUPER + code:55"), "")
  assert.equal(Model.validKeyChord('SUPER + V") os.execute("x'), "")
  assert.equal(Model.validKeyChord(""), "")
  assert.equal(Model.validKeyChord(null), "")
})

test("toggleBindArgv replaces the plugin's bind, or only removes it without a key", () => {
  const bind = Model.toggleBindArgv("SUPER + ALT + V")
  assert.deepEqual(bind.slice(0, 2), ["hyprctl", "eval"])
  assert.match(bind[2], /old:remove\(\)/)
  assert.match(bind[2], /hl\.bind\("SUPER \+ ALT \+ V", hl\.dsp\.event\("sergey-frv\.openfortivpn:toggle"\)/)
  const off = Model.toggleBindArgv("")
  assert.match(off[2], /old:remove\(\)/)
  assert.doesNotMatch(off[2], /hl\.bind/)
})

test("toggleKeyConflict names another global bind on the chord and ignores the plugin's own", () => {
  const binds = JSON.stringify([
    { key: "V", modmask: 72, submap: "", description: "OpenFortiVPN: toggle", dispatcher: "__lua", arg: "" },
    { key: "v", modmask: 68, submap: "", description: "Clipboard", dispatcher: "__lua", arg: "" },
    { key: "V", modmask: 72, submap: "resize", description: "In a submap", dispatcher: "__lua", arg: "" },
    { key: "B", modmask: 72, submap: "", description: "", dispatcher: "exec", arg: "brave" },
  ])
  assert.equal(Model.toggleKeyConflict("SUPER + ALT + V", binds), "")
  assert.equal(Model.toggleKeyConflict("SUPER + CTRL + V", binds), "Clipboard")
  assert.equal(Model.toggleKeyConflict("super + alt + b", binds), "exec brave")
  assert.equal(Model.toggleKeyConflict("SUPER + ALT + V", "not json"), "")
  assert.equal(Model.toggleKeyConflict("HYPER + V", binds), "")
})

test("noticeArgv for a taken key names the key and the bind that holds it", () => {
  const argv = Model.noticeArgv({ kind: "keyTaken", key: "SUPER + CTRL + V", by: "Clipboard" }, null)
  assert.equal(argv[0], "notify-send")
  assert.match(argv[4], /SUPER \+ CTRL \+ V/)
  assert.match(argv[5], /Clipboard/)
})

// ── system/50-openfortivpn.rules ────────────────────────────────────────────

const MANAGE_UNITS = "org.freedesktop.systemd1.manage-units"

function loadPolkitRule() {
  const rules = []
  const polkit = { Result: { YES: "yes", NOT_HANDLED: "not handled" }, addRule: rule => rules.push(rule) }
  vm.runInNewContext(readFileSync(new URL("../system/50-openfortivpn.rules", import.meta.url), "utf8"), { polkit })
  assert.equal(rules.length, 1)
  return rules[0]
}

const polkitRule = loadPolkitRule()

// What polkit answers; details the action does not have are undefined, as in polkit
function polkitAnswer(unit, verb, { id = MANAGE_UNITS, groups = ["wheel"] } = {}) {
  const details = { unit, verb }
  return polkitRule({ id, lookup: key => details[key] }, { isInGroup: group => groups.includes(group) })
}

// Every verb of systemd for manage-units, with none and two that do not exist
const VERBS = ["start", "stop", "restart", "reset-failed", "reload", "try-restart", "reload-or-restart",
  "reload-or-try-restart", "kill", "kill-subgroup", "set-property", "ref", "clean", "freeze", "thaw",
  undefined, "", "Start", "start "]

function allowedVerbs(unit, options) {
  return VERBS.filter(verb => polkitAnswer(unit, verb, options) !== "not handled")
}

test("polkit: wheel starts and stops the VPN, and only starts the unit that applies the list", () => {
  for (const profile of ["work", "work-old_2", "_", "-"]) {
    assert.deepEqual(allowedVerbs(`openfortivpn@${profile}.service`), ["start", "stop", "restart", "reset-failed"])
    assert.deepEqual(allowedVerbs(`openfortivpn-split@${profile}.service`), ["start"])
  }
  assert.equal(polkitAnswer("openfortivpn-split@work.service", "start"), "yes")
})

test("polkit: the refresh units belong to systemd alone", () => {
  for (const unit of ["openfortivpn-split-refresh@work.service", "openfortivpn-split-refresh@work.timer"]) {
    assert.deepEqual(allowedVerbs(unit), [], unit)
  }
})

test("polkit: names that only look like the allowed units are not handled", () => {
  for (const base of ["openfortivpn", "openfortivpn-split"]) {
    const units = [
      `${base}@.service`, `${base}.service`, `${base}@work`, `${base}@work.timer`, `${base}@work.socket`,
      `${base}@workXservice`, `${base}@work.service.timer`, `${base}@work.service.d`, `${base}@work.services`,
      `x${base}@work.service`, ` ${base}@work.service`, `../${base}@work.service`, `system-${base}@work.service`,
      `${base}@work.service\n`, `${base}@work.service `, `${base}@work.service\0`,
      `sshd.service\n${base}@work.service`, `${base}@work.service\nsshd.service`,
      `${base}@work.service sshd.service`, `${base}@work\n.service`, `${base}@a b.service`,
      `${base}@a/b.service`, `${base}@../work.service`, `${base}@a.b.service`, `${base}@a@b.service`,
      `${base}@a:b.service`, `${base}@a\\x2db.service`, `${base}@*.service`, `${base}@%i.service`,
      `${base}@w\u00f6rk.service`, `${base}@work\u00b2.service`, `${base}@w\u043erk.service`,
      `${base.toUpperCase()}@work.service`, `${base}@work.SERVICE`, `${base}\u0040\u200bwork.service`
    ]
    for (const unit of units) assert.deepEqual(allowedVerbs(unit), [], JSON.stringify(unit))
  }
  for (const unit of ["openfortivpn-splitter@work.service", "openfortivpn-saml@work.service",
    "openfortivpn_split@work.service", "openfortivpnXsplit@work.service", "sshd.service", "", undefined]) {
    assert.deepEqual(allowedVerbs(unit), [], JSON.stringify(unit))
  }
})

test("polkit: other users, groups and actions are not handled", () => {
  for (const unit of ["openfortivpn@work.service", "openfortivpn-split@work.service"]) {
    assert.deepEqual(allowedVerbs(unit, { groups: [] }), [])
    assert.deepEqual(allowedVerbs(unit, { groups: ["users", "wheels"] }), [])
    for (const id of ["org.freedesktop.systemd1.manage-unit-files", "org.freedesktop.systemd1.reload-daemon",
      "org.freedesktop.systemd1.set-environment", "org.freedesktop.policykit.exec", MANAGE_UNITS + "x"]) {
      assert.deepEqual(allowedVerbs(unit, { id }), [], id)
    }
  }
})
