// The state of the tunnel: `fortivpn status --json` and what follows from it.
// A failure needs no memory here: the unit stays failed, and `fortivpn status`
// reports it, until `fortivpn up` or `down` resets it.
.import "Strings.js" as Strings
.import "Values.js" as Values
.import "Cli.js" as Cli

var STATES = ["down", "connecting", "up", "failed"]
var MODES = ["full", "split"]
var FAST_POLL_MS = 3000

// `fortivpn status --json`. Bad output returns ok:false and the caller keeps
// its last state. `mode` is "full" or "split" for an up tunnel, otherwise "".
function parseStatus(raw) {
  var parsed = Cli.parseObject(raw, Values.MAX_RAW, "status")
  if (parsed.error) return parsed
  var data = parsed.data
  var state = typeof data.state === "string" ? data.state : ""
  if (STATES.indexOf(state) === -1) return { ok: false, error: "unknown state" }
  var up = state === "up"
  return {
    ok: true,
    state: state,
    profile: Values.validProfile(data.profile),
    url: Values.safeLoginUrl(data.url),
    message: Strings.cleanText(data.message, Strings.MAX_MESSAGE),
    ip: up ? Values.validIpv4(data.ip) : "",
    since: up ? Values.validSince(data.since) : 0,
    mode: up && MODES.indexOf(data.mode) !== -1 ? data.mode : ""
  }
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

// Whether two good statuses in a row tell of one tunnel that is up, and not of
// a reconnect between them. What was found out through the tunnel is of no use
// in another one.
function sameTunnel(last, next) {
  return !!last && last.state === "up" && next.state === "up" && last.profile === next.profile && last.since === next.since
}

// What the toggle key does in a state: "down" while the tunnel is up or
// connecting, "up" (the profile of the last connect) otherwise, including
// after a failure.
function toggleAction(state) {
  return state === "up" || state === "connecting" ? "down" : "up"
}

// Poll fast while a login is in flight or an action has just been sent,
// otherwise at the configured interval, which the service has bounded.
function pollIntervalMs(state, refreshIntervalSec, fastTicks) {
  return state === "connecting" || fastTicks > 0 ? FAST_POLL_MS : refreshIntervalSec * 1000
}
