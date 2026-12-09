import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Ui

// roshan.vpn — OpenVPN manager bar widget for Omarchy.
//
// Bar: lock icon, bright while a VPN profile is active. Click opens the
// panel; right-click toggles the selected profile.
//
// Panel:
//   - hero with status + on/off switch
//   - PROFILES: managed profiles (custom name, .ovpn path shown), add/delete
//   - ADD PROFILE: pick a .ovpn from disk via a built-in file browser,
//     give it a name, optionally fill username / password / key password
//   - CREDENTIALS: collapsed by default; open with EDIT CREDENTIALS
Panel {
  id: root
  moduleName: "vpn-manager"
  ipcTarget: "vpn-manager"

  readonly property color foreground: bar ? bar.foreground : Color.foreground
  readonly property color urgent: bar ? bar.urgent : Color.urgent
  readonly property color dim: Qt.darker(foreground, 1.55)
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family
  readonly property color hoverFill: bar ? Style.hoverFillFor(bar.foreground, Color.accent) : "transparent"
  readonly property color selectedFill: bar ? Style.selectedFillFor(bar.foreground, Color.accent) : "transparent"
  readonly property color barIconColor: vpn.connected
      ? (bar ? bar.foreground : Color.accent)
      : Qt.darker(bar ? bar.barForeground : Color.foreground, 1.55)

  // Add-profile flow state
  property bool addMode: false
  property bool browseOpen: false
  property string chosenFile: ""
  property string pendingDelete: ""
  property bool showCreds: false

  Service {
    id: vpn
    settings: root.settings

    onImported: function(name) {
      root.addMode = false
      root.browseOpen = false
      root.chosenFile = ""
      newNameField.text = ""
      newUserField.text = ""
      newPassField.text = ""
      newKeyField.text = ""
      vpn.selectProfile(name)
    }
    onRemoved: function(name) {
      root.pendingDelete = ""
    }
  }

  // Extra control surface. The base Panel already owns "roshan.vpn" IPC
  // (open/close/show/hide/toggle); these VPN-specific methods live here.
  IpcHandler {
    target: root.ipcTarget + ".control"
    function refresh(): string { vpn.refresh(); return "ok" }
    function status(): string { return vpn.statusText }
    function connect(): string { vpn.connect(); return "ok" }
    function disconnect(): string { vpn.disconnect(); return "ok" }
    function toggleVpn(): string { vpn.toggle(); return "ok" }
    function selectProfile(name: string): string { vpn.selectProfile(name); return "ok" }
    function importProfile(ovpnPath: string, name: string, user: string, pass: string, keyPass: string): string {
      vpn.importProfile(ovpnPath, name, user, pass, keyPass)
      return "ok"
    }
    function deleteProfile(name: string): string { vpn.deleteProfile(name); return "ok" }
  }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  onOpenedChanged: if (opened) {
    vpn.refresh()
    Qt.callLater(function() { keyCatcher.forceActiveFocus() })
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    iconComponent: Component {
      Item {
        Text {
          anchors.centerIn: parent
          text: "󰌾"
          font.family: root.fontFamily
          font.pixelSize: Style.space(11)
          color: root.barIconColor
        }
      }
    }
    onPressed: function(buttonCode) {
      if (buttonCode === Qt.RightButton) vpn.toggle()
      else if (buttonCode === Qt.MiddleButton) vpn.refresh()
      else root.toggle()
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(400))
    contentHeight: panel.fittedContentHeight(column.implicitHeight, Style.space(600))

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onTextKey: function(t) { if (t === "t" || t === "T") vpn.toggle() }

      Flickable {
        id: panelFlick
        anchors.fill: parent
        contentWidth: width
        contentHeight: column.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.VerticalFlick
        interactive: contentHeight > height
        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

        Column {
          id: column
          width: panelFlick.width
          spacing: Style.space(12)

          // ── Header with status + power switch ──────────────────────────
          PanelHero {
            width: parent.width
            title: "VPN"
            meta: vpn.statusText
            foreground: root.foreground
            fontFamily: root.fontFamily
            iconOpacity: vpn.installed ? 1.0 : 0.4

            trailingControl: Component {
              ToggleSwitch {
                checked: vpn.connected
                busy: vpn.working
                visible: vpn.installed
                foreground: root.foreground
                onToggled: vpn.toggle()
              }
            }
          }

          Text {
            visible: vpn.lastError !== "" || vpn.savedMessage !== ""
            width: parent.width
            text: vpn.lastError !== "" ? vpn.lastError : vpn.savedMessage
            color: vpn.lastError !== "" ? root.urgent : root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
            wrapMode: Text.WordWrap
          }

          CursorSurface {
            visible: !vpn.installed
            width: parent.width
            implicitHeight: missingText.implicitHeight + Style.spacing.rowPaddingX
            foreground: root.foreground

            Text {
              id: missingText
              anchors.left: parent.left
              anchors.right: parent.right
              anchors.margins: Style.space(12)
              text: "nmcli / openvpn not found.\nInstall with: omarchy pkg add openvpn networkmanager-openvpn"
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.body
              wrapMode: Text.WordWrap
            }
          }

          // ══ ADD-PROFILE FLOW ═══════════════════════════════════════════
          Column {
            visible: root.addMode && vpn.installed
            width: parent.width
            spacing: Style.space(8)

            PanelSectionHeader {
              text: "ADD PROFILE"
              foreground: root.foreground
              fontFamily: root.fontFamily
            }

            TextField {
              id: newNameField
              width: parent.width
              foreground: root.foreground
              placeholderText: "Profile name"
            }

            CursorSurface {
              width: parent.width
              implicitHeight: chooseFileRow.implicitHeight + Style.spacing.rowPaddingX * 0.6
              foreground: root.foreground
              hasCursor: false
              bordered: true

              MouseArea {
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: root.browseOpen = !root.browseOpen
              }

              RowLayout {
                id: chooseFileRow
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                anchors.leftMargin: Style.space(10)
                anchors.rightMargin: Style.space(10)
                spacing: Style.space(8)

                Text {
                  text: root.browseOpen ? "Close browser" : "Browse…"
                  color: root.foreground
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                }

                Text {
                  Layout.fillWidth: true
                  text: root.chosenFile === "" ? "(no .ovpn chosen)" : root.chosenFile
                  color: root.chosenFile === "" ? root.dim : root.dim
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                  elide: Text.ElideMiddle
                  horizontalAlignment: Text.AlignRight
                }
              }
            }

            FileBrowser {
              visible: root.browseOpen
              width: parent.width

              onPicked: function(path) {
                root.chosenFile = path
                if (newNameField.text.trim() === "") {
                  var base = path.split("/").pop().replace(/\.ovpn$/i, "")
                  newNameField.text = vpn.sanitizeName(base)
                }
                root.browseOpen = false
              }
            }

            TextField {
              id: newUserField
              width: parent.width
              foreground: root.foreground
              placeholderText: "Username (optional)"
            }

            TextField {
              id: newPassField
              width: parent.width
              foreground: root.foreground
              password: true
              placeholderText: "Password (optional)"
            }

            TextField {
              id: newKeyField
              width: parent.width
              foreground: root.foreground
              password: true
              placeholderText: "Private key password (optional)"
            }

            RowLayout {
              width: parent.width
              spacing: Style.space(8)

              Button {
                Layout.fillWidth: true
                bordered: true
                enabled: !vpn.importing &&
                         newNameField.text.trim() !== "" && root.chosenFile !== ""
                text: vpn.importing ? "Importing…" : "Import"
                foreground: root.foreground
                fontFamily: root.fontFamily
                onClicked: vpn.importProfile(root.chosenFile, newNameField.text,
                                             newUserField.text, newPassField.text, newKeyField.text)
              }

              Button {
                bordered: true
                text: "Cancel"
                foreground: root.dim
                fontFamily: root.fontFamily
                onClicked: {
                  root.addMode = false
                  root.browseOpen = false
                  root.chosenFile = ""
                  newNameField.text = ""
                  newUserField.text = ""
                  newPassField.text = ""
                  newKeyField.text = ""
                }
              }
            }
          }

          // ══ MAIN VIEW ══════════════════════════════════════════════════
          Column {
            visible: !root.addMode && vpn.installed
            width: parent.width
            spacing: Style.space(10)

            PanelSectionHeader {
              text: "PROFILES"
              foreground: root.foreground
              fontFamily: root.fontFamily
            }

            Text {
              width: parent.width
              text: "Stored in " + vpn.vpnRoot
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              elide: Text.ElideMiddle
            }

            CursorSurface {
              width: parent.width
              implicitHeight: addRow.implicitHeight + Style.spacing.rowPaddingX * 0.8
              foreground: root.foreground
              hasCursor: false
              current: false

              MouseArea {
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: root.addMode = true
              }

              Row {
                id: addRow
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                anchors.leftMargin: Style.space(10)
                spacing: Style.space(8)

                Text {
                  text: "+"
                  color: root.foreground
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.heading
                  anchors.verticalCenter: parent.verticalCenter
                }

                Text {
                  text: "ADD PROFILE"
                  color: root.foreground
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.bodySmall
                  anchors.verticalCenter: parent.verticalCenter
                }
              }
            }

            Repeater {
              model: vpn.profiles
              ProfileRow {
                required property var modelData
                required property int index
                width: parent.width
                profileName: modelData.name
                profilePath: modelData.path
                isActive: modelData.active
              }
            }

            Text {
              visible: vpn.profiles.length === 0 && !vpn.syncing
              width: parent.width
              text: "No profiles yet — add one above."
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.body
              horizontalAlignment: Text.AlignHCenter
            }
          }

          // ── Credentials editor (collapsed until requested) ──────────────
          Column {
            visible: !root.addMode && vpn.selectedProfile !== ""
            width: parent.width
            spacing: Style.space(8)

            PanelSeparator {}

            CursorSurface {
              width: parent.width
              implicitHeight: credsToggleRow.implicitHeight + Style.spacing.rowPaddingX * 0.8
              foreground: root.foreground
              hasCursor: false

              MouseArea {
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: root.showCreds = !root.showCreds
              }

              RowLayout {
                id: credsToggleRow
                  anchors.left: parent.left
                  anchors.right: parent.right
                  anchors.verticalCenter: parent.verticalCenter
                  anchors.leftMargin: Style.space(10)
                  anchors.rightMargin: Style.space(10)
                  spacing: Style.space(8)

                  Text {
                    text: root.showCreds ? "▾" : "▸"
                    color: root.foreground
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                  }

                  Text {
                    Layout.fillWidth: true
                    text: (root.showCreds ? "HIDE" : "EDIT") + " CREDENTIALS · "
                          + vpn.selectedProfile.toUpperCase()
                    color: root.foreground
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                    elide: Text.ElideRight
                  }
              }
            }

            Column {
              visible: root.showCreds
              width: parent.width
              spacing: Style.space(8)

              TextField {
                id: userField
                width: parent.width
                foreground: root.foreground
                placeholderText: "Username"
                text: vpn.currentUsername
              }

              TextField {
                id: passField
                width: parent.width
                foreground: root.foreground
                password: true
                placeholderText: "Password (empty = keep stored)"
                Keys.onReturnPressed: saveButton.clicked()
              }

              TextField {
                id: keyField
                width: parent.width
                foreground: root.foreground
                password: true
                placeholderText: "Private key password (empty = keep stored)"
                Keys.onReturnPressed: saveButton.clicked()
              }

              Button {
                id: saveButton
                width: parent.width
                bordered: true
                enabled: !vpn.saving
                text: vpn.saving ? "Saving…" : "Save credentials"
                foreground: root.foreground
                fontFamily: root.fontFamily
                onClicked: {
                  vpn.saveCredentials(userField.text, passField.text, keyField.text)
                  passField.text = ""
                  keyField.text = ""
                }
              }

              Text {
                width: parent.width
                text: "Password / key password are stored in the profile folder (mode 600) and passed to nmcli on connect."
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                wrapMode: Text.WordWrap
              }
            }
          }
        }
      }
    }
  }

  // Built-in minimal file browser for picking an .ovpn file.
  // Lists the current directory with `ls`; directories carry a trailing '/'
  // and navigate on click, *.ovpn files emit picked(). State fully resets
  // on every navigation so repeated opens always work.
  component FileBrowser: Column {
    id: fb
    property string currentPath: Quickshell.env("HOME") || "/"
    property var entries: []
    property bool loading: false
    property string errorText: ""
    signal picked(string path)

    function join(base, entry) {
      if (entry === "..") {
        var trimmed = base.length > 1 && base.endsWith("/") ? base.slice(0, -1) : base
        var idx = trimmed.lastIndexOf("/")
        return idx <= 0 ? "/" : trimmed.slice(0, idx)
      }
      var b = base.endsWith("/") ? base.slice(0, -1) : base
      return b === "" ? "/" + entry : b + "/" + entry
    }

    function navigate(path) {
      errorText = ""
      loading = true
      entries = []
      _lines = []
      currentPath = path
      lister.command = ["bash", "-c",
        "cd " + Util.shellQuote(path) + " 2>/dev/null && ls -1Ap || echo __FAIL__"]
      lister.running = true
    }

    onVisibleChanged: if (visible) navigate(currentPath)
    Component.onCompleted: if (visible) navigate(currentPath)

    property var _lines: []

    Process {
      id: lister
      command: []
      stdout: SplitParser {
        onRead: function(line) {
          if (line === "__FAIL__") {
            fb.errorText = "Cannot open " + fb.currentPath
            return
          }
          if (line.trim() !== "") fb._lines.push(line)
        }
      }
      stderr: SplitParser { onRead: function(line) {} }
      onExited: function(exitCode) {
        fb.loading = false
        fb.entries = [".."].concat(fb._lines)
        fb._lines = []
      }
    }

    Rectangle {
      width: parent.width
      height: Style.space(2)
      color: root.dim
      opacity: 0.3
    }

    Text {
      width: parent.width
      text: fb.currentPath
      color: root.dim
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
      elide: Text.ElideMiddle
      leftPadding: Style.space(8)
      rightPadding: Style.space(8)
    }

    Text {
      visible: fb.loading
      width: parent.width
      text: "Loading…"
      color: root.dim
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
      leftPadding: Style.space(8)
    }

    Text {
      visible: fb.errorText !== ""
      width: parent.width
      text: fb.errorText
      color: root.urgent
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
      wrapMode: Text.WordWrap
      leftPadding: Style.space(8)
      rightPadding: Style.space(8)
    }

    Column {
      width: parent.width
      spacing: Style.space(2)

      Repeater {
        model: fb.entries

        delegate: CursorSurface {
          id: fbRow
          required property var modelData
          required property int index
          width: parent ? parent.width : 0
          readonly property bool isUp: modelData === ".."
          readonly property bool isDir: isUp || modelData.endsWith("/")
          readonly property bool selectable: !isDir && /\.ovpn$/i.test(modelData)

          foreground: root.foreground
          implicitHeight: rowText.implicitHeight + Style.space(8)
          radius: 0

          MouseArea {
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: fbRow.isDir || fbRow.selectable ? Qt.PointingHandCursor : Qt.ArrowCursor
            onClicked: {
              if (fbRow.isDir) {
                fb.navigate(fb.join(fb.currentPath, fbRow.modelData))
              } else if (fbRow.selectable) {
                fb.picked(fb.join(fb.currentPath, fbRow.modelData))
              }
            }
          }

          Text {
            id: rowText
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.margins: Style.space(8)
            text: (fbRow.isDir ? "[dir] " : (fbRow.selectable ? "[ovpn] " : "      ")) + fbRow.modelData
            color: fbRow.isDir ? root.foreground
                     : (fbRow.selectable ? Color.accent : root.dim)
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            elide: Text.ElideRight
          }
        }
      }
    }
  }

  component ProfileRow: CursorSurface {
    id: profileRow
    property string profileName: ""
    property string profilePath: ""
    property bool isActive: false
    readonly property bool confirmingDelete: root.pendingDelete === profileName

    hasCursor: false
    current: isActive
    foreground: root.foreground
    fill: root.hoverFill
    currentFill: root.selectedFill

    implicitHeight: rowGrid.implicitHeight + Style.spacing.rowPaddingX

    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: {
        vpn.selectProfile(profileRow.profileName)
        root.pendingDelete = ""
      }
    }

    ColumnLayout {
      id: rowGrid
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.leftMargin: Style.space(10)
      anchors.rightMargin: Style.space(8)
      spacing: Style.space(4)

      RowLayout {
        Layout.fillWidth: true
        spacing: Style.space(6)

        Text {
          text: profileRow.isActive ? "●" : "○"
          color: profileRow.isActive ? Color.accent : root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
          Layout.alignment: Qt.AlignVCenter
        }

        Text {
          Layout.fillWidth: true
          text: profileRow.profileName
          color: root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
          font.bold: profileRow.isActive || vpn.selectedProfile === profileRow.profileName
          elide: Text.ElideRight
          Layout.alignment: Qt.AlignVCenter
        }

        Button {
          enabled: !vpn.working
          text: profileRow.isActive ? "Disconnect" : "Connect"
          foreground: root.foreground
          fontFamily: root.fontFamily
          fontSize: Style.font.caption
          horizontalPadding: Style.space(8)
          verticalPadding: Style.space(3)
          tooltipText: profileRow.isActive ? "Disconnect" : "Connect"
          onClicked: {
            vpn.selectProfile(profileRow.profileName)
            vpn.toggleProfile(profileRow.profileName)
          }
        }

        Button {
          enabled: !vpn.working
          text: profileRow.confirmingDelete ? "Confirm?" : "Delete"
          foreground: profileRow.confirmingDelete ? root.urgent : root.dim
          fontFamily: root.fontFamily
          fontSize: Style.font.caption
          horizontalPadding: Style.space(8)
          verticalPadding: Style.space(3)
          onClicked: {
            if (profileRow.confirmingDelete) {
              vpn.deleteProfile(profileRow.profileName)
            } else {
              root.pendingDelete = profileRow.profileName
              deleteReset.restart()
            }
          }
        }

        Timer {
          id: deleteReset
          interval: 3000
          onTriggered: root.pendingDelete = ""
        }
      }

      Text {
        Layout.fillWidth: true
        Layout.leftMargin: Style.space(16)
        text: profileRow.profilePath !== "" ? profileRow.profilePath
                                            : "(managed by NetworkManager — no local .ovpn)"
        color: root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
        elide: Text.ElideMiddle
      }
    }
  }
}
