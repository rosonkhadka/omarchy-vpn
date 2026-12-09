import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons

// Backend for the roshan.vpn bar widget.
//
// Profiles live in ~/.local/share/omarchy/vpn/<ProfileName>/ (one directory per
// profile): profile.ovpn plus, when given, password / cert-pass (mode 600).
// Importing copies the user's .ovpn there, strips any external auth-user-pass
// credential-file reference, and imports it into NetworkManager (connection id
// = profile name). Secrets are passed to nmcli via passwd-file at connect time
// (NetworkManager will not let the plugin use secrets a normal user stored on
// the connection — they are treated as agent-owned and no agent exists here).
//
// nm-openvpn expects HYPHENATED secret names: cert-pass / cert-pass-flags.
Item {
  id: root

  property var settings: ({})

  // Where profile directories are stored. Each profile is
  // <vpnRoot>/<ProfileName>/profile.ovpn
  readonly property string vpnRoot: Quickshell.env("HOME") + "/.local/share/omarchy/vpn"

  property bool installed: false
  property var profiles: [] // [{ name, active, managed, path }]
  property bool nmConnected: false

  property int _desired: -1
  readonly property bool connected: _desired === -1 ? nmConnected : (_desired === 1)

  property string selectedProfile: ""
  property string currentUsername: ""
  property string actionLabel: ""
  property string savedMessage: ""
  property string statusText: "Checking…"
  property string lastError: ""

  signal imported(string name)
  signal removed(string name)

  readonly property bool busy: whichProcess.running || listProcess.running || fsScan.running
      || actionProcess.running || saveProcess.running || userQueryProcess.running
      || importProcess.running || deleteProcess.running
  readonly property bool syncing: listProcess.running || fsScan.running
  readonly property bool working: actionProcess.running || importProcess.running || deleteProcess.running || saveProcess.running
  readonly property bool importing: importProcess.running
  readonly property bool saving: saveProcess.running
  readonly property int refreshIntervalSec: intSetting("refreshIntervalSec", 10, 5, 3600)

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

  function elide(text) {
    var value = String(text || "").replace(/\s+/g, " ").trim()
    return value.length > 160 ? value.substring(0, 157) + "…" : value
  }

  // Timer restarts from process callbacks can fire after a plugin hot-reload
  // has torn the old object tree down — guard so they never crash.
  function safeTimerRestart(t) {
    try { t.restart() } catch (e) { /* torn down */ }
  }

  // Sanitize a display name into a filesystem/nmcli-safe profile name.
  function sanitizeName(displayName) {
    var s = String(displayName || "").trim()
    s = s.replace(/[\s\/\\:*?"<>|]+/g, "-").replace(/-+/g, "-").replace(/^-|-$/g, "")
    return s.substring(0, 64)
  }

  // Activate <name>, feeding any stored credentials through a passwd-file.
  //
  // NetworkManager will not hand the nm-openvpn plugin a VPN secret that a
  // normal user stored on the connection: such secrets are treated as
  // agent-owned, and with no secret agent present the activation dies with
  // "No valid secrets". Secrets we keep ourselves (profile dir, mode 600) are
  // therefore passed explicitly at connect time; if the profile has none we
  // fall back to reading any secrets stored on the NetworkManager connection.
  function connectScript(name) {
    var dir = Util.shellQuote(vpnRoot + "/" + name)
    var n = Util.shellQuote(name)
    return [
      "pwfile=$(mktemp)",
      "trap 'rm -f \"$pwfile\"' EXIT",
      "if [ -s " + dir + "/password ]; then printf 'vpn.secrets.password:%s\\n' \"$(cat " + dir + "/password)\" >> \"$pwfile\"; fi",
      "if [ -s " + dir + "/cert-pass ]; then printf 'vpn.secrets.cert-pass:%s\\n' \"$(cat " + dir + "/cert-pass)\" >> \"$pwfile\"; fi",
      "if [ ! -s \"$pwfile\" ]; then nmcli -s -g vpn.secrets connection show " + n + " 2>/dev/null | tr ',' '\\n' | sed -n 's/^ *\\(password\\|cert-pass\\) *= *\\(.*\\)$/vpn.secrets.\\1:\\2/p' > \"$pwfile\" || true; fi",
      "if [ -s \"$pwfile\" ]; then nmcli --wait 45 connection up " + n + " passwd-file \"$pwfile\"; else nmcli --wait 45 connection up " + n + "; fi"
    ].join("\n")
  }

  function profileByName(name) {
    for (var i = 0; i < profiles.length; i++)
      if (profiles[i].name === name) return profiles[i]
    return null
  }

  function activeProfileName() {
    for (var i = 0; i < profiles.length; i++)
      if (profiles[i].active) return profiles[i].name
    return ""
  }

  // nmcli terse output escapes ':' as '\:' inside fields.
  function splitTerse(line) {
    var out = [], cur = ""
    for (var i = 0; i < line.length; i++) {
      var ch = line[i]
      if (ch === "\\" && i + 1 < line.length) { cur += line[++i]; continue }
      if (ch === ":") { out.push(cur); cur = ""; continue }
      cur += ch
    }
    out.push(cur)
    return out
  }

  function refresh() {
    if (!installed) {
      if (!whichProcess.running && !listProcess.running && !fsScan.running) {
        whichProcess.command = ["bash", "-c",
          "command -v nmcli >/dev/null 2>&1 && command -v openvpn >/dev/null 2>&1"]
        whichProcess.running = true
      }
      return
    }
    if (listProcess.running || fsScan.running) return
    _listDone = false
    _fsDone = false
    listProcess.command = ["nmcli", "-t", "-f", "NAME,TYPE,DEVICE,STATE", "connection", "show"]
    listProcess.running = true
    fsScan.command = ["bash", "-c",
      "find " + Util.shellQuote(vpnRoot) + " -mindepth 2 -maxdepth 2 -name profile.ovpn 2>/dev/null | while IFS= read -r p; do dirname \"$p\"; done"]
    fsScan.running = true
  }

  property bool _listDone: false
  property bool _fsDone: false
  property var _nmMap: ({})       // name -> active(bool) for vpn-type connections
  property var _fsDirs: []        // absolute profile dirs containing profile.ovpn

  function _maybeCombine() {
    if (!_listDone || !_fsDone) return

    var managed = []
    for (var d = 0; d < _fsDirs.length; d++) {
      var dir = String(_fsDirs[d])
      var name = dir.split("/").filter(function(x){return x !== ""}).pop()
      managed.push({
        name: name,
        active: _nmMap[name] === true,
        managed: true,
        path: dir + "/profile.ovpn"
      })
    }
    var known = {}
    for (var m = 0; m < managed.length; m++) known[managed[m].name] = true

    // VPN connections in NetworkManager without a local profile dir
    // (imported elsewhere). Still togglable/deleteable, just no path shown.
    var extra = []
    for (var nmName in _nmMap) {
      if (!known[nmName])
        extra.push({ name: nmName, active: _nmMap[nmName], managed: false, path: "" })
    }

    profiles = managed.concat(extra).sort(function(a, b) {
      return a.name.localeCompare(b.name)
    })
    nmConnected = false
    for (var k = 0; k < profiles.length; k++)
      if (profiles[k].active) { nmConnected = true; break }
    if (_desired !== -1 && (_desired === 1) === nmConnected) _desired = -1

    var names = []
    for (var j = 0; j < profiles.length; j++) names.push(profiles[j].name)
    if (names.indexOf(selectedProfile) === -1)
      selectedProfile = names.length > 0 ? names[0] : ""

    updateStatus()
  }

  function updateStatus() {
    if (!installed) { statusText = "OpenVPN support not installed"; return }
    var activeName = activeProfileName()
    if (working) { statusText = actionLabel !== "" ? actionLabel : "Working…"; return }
    if (activeName !== "") statusText = "Connected · " + activeName
    else if (profiles.length === 0) statusText = "No VPN profiles"
    else statusText = "Disconnected"
  }

  function selectProfile(name) {
    if (selectedProfile === name) return
    selectedProfile = String(name || "")
    refreshUser()
  }

  function connect() {
    if (!connected) toggleProfile(selectedProfile)
  }

  function disconnect() {
    if (connected) toggleProfile(selectedProfile)
  }

  function toggle() {
    toggleProfile(selectedProfile)
  }

  function toggleProfile(name) {
    if (!installed || !name || actionProcess.running) return
    var p = profileByName(name)
    var wantConnect = !(p && p.active)
    _desired = wantConnect ? 1 : 0
    if (wantConnect)
      runAction(["bash", "-c", connectScript(name)], "Connecting to " + name + "…")
    else
      runAction(["nmcli", "--wait", "45", "connection", "down", name],
                "Disconnecting " + name + "…")
  }

  function runAction(cmd, label) {
    lastError = ""
    savedMessage = ""
    actionLabel = label || ""
    statusText = actionLabel
    actionProcess.command = cmd
    actionProcess.running = true
  }

  // Import a user-chosen .ovpn: stage into the vault root, import into
  // NetworkManager, apply flags/TLS fixes, then move into <name>/profile.ovpn.
  // The profile dir is only created after every step succeeds — failures
  // leave no partial state.
  function importProfile(sourcePath, displayName, username, password, keyPassword) {
    if (!installed || importProcess.running) return
    var safe = sanitizeName(displayName)
    if (safe === "") { lastError = "Please enter a profile name"; return }
    if (String(sourcePath || "") === "") { lastError = "Please choose a .ovpn file"; return }

    var src = Util.shellQuote(String(sourcePath))
    var rootQ = Util.shellQuote(vpnRoot)
    // NOTE: nmcli names the imported connection after the FILE's basename,
    // so the staging file must be exactly "<name>.ovpn" inside the vault root.
    var tmpOvpn = vpnRoot + "/" + safe + ".ovpn"
    var tmpQ = Util.shellQuote(tmpOvpn)
    var u = Util.shellQuote(String(username || ""))

    var steps = [
      "set -e",
      "mkdir -p " + rootQ,
      // Strip any external credential-file reference: NM stores its own secrets.
      "sed -E 's|^[[:space:]]*auth-user-pass[[:space:]].*|auth-user-pass|' " + src + " > " + tmpQ,
      "trap 'rm -f " + tmpQ + "' EXIT",
      // Replace semantics: `nmcli connection import` ALWAYS creates a new
      // connection, even when one with the same id already exists. Re-importing
      // a name would therefore pile up duplicate NM connections, after which
      // every name-based nmcli call is ambiguous ("There is another connection
      // with the name ..."). Drop any existing connection(s) with this exact
      // name first, deleting by UUID so the match stays unambiguous.
      "nmcli -t -f UUID,NAME connection show | while IFS=: read -r _uuid _name; do",
      "  if [ \"$_name\" = " + Util.shellQuote(safe) + " ]; then nmcli connection delete uuid \"$_uuid\" >/dev/null; fi",
      "done",
      "nmcli connection import type openvpn file " + tmpQ,
      "(nmcli connection modify " + Util.shellQuote(safe) + " -vpn.data password-flags) >/dev/null 2>&1 || true",
      "nmcli connection modify " + Util.shellQuote(safe) + " +vpn.data \"password-flags = 0\"",
      "(nmcli connection modify " + Util.shellQuote(safe) + " -vpn.data cert-pass-flags) >/dev/null 2>&1 || true",
      "nmcli connection modify " + Util.shellQuote(safe) + " +vpn.data \"cert-pass-flags = 0\"",
      "(nmcli connection modify " + Util.shellQuote(safe) + " -vpn.data challenge-response-flags) >/dev/null 2>&1 || true",
      "nmcli connection modify " + Util.shellQuote(safe) + " +vpn.data \"challenge-response-flags = 2\"",
      // Relax TLS for older servers (RouterOS etc.); harmless otherwise.
      "(nmcli connection modify " + Util.shellQuote(safe) + " -vpn.data tls-version-min) >/dev/null 2>&1 || true",
      "nmcli connection modify " + Util.shellQuote(safe) + " +vpn.data \"tls-version-min = 1.0\"",
      "(nmcli connection modify " + Util.shellQuote(safe) + " -vpn.data tls-cipher) >/dev/null 2>&1 || true",
      "nmcli connection modify " + Util.shellQuote(safe) + " +vpn.data \"tls-cipher = DEFAULT:@SECLEVEL=0\"",
      // OpenVPN >= 2.6 ignores `--cipher` during negotiation (GCM-only
      // defaults); old servers speaking a legacy cipher RST the handshake
      // unless it is offered via data-ciphers.
      "OLD_CIPHER=$(grep -Ei '^[[:space:]]*cipher[[:space:]]+[^[:space:]]+' " + tmpQ + " | awk '{print $NF}' | tail -1 || true)",
      "case \"$OLD_CIPHER\" in ''|AES-256-GCM|AES-128-GCM|CHACHA20-POLY1305) ;; *) nmcli connection modify " + Util.shellQuote(safe) + " +vpn.data \"data-ciphers = $OLD_CIPHER\" ;; esac",
      "nmcli connection modify " + Util.shellQuote(safe) + " vpn.user-name " + u,
      "mkdir -p " + rootQ + "/" + Util.shellQuote(safe),
      "mv " + tmpQ + " " + rootQ + "/" + Util.shellQuote(safe) + "/profile.ovpn",
      "trap - EXIT"
    ]

    // Persist secrets in the profile dir (mode 600) for headless re-connect;
    // see connectScript() for why NetworkManager's own storage is not enough.
    var dirQ = rootQ + "/" + Util.shellQuote(safe)
    steps.push("umask 077")
    if (String(password || "") !== "")
      steps.push("printf '%s' " + Util.shellQuote(String(password)) + " > " + dirQ + "/password")
    if (String(keyPassword || "") !== "")
      steps.push("printf '%s' " + Util.shellQuote(String(keyPassword)) + " > " + dirQ + "/cert-pass")
    steps.push("echo IMPORT_OK")

    _pendingImportName = safe
    importProcess.command = ["bash", "-c", steps.join("\n")]
    importProcess.running = true
    lastError = ""
    savedMessage = ""
    actionLabel = "Importing " + safe + "…"
    statusText = actionLabel
  }

  property string _pendingImportName: ""
  property string _pendingDeleteName: ""

  function deleteProfile(name) {
    if (!installed || !name || deleteProcess.running) return
    _pendingDeleteName = String(name)
    var script = [
      "set -e",
      // Delete by UUID matching the exact name, so legacy duplicate
      // connections sharing the name are all removed and the delete never
      // fails on an ambiguous name match.
      "nmcli -t -f UUID,NAME connection show | while IFS=: read -r _uuid _name; do",
      "  if [ \"$_name\" = " + Util.shellQuote(name) + " ]; then nmcli connection delete uuid \"$_uuid\" >/dev/null; fi",
      "done",
      "rm -rf " + Util.shellQuote(vpnRoot + "/" + name),
      "echo DELETE_OK"
    ].join("\n")
    deleteProcess.command = ["bash", "-c", script]
    deleteProcess.running = true
    lastError = ""
    savedMessage = ""
  }

  // Store the username on the NM connection and the password (+ optional
  // encrypted-key password) in the profile dir (mode 600), where connectScript
  // picks them up. An empty field leaves the stored secret unchanged.
  function saveCredentials(username, password, keyPassword) {
    if (!installed || selectedProfile === "" || saveProcess.running) return
    var p = Util.shellQuote(selectedProfile)
    var u = Util.shellQuote(String(username || ""))
    var steps = [
      "nmcli connection modify " + p + " vpn.user-name " + u,
      "(nmcli connection modify " + p + " -vpn.data password-flags) >/dev/null 2>&1 || true",
      "nmcli connection modify " + p + " +vpn.data \"password-flags = 0\"",
      "(nmcli connection modify " + p + " -vpn.data certpass-flags) >/dev/null 2>&1 || true",
      "(nmcli connection modify " + p + " -vpn.data cert-pass-flags) >/dev/null 2>&1 || true",
      "nmcli connection modify " + p + " +vpn.data \"cert-pass-flags = 0\""
    ]
    // Secrets live in the profile dir (mode 600) and are supplied to nmcli via
    // passwd-file at connect time. An empty field keeps the stored value.
    var dirQ = Util.shellQuote(vpnRoot + "/" + selectedProfile)
    steps.push("mkdir -p " + dirQ)
    steps.push("umask 077")
    if (String(password || "") !== "")
      steps.push("printf '%s' " + Util.shellQuote(String(password)) + " > " + dirQ + "/password")
    if (String(keyPassword || "") !== "")
      steps.push("printf '%s' " + Util.shellQuote(String(keyPassword)) + " > " + dirQ + "/cert-pass")
    steps.push("echo SAVE_OK")

    saveProcess.command = ["bash", "-c", steps.join("\n")]
    saveProcess.running = true
    savedMessage = ""
    lastError = ""
  }

  function refreshUser() {
    if (selectedProfile === "") { currentUsername = ""; return }
    userQueryProcess.command = ["nmcli", "-g", "vpn.user-name", "connection", "show", selectedProfile]
    userQueryProcess.running = true
  }

  Timer {
    id: refreshTimer
    interval: root.refreshIntervalSec * 1000
    repeat: true
    running: true
    triggeredOnStart: true
    onTriggered: root.refresh()
  }

  Timer {
    id: delayedRefresh
    interval: 800
    onTriggered: root.refresh()
  }

  Timer {
    id: savedMessageTimer
    interval: 3500
    onTriggered: root.savedMessage = ""
  }

  Process {
    id: whichProcess
    running: false
    command: []
    onExited: function(exitCode) {
      root.installed = exitCode === 0
      if (root.installed) root.refresh()
      else root.updateStatus()
    }
  }

  Process {
    id: listProcess
    running: false
    command: []
    stdout: StdioCollector { id: listStdout; waitForEnd: true }
    stderr: StdioCollector { id: listStderr; waitForEnd: true }
    onExited: function(exitCode) {
      root._listDone = true
      if (exitCode !== 0) {
        root.lastError = root.elide(listStderr.text || "Could not list NetworkManager connections")
        root._nmMap = {}
      } else {
        var map = {}
        var lines = String(listStdout.text || "").split("\n")
        for (var i = 0; i < lines.length; i++) {
          if (lines[i].trim() === "") continue
          var parts = root.splitTerse(lines[i])
          if (parts.length < 2) continue
          var type = String(parts[1])
          if (type.indexOf("openvpn") === -1 && type !== "vpn") continue
          map[parts[0]] = parts.length >= 4 && parts[3] === "activated"
        }
        root._nmMap = map
      }
      root._maybeCombine()
    }
  }

  Process {
    id: fsScan
    running: false
    command: []
    stdout: StdioCollector { id: fsStdout; waitForEnd: true }
    onExited: function(exitCode) {
      root._fsDone = true
      var dirs = []
      if (exitCode === 0) {
        var lines = String(fsStdout.text || "").split("\n")
        for (var i = 0; i < lines.length; i++)
          if (lines[i].trim() !== "") dirs.push(lines[i].trim())
      }
      root._fsDirs = dirs
      root._maybeCombine()
    }
  }

  Process {
    id: actionProcess
    running: false
    command: []
    stdout: StdioCollector { id: actionStdout; waitForEnd: true }
    stderr: StdioCollector { id: actionStderr; waitForEnd: true }
    onExited: function(exitCode) {
      root.actionLabel = ""
      if (exitCode !== 0) {
        root._desired = -1
        root.lastError = root.elide(actionStderr.text || actionStdout.text || "VPN command failed")
      } else {
        root.lastError = ""
      }
      root.safeTimerRestart(delayedRefresh)
    }
  }

  Process {
    id: importProcess
    running: false
    command: []
    stdout: StdioCollector { id: importStdout; waitForEnd: true }
    stderr: StdioCollector { id: importStderr; waitForEnd: true }
    onExited: function(exitCode) {
      root.actionLabel = ""
      if (exitCode === 0 && String(importStdout.text || "").indexOf("IMPORT_OK") !== -1) {
        root.lastError = ""
        root.savedMessage = "Imported profile '" + root._pendingImportName + "'"
        root.imported(root._pendingImportName)
      } else {
        root.lastError = root.elide(importStderr.text || importStdout.text || "Import failed")
      }
      root.safeTimerRestart(delayedRefresh)
    }
  }

  Process {
    id: deleteProcess
    running: false
    command: []
    stdout: StdioCollector { id: deleteStdout; waitForEnd: true }
    stderr: StdioCollector { id: deleteStderr; waitForEnd: true }
    onExited: function(exitCode) {
      root.actionLabel = ""
      var gone = root._pendingDeleteName
      root._pendingDeleteName = ""
      if (exitCode === 0 && String(deleteStdout.text || "").indexOf("DELETE_OK") !== -1) {
        root.lastError = ""
        root.savedMessage = "Deleted profile '" + gone + "'"
        if (root.selectedProfile === gone) root.selectedProfile = ""
        root.removed(gone)
      } else {
        root.lastError = root.elide(deleteStderr.text || deleteStdout.text || "Delete failed")
      }
      root.safeTimerRestart(delayedRefresh)
    }
  }

  Process {
    id: saveProcess
    running: false
    command: []
    stdout: StdioCollector { id: saveStdout; waitForEnd: true }
    stderr: StdioCollector { id: saveStderr; waitForEnd: true }
    onExited: function(exitCode) {
      if (exitCode !== 0) {
        root.lastError = root.elide(saveStderr.text || saveStdout.text || "Could not save credentials")
      } else {
        root.lastError = ""
        root.savedMessage = "Credentials saved for " + root.selectedProfile
        root.refreshUser()
      }
      root.safeTimerRestart(savedMessageTimer)
    }
  }

  Process {
    id: userQueryProcess
    running: false
    command: []
    stdout: StdioCollector { id: userStdout; waitForEnd: true }
    onExited: function(exitCode) {
      var v = exitCode === 0 ? String(userStdout.text || "").trim() : ""
      root.currentUsername = (v === "--") ? "" : v
    }
  }

  onSelectedProfileChanged: refreshUser()

  Component.onCompleted: refresh()
}
