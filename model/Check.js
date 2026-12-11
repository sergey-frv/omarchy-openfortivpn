// The check of one name or address: `fortivpn check`, its argv, its output, what
// its end means for the service and the rows the panel shows.
.import "Strings.js" as Strings
.import "Values.js" as Values
.import "Cli.js" as Cli

// argv of `fortivpn check` for typed text, which fails when another profile is
// connected by then; [] for blank text.
function checkArgv(cli, profile, text) {
  var name = Values.validProfile(profile)
  if (!cli || name === "" || typeof text !== "string" || text.trim() === "") return []
  return [cli, "check", "--profile", name, "--json", "--", Values.typedTarget(text)]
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
  var parsed = Cli.parseObject(raw, Values.MAX_RAW, "check")
  if (parsed.error) return parsed
  var data = parsed.data
  var dns = data.dns
  var tcp = data.tcp
  if (typeof data.port !== "number" || data.port % 1 !== 0 || data.port < 1 || data.port > 65535) return { ok: false, error: "check without a port" }
  if (!Cli.isObject(dns) || !Values.areIpv4(dns.addresses)) return { ok: false, error: "check without DNS" }
  if (dns.status !== null && (typeof dns.status !== "string" || !/^[A-Z0-9]{1,20}$/.test(dns.status))) return { ok: false, error: "unknown DNS status" }
  if (!Cli.isObject(tcp) || typeof tcp.ok !== "boolean") return { ok: false, error: "check without TCP" }
  if (Values.validIpv4(tcp.address) === "" && (tcp.ok || tcp.address !== null)) return { ok: false, error: "check without a TCP address" }
  if (["vpn", "direct", null].indexOf(data.path) === -1) return { ok: false, error: "unknown path" }
  if ([true, false, null].indexOf(data.listed) === -1) return { ok: false, error: "unknown listed" }
  if (["add", "apply", null].indexOf(data.fix) === -1) return { ok: false, error: "unknown fix" }
  return {
    ok: true,
    port: data.port,
    dns: { status: dns.status || "", addresses: dns.addresses },
    tcp: { ok: tcp.ok, address: tcp.address || "", error: Strings.cleanText(tcp.error, Strings.MAX_MESSAGE) },
    path: data.path || "",
    listed: data.listed,
    fix: data.fix || ""
  }
}

// `check`: { result, error, log }. Any output is a result, also with exit
// code 1: no connection.
function checkOutcome(run, tr) {
  if (run.output.trim() === "") return { result: null, error: Cli.runError(run, tr), log: "" }
  var parsed = parseCheck(run.output)
  if (!parsed.ok) return { result: null, error: Cli.unreadable(tr), log: parsed.error }
  parsed.warnings = Cli.cliWarnings(run.errors)
  return { result: parsed, error: "", log: "" }
}

// The rows that show a result of parseCheck: [{ label, text, tone }], tone
// "normal" or "error". DNS and TCP keep their names in every language.
function checkRows(result, tr) {
  if (!result) return []
  var t = Strings.translator(tr)
  var rows = []
  var dns = result.dns
  if (dns.addresses.length > 0) rows.push({ label: "DNS", text: dns.addresses.join(", "), tone: "normal" })
  else if (dns.status === "NOERROR") rows.push({ label: "DNS", text: t("check.dnsNoAddress", "the name has no IPv4 address"), tone: "error" })
  else if (dns.status === "NXDOMAIN") rows.push({ label: "DNS", text: t("check.dnsNoName", "no such name (NXDOMAIN)"), tone: "error" })
  else if (dns.status === "TIMEOUT") rows.push({ label: "DNS", text: t("check.dnsTimeout", "the DNS server of the VPN did not answer"), tone: "error" })
  else if (dns.status !== "") rows.push({ label: "DNS", text: Strings.fill(t("check.dnsError", "error %1"), dns.status), tone: "error" })

  var target = result.tcp.address + ":" + result.port
  if (result.tcp.ok) rows.push({ label: "TCP", text: Strings.fill(t("check.tcpOk", "connected to %1"), target), tone: "normal" })
  else if (result.tcp.address === "") rows.push({ label: "TCP", text: t("check.tcpNoAddress", "no address to connect to"), tone: "error" })
  else rows.push({ label: "TCP", text: Strings.fill(t("check.tcpFailed", "no connection to %1: %2").replace("%2", function() { return result.tcp.error }), target), tone: "error" })

  var route = ""
  var otherDns = result.path === "vpn" && result.listed === false
  if (otherDns && result.fix === "apply")
    route = t("check.routeNameNotApplied", "through the VPN, but applications ask another DNS for the name: the tunnel does not use it yet")
  else if (otherDns)
    route = t("check.routeNoName", "through the VPN, but applications ask another DNS for the name: the applied list does not cover it")
  else if (result.path === "vpn") route = t("check.routeVpn", "through the VPN")
  else if (result.path === "direct" && result.fix === "apply")
    route = t("check.routeNotApplied", "direct: it is on the list, but the tunnel does not use this address yet")
  else if (result.path === "direct") route = t("check.routeDirect", "direct, not through the VPN")
  if (route !== "") rows.push({ label: t("check.route", "Route"), text: route, tone: otherDns ? "error" : "normal" })
  return rows
}
