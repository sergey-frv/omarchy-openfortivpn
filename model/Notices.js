// The notifications: which are sent, and their argv.
.import "Strings.js" as Strings
.import "Values.js" as Values
.import "ToggleKey.js" as ToggleKey

// Whether a notice is sent: "connected" can be switched off in the widget's
// settings; failures and unexpected drops always notify.
function wantsNotice(notice, notifyOnConnect) {
  if (!notice) return false
  if (notice.kind === "connected" && notifyOnConnect === false) return false
  return true
}

var NOTICE_GLYPH = "\uDB81\uDC98"  // U+F0498 nf-md-shield, as on the bar

// The argv for a notice. Summary and body pass through
// Strings.neutralizeMarkup, as the daemon reads the body as markup, and "--"
// ends option parsing so text can never be taken for a flag.
function noticeArgv(notice, tr) {
  if (!notice) return []
  var t = Strings.translator(tr)
  var profile = Values.validProfile(notice.profile)
  var summary = ""
  var body = ""
  if (notice.kind === "connected") {
    summary = profile !== "" ? Strings.fill(t("notify.connected", "VPN %1 connected"), profile) : t("notify.connectedNoProfile", "VPN connected")
  } else if (notice.kind === "failed") {
    summary = profile !== "" ? Strings.fill(t("notify.failed", "VPN %1 failed"), profile) : t("notify.failedNoProfile", "VPN failed")
    body = String(notice.message || "")
  } else if (notice.kind === "keyTaken") {
    summary = Strings.fill(t("notify.keyTaken", "VPN key %1 is already taken"), ToggleKey.validKeyChord(notice.key))
    // The setting of the key: toggleKey or panelKey
    var setting = notice.setting === "panelKey" ? "panelKey" : "toggleKey"
    body = t("notify.keyTakenBody", "It runs: %1. Set another key: omarchy bar set sergey-frv.openfortivpn %2 \"SUPER + CTRL + SHIFT + V\"")
      .replace("%2", function() { return setting })
    body = Strings.fill(body, String(notice.by || ""))
  } else if (notice.kind === "changeFailed") {
    summary = Strings.fill(t("notify.changeFailed", "VPN %1: the split tunnel change failed"), profile)
    body = String(notice.message || "")
  } else if (notice.kind === "disconnected") {
    summary = profile !== "" ? Strings.fill(t("notify.disconnected", "VPN %1 disconnected"), profile) : t("notify.disconnectedNoProfile", "VPN disconnected")
  } else {
    return []
  }
  // A summary that opens with a glyph and two spaces shows that glyph in place
  // of the card's icon slot, which otherwise holds the app name's first letter.
  var argv = ["notify-send", "-a", "OpenFortiVPN", "--", NOTICE_GLYPH + "  " + Strings.neutralizeMarkup(summary, 120)]
  var safeBody = Strings.neutralizeMarkup(body, Strings.MAX_MESSAGE)
  if (safeBody !== "") argv.push(safeBody)
  return argv
}
