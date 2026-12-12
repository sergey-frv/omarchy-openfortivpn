import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "model/Check.js" as Check
import "model/Labels.js" as Labels
import "model/Layout.js" as KeyLayout
import "model/Profiles.js" as Profiles
import "model/Split.js" as Split

// OpenFortiVPN bar widget: a shield in the bar and a keyboard panel with the
// tunnel state and the profiles, and with a screen of each profile's split
// tunnel. Every action goes through the `fortivpn` CLI (see Service.qml).
// Text from the CLI is untrusted: every Text here is PlainText, and
// notifications go through Strings.neutralizeMarkup.
Panel {
  id: root
  moduleName: "sergey-frv.openfortivpn"
  ipcTarget: "sergey-frv.openfortivpn"
  manageIpc: false

  readonly property Item panelFlick: panel.loadedContent ? panel.loadedContent.panelFlick : null

  // Cursor over a flat list: the state actions first (login link, log),
  // then the profile rows.
  property int cursorIndex: 0
  property bool cursorActive: false
  // Whether the cursor is on the Routes button of its profile row.
  property bool routesFocused: false

  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property color urgent: bar ? bar.urgent : Commons.Color.urgent
  readonly property color accent: Commons.Color.accent
  readonly property color dim: Qt.darker(foreground, 1.55)
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family
  readonly property color barDim: Qt.darker(barForeground, 1.55)
  readonly property color hoverFill: bar ? Style.hoverFillFor(bar.foreground, Commons.Color.accent) : "transparent"
  readonly property color selectedFill: bar ? Style.selectedFillFor(bar.foreground, Commons.Color.accent) : "transparent"

  readonly property string viewState: vpn.displayState
  readonly property string stateText: Labels.stateLabel(viewState, catalog.t)
  readonly property bool canDisconnect: vpn.installed && (viewState === "up" || viewState === "connecting" || viewState === "failed")
  readonly property var actionItems: {
    var items = []
    if (!vpn.installed) return items
    if (viewState === "connecting" && vpn.loginUrl !== "") items.push("login")
    if (viewState === "failed") items.push("log")
    return items
  }
  readonly property var profileItems: vpn.installed ? Profiles.displayProfiles(vpn.profiles, vpn.profile) : []
  readonly property int navCount: actionItems.length + profileItems.length

  // The profile whose split tunnel screen replaces the list, "" for the list.
  property string screenProfile: ""
  readonly property Item screen: panel.loadedContent ? panel.loadedContent.screen : null
  // The check goes through the tunnel of the profile on the screen: another
  // profile's VPN answers differently.
  readonly property bool checkable: vpn.installed && viewState === "up" && vpn.profile === screenProfile
  readonly property bool editable: vpn.routes !== null && !vpn.changing
  // To add what is on the list already would change nothing; its button then
  // applies the list again.
  readonly property bool listedAlready: vpn.checkResult !== null && vpn.checkResult.fix === "apply"
  // Cursor of the screen, by name: the list is read again while it is open,
  // and the cursor must stay on its row. A row is routePrefix and its value.
  property string screenCursor: "split"
  property int screenCursorIndex: 0
  readonly property string routePrefix: "route:"
  readonly property var screenItems: {
    var items = []
    if (vpn.routes) items.push("split")
    if (vpn.routes && vpn.routes.pending === "apply") items.push("apply")
    if (checkable) items.push("field", "check", "add")
    // itemOf() counts on the routes standing last.
    return vpn.routes ? items.concat(vpn.routes.routes.map(function(route) { return root.routePrefix + route.value })) : items
  }
  onScreenItemsChanged: {
    // Loading: the cursor waits for the list
    if (!vpn.routes) return
    // After a removal it is on the next row.
    if (screenItems.indexOf(screenCursor) === -1) screenCursor = screenItems[Math.min(screenCursorIndex, screenItems.length - 1)]
    else screenCursorIndex = screenItems.indexOf(screenCursor)
  }
  onScreenCursorChanged: screenCursorIndex = Math.max(0, screenItems.indexOf(screenCursor))

  Commons.Translations {
    id: catalog
    directory: Qt.resolvedUrl("i18n")
  }

  function ensureCursor() {
    if (cursorIndex >= navCount) cursorIndex = Math.max(0, navCount - 1)
    if (cursorIndex < 0) cursorIndex = 0
  }

  function moveCursor(dx, dy) {
    cursorActive = true
    if (screenProfile !== "") return moveScreenCursor(dx, dy)
    if (navCount === 0) return
    // A second → (or l) on the routes button opens the screen, as in a file manager.
    if (dy === 0 && dx > 0 && routesFocused) return openRoutes(profileItems[cursorIndex - actionItems.length])
    routesFocused = dy === 0 && dx > 0 && cursorIndex >= actionItems.length
    if (dy !== 0) cursorIndex = Math.max(0, Math.min(navCount - 1, cursorIndex + (dy > 0 ? 1 : -1)))
    ensureCursor()
    scrollCursorIntoView()
  }

  // gg and G, as in vim: the first and the last row of the list or the screen.
  property bool gPending: false
  function jumpCursor(last) {
    cursorActive = true
    if (screenProfile !== "") {
      if (screenItems.length > 0) setScreenCursor(screenItems[last ? screenItems.length - 1 : 0])
    } else if (navCount > 0) {
      routesFocused = false
      cursorIndex = last ? navCount - 1 : 0
    }
    scrollCursorIntoView()
  }

  function setCursor(index) {
    cursorActive = true
    routesFocused = false
    cursorIndex = index
  }

  function activateIndex(index) {
    if (index < 0 || index >= navCount) return
    var action = index < actionItems.length ? actionItems[index] : ""
    if (action === "login") vpn.openLoginUrl()
    else if (action === "log") openLog()
    else chooseProfile(profileItems[index - actionItems.length])
  }

  function activateCursor() {
    if (screenProfile !== "") return activateScreenItem(screenCursor)
    ensureCursor()
    if (routesFocused) openRoutes(profileItems[cursorIndex - actionItems.length])
    else activateIndex(cursorIndex)
  }

  function openRoutes(name) {
    vpn.showRoutes(name)
    screenCursor = "split"
    screenProfile = name
    panelFlick.contentY = 0
  }

  // Back to the list, on the row of the profile.
  function closeRoutes() {
    if (screenProfile === "") return
    cursorIndex = actionItems.length + Math.max(0, profileItems.indexOf(screenProfile))
    routesFocused = false
    screenProfile = ""
    vpn.showRoutes("")
    vpn.clearCheck()
    focusPanel()
    if (panelFlick) panelFlick.contentY = 0
    scrollCursorIntoView()
  }

  function focusPanel() {
    if (panel.loadedContent) panel.loadedContent.forceActiveFocus()
  }

  function setScreenCursor(key) {
    cursorActive = true
    screenCursor = key
  }

  function moveScreenCursor(dx, dy) {
    var index = screenItems.indexOf(screenCursor)
    // ← (or h) goes back to the profiles, except from Add to Check, which stand side by side.
    if (dy === 0 && dx < 0 && screenCursor !== "add" && screenCursor !== "check") return closeRoutes()
    if (dy === 0 && screenCursor !== (dx > 0 ? "check" : "add")) return
    index = Math.max(0, Math.min(screenItems.length - 1, index + (dy !== 0 ? dy : dx)))
    if (index < screenItems.length) setScreenCursor(screenItems[index])
    scrollCursorIntoView()
  }

  function activateScreenItem(key) {
    if (key === "split") changeRoutes(vpn.routes && vpn.routes.split ? "off" : "on", "")
    else if (key === "apply") changeRoutes("apply", "")
    else if (key === "field") screen.field.forceActiveFocus()
    else if (key === "check") checkTyped()
    else if (key === "add" && listedAlready) changeRoutes("apply", "")
    else if (key === "add" && changeRoutes("add", screen.field.text)) screen.adding = true
  }

  function changeRoutes(action, value) {
    return editable && vpn.changeRoutes(screenProfile, action, value)
  }

  function checkTyped() {
    if (checkable && !vpn.changing) vpn.checkAddress(screenProfile, screen.field.text)
  }

  function removeCursorRoute() {
    if (screenProfile !== "" && cursorActive && screenCursor.indexOf(routePrefix) === 0) changeRoutes("remove", screenCursor.substring(routePrefix.length))
  }

  // Clicking the profile that is already up or connecting does nothing; the
  // row's Disconnect button is the way out. A failed profile is retried.
  function chooseProfile(name) {
    if (name === vpn.profile && (viewState === "up" || viewState === "connecting")) return
    vpn.up(name)
  }

  function disconnect() {
    if (canDisconnect) vpn.down()
  }

  // The log opens in a terminal, so get the panel out of the way.
  function openLog() {
    vpn.openLog()
    close()
  }

  function scrollCursorIntoView() {
    if (!panelFlick || !panel.loadedContent) return
    var column = panel.loadedContent.navColumn
    var item = null
    if (screenProfile !== "") item = screen ? screen.itemOf(screenCursor) : null
    else if (cursorIndex < actionItems.length) item = panel.loadedContent.actionRow
    else if (column && cursorIndex - actionItems.length < column.children.length) item = column.children[cursorIndex - actionItems.length]
    if (!item) return
    Qt.callLater(function() {
      if (!item || !panelFlick) return
      var margin = Style.space(6)
      var point = item.mapToItem(panelFlick.contentItem, 0, 0)
      var top = point.y
      var bottom = top + item.height
      var maxY = Math.max(0, panelFlick.contentHeight - panelFlick.height)
      if (top < panelFlick.contentY + margin) panelFlick.contentY = Math.max(0, top - margin)
      else if (bottom > panelFlick.contentY + panelFlick.height - margin) panelFlick.contentY = Math.min(maxY, bottom + margin - panelFlick.height)
    })
  }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  onOpenedChanged: if (opened) {
    closeRoutes()
    cursorActive = false
    cursorIndex = 0
    if (panelFlick) panelFlick.contentY = 0
    vpn.refresh()
    vpn.refreshProfiles()
    vpn.refreshPublicIp(false)
    Qt.callLater(focusPanel)
  }
  onNavCountChanged: ensureCursor()

  // The plugin's service, which the shell creates once for all bars. Until it
  // exists the panel reads pendingService: nothing installed yet, every action
  // a no-op.
  readonly property var liveService: bar && bar.shell ? bar.shell.serviceFor("sergey-frv.openfortivpn") : null
  readonly property var vpn: liveService || pendingService

  QtObject {
    id: pendingService
    readonly property string displayState: "down"
    readonly property bool installed: false
    readonly property bool installChecked: false
    readonly property string loginUrl: ""
    readonly property var profiles: []
    readonly property string profile: ""
    readonly property string lastError: ""
    readonly property string message: ""
    readonly property string statusText: "down"
    readonly property string tunnelIp: ""
    readonly property int tunnelSince: 0
    readonly property string tunnelMode: ""
    function refresh() {}
    function refreshProfiles() {}
    function up(name) {}
    function down() {}
    function toggleTunnel() {}
    function openLoginUrl() {}
    function openLog() {}
    function copyAddress(value) { return false }
    readonly property bool publicIpLookup: false
    readonly property string publicIp: ""
    readonly property bool publicIpChecked: false
    function refreshPublicIp(force) {}
    readonly property var routes: null
    readonly property string routesError: ""
    readonly property bool changing: false
    readonly property string changeProfile: ""
    readonly property string changeError: ""
    readonly property var changeWarnings: []
    readonly property bool checking: false
    readonly property var checkResult: null
    readonly property string checkError: ""
    function showRoutes(name) {}
    function changeRoutes(name, action, value) { return false }
    function checkAddress(name, text) { return false }
    function clearCheck() {}
  }

  // Which address chip reads "Copied" for a moment after a copy: "vpn",
  // "public" or "".
  property string copiedAddress: ""
  Timer {
    id: copiedTimer
    interval: 1500
    onTriggered: root.copiedAddress = ""
  }

  function markCopied(which) {
    root.copiedAddress = which
    copiedTimer.restart()
  }

  function copyIp() {
    if (vpn.copyAddress(vpn.tunnelIp)) markCopied("vpn")
  }

  function copyPublicIp() {
    if (vpn.copyAddress(vpn.publicIp)) markCopied("public")
  }

  // Wall clock for the uptime in the header, ticking only while it is on screen.
  property real nowSec: Date.now() / 1000
  Timer {
    interval: 1000
    repeat: true
    triggeredOnStart: true
    running: root.opened && root.viewState === "up"
    onTriggered: root.nowSec = Date.now() / 1000
  }

  Binding {
    target: root.liveService
    property: "settings"
    value: root.settings
    when: root.liveService !== null
  }

  Commons.ShellIpc {
    target: root.ipcTarget
    function open(): void { root.open() }
    function close(): void { root.close() }
    function show(): void { root.open() }
    function hide(): void { root.close() }
    function toggle(): void { root.toggle() }
    function refresh(): string { vpn.refresh(); vpn.refreshProfiles(); return "ok" }
    function down(): string { vpn.down(); return "ok" }
    function toggleVpn(): string { vpn.toggleTunnel(); return "ok" }
    function status(): string { return vpn.statusText }
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    tooltipText: Labels.tooltipText(root.viewState, vpn.profile, catalog.t)
    iconComponent: Component {
      Item {
        ShieldIcon {
          x: (parent.width - width) / 2
          y: (parent.height - height) / 2
          iconSize: button.iconSize
          fontFamily: root.fontFamily
          vpnState: root.viewState
          dimColor: root.barDim
          normalColor: root.barForeground
          accentColor: root.accent
          errorColor: root.urgent
        }
      }
    }
    onPressed: function(buttonCode) {
      if (buttonCode === Qt.MiddleButton) {
        vpn.refresh()
        vpn.refreshProfiles()
      } else root.toggle()
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(Style.space(340))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight, Style.space(520))
    // Once the panel has faded out: the service stops reading the list.
    onVisibleChanged: if (!visible && !root.opened) root.closeRoutes()

    content: PanelKeyCatcher {
      id: keyCatcher
      property alias panelFlick: panelFlick
      property alias navColumn: profileColumn
      property alias actionRow: actionRow
      property alias screen: screenLoader.item
      implicitHeight: panelFlick.contentHeight
      anchors.fill: parent
      // The address field takes every key itself.
      blocked: screen !== null && screen.field.activeFocus
      onMoveRequested: function(dx, dy) {
        root.gPending = false
        if (!root.cursorActive) { root.cursorActive = true; return }
        root.moveCursor(dx, dy)
      }
      onActivateRequested: { root.gPending = false; if (root.cursorActive) root.activateCursor() }
      onCloseRequested: { root.gPending = false; root.screenProfile !== "" ? root.closeRoutes() : root.close() }
      onDeleteRequested: { root.gPending = false; root.removeCursorRoute() }
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onTextKey: function(text) {
        // The Russian layout: the keys the shell reads only as Latin letters
        var t = KeyLayout.latinKey(text)
        if (t !== text) {
          if (t === "j" || t === "k") return keyCatcher.moveRequested(0, t === "j" ? 1 : -1)
          if (t === "h" || t === "l") return keyCatcher.moveRequested(t === "l" ? 1 : -1, 0)
          if (t === "x" || t === "X") return keyCatcher.deleteRequested()
        }
        if (t === "g") {
          if (root.gPending) root.jumpCursor(false)
          root.gPending = !root.gPending
          return
        }
        root.gPending = false
        if (t === "G") root.jumpCursor(true)
        else if (root.screenProfile !== "") {
          // No other letters here: an address typed past the field would
          // disconnect the VPN.
          if (t === "/" && root.checkable && !vpn.changing) screen.field.forceActiveFocus()
          else if (t === "r" || t === "R") vpn.refresh()
        } else if (t === "d" || t === "D") root.disconnect()
        else if (t === "r" || t === "R") { vpn.refresh(); vpn.refreshProfiles() }
        else if ((t === "o" || t === "O") && root.actionItems.indexOf("login") !== -1) vpn.openLoginUrl()
        else if ((t === "l" || t === "L") && vpn.installed) root.openLog()
        else if (t === "c" || t === "C") root.copyIp()
      }

      Flickable {
        id: panelFlick
        anchors.fill: parent
        contentWidth: width
        contentHeight: root.screenProfile !== "" ? screenLoader.height : column.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.VerticalFlick
        interactive: contentHeight > height
        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

        // Built anew for each profile, so the field starts empty.
        Loader {
          id: screenLoader
          width: panelFlick.width
          active: root.screenProfile !== ""
          sourceComponent: RoutesScreen {}
        }

        Column {
          id: column
          visible: root.screenProfile === ""
          width: panelFlick.width
          spacing: Style.space(12)

          PanelHero {
            id: hero
            width: parent.width
            title: vpn.profile !== "" ? vpn.profile : "OpenFortiVPN"
            meta: root.stateText
            // Uptime and address share the trailing slot, so they sit on one
            // line: the hero's own detail pill rides the title row instead.
            trailingControl: Component {
              Row {
                visible: root.viewState === "up" && (uptimeText.text !== "" || vpn.tunnelIp !== "")
                spacing: Style.space(6)

                // No border: only the address is a control. Same padding as
                // the address chip, so both texts share a line.
                Item {
                  visible: uptimeText.text !== ""
                  implicitWidth: Math.ceil(uptimeText.implicitWidth) + Style.space(10)
                  implicitHeight: uptimeText.implicitHeight + Style.space(4)

                  Text {
                    id: uptimeText
                    textFormat: Text.PlainText
                    anchors.centerIn: parent
                    text: root.viewState === "up" ? Labels.uptimeText(vpn.tunnelSince, root.nowSec) : ""
                    color: root.dim
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.body
                    font.bold: true
                  }
                }

                AddressChip {
                  visible: vpn.tunnelIp !== ""
                  address: vpn.tunnelIp
                  copied: root.copiedAddress === "vpn"
                  tooltip: catalog.t("panel.copyIp")
                  onActivated: root.copyIp()
                }
              }
            }
            foreground: root.foreground
            fontFamily: root.fontFamily
            iconOpacity: root.viewState === "down" || root.viewState === "missing" ? 0.5 : 1.0
            iconComponent: Component {
              ShieldIcon {
                iconSize: Style.font.display
                fontFamily: root.fontFamily
                vpnState: root.viewState
                dimColor: root.dim
                normalColor: root.foreground
                accentColor: root.accent
                errorColor: root.urgent
              }
            }
          }

          // The address the internet sees behind the tunnel while it is up.
          RowLayout {
            visible: root.viewState === "up" && vpn.publicIpLookup
            width: parent.width
            spacing: Style.space(8)

            PlainLabel {
              text: vpn.tunnelMode === "split" ? catalog.t("panel.publicIpVpn") : catalog.t("panel.publicIp")
              color: root.dim
              font.pixelSize: Style.font.bodySmall
              Layout.fillWidth: true
              Layout.alignment: Qt.AlignVCenter
            }

            PlainLabel {
              visible: vpn.publicIp === ""
              text: vpn.publicIpChecked ? catalog.t("panel.publicIpUnknown") : "…"
              color: root.dim
              font.pixelSize: Style.font.bodySmall
              Layout.alignment: Qt.AlignVCenter
            }

            AddressChip {
              visible: vpn.publicIp !== ""
              address: vpn.publicIp
              copied: root.copiedAddress === "public"
              tooltip: catalog.t("panel.copyPublicIp")
              onActivated: root.copyPublicIp()
              Layout.alignment: Qt.AlignVCenter
            }
          }

          CursorSurface {
            visible: vpn.installChecked && !vpn.installed
            width: parent.width
            implicitHeight: missingText.implicitHeight + Style.spacing.rowPaddingX
            foreground: root.foreground

            PlainLabel {
              id: missingText
              anchors.left: parent.left
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              anchors.margins: Style.space(12)
              text: catalog.t("panel.notInstalled")
              color: root.dim
              wrapMode: Text.WordWrap
            }
          }

          PlainLabel {
            visible: vpn.installed && vpn.lastError !== ""
            width: parent.width
            text: catalog.t("panel.statusFailed").arg(vpn.lastError)
            color: root.urgent
            font.pixelSize: Style.font.bodySmall
            wrapMode: Text.WordWrap
          }

          PlainLabel {
            visible: vpn.installed && root.viewState === "connecting"
            width: parent.width
            text: catalog.t("panel.waitingLogin")
            color: root.dim
            wrapMode: Text.WordWrap
          }

          PlainLabel {
            visible: vpn.installed && root.viewState === "failed" && vpn.message !== ""
            width: parent.width
            text: vpn.message
            color: root.urgent
            wrapMode: Text.WordWrap
            maximumLineCount: 6
            elide: Text.ElideRight
          }

          Row {
            id: actionRow
            visible: root.actionItems.length > 0
            spacing: Style.space(8)

            Button {
              visible: root.actionItems.indexOf("login") !== -1
              text: catalog.t("panel.openLogin")
              iconText: "󰌆"
              bordered: true
              foreground: root.foreground
              fontFamily: root.fontFamily
              hasCursor: root.cursorActive && root.cursorIndex === root.actionItems.indexOf("login")
              onHovered: function(on) { if (on) root.setCursor(root.actionItems.indexOf("login")) }
              onClicked: vpn.openLoginUrl()
            }

            Button {
              visible: root.actionItems.indexOf("log") !== -1
              text: catalog.t("panel.log")
              iconText: "󰈙"
              bordered: true
              foreground: root.foreground
              fontFamily: root.fontFamily
              hasCursor: root.cursorActive && root.cursorIndex === root.actionItems.indexOf("log")
              onHovered: function(on) { if (on) root.setCursor(root.actionItems.indexOf("log")) }
              onClicked: root.openLog()
            }
          }

          PanelSeparator {
            visible: vpn.installed
            foreground: root.foreground
          }

          Column {
            visible: vpn.installed
            width: parent.width
            spacing: Style.space(10)

            PanelSectionHeader {
              text: catalog.t("panel.profiles")
              foreground: root.foreground
              fontFamily: root.fontFamily
            }

            PlainLabel {
              visible: root.profileItems.length === 0
              width: parent.width
              text: catalog.t("panel.noProfiles")
              color: root.dim
              horizontalAlignment: Text.AlignHCenter
            }

            Column {
              id: profileColumn
              width: parent.width
              spacing: Style.space(6)

              Repeater {
                model: root.profileItems
                ProfileRow {
                  required property var modelData
                  required property int index
                  width: profileColumn.width
                  name: String(modelData)
                  rowIndex: root.actionItems.length + index
                }
              }
            }
          }
        }
      }
    }
  }

  // A Text that never promotes itself to rich text.
  component PlainLabel: Text {
    textFormat: Text.PlainText
    color: root.foreground
    font.family: root.fontFamily
    font.pixelSize: Style.font.body
  }

  component ProfileRow: CursorSurface {
    id: profileRow
    property string name: ""
    property int rowIndex: 0
    readonly property bool activeProfile: name !== "" && name === vpn.profile && root.viewState !== "down"
    readonly property bool connected: activeProfile && root.viewState === "up"
    readonly property bool connecting: activeProfile && root.viewState === "connecting"
    readonly property bool failed: activeProfile && root.viewState === "failed"

    hasCursor: root.cursorActive && root.cursorIndex === rowIndex
    current: connected
    foreground: root.foreground
    fill: root.hoverFill
    currentFill: root.selectedFill

    implicitHeight: Math.max(rowInner.implicitHeight, disconnectButton.visible ? disconnectButton.implicitHeight : 0) + Style.spacing.xl

    MouseArea {
      id: rowMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onEntered: root.setCursor(profileRow.rowIndex)
      onClicked: root.chooseProfile(profileRow.name)
    }

    RowLayout {
      id: rowInner
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.leftMargin: Style.space(6)
      anchors.rightMargin: Style.space(6)
      spacing: Style.space(8)

      PlainLabel {
        text: profileRow.connected ? "󰄬" : (profileRow.failed ? "󰀦" : "󰒙")
        color: profileRow.connected || profileRow.connecting ? root.accent : (profileRow.failed ? root.urgent : root.dim)
        horizontalAlignment: Text.AlignHCenter
        Layout.preferredWidth: Style.space(22)
        Layout.alignment: Qt.AlignVCenter
      }

      PlainLabel {
        text: profileRow.name
        font.bold: profileRow.connected
        elide: Text.ElideRight
        Layout.fillWidth: true
        Layout.alignment: Qt.AlignVCenter
      }

      PlainLabel {
        visible: profileRow.connecting || profileRow.failed
        text: root.stateText
        color: profileRow.failed ? root.urgent : root.dim
        font.pixelSize: Style.font.caption
        Layout.alignment: Qt.AlignVCenter
      }

      PanelActionButton {
        iconText: "󰑪"
        tooltipText: catalog.t("panel.routes")
        foreground: root.foreground
        fontFamily: root.fontFamily
        hasCursor: profileRow.hasCursor && root.routesFocused
        Layout.alignment: Qt.AlignVCenter
        onHovered: function(on) { if (on) root.setCursor(profileRow.rowIndex) }
        onClicked: root.openRoutes(profileRow.name)
      }

      Button {
        id: disconnectButton
        visible: profileRow.activeProfile && root.canDisconnect
        text: catalog.t("panel.disconnect")
        foreground: root.foreground
        fontFamily: root.fontFamily
        fontSize: Style.font.bodySmall
        bordered: true
        Layout.alignment: Qt.AlignVCenter
        onClicked: root.disconnect()
      }
    }

    PanelToolTip {
      visible: rowMouse.containsMouse && !profileRow.activeProfile
      text: catalog.t("panel.connect")
      fontFamily: root.fontFamily
    }
  }

  // The split tunnel of root.screenProfile: the switch, what is left to apply,
  // the check of an address and the list.
  component RoutesScreen: Column {
    id: routesScreen
    property alias field: addressField
    readonly property bool active: root.screenProfile === vpn.profile && root.viewState !== "down"
    readonly property string pending: vpn.routes ? vpn.routes.pending : ""
    readonly property string changeError: vpn.changeProfile === root.screenProfile ? vpn.changeError : ""
    // The message stands at the top, while the change may have been made at
    // the end of a long list.
    onChangeErrorChanged: if (changeError !== "") root.panelFlick.contentY = 0

    function itemOf(key) {
      if (key === "split") return splitToggle
      if (key === "apply") return applyButton
      if (key === "field") return addressField
      if (key === "check" || key === "add") return checkButtons
      var firstRoute = root.screenItems.length - routeRows.count
      return routeRows.itemAt(root.screenItems.indexOf(key) - firstRoute)
    }

    spacing: Style.space(12)

    // A destination that was added leaves the field.
    property bool adding: false
    Connections {
      target: vpn
      function onChangingChanged() {
        if (vpn.changing || !routesScreen.adding) return
        routesScreen.adding = false
        if (vpn.changeError === "") addressField.text = ""
      }
    }

    PanelHero {
      width: parent.width
      title: root.screenProfile
      meta: vpn.changing ? catalog.t("routes.changing") : (routesScreen.active ? root.stateText : Labels.stateLabel("down", catalog.t))
      foreground: root.foreground
      fontFamily: root.fontFamily
      iconComponent: Component {
        PanelActionButton {
          iconText: Commons.I18n.rightToLeft ? "󰅂" : "󰅁"
          tooltipText: catalog.t("routes.back")
          foreground: root.foreground
          fontFamily: root.fontFamily
          onClicked: root.closeRoutes()
        }
      }
    }

    MessageLabel {
      visible: vpn.routesError !== ""
      text: catalog.t("routes.readFailed").arg(vpn.routesError)
      color: root.urgent
    }

    MessageLabel {
      visible: text !== ""
      text: routesScreen.changeError
      color: root.urgent
    }

    MessageLabel {
      visible: text !== ""
      text: Split.routesWarnings(vpn.routes, vpn.changeProfile === root.screenProfile ? vpn.changeWarnings : []).join("\n")
      color: root.dim
    }

    Toggle {
      id: splitToggle
      // An unreadable list does not say which way the switch is.
      visible: vpn.routes !== null || vpn.routesError === ""
      width: parent.width
      enabled: root.editable
      opacity: enabled ? 1 : 0.5
      label: catalog.t("routes.split")
      description: checked ? catalog.t("routes.splitOn") : catalog.t("routes.splitOff")
      checked: vpn.routes !== null && vpn.routes.split
      foreground: root.foreground
      fontFamily: root.fontFamily
      hasCursor: root.cursorActive && root.screenCursor === "split"
      onHovered: function(on) { if (on) root.setScreenCursor("split") }
      onClicked: root.activateScreenItem("split")
    }

    MessageLabel {
      visible: routesScreen.pending === "reconnect"
      text: catalog.t("routes.reconnect")
    }

    Column {
      visible: routesScreen.pending === "apply"
      width: parent.width
      spacing: Style.space(8)

      MessageLabel {
        text: catalog.t("routes.notApplied")
      }

      Button {
        id: applyButton
        enabled: root.editable
        opacity: enabled ? 1 : 0.5
        text: catalog.t("routes.apply")
        bordered: true
        foreground: root.foreground
        fontFamily: root.fontFamily
        hasCursor: root.cursorActive && root.screenCursor === "apply"
        onHovered: function(on) { if (on) root.setScreenCursor("apply") }
        onClicked: root.activateScreenItem("apply")
      }
    }

    PanelSeparator { foreground: root.foreground }

    Column {
      width: parent.width
      spacing: Style.space(8)

      PanelSectionHeader {
        text: catalog.t("check.title")
        foreground: root.foreground
        fontFamily: root.fontFamily
      }

      TextField {
        id: addressField
        width: parent.width
        enabled: root.checkable && !vpn.changing
        opacity: vpn.changing ? 0.5 : 1
        foreground: root.foreground
        font.family: root.fontFamily
        placeholderText: root.checkable ? catalog.t("check.placeholder") : catalog.t("check.needsTunnel")
        hasCursor: root.cursorActive && root.screenCursor === "field"
        onHoveredChanged: if (hovered) root.setScreenCursor("field")
        onActiveFocusChanged: if (activeFocus) root.setScreenCursor("field")
        // A disabled field loses the focus, and the panel its keys.
        onEnabledChanged: if (!enabled) root.focusPanel()
        // The result belongs to the text it was made for.
        onTextChanged: vpn.clearCheck()
        onAccepted: root.checkTyped()
        Keys.onPressed: function(event) {
          // Leaves the field, as Esc leaves the insert mode of vim; a second Esc goes back to the profiles.
          if (event.key === Qt.Key_Escape) root.focusPanel()
          else if (event.key === Qt.Key_Up || event.key === Qt.Key_Down) {
            root.focusPanel()
            root.moveCursor(0, event.key === Qt.Key_Up ? -1 : 1)
          } else if (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab) root.switchPanel(event.key === Qt.Key_Tab ? 1 : -1)
          else return
          event.accepted = true
        }
      }

      RowLayout {
        id: checkButtons
        visible: root.checkable
        width: parent.width
        spacing: Style.space(8)
        readonly property bool ready: !vpn.changing && addressField.text.trim() !== ""

        Button {
          enabled: checkButtons.ready && !vpn.checking
          opacity: enabled ? 1 : 0.5
          text: vpn.checking ? catalog.t("check.running") : catalog.t("check.start")
          bordered: true
          foreground: root.foreground
          fontFamily: root.fontFamily
          hasCursor: root.cursorActive && root.screenCursor === "check"
          onHovered: function(on) { if (on) root.setScreenCursor("check") }
          onClicked: root.activateScreenItem("check")
        }

        // Adds what is typed, also without a check: a subnet cannot be
        // checked.
        Button {
          enabled: checkButtons.ready && root.editable
          opacity: enabled ? 1 : 0.5
          text: root.listedAlready ? catalog.t("check.apply") : catalog.t("check.add").arg(root.screenProfile)
          bordered: true
          foreground: root.foreground
          fontFamily: root.fontFamily
          hasCursor: root.cursorActive && root.screenCursor === "add"
          Layout.fillWidth: true
          Layout.maximumWidth: implicitWidth
          onHovered: function(on) { if (on) root.setScreenCursor("add") }
          onClicked: root.activateScreenItem("add")
        }

        Item { Layout.fillWidth: true }
      }

      MessageLabel {
        visible: vpn.checkError !== ""
        text: vpn.checkError
        color: root.urgent
      }

      GridLayout {
        visible: vpn.checkResult !== null
        width: parent.width
        columns: 2
        columnSpacing: Style.space(12)
        rowSpacing: Style.space(4)

        Repeater {
          // Label and text of each row in turn
          model: {
            var cells = []
            Check.checkRows(vpn.checkResult, catalog.t).forEach(function(row) {
              cells.push({ text: row.label, tone: "" }, row)
            })
            return cells
          }

          PlainLabel {
            required property var modelData
            text: modelData.text
            font.pixelSize: Style.font.bodySmall
            wrapMode: Text.WrapAtWordBoundaryOrAnywhere
            maximumLineCount: 4
            elide: Text.ElideRight
            color: modelData.tone === "error" ? root.urgent : (modelData.tone === "normal" ? root.foreground : root.dim)
            Layout.fillWidth: modelData.tone !== ""
            Layout.alignment: Qt.AlignTop
          }
        }
      }

      MessageLabel {
        visible: text !== ""
        text: vpn.checkResult ? vpn.checkResult.warnings.join("\n") : ""
        color: root.dim
      }
    }

    PanelSeparator {
      visible: splitToggle.visible
      foreground: root.foreground
    }

    Column {
      visible: splitToggle.visible
      width: parent.width
      spacing: Style.space(10)

      PanelSectionHeader {
        text: catalog.t("routes.list")
        foreground: root.foreground
        fontFamily: root.fontFamily
      }

      PlainLabel {
        visible: routeRows.count === 0
        width: parent.width
        text: vpn.routes ? catalog.t("routes.empty") : "…"
        color: root.dim
        horizontalAlignment: Text.AlignHCenter
      }

      Column {
        width: parent.width
        spacing: Style.space(2)

        Repeater {
          id: routeRows
          model: vpn.routes ? vpn.routes.routes : []
          RouteRow {
            required property var modelData
            width: parent.width
            route: modelData
          }
        }
      }
    }
  }

  // Text of the CLI and other messages: wraps anywhere, as it may hold a
  // name or a path longer than the line.
  component MessageLabel: PlainLabel {
    width: parent.width
    font.pixelSize: Style.font.bodySmall
    wrapMode: Text.WrapAtWordBoundaryOrAnywhere
    maximumLineCount: 8
    elide: Text.ElideRight
  }

  // A destination of the list, with the addresses the tunnel uses for a name.
  component RouteRow: CursorSurface {
    id: routeRow
    property var route: null
    readonly property string key: root.routePrefix + route.value

    hasCursor: root.cursorActive && root.screenCursor === key
    foreground: root.foreground
    fill: root.hoverFill
    opacity: root.editable ? 1 : 0.5
    implicitHeight: Math.max(routeText.implicitHeight, removeButton.implicitHeight) + Style.space(6)

    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      onEntered: root.setScreenCursor(routeRow.key)
    }

    Column {
      id: routeText
      anchors.left: parent.left
      anchors.right: removeButton.left
      anchors.verticalCenter: parent.verticalCenter
      anchors.leftMargin: Style.space(6)
      anchors.rightMargin: Style.space(8)

      PlainLabel {
        width: parent.width
        text: routeRow.route.value
        wrapMode: Text.WrapAnywhere
      }

      PlainLabel {
        visible: text !== ""
        width: parent.width
        text: routeRow.route.addresses.join(", ")
        color: root.dim
        font.pixelSize: Style.font.caption
        elide: Text.ElideRight
      }
    }

    PanelActionButton {
      id: removeButton
      anchors.right: parent.right
      anchors.rightMargin: Style.space(6)
      anchors.verticalCenter: parent.verticalCenter
      enabled: root.editable
      iconText: "󰅖"
      tooltipText: catalog.t("routes.remove")
      foreground: root.dim
      hoverColor: root.urgent
      fontFamily: root.fontFamily
      onHovered: function(on) { if (on) root.setScreenCursor(routeRow.key) }
      onClicked: root.changeRoutes("remove", routeRow.route.value)
    }
  }

  // An address that copies itself on click, as the address in Omarchy's
  // network panel does; reads "Copied" while `copied` is set.
  component AddressChip: BorderSurface {
    id: chip
    property string address: ""
    property bool copied: false
    property string tooltip: ""
    signal activated()

    // Whole pixels: a fraction would push the right border off the edge.
    implicitWidth: Math.ceil(chipText.implicitWidth) + Style.space(10)
    implicitHeight: chipText.implicitHeight + Style.space(4)
    color: chipMouse.containsMouse ? root.hoverFill : "transparent"
    borderSpec: Border.controlSpec(chipMouse.containsMouse ? "hover" : "normal", root.foreground, Commons.Color.accent)
    radius: Style.cornerRadius

    Text {
      id: chipText
      textFormat: Text.PlainText
      anchors.centerIn: parent
      text: chip.copied ? catalog.t("panel.copied") : chip.address
      color: chip.copied ? root.accent : root.dim
      font.family: root.fontFamily
      font.pixelSize: Style.font.body
      font.bold: true
    }

    MouseArea {
      id: chipMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: chip.activated()
    }

    PanelToolTip {
      visible: chipMouse.containsMouse && !chip.copied && chip.tooltip !== ""
      text: chip.tooltip
      fontFamily: root.fontFamily
    }
  }
}
