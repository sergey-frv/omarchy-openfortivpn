// The public address, which curl looks up.
.import "Values.js" as Values

// Public address lookup: Cloudflare's trace, asked by name like an ordinary
// site. Not 1.1.1.1: a network may send its DNS resolver out of another exit,
// and the address would then differ from the one websites see.
var PUBLIC_IP_URL = "https://www.cloudflare.com/cdn-cgi/trace"
var PUBLIC_IP_MAX_AGE_MS = 60000

// curl argv for the public address lookup; no shell, fixed URL. The routes of
// a split tunnel lead past it, so there the lookup is bound to the tunnel.
function publicIpArgv(mode) {
  return ["curl", "-fsS"].concat(mode === "split" ? ["--interface", "if!ppp0"] : [], ["--max-time", "5", "--", PUBLIC_IP_URL])
}

// The "ip=" line of Cloudflare's trace, validated; "" when there is none.
function parseTrace(raw) {
  var text = typeof raw === "string" ? raw : ""
  if (text.length > Values.MAX_RAW) return ""
  var lines = text.split("\n")
  for (var i = 0; i < lines.length; i++) {
    var line = lines[i].trim()
    if (line.indexOf("ip=") === 0) return Values.validIp(line.substring(3))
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
