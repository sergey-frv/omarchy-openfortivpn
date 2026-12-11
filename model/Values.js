// Validation of single values. What the CLI prints and what the user types is
// untrusted: only what passes here is used or goes into argv.

var MAX_RAW = 65536
var MAX_PROFILE = 64
var MAX_TARGET = 1000
var MAX_URL = 2048
var MAX_SINCE = 1e11

// A profile name goes into argv, so it must look like a name and not an
// option: letters, digits, `_` and `-`, not starting with `-`.
function validProfile(value) {
  if (typeof value !== "string") return ""
  if (value.length === 0 || value.length > MAX_PROFILE) return ""
  if (!/^[A-Za-z0-9_-]+$/.test(value)) return ""
  if (value.charAt(0) === "-") return ""
  return value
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

function areIpv4(list) {
  return Array.isArray(list) && list.every(function(value) { return validIpv4(value) !== "" })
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

// Unix seconds the tunnel came up, or 0 for anything that is not one.
function validSince(value) {
  if (typeof value !== "number" || !isFinite(value) || value <= 0 || value >= MAX_SINCE) return 0
  return Math.floor(value)
}

// What the user typed or pasted, as it may stand on a command line, which
// every user of the machine can read: of a URL, with a scheme or without,
// only the scheme, the host and the port. The CLI says what is wrong with the
// rest. Text cut at MAX_TARGET stays too long to be valid.
function typedTarget(text) {
  var value = typeof text === "string" ? text.trim() : ""
  var scheme = /^[A-Za-z][A-Za-z0-9+.-]*:\/\//.exec(value)
  var prefix = scheme ? scheme[0] : ""
  // A subnet, also a misspelt one, is not a host with a path: up to three characters or a mask like 255.255.0.0
  if (prefix === "" && /^[0-9.]+\/([^\/?#\\@]{0,3}|[0-9]+\.[0-9.]+)$/.test(value)) return value.substring(0, MAX_TARGET)
  var host = value.substring(prefix.length).split(/[\/?#\\]/)[0]
  return (prefix + host.substring(host.lastIndexOf("@") + 1)).substring(0, MAX_TARGET)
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

// Copies an address with wl-copy, as argv: no shell, and only a value that is
// an IP address gets through.
function copyArgv(ip) {
  var address = validIp(ip)
  return address !== "" ? ["wl-copy", "--", address] : []
}

function browserArgv(url) {
  return isSafeLoginUrl(url) ? ["omarchy-launch-browser", url] : []
}
