// Tests for the modules of model/, for the texts of the plugin and for the polkit rule, which is JavaScript too. Run: node --test tests/model.test.mjs
import { test } from "node:test"
import assert from "node:assert/strict"
import { readdirSync, readFileSync } from "node:fs"
import vm from "node:vm"
import { loadModel } from "./load-model.mjs"

const Check = loadModel("Check")
const Cli = loadModel("Cli")
const Labels = loadModel("Labels")
const Notices = loadModel("Notices")
const Profiles = loadModel("Profiles")
const PublicIp = loadModel("PublicIp")
const Split = loadModel("Split")
const Status = loadModel("Status")
const Strings = loadModel("Strings")
const ToggleKey = loadModel("ToggleKey")
const Values = loadModel("Values")

const MARKUP = '<img src="https://example.invalid/x">'

function status(obj) {
  return JSON.stringify(obj)
}

function track(...lines) {
  // Feeds status lines through the reducer, collecting notices.
  let tracker = Status.initialTracker()
  const notices = []
  for (const line of lines) {
    const parsed = Status.parseStatus(typeof line === "string" ? line : status(line.s))
    if (!parsed.ok) continue
    const step = Status.reduceStatus(tracker, parsed, line.expectingDrop === true)
    tracker = step.tracker
    if (step.notice) notices.push(step.notice)
  }
  return { tracker, notices }
}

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

test("status message is bounded and flattened", () => {
  const r = Status.parseStatus(status({ profile: "work", state: "failed", message: "a\nb" + "x".repeat(1000) }))
  assert.ok(r.message.length <= Strings.MAX_MESSAGE)
  assert.doesNotMatch(r.message, /\n/)
  assert.equal(Status.parseStatus(status({ state: "failed", message: { toString: 1 } })).message, "")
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
  assert.equal(Status.displayState(true, tracker), "failed")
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
  assert.equal(Status.displayState(true, tracker), "failed")
  assert.equal(Status.displayProfile(tracker), "work")
  assert.equal(Status.displayMessage(tracker), "bad cookie")
  tracker = Status.acknowledgeFailure(tracker)
  assert.equal(Status.displayState(true, tracker), "down")
  assert.equal(Status.displayMessage(tracker), "")
  // Coming back up clears it too.
  const back = track(
    { s: { profile: "work", state: "failed", message: "x" } },
    { s: { profile: "work", state: "up" } }
  )
  assert.equal(Status.displayState(true, back.tracker), "up")
})

test("displayState is missing when the CLI is not installed", () => {
  assert.equal(Status.displayState(false, Status.initialTracker()), "missing")
  assert.equal(Status.displayState(true, Status.initialTracker()), "down")
})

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

test("notification argv: neutralized, -- before text, never a shell string", () => {
  const G = "\u{F0498}  "
  const argv = Notices.noticeArgv({ kind: "failed", profile: "work", message: MARKUP + " see https://evil.example/" })
  assert.deepEqual(argv.slice(0, 4), ["notify-send", "-a", "OpenFortiVPN", "--"])
  assert.equal(argv[4], G + "VPN work failed")
  assert.doesNotMatch(argv[5], /[<>&]/)
  assert.doesNotMatch(argv[5], /https?:\/\//)
  assert.deepEqual(Notices.noticeArgv({ kind: "connected", profile: "work" }), ["notify-send", "-a", "OpenFortiVPN", "--", G + "VPN work connected"])
  assert.deepEqual(Notices.noticeArgv({ kind: "disconnected", profile: "" }), ["notify-send", "-a", "OpenFortiVPN", "--", G + "VPN disconnected"])
  assert.deepEqual(Notices.noticeArgv({ kind: "connected", profile: MARKUP }), ["notify-send", "-a", "OpenFortiVPN", "--", G + "VPN connected"])
  assert.deepEqual(Notices.noticeArgv(null), [])
  assert.deepEqual(Notices.noticeArgv({ kind: "other" }), [])
  assert.deepEqual(Notices.noticeArgv({ kind: "changeFailed", profile: "work", message: "no DNS" }).slice(4),
    [G + "VPN work: the split tunnel change failed", "no DNS"])
  // A message that looks like an option stays after "--".
  const opt = Notices.noticeArgv({ kind: "failed", profile: "a", message: "-u critical" })
  assert.equal(opt[3], "--")
  assert.equal(opt[5], "-u critical")
})

test("poll interval: 3 s while connecting or right after an action", () => {
  assert.equal(Status.pollIntervalMs("connecting", 15, 0), 3000)
  assert.equal(Status.pollIntervalMs("down", 15, 3), 3000)
  assert.equal(Status.pollIntervalMs("up", 15, 0), 15000)
  assert.equal(Status.pollIntervalMs("up", 1, 0), 5000)
  assert.equal(Status.pollIntervalMs("up", 99999, 0), 3600000)
  assert.equal(Status.pollIntervalMs("up", "junk", 0), 15000)
})

test("CLI path is absolute from HOME and the log command is quoted", () => {
  assert.equal(Cli.cliPath("/home/sf"), "/home/sf/.local/bin/fortivpn")
  assert.equal(Cli.cliPath("/home/sf/"), "/home/sf/.local/bin/fortivpn")
  assert.equal(Cli.cliPath(""), "")
  assert.equal(Cli.cliPath("relative"), "")
  assert.equal(Cli.cliPath(undefined), "")
  assert.deepEqual(Cli.logArgv("/home/sf/.local/bin/fortivpn"), ["omarchy-launch-floating-terminal-with-presentation", "'/home/sf/.local/bin/fortivpn' log"])
  assert.deepEqual(Cli.logArgv("/home/o'brien/.local/bin/fortivpn")[1], "'/home/o'\\''brien/.local/bin/fortivpn' log")
  assert.deepEqual(Cli.logArgv(""), [])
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

test("copying the address: wl-copy argv for an IPv4 address only", () => {
  assert.deepEqual(Values.copyArgv("10.0.0.42"), ["wl-copy", "--", "10.0.0.42"])
  for (const ip of ["", "-x", "10.0.0.1; rm -rf /", "$(id)", MARKUP, null]) assert.deepEqual(Values.copyArgv(ip), [], String(ip))
})

test("the connected notification can be switched off; failures and drops cannot", () => {
  assert.equal(Notices.wantsNotice({ kind: "connected", profile: "work" }, false), false)
  assert.equal(Notices.wantsNotice({ kind: "connected", profile: "work" }, true), true)
  assert.equal(Notices.wantsNotice({ kind: "failed", profile: "work", message: "x" }, false), true)
  assert.equal(Notices.wantsNotice({ kind: "disconnected", profile: "work" }, false), true)
  assert.equal(Notices.wantsNotice(null, true), false)
})

test("public address: parsed from Cloudflare's trace, validated, refetched after a minute", () => {
  assert.equal(PublicIp.parseTrace("fl=1\nh=1.1.1.1\nip=203.0.113.5\nts=1\n"), "203.0.113.5")
  assert.equal(PublicIp.parseTrace("ip=2001:db8::1\n"), "2001:db8::1")
  for (const raw of ["", "ip=\n", "ip=203.0.113.5; rm -rf /\n", "ip=" + MARKUP, "no ip here", null]) assert.equal(PublicIp.parseTrace(raw), "", String(raw))
  // The list of a split tunnel leads past it: only then the lookup is bound to the tunnel.
  for (const mode of ["full", "", undefined]) {
    assert.deepEqual(PublicIp.publicIpArgv(mode), ["curl", "-fsS", "--max-time", "5", "--", "https://www.cloudflare.com/cdn-cgi/trace"])
  }
  assert.deepEqual(PublicIp.publicIpArgv("split"), ["curl", "-fsS", "--interface", "if!ppp0", "--max-time", "5", "--", "https://www.cloudflare.com/cdn-cgi/trace"])
  assert.deepEqual(Values.copyArgv("2001:db8::1"), ["wl-copy", "--", "2001:db8::1"])
  assert.equal(PublicIp.publicIpStale(0, 1000), true)
  assert.equal(PublicIp.publicIpStale(1000, 30000), false)
  assert.equal(PublicIp.publicIpStale(1000, 62000), true)
  assert.equal(PublicIp.publicIpStale(5000, 1000), true)
})

test("toggleAction disconnects an up or connecting tunnel and connects otherwise", () => {
  assert.equal(Status.toggleAction("up"), "down")
  assert.equal(Status.toggleAction("connecting"), "down")
  assert.equal(Status.toggleAction("down"), "up")
  assert.equal(Status.toggleAction("failed"), "up")
  assert.equal(Status.toggleAction("missing"), "up")
})

test("validKeyChord accepts Hyprland chords and rejects anything that could leave the Lua string", () => {
  assert.equal(ToggleKey.validKeyChord("SUPER + ALT + V"), "SUPER + ALT + V")
  assert.equal(ToggleKey.validKeyChord("super+alt+v"), "super + alt + v")
  assert.equal(ToggleKey.validKeyChord("SUPER + code:55"), "")
  assert.equal(ToggleKey.validKeyChord('SUPER + V") os.execute("x'), "")
  assert.equal(ToggleKey.validKeyChord(""), "")
  assert.equal(ToggleKey.validKeyChord(null), "")
})

test("toggleBindArgv replaces the plugin's bind, or only removes it without a key", () => {
  const bind = ToggleKey.toggleBindArgv("SUPER + ALT + V")
  assert.deepEqual(bind.slice(0, 2), ["hyprctl", "eval"])
  assert.match(bind[2], /old:remove\(\)/)
  assert.match(bind[2], /hl\.bind\("SUPER \+ ALT \+ V", hl\.dsp\.event\("sergey-frv\.openfortivpn:toggle"\)/)
  const off = ToggleKey.toggleBindArgv("")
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
  assert.equal(ToggleKey.toggleKeyConflict("SUPER + ALT + V", binds), "")
  assert.equal(ToggleKey.toggleKeyConflict("SUPER + CTRL + V", binds), "Clipboard")
  assert.equal(ToggleKey.toggleKeyConflict("super + alt + b", binds), "exec brave")
  assert.equal(ToggleKey.toggleKeyConflict("SUPER + ALT + V", "not json"), "")
  assert.equal(ToggleKey.toggleKeyConflict("HYPER + V", binds), "")
})

test("noticeArgv for a taken key names the key and the bind that holds it", () => {
  const argv = Notices.noticeArgv({ kind: "keyTaken", key: "SUPER + CTRL + V", by: "Clipboard" }, null)
  assert.equal(argv[0], "notify-send")
  assert.match(argv[4], /SUPER \+ CTRL \+ V/)
  assert.match(argv[5], /Clipboard/)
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

const CLI = "/home/user/.local/bin/fortivpn"

test("argv of routes, split and check: the typed text is one argument after --", () => {
  assert.deepEqual(Split.routesArgv(CLI, "work"), [CLI, "routes", "list", "--profile", "work", "--json"])
  assert.deepEqual(Check.checkArgv(CLI, "work", " git.example.com "),
    [CLI, "check", "--profile", "work", "--json", "--", "git.example.com"])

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
    for (const argv of [Check.checkArgv(CLI, "work", typed), Split.changeArgv(CLI, "work", "add", typed)]) {
      assert.equal(argv.indexOf("--"), argv.length - 2, typed)
      assert.ok(typed.startsWith(argv.at(-1)), typed)
      assert.ok(!argv.includes("sh") && !argv.includes("bash") && !argv.includes("-c"))
    }
  }
  for (const argv of [Check.checkArgv(CLI, "work", "https://login:secret@git.example.com/secret?secret"),
    Split.changeArgv(CLI, "work", "add", "https://login:secret@git.example.com/secret?secret")]) {
    assert.doesNotMatch(argv.join(" "), /login|secret/)
  }
})

test("argv of routes, split and check is empty without anything to run", () => {
  for (const profile of ["", "-x", "--json", "a b", MARKUP, null]) {
    assert.deepEqual(Split.routesArgv(CLI, profile), [])
    assert.deepEqual(Check.checkArgv(CLI, profile, "git.example.com"), [])
    assert.deepEqual(Split.changeArgv(CLI, profile, "on"), [])
  }
  for (const action of ["", "list", "toString", "down", null]) assert.deepEqual(Split.changeArgv(CLI, "work", action, "a.example.com"), [])
  for (const blank of ["", "  ", null, undefined]) {
    assert.deepEqual(Check.checkArgv(CLI, "work", blank), [])
    assert.deepEqual(Split.changeArgv(CLI, "work", "add", blank), [])
  }
  // Only a value of the list is removed
  for (const value of ["", "--all", "https://git.example.com/", MARKUP, null]) assert.deepEqual(Split.changeArgv(CLI, "work", "remove", value), [])
  assert.deepEqual(Split.routesArgv("", "work"), [])
  assert.deepEqual(Check.checkArgv("", "work", "git.example.com"), [])
  assert.deepEqual(Split.changeArgv("", "work", "on"), [])
})

test("cliError finds the reason in stderr, cliWarnings the warnings", () => {
  assert.equal(Cli.cliError("Error: VPN is not connected\n", 1), "VPN is not connected")
  assert.equal(Cli.cliError("Warning: a:1: x\nError: the reason\n", 1), "the reason")
  assert.equal(Cli.cliError("bash: line 1: oops\nmore\n", 1), "bash: line 1: oops")
  assert.equal(Cli.cliError("Warning: only this\n", 1), "exit 1")
  assert.equal(Cli.cliError("", 127), "exit 127")
  assert.equal(Cli.cliError(null, 15), "exit 15")
  // The end of a refused change says what became of the file: it stays readable
  const refused = "Could not apply the change to the tunnel: " + "x".repeat(400) + ". The profile file is as it was before"
  assert.equal(Cli.cliError("Error: " + refused, 1), refused)
  assert.ok(Cli.cliError("Error: " + "x".repeat(5000), 1).length <= 1000)
  assert.equal(Cli.cliError("Error: a\u001b[31mb\u0007", 1), "a[31mb")

  assert.deepEqual(Cli.cliWarnings("Warning: first\nnoise\nWarning: sec\u0007ond\nError: x\n"), ["first", "second"])
  assert.deepEqual(Cli.cliWarnings(""), [])
  assert.deepEqual(Cli.cliWarnings(null), [])
  assert.equal(Cli.cliWarnings("Warning: x\n".repeat(5000)).length, 20)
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

// What a command of the CLI ended with
function run(change = {}) {
  return { exitCode: 0, timedOut: false, output: "", errors: "", ...change }
}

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

test("tunnelMode: that of the last status, for an up tunnel", () => {
  const mode = line => Status.tunnelMode(track({ s: line }).tracker)
  assert.equal(mode({ state: "up", profile: "work", mode: "split" }), "split")
  assert.equal(mode({ state: "up", profile: "work", mode: "full" }), "full")
  assert.equal(mode({ state: "connecting", profile: "work", mode: "split" }), "")
  assert.equal(Status.tunnelMode(Status.initialTracker()), "")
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

function source(name) {
  return readFileSync(new URL("../" + name, import.meta.url), "utf8")
}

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

test("panel: everything it uses of the service exists there and in its stand-in", () => {
  const panel = source("Panel.qml")
  const start = panel.indexOf("id: pendingService")
  const pending = panel.slice(start, panel.indexOf("\n  }\n", start))
  const declares = (text, name) => new RegExp(`(property \\w+|function) ${name}\\b`).test(text)
  const used = new Set([...panel.matchAll(/\bvpn\.(\w+)/g)].map(match => match[1]))
  assert.ok(used.size > 20, "the uses are found")
  for (const name of used) {
    assert.ok(declares(source("Service.qml"), name), `Service.qml: ${name}`)
    assert.ok(declares(pending, name), `pendingService: ${name}`)
  }
})

test("panel: its own texts are plain text", () => {
  const blocks = [...source("Panel.qml").matchAll(/\bText \{([^{}]*)/g)]
  assert.ok(blocks.length >= 3, "the texts are found")
  for (const [block] of blocks) assert.match(block, /textFormat: Text\.PlainText/)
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
