// The state of the tunnel: `fortivpn status --json`, the tracker that folds one
// status after another, and what follows from the state.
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

function displayMessage(tracker) {
  var t = tracker || initialTracker()
  if (t.last && t.last.state === "failed") return t.last.message || ""
  return t.stickyFailed === true ? (t.failedMessage || "") : ""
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

// What the toggle key does in a state: "down" while the tunnel is up or
// connecting, "up" (the profile of the last connect) otherwise, including
// after a failure.
function toggleAction(state) {
  return state === "up" || state === "connecting" ? "down" : "up"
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
