// How the state looks on the bar and in the panel: the icon, the texts, the time.
.import "Strings.js" as Strings
.import "Values.js" as Values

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
  return Strings.translator(tr)(entry[0], entry[1])
}

// "VPN: work — connected" or "VPN: disconnected". The bar tooltip renders
// plain text; the profile is a validated name anyway.
function tooltipText(state, profile, tr) {
  var t = Strings.translator(tr)
  var label = stateLabel(state, tr)
  var name = Values.validProfile(profile)
  if (name !== "" && state !== "missing") {
    return Strings.fill(t("tooltip.withProfile", "VPN: %1 — %2").replace("%2", function() { return label }), name)
  }
  return Strings.fill(t("tooltip.noProfile", "VPN: %1"), label)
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
  var start = Values.validSince(since)
  if (start === 0 || typeof nowSec !== "number" || nowSec < start) return ""
  return formatUptime(nowSec - start)
}
