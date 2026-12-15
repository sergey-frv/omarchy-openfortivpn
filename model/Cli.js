// The `fortivpn` CLI as a program: where it is, how its JSON is read, why a
// command failed. The commands are in Status.js, Profiles.js, Split.js and
// Check.js.
//
// `run`, here and in the outcome functions of Split.js and Check.js, is how a
// command ended: { exitCode, timedOut, output, errors }. The `log` those
// functions return is for the journal of the shell.
.import "Strings.js" as Strings

var MAX_ERROR = 1000
var MAX_WARNINGS = 20

// The CLI lives in ~/.local/bin, which the shell's PATH may not include, so
// it is always called by absolute path built from HOME.
function cliPath(home) {
  var value = String(home || "").replace(/\/+$/, "")
  if (value === "" || value.charAt(0) !== "/") return ""
  if (/[\x00-\x1f\x7f]/.test(value)) return ""
  return value + "/.local/bin/fortivpn"
}

function logArgv(cli) {
  if (!cli) return []
  return ["omarchy-launch-floating-terminal-with-presentation", Strings.shellQuote(cli) + " log"]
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

// Why a command of the CLI failed, for display: the text of its "Error: "
// line, else the first line that is not a warning, else the exit code.
function cliError(stderr, exitCode) {
  var first = ""
  var lines = String(stderr || "").split("\n")
  for (var i = 0; i < lines.length; i++) {
    if (lines[i].indexOf("Error: ") === 0) return Strings.cleanText(lines[i].substring(7), MAX_ERROR)
    if (first === "" && lines[i].indexOf("Warning: ") !== 0) first = Strings.cleanText(lines[i], MAX_ERROR)
  }
  return first !== "" ? first : "exit " + exitCode
}

// The "Warning: " lines of the CLI, for display. A command that succeeds may
// print them too.
function cliWarnings(stderr) {
  var result = []
  var lines = String(stderr || "").split("\n")
  for (var i = 0; i < lines.length && result.length < MAX_WARNINGS; i++)
    if (lines[i].indexOf("Warning: ") === 0) result.push(Strings.cleanText(lines[i].substring(9), MAX_ERROR))
  return result
}

// Why a command of the CLI failed or had to be stopped, for display.
function runError(run, tr) {
  return run.timedOut ? Strings.translator(tr)("error.timeout", "fortivpn did not answer in time") : cliError(run.errors, run.exitCode)
}

function unreadable(tr) {
  return Strings.translator(tr)("error.unreadable", "fortivpn printed an answer the panel cannot read")
}
