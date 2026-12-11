// Pure logic for the OpenFortiVPN bar widget: parsing and validating what the
// `fortivpn` CLI prints, mapping state to the icon and labels, deciding which
// transitions notify, and neutralizing markup before it reaches a sink the
// plugin does not control. Everything from the CLI is untrusted.
//
// Loaded by QML (`import "Model.js" as Model`) and by node for the tests
// (`tests/model.test.mjs`), so it sticks to plain functions and `var`.

var STATES = ["down", "connecting", "up", "failed"]
var MODES = ["full", "split"]
var MAX_RAW = 65536
var MAX_ROUTES = 1024  // PROFILE_ROUTES_MAX of openfortivpn-profiles.sh
// A split tunnel list as JSON: the profile file, 64 KiB at most, and for each
// route 64 addresses (MAX_ADDRESSES of openfortivpn-split) of up to 18
// characters and 64 characters of keys. Names may share their addresses, so
// the limit for the routes in the kernel does not bound it.
var MAX_ROUTES_RAW = 65536 + MAX_ROUTES * (64 * 18 + 64)
var MAX_PROFILE = 64
var MAX_PROFILES = 100
var MAX_MESSAGE = 300
var MAX_ERROR = 1000
var MAX_WARNINGS = 20
var MAX_TARGET = 1000
var MAX_URL = 2048
var MAX_SINCE = 1e11
// Public address lookup: Cloudflare's trace, asked by name like an ordinary
// site. Not 1.1.1.1: a network may send its DNS resolver out of another exit,
// and the address would then differ from the one websites see.
var PUBLIC_IP_URL = "https://www.cloudflare.com/cdn-cgi/trace"
var PUBLIC_IP_MAX_AGE_MS = 60000
var FAST_POLL_MS = 3000

function translator(tr) {
  return typeof tr === "function" ? tr : function(key, english) { return english }
}

// Replace "%1" with a value without String.replace's "$&"-style patterns.
function fill(template, value) {
  return String(template).replace("%1", function() { return String(value) })
}

// The CLI lives in ~/.local/bin, which the shell's PATH may not include, so
// it is always called by absolute path built from HOME.
function cliPath(home) {
  var value = String(home || "").replace(/\/+$/, "")
  if (value === "" || value.charAt(0) !== "/") return ""
  if (/[\x00-\x1f\x7f]/.test(value)) return ""
  return value + "/.local/bin/fortivpn"
}

// A profile name goes into argv, so it must look like a name and not an
// option: letters, digits, `_` and `-`, not starting with `-`.
function validProfile(value) {
  if (typeof value !== "string") return ""
  if (value.length === 0 || value.length > MAX_PROFILE) return ""
  if (!/^[A-Za-z0-9_-]+$/.test(value)) return ""
  if (value.charAt(0) === "-") return ""
  return value
}

// One line, control characters removed, bounded.
function cleanText(value, max) {
  if (typeof value !== "string") return ""
  var text = value.replace(/[\r\n\t]+/g, " ").replace(/[\x00-\x1f\x7f-\x9f]/g, "")
  text = text.replace(/\s+/g, " ").trim()
  var limit = typeof max === "number" ? max : MAX_MESSAGE
  return text.length > limit ? text.substring(0, limit - 1) + "…" : text
}

// Only https links with a plain host open in the browser. Userinfo
// ("https://good@evil"), whitespace and control characters are refused.
function isSafeLoginUrl(value) {
  if (typeof value !== "string") return false
  if (value.length < 9 || value.length > MAX_URL) return false
  if (/[\s\x00-\x1f\x7f-\x9f]/.test(value)) return false
  return /^https:\/\/[A-Za-z0-9.-]+(:[0-9]{1,5})?([\/?#]|$)/.test(value)
}

function safeLoginUrl(value) {
  return isSafeLoginUrl(value) ? value : ""
}

// For sinks that interpret markup and whose text format the plugin cannot
// set: the notification body is markup by spec, and the daemon decodes
// entities, keeps a tag subset and turns bare URLs into links. Swap the
// markup characters for look-alikes, so neither tags nor entities survive,
// and break "://" so no link is made from untrusted text.
function neutralizeMarkup(value, max) {
  var text = cleanText(typeof value === "string" ? value : String(value === undefined || value === null ? "" : value), max)
  return text
    .replace(/&/g, "＆")
    .replace(/</g, "‹")
    .replace(/>/g, "›")
    .replace(/:\/\//g, ":​//")
}

function isObject(value) {
  return !!value && typeof value === "object" && !Array.isArray(value)
}

// One JSON object of at most max characters: { data }, or
// { ok: false, error } with `what` as the subject of the error.
function parseObject(raw, max, what) {
  var text = typeof raw === "string" ? raw.trim() : ""
  if (text === "" || text.length > max) return { ok: false, error: "empty or oversized " + what }
  var data
  try {
    data = JSON.parse(text)
  } catch (e) {
    return { ok: false, error: what + " is not JSON" }
  }
  return isObject(data) ? { data: data } : { ok: false, error: what + " is not an object" }
}

// `fortivpn status --json`. Bad output returns ok:false and the caller keeps
// its last state. `mode` is "full" or "split" for an up tunnel, otherwise "".
function parseStatus(raw) {
  var parsed = parseObject(raw, MAX_RAW, "status")
  if (parsed.error) return parsed
  var data = parsed.data
  var state = typeof data.state === "string" ? data.state : ""
  if (STATES.indexOf(state) === -1) return { ok: false, error: "unknown state" }
  var up = state === "up"
  return {
    ok: true,
    state: state,
    profile: validProfile(data.profile),
    url: safeLoginUrl(data.url),
    message: cleanText(data.message, MAX_MESSAGE),
    ip: up ? validIpv4(data.ip) : "",
    since: up ? validSince(data.since) : 0,
    mode: up && MODES.indexOf(data.mode) !== -1 ? data.mode : ""
  }
}

// Whether the text can stand in the split tunnel list: a name, an address or
// a subnet. Reserved ranges and host bits are left to the CLI.
function isRoute(value) {
  if (typeof value !== "string" || value.length > 253) return false
  if (validIpv4(value) !== "") return true
  var slash = value.indexOf("/")
  if (slash !== -1) return validIpv4(value.substring(0, slash)) !== "" && /^\/\d{1,2}$/.test(value.substring(slash))
  // 10.0.0.256 is not a name
  return /^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$/.test(value) && /[a-z][^.]*$/.test(value)
}

function areIpv4(list) {
  return Array.isArray(list) && list.every(function(value) { return validIpv4(value) !== "" })
}

// `fortivpn routes list --json`:
//   { ok: true, split, pending, routes: [{ value, addresses }] }
// split is a boolean; pending is "" (the tunnel follows the list), "apply"
// (the list is not applied) or "reconnect"; addresses are those the connected
// tunnel uses for a name. One bad entry rejects the list, { ok: false, error }:
// a list without it would be wrong.
function parseRoutes(raw) {
  var parsed = parseObject(raw, MAX_ROUTES_RAW, "list")
  if (parsed.error) return parsed
  var data = parsed.data
  if (typeof data.split !== "boolean") return { ok: false, error: "list without split" }
  if (["", "apply", "reconnect"].indexOf(data.pending) === -1) return { ok: false, error: "unknown pending" }
  if (!Array.isArray(data.routes)) return { ok: false, error: "list without routes" }
  if (data.routes.length > MAX_ROUTES) return { ok: false, error: "more than " + MAX_ROUTES + " routes" }
  var routes = []
  for (var i = 0; i < data.routes.length; i++) {
    var route = data.routes[i]
    if (!isObject(route) || !isRoute(route.value) || !areIpv4(route.addresses)) return { ok: false, error: "invalid route" }
    routes.push({ value: route.value, addresses: route.addresses })
  }
  return { ok: true, split: data.split, pending: data.pending, routes: routes }
}

// `fortivpn check --json`:
//   { ok: true, port, dns: { status, addresses },
//     tcp: { ok, address, error }, path, listed, fix }
// ok says that the output is a result; tcp.ok that the connection was made.
// dns.status is the answer of the server (NOERROR, NXDOMAIN, ...), TIMEOUT
// without one, "" when the host is an address. tcp.address is the last
// address tried, "" when there was none. path is where applications go now:
// "vpn", "direct", or "" without an address. listed is false when the list in
// use does not cover the name, so that applications ask another DNS for it,
// null without a list or for an address. fix is what makes applications use
// the VPN: "add" it to the list, "apply" the list that already has it, or "".
function parseCheck(raw) {
  var parsed = parseObject(raw, MAX_RAW, "check")
  if (parsed.error) return parsed
  var data = parsed.data
  var dns = data.dns
  var tcp = data.tcp
  if (typeof data.port !== "number" || data.port % 1 !== 0 || data.port < 1 || data.port > 65535) return { ok: false, error: "check without a port" }
  if (!isObject(dns) || !areIpv4(dns.addresses)) return { ok: false, error: "check without DNS" }
  if (dns.status !== null && (typeof dns.status !== "string" || !/^[A-Z0-9]{1,20}$/.test(dns.status))) return { ok: false, error: "unknown DNS status" }
  if (!isObject(tcp) || typeof tcp.ok !== "boolean") return { ok: false, error: "check without TCP" }
  if (validIpv4(tcp.address) === "" && (tcp.ok || tcp.address !== null)) return { ok: false, error: "check without a TCP address" }
  if (["vpn", "direct", null].indexOf(data.path) === -1) return { ok: false, error: "unknown path" }
  if ([true, false, null].indexOf(data.listed) === -1) return { ok: false, error: "unknown listed" }
  if (["add", "apply", null].indexOf(data.fix) === -1) return { ok: false, error: "unknown fix" }
  return {
    ok: true,
    port: data.port,
    dns: { status: dns.status || "", addresses: dns.addresses },
    tcp: { ok: tcp.ok, address: tcp.address || "", error: cleanText(tcp.error, MAX_MESSAGE) },
    path: data.path || "",
    listed: data.listed,
    fix: data.fix || ""
  }
}

// The rows that show a result of parseCheck: [{ label, text, tone }], tone
// "normal" or "error". DNS and TCP keep their names in every language.
function checkRows(result, tr) {
  if (!result) return []
  var t = translator(tr)
  var rows = []
  var dns = result.dns
  if (dns.addresses.length > 0) rows.push({ label: "DNS", text: dns.addresses.join(", "), tone: "normal" })
  else if (dns.status === "NOERROR") rows.push({ label: "DNS", text: t("check.dnsNoAddress", "the name has no IPv4 address"), tone: "error" })
  else if (dns.status === "NXDOMAIN") rows.push({ label: "DNS", text: t("check.dnsNoName", "no such name (NXDOMAIN)"), tone: "error" })
  else if (dns.status === "TIMEOUT") rows.push({ label: "DNS", text: t("check.dnsTimeout", "the DNS server of the VPN did not answer"), tone: "error" })
  else if (dns.status !== "") rows.push({ label: "DNS", text: fill(t("check.dnsError", "error %1"), dns.status), tone: "error" })

  var target = result.tcp.address + ":" + result.port
  if (result.tcp.ok) rows.push({ label: "TCP", text: fill(t("check.tcpOk", "connected to %1"), target), tone: "normal" })
  else if (result.tcp.address === "") rows.push({ label: "TCP", text: t("check.tcpNoAddress", "no address to connect to"), tone: "error" })
  else rows.push({ label: "TCP", text: fill(t("check.tcpFailed", "no connection to %1: %2").replace("%2", function() { return result.tcp.error }), target), tone: "error" })

  var route = ""
  var otherDns = result.path === "vpn" && result.listed === false
  if (otherDns && result.fix === "apply")
    route = t("check.routeNameNotApplied", "through the VPN, but applications ask another DNS for the name: the tunnel does not use it yet")
  else if (otherDns)
    route = t("check.routeNoName", "through the VPN, but applications ask another DNS for the name: the list does not cover it")
  else if (result.path === "vpn") route = t("check.routeVpn", "through the VPN")
  else if (result.path === "direct" && result.fix === "apply")
    route = t("check.routeNotApplied", "direct: it is on the list, but the tunnel does not use this address yet")
  else if (result.path === "direct") route = t("check.routeDirect", "direct, not through the VPN")
  if (route !== "") rows.push({ label: t("check.route", "Route"), text: route, tone: otherDns ? "error" : "normal" })
  return rows
}

// Why a command of the CLI failed, for display: the text of its "Error: "
// line, else the first line that is not a warning, else the exit code.
function cliError(stderr, exitCode) {
  var first = ""
  var lines = String(stderr || "").split("\n")
  for (var i = 0; i < lines.length; i++) {
    if (lines[i].indexOf("Error: ") === 0) return cleanText(lines[i].substring(7), MAX_ERROR)
    if (first === "" && lines[i].indexOf("Warning: ") !== 0) first = cleanText(lines[i], MAX_ERROR)
  }
  return first !== "" ? first : "exit " + exitCode
}

// The "Warning: " lines of the CLI, for display. A command that succeeds may
// print them too.
function cliWarnings(stderr) {
  var result = []
  var lines = String(stderr || "").split("\n")
  for (var i = 0; i < lines.length && result.length < MAX_WARNINGS; i++)
    if (lines[i].indexOf("Warning: ") === 0) result.push(cleanText(lines[i].substring(9), MAX_ERROR))
  return result
}

// Why a command of the CLI failed or had to be stopped, for display.
function runError(run, tr) {
  return run.timedOut ? translator(tr)("error.timeout", "fortivpn did not answer in time") : cliError(run.errors, run.exitCode)
}

function unreadable(tr) {
  return translator(tr)("error.unreadable", "fortivpn printed an answer the panel cannot read")
}

// What the end of a command of the CLI means for the service: routesOutcome,
// checkOutcome and changeOutcome. `run` is
// { exitCode, timedOut, dropped, output, errors }, dropped when nobody waits
// for the answer any more: then there is no outcome, null. `log` is for the
// journal of the shell.

// `routes list`: { routes, error, log }. After a failure routes is `last`, the
// list of before; the same list keeps its object: a new one would rebuild the
// rows on the screen.
function routesOutcome(run, last, tr) {
  if (run.dropped) return null
  if (run.exitCode !== 0) return { routes: last, error: runError(run, tr), log: "" }
  var parsed = parseRoutes(run.output)
  if (!parsed.ok) return { routes: last, error: unreadable(tr), log: parsed.error }
  parsed.warnings = cliWarnings(run.errors)
  return { routes: JSON.stringify(parsed) === JSON.stringify(last) ? last : parsed, error: "", log: "" }
}

// `check`: { result, error, log }. Any output is a result, also with exit
// code 1: no connection.
function checkOutcome(run, tr) {
  if (run.dropped) return null
  if (run.output.trim() === "") return { result: null, error: runError(run, tr), log: "" }
  var parsed = parseCheck(run.output)
  if (!parsed.ok) return { result: null, error: unreadable(tr), log: parsed.error }
  parsed.warnings = cliWarnings(run.errors)
  return { result: parsed, error: "", log: "" }
}

// A change of the split tunnel: { error, warnings, notice }. The panel shows
// the error when the profile is on its screen, `shown`; otherwise the notice
// tells it.
function changeOutcome(run, profile, shown, tr) {
  if (run.exitCode === 0) return { error: "", warnings: cliWarnings(run.errors), notice: null }
  var error = run.timedOut
    ? translator(tr)("error.changeTimeout", "The change took more than two minutes; the list shows whether it was made")
    : cliError(run.errors, run.exitCode)
  return { error: error, warnings: [], notice: shown ? null : { kind: "changeFailed", profile: profile, message: error } }
}

// The warnings of the last change and of the list, which repeats those about
// lines of the profile file.
function routesWarnings(routes, changeWarnings) {
  var list = routes ? routes.warnings : []
  return changeWarnings.filter(function(warning) { return list.indexOf(warning) === -1 }).concat(list)
}

// A dotted IPv4 address, or "" for anything else.
function validIpv4(value) {
  if (typeof value !== "string" || !/^\d{1,3}(\.\d{1,3}){3}$/.test(value)) return ""
  var parts = value.split(".")
  for (var i = 0; i < parts.length; i++)
    if (parseInt(parts[i], 10) > 255) return ""
  return value
}

// An IPv4 address or a plain IPv6 address (hex groups and colons, no zone),
// or "" for anything else.
function validIp(value) {
  if (validIpv4(value) !== "") return value
  if (typeof value !== "string" || value.length < 2 || value.length > 39) return ""
  if (!/^[0-9A-Fa-f:]+$/.test(value) || value.indexOf(":") === -1) return ""
  return value
}

// curl argv for the public address lookup; no shell, fixed URL. The routes of
// a split tunnel lead past it, so there the lookup is bound to the tunnel.
function publicIpArgv(mode) {
  return ["curl", "-fsS"].concat(mode === "split" ? ["--interface", "if!ppp0"] : [], ["--max-time", "5", "--", PUBLIC_IP_URL])
}

// What the user typed or pasted, as it may stand on a command line, which
// every user of the machine can read: of a URL, with a scheme or without,
// only the scheme, the host and the port. The CLI says what is wrong with the
// rest. Text cut at MAX_TARGET stays too long to be valid.
function typedTarget(text) {
  var value = typeof text === "string" ? text.trim() : ""
  var scheme = /^[A-Za-z][A-Za-z0-9+.-]*:\/\//.exec(value)
  var prefix = scheme ? scheme[0] : ""
  // A subnet, also a misspelt one, is not a host with a path
  if (prefix === "" && /^[0-9.]+\/[^\/?#\\@]*$/.test(value)) return value.substring(0, MAX_TARGET)
  var host = value.substring(prefix.length).split(/[\/?#\\]/)[0]
  return (prefix + host.substring(host.lastIndexOf("@") + 1)).substring(0, MAX_TARGET)
}

// argv of `fortivpn check` for typed text, which fails when another profile is
// connected by then; [] for blank text.
function checkArgv(cli, profile, text) {
  var name = validProfile(profile)
  if (!cli || name === "" || typeof text !== "string" || text.trim() === "") return []
  return [cli, "check", "--profile", name, "--json", "--", typedTarget(text)]
}

// argv that prints the split tunnel list of a profile, see parseRoutes.
function routesArgv(cli, profile) {
  var name = validProfile(profile)
  return cli && name !== "" ? [cli, "routes", "list", "--profile", name, "--json"] : []
}

// argv of a change of the split tunnel of a profile, [] when there is nothing
// to run. Actions:
//   "add"         adds the typed text
//   "remove"      removes a value of the list
//   "apply"       applies the profile file to the tunnel
//   "on", "off"   switches split
// setsid keeps the command in a session of its own: a restart of the shell
// kills only setsid, and the CLI goes on until the change is applied or undone.
function changeArgv(cli, profile, action, value) {
  var name = validProfile(profile)
  if (!cli || name === "") return []
  var argv = ["setsid", "--fork", "--wait", cli]
  if (action === "on" || action === "off") return argv.concat(["split", action, "--profile", name])
  argv.push("routes", action, "--profile", name)
  if (action === "apply") return argv
  if (action === "add" && typeof value === "string" && value.trim() !== "") return argv.concat(["--", typedTarget(value)])
  if (action === "remove" && isRoute(value)) return argv.concat(["--", value])
  return []
}

// The "ip=" line of Cloudflare's trace, validated; "" when there is none.
function parseTrace(raw) {
  var text = typeof raw === "string" ? raw : ""
  if (text.length > MAX_RAW) return ""
  var lines = text.split("\n")
  for (var i = 0; i < lines.length; i++) {
    var line = lines[i].trim()
    if (line.indexOf("ip=") === 0) return validIp(line.substring(3))
  }
  return ""
}

// Whether the public address is worth looking up again: never fetched, or
// older than PUBLIC_IP_MAX_AGE_MS.
function publicIpStale(fetchedAtMs, nowMs) {
  if (typeof fetchedAtMs !== "number" || fetchedAtMs <= 0) return true
  if (typeof nowMs !== "number") return true
  return nowMs - fetchedAtMs > PUBLIC_IP_MAX_AGE_MS || nowMs < fetchedAtMs
}

// Unix seconds the tunnel came up, or 0 for anything that is not one.
function validSince(value) {
  if (typeof value !== "number" || !isFinite(value) || value <= 0 || value >= MAX_SINCE) return 0
  return Math.floor(value)
}

// Elapsed time as h:mm:ss, or m:ss under an hour; "" when unknown.
function formatUptime(seconds) {
  if (typeof seconds !== "number" || !isFinite(seconds) || seconds < 0) return ""
  var s = Math.floor(seconds)
  var h = Math.floor(s / 3600)
  var m = Math.floor((s % 3600) / 60)
  var sec = s % 60
  var mm = h > 0 && m < 10 ? "0" + m : String(m)
  var ss = sec < 10 ? "0" + sec : String(sec)
  return h > 0 ? h + ":" + mm + ":" + ss : mm + ":" + ss
}

// How long an up tunnel has been up, for the panel header. A clock behind
// `since` shows nothing rather than a negative time.
function uptimeText(since, nowSec) {
  var start = validSince(since)
  if (start === 0 || typeof nowSec !== "number" || nowSec < start) return ""
  return formatUptime(nowSec - start)
}

// Copies an address with wl-copy, as argv: no shell, and only a value that is
// an IP address gets through.
function copyArgv(ip) {
  var address = validIp(ip)
  return address !== "" ? ["wl-copy", "--", address] : []
}

// Whether a notice is sent: "connected" can be switched off in the widget's
// settings; failures and unexpected drops always notify.
function wantsNotice(notice, notifyOnConnect) {
  if (!notice) return false
  if (notice.kind === "connected" && notifyOnConnect === false) return false
  return true
}

// `fortivpn profiles --json`: an array of names. Invalid names are dropped,
// duplicates folded, and the list bounded.
function parseProfiles(raw) {
  var text = typeof raw === "string" ? raw.trim() : ""
  if (text === "" || text.length > MAX_RAW) return { ok: false, profiles: [] }
  var data
  try {
    data = JSON.parse(text)
  } catch (e) {
    return { ok: false, profiles: [] }
  }
  if (!Array.isArray(data)) return { ok: false, profiles: [] }
  var result = []
  for (var i = 0; i < data.length && result.length < MAX_PROFILES; i++) {
    var name = validProfile(data[i])
    if (name !== "" && result.indexOf(name) === -1) result.push(name)
  }
  return { ok: true, profiles: result }
}

// The list the panel shows: the CLI's profiles, plus the current one if the
// list has not caught up with it.
function displayProfiles(profiles, current) {
  var result = []
  var list = Array.isArray(profiles) ? profiles : []
  for (var i = 0; i < list.length; i++) {
    var name = validProfile(list[i])
    if (name !== "" && result.indexOf(name) === -1) result.push(name)
  }
  var active = validProfile(current)
  if (active !== "" && result.indexOf(active) === -1) result.unshift(active)
  return result
}

function initialTracker() {
  return { last: null, stickyFailed: false, failedProfile: "", failedMessage: "" }
}

// Which notification, if any, a status change deserves.
//   → up                         "connected" (also up on a different profile)
//   → failed                     "failed: <message>"; this covers an up tunnel
//                                that dropped into failed, so it is one
//                                notification rather than two
//   up → down, not expected      "disconnected"
// expectingDrop is true while the user's own Disconnect (or a switch to
// another profile) is playing out; it silences the drop it caused.
// The first status after start has nothing to compare with and is silent.
function transitionNotice(prev, next, expectingDrop) {
  if (!prev || !next) return null
  var ps = prev.state
  var ns = next.state
  if (ns === "up") {
    if (ps !== "up" || prev.profile !== next.profile) return { kind: "connected", profile: next.profile || "" }
    return null
  }
  if (ns === "failed") {
    if (ps === "failed") return null
    if (ps === "up" && expectingDrop === true) return null
    return { kind: "failed", profile: next.profile || prev.profile || "", message: next.message || "" }
  }
  if (ns === "down") {
    if (ps === "up" && expectingDrop !== true) return { kind: "disconnected", profile: prev.profile || "" }
    return null
  }
  return null
}

// The key that toggles the tunnel. The plugin binds it in Hyprland itself
// (see toggleBindArgv); the bind raises TOGGLE_EVENT, which the service
// handles. The setting value is untrusted: it becomes part of a Lua string.
var TOGGLE_EVENT = "sergey-frv.openfortivpn:toggle"
var DEFAULT_TOGGLE_KEY = "SUPER + ALT + V"
// The description of the plugin's bind: tells it apart from other binds in
// `hyprctl binds -j`.
var TOGGLE_DESCRIPTION = "OpenFortiVPN: toggle"
var MODIFIER_BITS = {
  SHIFT: 1, CAPS: 2, CTRL: 4, CONTROL: 4, ALT: 8, MOD1: 8, MOD2: 16, MOD3: 32,
  SUPER: 64, WIN: 64, LOGO: 64, MOD4: 64, META: 64, MOD5: 128
}

// A Hyprland chord such as "SUPER + ALT + V": up to six parts joined by "+",
// each letters, digits or "_". Anything else, the empty string included,
// is "": no key.
function validKeyChord(value) {
  if (typeof value !== "string") return ""
  var parts = value.split("+").map(function (part) { return part.trim() })
  if (parts.length > 6) return ""
  for (var i = 0; i < parts.length; i++) {
    if (!/^[A-Za-z0-9_]{1,24}$/.test(parts[i])) return ""
  }
  return parts.join(" + ")
}

// hyprctl eval that replaces the plugin's bind with one on the chord, or only
// removes it when the chord is "". The bind handle lives in Hyprland's Lua
// state, so a second call (a shell restart, a changed setting) removes the
// first bind instead of adding another. A config reload drops the bind: the
// service calls this again on the configreloaded event.
function toggleBindArgv(chord) {
  var key = validKeyChord(chord)
  var lua = "local old = _G.sergey_frv_openfortivpn_toggle; " +
    "if old and tostring(old) ~= \"HL.Keybind(expired)\" then old:remove() end; " +
    "_G.sergey_frv_openfortivpn_toggle = nil"
  if (key !== "") {
    lua += "; _G.sergey_frv_openfortivpn_toggle = hl.bind(\"" + key + "\", hl.dsp.event(\"" + TOGGLE_EVENT +
      "\"), { description = \"" + TOGGLE_DESCRIPTION + "\" })"
  }
  return ["hyprctl", "eval", lua]
}

// Another bind of Hyprland on the chord, read from `hyprctl binds -j`: its
// description (or its dispatcher when it has none), "" when the chord is
// free. Binds of a submap other than the global one, and the plugin's own,
// do not count. A bind on a scan code ("code:55") is listed without its key
// and cannot be matched. Output that does not parse counts as free.
function toggleKeyConflict(chord, raw) {
  var key = validKeyChord(chord)
  if (key === "") return ""
  var parts = key.split(" + ")
  var mask = 0
  for (var i = 0; i < parts.length - 1; i++) {
    var bit = MODIFIER_BITS[parts[i].toUpperCase()]
    if (bit === undefined) return ""
    mask |= bit
  }
  var name = parts[parts.length - 1].toLowerCase()
  var binds
  try {
    binds = JSON.parse(String(raw || ""))
  } catch (e) {
    return ""
  }
  if (!Array.isArray(binds)) return ""
  for (var j = 0; j < binds.length; j++) {
    var b = binds[j]
    if (!b || typeof b !== "object") continue
    if (b.description === TOGGLE_DESCRIPTION) continue
    if (b.submap && b.submap !== "") continue
    if (b.mouse === true) continue
    if (b.modmask !== mask || String(b.key || "").toLowerCase() !== name) continue
    var what = cleanText(String(b.description || ""), 80)
    if (what === "") what = cleanText(String(b.dispatcher || "") + " " + String(b.arg || ""), 80)
    return what !== "" ? what : "?"
  }
  return ""
}

// What the toggle key does in a state: "down" while the tunnel is up or
// connecting, "up" (the profile of the last connect) otherwise, including
// after a failure.
function toggleAction(state) {
  return state === "up" || state === "connecting" ? "down" : "up"
}

// Folds one parsed status into the tracker. A failure stays visible ("sticky")
// after the CLI falls back to down, until the user acts or the tunnel comes
// back up or starts connecting.
function reduceStatus(tracker, next, expectingDrop) {
  var prev = tracker || initialTracker()
  var notice = transitionNotice(prev.last, next, expectingDrop)
  var sticky = prev.stickyFailed === true
  var failedProfile = prev.failedProfile || ""
  var failedMessage = prev.failedMessage || ""
  if (next.state === "failed") {
    sticky = true
    failedProfile = next.profile || (prev.last ? prev.last.profile : "") || failedProfile
    failedMessage = next.message || ""
  } else if (next.state === "up" || next.state === "connecting") {
    sticky = false
    failedProfile = ""
    failedMessage = ""
  }
  return {
    tracker: { last: next, stickyFailed: sticky, failedProfile: failedProfile, failedMessage: failedMessage },
    notice: notice
  }
}

// The user acted (up or down): the red icon has served its purpose.
function acknowledgeFailure(tracker) {
  var prev = tracker || initialTracker()
  return { last: prev.last, stickyFailed: false, failedProfile: "", failedMessage: "" }
}

// The state the widget shows: "missing" when the CLI is not installed, and
// "failed" while a failure is sticky.
function displayState(installed, tracker) {
  if (installed !== true) return "missing"
  var t = tracker || initialTracker()
  var state = t.last ? t.last.state : "down"
  if (state === "down" && t.stickyFailed === true) return "failed"
  return state
}

function displayProfile(tracker) {
  var t = tracker || initialTracker()
  var current = t.last ? t.last.profile : ""
  if (current === "" && displayState(true, t) === "failed") return t.failedProfile || ""
  return current || ""
}

// "full" or "split" while the tunnel is up, otherwise "".
function tunnelMode(tracker) {
  return tracker && tracker.last && tracker.last.state === "up" ? (tracker.last.mode || "") : ""
}

// Whether two good statuses in a row tell of one tunnel that is up, and not of
// a reconnect between them. What was found out through the tunnel is of no use
// in another one.
function sameTunnel(last, next) {
  return !!last && last.state === "up" && next.state === "up" && last.profile === next.profile && last.since === next.since
}

function displayMessage(tracker) {
  var t = tracker || initialTracker()
  if (t.last && t.last.state === "failed") return t.last.message || ""
  return t.stickyFailed === true ? (t.failedMessage || "") : ""
}

// Shield in every state; color and motion carry the state.
//   tone: "dim" | "normal" | "accent" | "error"; "normal" is the color of the other bar icons
function iconSpec(state) {
  var glyph = "\uDB81\uDC98"  // U+F0498 nf-md-shield
  if (state === "up") return { glyph: glyph, tone: "normal", pulse: false }
  if (state === "connecting") return { glyph: glyph, tone: "accent", pulse: true }
  if (state === "failed") return { glyph: glyph, tone: "error", pulse: false }
  return { glyph: glyph, tone: "dim", pulse: false }
}

var STATE_LABELS = {
  missing: ["state.missing", "not installed"],
  down: ["state.down", "disconnected"],
  connecting: ["state.connecting", "connecting"],
  up: ["state.up", "connected"],
  failed: ["state.failed", "failed"]
}

function stateLabel(state, tr) {
  var entry = STATE_LABELS[state] || STATE_LABELS.down
  return translator(tr)(entry[0], entry[1])
}

// "VPN: work — connected" or "VPN: disconnected". The bar tooltip renders
// plain text; the profile is a validated name anyway.
function tooltipText(state, profile, tr) {
  var t = translator(tr)
  var label = stateLabel(state, tr)
  var name = validProfile(profile)
  if (name !== "" && state !== "missing") {
    return fill(t("tooltip.withProfile", "VPN: %1 — %2").replace("%2", function() { return label }), name)
  }
  return fill(t("tooltip.noProfile", "VPN: %1"), label)
}

var NOTICE_GLYPH = "\uDB81\uDC98"  // U+F0498 nf-md-shield, as on the bar

// The argv for a notice. Summary and body pass through neutralizeMarkup, as
// the daemon reads the body as markup, and "--" ends option parsing so text
// can never be taken for a flag.
function noticeArgv(notice, tr) {
  if (!notice) return []
  var t = translator(tr)
  var profile = validProfile(notice.profile)
  var summary = ""
  var body = ""
  if (notice.kind === "connected") {
    summary = profile !== "" ? fill(t("notify.connected", "VPN %1 connected"), profile) : t("notify.connectedNoProfile", "VPN connected")
  } else if (notice.kind === "failed") {
    summary = profile !== "" ? fill(t("notify.failed", "VPN %1 failed"), profile) : t("notify.failedNoProfile", "VPN failed")
    body = String(notice.message || "")
  } else if (notice.kind === "keyTaken") {
    summary = fill(t("notify.keyTaken", "VPN key %1 is already taken"), validKeyChord(notice.key))
    body = fill(t("notify.keyTakenBody", "It runs: %1. Set another key: omarchy bar set sergey-frv.openfortivpn toggleKey \"SUPER + CTRL + V\""), String(notice.by || ""))
  } else if (notice.kind === "changeFailed") {
    summary = fill(t("notify.changeFailed", "VPN %1: the split tunnel change failed"), profile)
    body = String(notice.message || "")
  } else if (notice.kind === "disconnected") {
    summary = profile !== "" ? fill(t("notify.disconnected", "VPN %1 disconnected"), profile) : t("notify.disconnectedNoProfile", "VPN disconnected")
  } else {
    return []
  }
  // A summary that opens with a glyph and two spaces shows that glyph in place
  // of the card's icon slot, which otherwise holds the app name's first letter.
  var argv = ["notify-send", "-a", "OpenFortiVPN", "--", NOTICE_GLYPH + "  " + neutralizeMarkup(summary, 120)]
  var safeBody = neutralizeMarkup(body, MAX_MESSAGE)
  if (safeBody !== "") argv.push(safeBody)
  return argv
}

// Poll fast while a login is in flight or an action has just been sent,
// otherwise at the configured interval.
function pollIntervalMs(state, refreshIntervalSec, fastTicks) {
  if (state === "connecting" || (typeof fastTicks === "number" && fastTicks > 0)) return FAST_POLL_MS
  var n = parseInt(String(refreshIntervalSec), 10)
  if (!isFinite(n)) n = 15
  if (n < 5) n = 5
  if (n > 3600) n = 3600
  return n * 1000
}

// Single-quote for bash; the floating terminal launcher runs its argument
// through `bash -c`.
function shellQuote(value) {
  return "'" + String(value === undefined || value === null ? "" : value).replace(/'/g, "'\\''") + "'"
}

function logArgv(cli) {
  if (!cli) return []
  return ["omarchy-launch-floating-terminal-with-presentation", shellQuote(cli) + " log"]
}

function browserArgv(url) {
  return isSafeLoginUrl(url) ? ["omarchy-launch-browser", url] : []
}

if (typeof module !== "undefined") {
  module.exports = {
    STATES: STATES,
    MAX_MESSAGE: MAX_MESSAGE,
    MAX_PROFILE: MAX_PROFILE,
    FAST_POLL_MS: FAST_POLL_MS,
    cliPath: cliPath,
    validProfile: validProfile,
    cleanText: cleanText,
    isSafeLoginUrl: isSafeLoginUrl,
    safeLoginUrl: safeLoginUrl,
    neutralizeMarkup: neutralizeMarkup,
    parseStatus: parseStatus,
    parseRoutes: parseRoutes,
    parseCheck: parseCheck,
    checkRows: checkRows,
    cliError: cliError,
    cliWarnings: cliWarnings,
    routesOutcome: routesOutcome,
    checkOutcome: checkOutcome,
    changeOutcome: changeOutcome,
    routesWarnings: routesWarnings,
    typedTarget: typedTarget,
    checkArgv: checkArgv,
    routesArgv: routesArgv,
    changeArgv: changeArgv,
    toggleAction: toggleAction,
    TOGGLE_EVENT: TOGGLE_EVENT,
    DEFAULT_TOGGLE_KEY: DEFAULT_TOGGLE_KEY,
    validKeyChord: validKeyChord,
    TOGGLE_DESCRIPTION: TOGGLE_DESCRIPTION,
    toggleKeyConflict: toggleKeyConflict,
    toggleBindArgv: toggleBindArgv,
    validIpv4: validIpv4,
    validIp: validIp,
    publicIpArgv: publicIpArgv,
    parseTrace: parseTrace,
    publicIpStale: publicIpStale,
    validSince: validSince,
    formatUptime: formatUptime,
    uptimeText: uptimeText,
    copyArgv: copyArgv,
    wantsNotice: wantsNotice,
    parseProfiles: parseProfiles,
    displayProfiles: displayProfiles,
    initialTracker: initialTracker,
    transitionNotice: transitionNotice,
    reduceStatus: reduceStatus,
    acknowledgeFailure: acknowledgeFailure,
    displayState: displayState,
    displayProfile: displayProfile,
    displayMessage: displayMessage,
    tunnelMode: tunnelMode,
    sameTunnel: sameTunnel,
    iconSpec: iconSpec,
    stateLabel: stateLabel,
    tooltipText: tooltipText,
    noticeArgv: noticeArgv,
    pollIntervalMs: pollIntervalMs,
    shellQuote: shellQuote,
    logArgv: logArgv,
    browserArgv: browserArgv
  }
}
