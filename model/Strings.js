// Texts, without any knowledge of the VPN: cleaning and neutralizing what the
// plugin did not write, placeholders, translation, quoting for a shell.

var MAX_MESSAGE = 300

// One line, control characters removed, bounded.
function cleanText(value, max) {
  if (typeof value !== "string") return ""
  var text = value.replace(/[\r\n\t]+/g, " ").replace(/[\x00-\x1f\x7f-\x9f]/g, "")
  text = text.replace(/\s+/g, " ").trim()
  var limit = typeof max === "number" ? max : MAX_MESSAGE
  return text.length > limit ? text.substring(0, limit - 1) + "…" : text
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

function translator(tr) {
  return typeof tr === "function" ? tr : function(key, english) { return english }
}

// Replace "%1" with a value without String.replace's "$&"-style patterns.
function fill(template, value) {
  return String(template).replace("%1", function() { return String(value) })
}

// Single-quote for bash; the floating terminal launcher runs its argument
// through `bash -c`.
function shellQuote(value) {
  return "'" + String(value === undefined || value === null ? "" : value).replace(/'/g, "'\\''") + "'"
}
