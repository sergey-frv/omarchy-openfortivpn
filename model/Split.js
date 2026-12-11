// The split tunnel of a profile: `fortivpn routes` and `fortivpn split`, their
// argv, their output and what the end of a command means for the service.
.import "Strings.js" as Strings
.import "Values.js" as Values
.import "Cli.js" as Cli

var MAX_ROUTES = 1024  // PROFILE_ROUTES_MAX of openfortivpn-profiles.sh
// A split tunnel list as JSON: the profile file, 64 KiB at most, and for each
// route 64 addresses (MAX_ADDRESSES of openfortivpn-split) of up to 18
// characters and 64 characters of keys. Names may share their addresses, so
// the limit for the routes in the kernel does not bound it.
var MAX_ROUTES_RAW = 65536 + MAX_ROUTES * (64 * 18 + 64)

// argv that prints the split tunnel list of a profile, see parseRoutes.
function routesArgv(cli, profile) {
  var name = Values.validProfile(profile)
  return cli && name !== "" ? [cli, "routes", "list", "--profile", name, "--json"] : []
}

// `fortivpn routes list --json`:
//   { ok: true, split, pending, routes: [{ value, addresses }] }
// split is a boolean; pending is "" (the tunnel follows the list), "apply"
// (the list is not applied) or "reconnect"; addresses are those the connected
// tunnel uses for a name. One bad entry rejects the list, { ok: false, error }:
// a list without it would be wrong.
function parseRoutes(raw) {
  var parsed = Cli.parseObject(raw, MAX_ROUTES_RAW, "list")
  if (parsed.error) return parsed
  var data = parsed.data
  if (typeof data.split !== "boolean") return { ok: false, error: "list without split" }
  if (["", "apply", "reconnect"].indexOf(data.pending) === -1) return { ok: false, error: "unknown pending" }
  if (!Array.isArray(data.routes)) return { ok: false, error: "list without routes" }
  if (data.routes.length > MAX_ROUTES) return { ok: false, error: "more than " + MAX_ROUTES + " routes" }
  var routes = []
  for (var i = 0; i < data.routes.length; i++) {
    var route = data.routes[i]
    if (!Cli.isObject(route) || !Values.isRoute(route.value) || !Values.areIpv4(route.addresses)) return { ok: false, error: "invalid route" }
    routes.push({ value: route.value, addresses: route.addresses })
  }
  return { ok: true, split: data.split, pending: data.pending, routes: routes }
}

// `routes list`: { routes, error, log }. After a failure routes is `last`, the
// list of before; the same list keeps its object: a new one would rebuild the
// rows on the screen.
function routesOutcome(run, last, tr) {
  if (run.exitCode !== 0) return { routes: last, error: Cli.runError(run, tr), log: "" }
  var parsed = parseRoutes(run.output)
  if (!parsed.ok) return { routes: last, error: Cli.unreadable(tr), log: parsed.error }
  parsed.warnings = Cli.cliWarnings(run.errors)
  return { routes: JSON.stringify(parsed) === JSON.stringify(last) ? last : parsed, error: "", log: "" }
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
  var name = Values.validProfile(profile)
  if (!cli || name === "") return []
  var argv = ["setsid", "--fork", "--wait", cli]
  if (action === "on" || action === "off") return argv.concat(["split", action, "--profile", name])
  argv.push("routes", action, "--profile", name)
  if (action === "apply") return argv
  if (action === "add" && typeof value === "string" && value.trim() !== "") return argv.concat(["--", Values.typedTarget(value)])
  if (action === "remove" && Values.isRoute(value)) return argv.concat(["--", value])
  return []
}

// A change of the split tunnel: { error, warnings, notice }. The panel shows
// the error when the profile is on its screen, `shown`; otherwise the notice
// tells it.
function changeOutcome(run, profile, shown, tr) {
  if (run.exitCode === 0) return { error: "", warnings: Cli.cliWarnings(run.errors), notice: null }
  var error = run.timedOut
    ? Strings.translator(tr)("error.changeTimeout", "The change took more than two minutes; the list shows whether it was made")
    : Cli.cliError(run.errors, run.exitCode)
  return { error: error, warnings: [], notice: shown ? null : { kind: "changeFailed", profile: profile, message: error } }
}

// The warnings of the last change and of the list, which repeats those about
// lines of the profile file.
function routesWarnings(routes, changeWarnings) {
  var list = routes ? routes.warnings : []
  return changeWarnings.filter(function(warning) { return list.indexOf(warning) === -1 }).concat(list)
}
