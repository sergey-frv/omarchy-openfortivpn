import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import qs.Commons as Commons
import "Model.js" as Model

// State of the tunnel as the `fortivpn` CLI reports it. Every action goes
// through the CLI by absolute path; nothing here talks to systemd. Output of
// the CLI is untrusted and is parsed and bounded in Model.js.
//
// The shell creates this service once for the plugin, while every bar draws
// its own copy of the widget (Panel.qml), so one poll and one notification
// serve all monitors.
Item {
  id: root

  // Set by the shell on creation.
  property var shell: null
  property var manifest: null

  // Settings of the bar widget, which the widget passes in.
  property var settings: ({})

  Commons.Translations {
    id: catalog
    directory: Qt.resolvedUrl("i18n")
  }
  // For notification text.
  readonly property var strings: catalog

  readonly property string cliPath: Model.cliPath(Quickshell.env("HOME"))
  readonly property int refreshIntervalSec: intSetting("refreshIntervalSec", 15, 5, 3600)

  property bool installed: false
  property bool installChecked: false
  property var tracker: Model.initialTracker()
  property var profiles: []
  property string lastError: ""

  // Raw CLI state of the last good status, and what the widget shows.
  readonly property string vpnState: tracker.last ? tracker.last.state : "down"
  readonly property string displayState: installChecked ? Model.displayState(installed, tracker) : "down"
  readonly property string profile: Model.displayProfile(tracker)
  readonly property string loginUrl: tracker.last && tracker.last.state === "connecting" ? tracker.last.url : ""
  readonly property string message: Model.displayMessage(tracker)
  // Address and start time of an up tunnel; "" and 0 in every other state.
  readonly property string tunnelIp: tracker.last && tracker.last.state === "up" ? (tracker.last.ip || "") : ""
  readonly property int tunnelSince: tracker.last && tracker.last.state === "up" ? (tracker.last.since || 0) : 0
  // "full" or "split" while the tunnel is up, otherwise "".
  readonly property string tunnelMode: tracker.last && tracker.last.state === "up" ? (tracker.last.mode || "") : ""
  readonly property bool notifyOnConnect: setting("notifyOnConnect", true) !== false
  // The address the internet sees while the tunnel is up, from one lookup per
  // connect (see refreshPublicIp); off with the publicIpLookup setting.
  readonly property bool publicIpLookup: setting("publicIpLookup", true) !== false
  property string publicIp: ""
  property bool publicIpChecked: false
  property real _publicIpAt: 0
  property string _publicIpOutput: ""
  readonly property bool busy: checkProcess.running || statusProcess.running || profilesProcess.running

  // Polls left at the fast rate after an action, so the state change that
  // follows is seen within seconds rather than at the next slow tick.
  property int fastPollTicks: 0
  // True while the user's own Disconnect (or a switch to another profile)
  // is playing out, so the drop it causes does not notify.
  property bool expectingDrop: false
  property bool _profilesWanted: true
  property string _statusOutput: ""
  property string _statusError: ""
  property string _profilesOutput: ""

  // Split tunnel list of one profile: the panel names it with showRoutes(),
  // and the list is then read again with every status until showRoutes("").
  property string routesProfile: ""
  // The last good list, see Model.parseRoutes, with `warnings` about lines of
  // the profile file; null until there is one. routesError is why the last
  // read failed: the list may then be out of date.
  property var routes: null
  property string routesError: ""
  property bool _routesOutdated: false

  // A change of the split tunnel, see changeRoutes(). changeError stays until
  // the next change or showRoutes(); it belongs to changeProfile.
  readonly property bool changing: changeProcess.running
  property string changeProfile: ""
  property string changeError: ""

  // A check of an address through the VPN, see checkAddress(). checkResult is
  // what Model.parseCheck returns, with `warnings`, or null. checkError says
  // why there is no result; a connection that failed is a result.
  readonly property bool checking: vpnCheckProcess.running
  property var checkResult: null
  property string checkError: ""

  // English, for the IPC status() call.
  readonly property string statusText: displayState + (profile !== "" ? " " + profile : "")

  function setting(name, fallback) {
    var value = settings ? settings[name] : undefined
    return value === undefined || value === null ? fallback : value
  }

  function intSetting(name, fallback, min, max) {
    var n = parseInt(String(setting(name, fallback)), 10)
    if (!isFinite(n)) n = fallback
    if (n < min) n = min
    if (n > max) n = max
    return n
  }

  function tr(key, english) {
    return root.strings ? root.strings.t(key, english) : english
  }

  function refresh() {
    if (root.cliPath === "") {
      root.installChecked = true
      root.installed = false
      return
    }
    if (checkProcess.running || statusProcess.running) return
    // Checked on every poll, so removing the CLI flips the widget to "not
    // installed" instead of polling a missing binary.
    checkProcess.command = ["test", "-x", root.cliPath]
    checkProcess.running = true
    if (!pollWatchdog.running) pollWatchdog.start()
  }

  function refreshProfiles() {
    if (!root.installed) {
      root._profilesWanted = true
      return
    }
    if (profilesProcess.running) return
    profilesProcess.command = [root.cliPath, "profiles", "--json"]
    profilesProcess.running = true
    if (!pollWatchdog.running) pollWatchdog.start()
  }

  function startStatus() {
    if (statusProcess.running) return
    statusProcess.command = [root.cliPath, "status", "--json"]
    statusProcess.running = true
  }

  function applyStatus(raw) {
    var parsed = Model.parseStatus(raw)
    if (!parsed.ok) {
      // Keep the last good state; a garbled line is not a disconnect.
      console.warn("sergey-frv.openfortivpn", parsed.error)
      return
    }
    var prevState = root.vpnState
    var prevProfile = root.tracker.last ? root.tracker.last.profile : ""
    var step = Model.reduceStatus(root.tracker, parsed, root.expectingDrop)
    root.tracker = step.tracker
    root.lastError = ""
    if (root.expectingDrop && parsed.state !== prevState) {
      root.expectingDrop = false
      expectDropTimer.stop()
    }
    notify(step.notice)
    // A new tunnel, or another profile's, routes differently: look again.
    if (parsed.state === "up" && (prevState !== "up" || prevProfile !== parsed.profile)) refreshPublicIp(true)
    else if (parsed.state !== "up") clearPublicIp()
    // A result belongs to the tunnel it went through.
    if (parsed.state !== "up" || prevProfile !== parsed.profile) root.checkResult = null
    // What is left to apply and the addresses of the names depend on the
    // tunnel, and the list can be changed in a terminal too.
    refreshRoutes()
  }

  // Chooses the profile whose list is kept in `routes`; "" for none, when the
  // panel no longer shows one.
  function showRoutes(name) {
    root.routesProfile = Model.validProfile(name)
    root.routes = null
    root.routesError = ""
    if (!changeProcess.running) root.changeError = ""
    // The end of the old read starts the new one.
    root._routesOutdated = routesProcess.running
    routesProcess.running = false
    refreshRoutes()
  }

  function refreshRoutes() {
    // In the middle of a change the file is ahead of the tunnel; the end of
    // the change reads the list again.
    if (!root.installed || root.routesProfile === "" || routesProcess.running || changeProcess.running) return
    routesProcess.command = Model.routesArgv(root.cliPath, root.routesProfile)
    routesProcess.running = true
  }

  // Changes the split tunnel of a profile; the actions are those of
  // Model.changeArgv: "add" with typed text, "remove" with a value of the
  // list, "apply", "on" and "off". False when nothing was started: another
  // change is running, or there is nothing to do. `changing` is true until the
  // CLI has applied the change or undone it, then changeError is "" or the
  // reason, and the list is read again.
  function changeRoutes(name, action, value) {
    if (!root.installed || changeProcess.running) return false
    var argv = Model.changeArgv(root.cliPath, name, action, value)
    if (argv.length === 0) return false
    root.changeProfile = name
    root.changeError = ""
    root._routesOutdated = routesProcess.running
    changeProcess.command = argv
    changeProcess.running = true
    return true
  }

  // Asks the DNS of the VPN for the typed name, address or URL and connects
  // to it through the VPN; changes nothing. False when nothing was started:
  // blank text, or another check is running (clearCheck() ends it).
  function checkAddress(text) {
    if (!root.installed || vpnCheckProcess.running) return false
    var argv = Model.checkArgv(root.cliPath, text)
    if (argv.length === 0) return false
    root.checkResult = null
    root.checkError = ""
    vpnCheckProcess.dropped = false
    vpnCheckProcess.command = argv
    vpnCheckProcess.running = true
    return true
  }

  // Ends a running check and forgets the last one.
  function clearCheck() {
    vpnCheckProcess.dropped = true
    vpnCheckProcess.running = false
    root.checkResult = null
    root.checkError = ""
  }

  // Looks the public address up when the tunnel is up: always with force,
  // otherwise only when the last answer is older than a minute.
  function refreshPublicIp(force) {
    if (!root.publicIpLookup || root.vpnState !== "up" || publicIpProcess.running) return
    if (!force && !Model.publicIpStale(root._publicIpAt, Date.now())) return
    publicIpProcess.command = Model.publicIpArgv()
    publicIpProcess.running = true
  }

  function clearPublicIp() {
    if (publicIpProcess.running) publicIpProcess.running = false
    root.publicIp = ""
    root.publicIpChecked = false
    root._publicIpAt = 0
  }

  onPublicIpLookupChanged: if (publicIpLookup) refreshPublicIp(true); else clearPublicIp()

  // Puts an address on the clipboard; false when there is none to copy.
  function copyAddress(value) {
    var argv = Model.copyArgv(value)
    if (argv.length === 0) return false
    Quickshell.execDetached(argv)
    return true
  }

  function copyIp() {
    return copyAddress(root.tunnelIp)
  }

  function copyPublicIp() {
    return copyAddress(root.publicIp)
  }

  function notify(notice) {
    if (!Model.wantsNotice(notice, root.notifyOnConnect)) return
    var argv = Model.noticeArgv(notice, root.tr)
    if (argv.length > 0) Quickshell.execDetached(argv)
  }

  function afterAction() {
    root.fastPollTicks = 10
    delayedRefresh.restart()
  }

  function up(name) {
    var target = Model.validProfile(name)
    if (!root.installed || target === "") return
    root.expectingDrop = root.vpnState === "up" && target !== (root.tracker.last ? root.tracker.last.profile : "")
    if (root.expectingDrop) expectDropTimer.restart()
    root.tracker = Model.acknowledgeFailure(root.tracker)
    // Detached: `fortivpn up` waits for the SAML login and must outlive a
    // plugin reload.
    Quickshell.execDetached([root.cliPath, "up", target])
    afterAction()
  }

  function down() {
    if (!root.installed) return
    root.expectingDrop = root.vpnState === "up"
    if (root.expectingDrop) expectDropTimer.restart()
    root.tracker = Model.acknowledgeFailure(root.tracker)
    Quickshell.execDetached([root.cliPath, "down"])
    afterAction()
  }

  // The toggle key from the widget settings; "" when switched off or invalid.
  readonly property string toggleKey: Model.validKeyChord(String(setting("toggleKey", Model.DEFAULT_TOGGLE_KEY)))
  onToggleKeyChanged: bindToggleKey()

  // The plugin binds its key in Hyprland itself, as a custom event (see
  // Model.toggleBindArgv), unless another bind already holds the chord: then
  // the plugin's bind is removed and a notification names the other bind,
  // once for each key and bind.
  property string _bindsOutput: ""
  property string _keyNotified: ""
  function bindToggleKey() {
    if (root.toggleKey === "") {
      Quickshell.execDetached(Model.toggleBindArgv(""))
      return
    }
    if (bindsProcess.running) return
    root._bindsOutput = ""
    bindsProcess.running = true
  }

  function applyBinds() {
    var by = Model.toggleKeyConflict(root.toggleKey, root._bindsOutput)
    if (by === "") {
      root._keyNotified = ""
      Quickshell.execDetached(Model.toggleBindArgv(root.toggleKey))
      return
    }
    Quickshell.execDetached(Model.toggleBindArgv(""))
    console.warn("sergey-frv.openfortivpn: key", root.toggleKey, "is taken by", by)
    var seen = root.toggleKey + "\n" + by
    if (root._keyNotified === seen) return
    root._keyNotified = seen
    notify({ kind: "keyTaken", key: root.toggleKey, by: by })
  }

  Process {
    id: bindsProcess
    running: false
    command: ["hyprctl", "binds", "-j"]
    stdout: StdioCollector { id: bindsStdout; waitForEnd: true; onStreamFinished: root._bindsOutput = text }
    onExited: function(exitCode) {
      root._bindsOutput = String(bindsStdout.text || root._bindsOutput || "")
      root.applyBinds()
    }
  }

  Component.onCompleted: bindToggleKey()
  Component.onDestruction: Quickshell.execDetached(Model.toggleBindArgv(""))

  Connections {
    target: Hyprland
    function onRawEvent(event) {
      if (!event) return
      if (event.name === "configreloaded") root.bindToggleKey()
      else if (event.name === "custom" && event.data === Model.TOGGLE_EVENT) root.toggleTunnel()
    }
  }

  // Connects the profile of the last connect, which the CLI remembers, so it
  // also works right after a shell restart.
  function upLast() {
    if (!root.installed) return
    root.expectingDrop = false
    root.tracker = Model.acknowledgeFailure(root.tracker)
    // Detached, as in up().
    Quickshell.execDetached([root.cliPath, "up", "--last"])
    afterAction()
  }

  // The toggle key: disconnect while up or connecting, otherwise connect the
  // last profile.
  function toggleTunnel() {
    if (Model.toggleAction(root.vpnState) === "down") down()
    else upLast()
  }

  function openLoginUrl() {
    var argv = Model.browserArgv(root.loginUrl)
    if (argv.length > 0) Quickshell.execDetached(argv)
  }

  function openLog() {
    if (!root.installed) return
    var argv = Model.logArgv(root.cliPath)
    if (argv.length > 0) Quickshell.execDetached(argv)
  }

  Timer {
    id: pollTimer
    interval: Model.pollIntervalMs(root.vpnState, root.refreshIntervalSec, root.fastPollTicks)
    repeat: true
    running: true
    triggeredOnStart: true
    onTriggered: {
      if (root.fastPollTicks > 0) root.fastPollTicks -= 1
      root.refresh()
    }
  }

  Timer {
    id: delayedRefresh
    interval: 700
    repeat: false
    onTriggered: root.refresh()
  }

  Timer {
    // A Disconnect that never takes effect must not silence a real drop
    // later on.
    id: expectDropTimer
    interval: 60000
    repeat: false
    onTriggered: root.expectingDrop = false
  }

  Timer {
    // Every poll is skipped while its own process still runs, so one that
    // hangs would stop the widget refreshing for good. Reap it well inside
    // the fast poll cadence's patience.
    id: pollWatchdog
    interval: 10000
    repeat: false
    onTriggered: {
      if (checkProcess.running) checkProcess.running = false
      if (statusProcess.running) statusProcess.running = false
      if (profilesProcess.running) profilesProcess.running = false
    }
  }

  Process {
    id: checkProcess
    running: false
    command: []
    onExited: function(exitCode) {
      var wasInstalled = root.installed
      root.installed = exitCode === 0
      root.installChecked = true
      if (!root.installed) {
        root.tracker = Model.initialTracker()
        root.profiles = []
        root.lastError = ""
        return
      }
      if (!wasInstalled || root._profilesWanted) {
        root._profilesWanted = false
        root.refreshProfiles()
      }
      root.startStatus()
    }
  }

  Process {
    id: statusProcess
    running: false
    command: []
    stdout: StdioCollector { id: statusStdout; waitForEnd: true; onStreamFinished: root._statusOutput = text }
    stderr: StdioCollector { id: statusStderr; waitForEnd: true; onStreamFinished: root._statusError = text }
    onStarted: {
      root._statusOutput = ""
      root._statusError = ""
    }
    onExited: function(exitCode) {
      var stdout = String(statusStdout.text || root._statusOutput || "")
      var stderr = String(statusStderr.text || root._statusError || "")
      if (exitCode === 0) root.applyStatus(stdout)
      else root.lastError = Model.cleanText(stderr || ("exit " + exitCode), 200)
    }
  }

  Process {
    id: publicIpProcess
    running: false
    command: []
    stdout: StdioCollector { id: publicIpStdout; waitForEnd: true; onStreamFinished: root._publicIpOutput = text }
    onStarted: root._publicIpOutput = ""
    onExited: function(exitCode) {
      // An answer that arrives after the tunnel went down is dropped.
      if (root.vpnState !== "up") return
      root.publicIp = exitCode === 0 ? Model.parseTrace(String(publicIpStdout.text || root._publicIpOutput || "")) : ""
      root.publicIpChecked = true
      root._publicIpAt = Date.now()
    }
  }

  Process {
    id: profilesProcess
    running: false
    command: []
    stdout: StdioCollector { id: profilesStdout; waitForEnd: true; onStreamFinished: root._profilesOutput = text }
    onStarted: root._profilesOutput = ""
    onExited: function(exitCode) {
      if (exitCode !== 0) return
      var parsed = Model.parseProfiles(String(profilesStdout.text || root._profilesOutput || ""))
      // Bad output keeps the last list.
      if (parsed.ok) root.profiles = parsed.profiles
    }
  }

  // A command of the CLI with a timeout of its own: pollWatchdog may end a
  // process right after its start, or a check in the middle.
  component CliProcess: Process {
    id: cli
    property int timeoutMs: 10000
    property bool timedOut: false
    readonly property Timer watchdog: Timer {
      interval: cli.timeoutMs
      onTriggered: {
        cli.timedOut = true
        cli.running = false
      }
    }
    signal finished(int exitCode, string output, string errors)

    stdout: StdioCollector { id: cliStdout; waitForEnd: true }
    stderr: StdioCollector { id: cliStderr; waitForEnd: true }
    onStarted: {
      cli.timedOut = false
      cli.watchdog.restart()
    }
    onExited: function(exitCode) {
      cli.watchdog.stop()
      cli.finished(exitCode, String(cliStdout.text || ""), String(cliStderr.text || ""))
    }
  }

  function cliFailure(process, exitCode, errors) {
    return process.timedOut ? tr("error.timeout", "fortivpn did not answer in time") : Model.cliError(errors, exitCode)
  }

  function unreadable(error) {
    console.warn("sergey-frv.openfortivpn", error)
    return tr("error.unreadable", "fortivpn printed an answer the panel cannot read")
  }

  CliProcess {
    id: routesProcess
    onFinished: function(exitCode, output, errors) {
      // Another profile was chosen or the list was changed meanwhile.
      if (root._routesOutdated) {
        root._routesOutdated = false
        root.refreshRoutes()
        return
      }
      if (exitCode !== 0) {
        root.routesError = root.cliFailure(routesProcess, exitCode, errors)
        return
      }
      var parsed = Model.parseRoutes(output)
      if (!parsed.ok) {
        root.routesError = root.unreadable(parsed.error)
        return
      }
      parsed.warnings = Model.cliWarnings(errors)
      // The same list keeps its object: a new one rebuilds the rows on screen.
      if (JSON.stringify(parsed) !== JSON.stringify(root.routes)) root.routes = parsed
      root.routesError = ""
    }
  }

  CliProcess {
    id: changeProcess
    // More than the wait for another command (60 s) and the change itself
    // (45 s) take together. A change made while the tunnel is still coming up
    // can take longer: then only the waiting ends, the CLI goes on (see
    // Model.changeArgv), and the list shows what has become of the change.
    timeoutMs: 120000
    onFinished: function(exitCode, output, errors) {
      if (exitCode === 0) {
        // Its route may be another one now.
        root.checkResult = null
      } else if (changeProcess.timedOut) {
        root.changeError = root.tr("error.changeTimeout", "The change took more than two minutes; the list shows whether it was made")
      } else {
        root.changeError = Model.cliError(errors, exitCode)
      }
      root.refreshRoutes()
      // The mode of the tunnel
      delayedRefresh.restart()
    }
  }

  CliProcess {
    id: vpnCheckProcess
    // clearCheck() was called
    property bool dropped: false
    // Two DNS servers and four addresses that do not answer take 36 s, each
    // further server 4 s.
    timeoutMs: 60000
    onFinished: function(exitCode, output, errors) {
      if (dropped) return
      // Any output is a result, also with exit code 1: no connection.
      if (output.trim() === "") {
        root.checkError = root.cliFailure(vpnCheckProcess, exitCode, errors)
        return
      }
      var parsed = Model.parseCheck(output)
      if (!parsed.ok) {
        root.checkError = root.unreadable(parsed.error)
        return
      }
      parsed.warnings = Model.cliWarnings(errors)
      root.checkResult = parsed
    }
  }
}
