import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons as Commons
import "Model.js" as Model

// Singleton owner of Jabra state, watcher process, actions, and IPC.
//
// Bar widgets are instantiated once per monitor. If each copy ran its own
// Process they would fight over hidraw/evdev and drift. All shelling out
// happens here; the chips only read properties and call these functions.
Item {
  id: root

  property var shell: null
  property var manifest: null
  property var pluginRegistry: null
  property var settings: ({})

  readonly property string pluginDir: Model.pluginDirFromUrl(Qt.resolvedUrl("."))
  readonly property string helper: root.pluginDir + "/bin/jabra-ctl"

  property var status: Model.emptyStatus()
  property bool busy: false
  property string lastError: ""
  property int watchRetryMs: 1500
  property int _pendingVolumeSteps: 0
  property var _queuedAction: null
  property var _panels: []
  property bool _alive: true

  Component.onDestruction: {
    _alive = false
    _panels = []
  }

  function registerPanel(panel) {
    if (!panel) return
    var next = _panels.filter(function(p) { return p && p !== panel })
    next.push(panel)
    _panels = next
  }

  function unregisterPanel(panel) {
    if (!panel) return
    _panels = _panels.filter(function(p) { return p && p !== panel })
  }

  function _primaryPanel() {
    for (var i = 0; i < _panels.length; i++) {
      if (_panels[i] && _panels[i].opened) return _panels[i]
    }
    for (var j = 0; j < _panels.length; j++) {
      if (_panels[j]) return _panels[j]
    }
    return null
  }

  function applyLine(raw) {
    if (!_alive) return
    var parsed = Model.parseStatus(raw)
    root.status = parsed
    root.watchRetryMs = 1500
    if (parsed.error && parsed.error !== "No Jabra USB device")
      root.lastError = parsed.error
    else if (parsed.ok) root.lastError = ""
  }

  function _drainPending() {
    if (!_alive || actionProc.running) return
    if (_pendingVolumeSteps !== 0) {
      var steps = _pendingVolumeSteps
      _pendingVolumeSteps = 0
      var curPct = Model.volumePercent(root.status)
      var targetPct = Math.max(0, Math.min(150, curPct + steps * 5))
      _startAction(["volume", String(targetPct)])
      return
    }
    if (_queuedAction) {
      var next = _queuedAction
      _queuedAction = null
      _startAction(next)
    }
  }

  function _startAction(args) {
    if (!_alive || actionProc.running) return
    root.busy = true
    actionProc.command = Model.helperCommand(root.pluginDir, args)
    actionProc.running = true
  }

  function run(args) {
    if (!_alive) return
    if (actionProc.running) {
      _queuedAction = args
      return
    }
    _startAction(args)
  }

  function setDefault() { run(["set-default"]) }
  function toggleMute() { run(["mute"]) }
  function toggleMic() { run(["mic-mute"]) }
  function volume(delta) {
    if (!_alive) return
    var step = (delta === "up" || delta === "+") ? 1 : ((delta === "down" || delta === "-") ? -1 : 0)
    if (actionProc.running && step !== 0) {
      _pendingVolumeSteps = Math.max(-20, Math.min(20, _pendingVolumeSteps + step))
      return
    }
    run(["volume", String(delta)])
  }
  function installUdev() {
    if (!_alive || udevProc.running) return
    udevProc.command = Model.installUdevCommand(root.pluginDir)
    udevProc.running = true
  }

  Process {
    id: watchProc
    running: true
    command: Model.helperCommand(root.pluginDir, ["watch"])
    stdout: SplitParser {
      onRead: function(line) { if (root && root._alive) root.applyLine(line) }
    }
    stderr: StdioCollector { waitForEnd: false }
    onExited: function() {
      if (!root || !root._alive) return
      watchRestart.interval = root.watchRetryMs
      root.watchRetryMs = Math.min(60000, root.watchRetryMs * 2)
      watchRestart.restart()
    }
  }

  Timer {
    id: watchRestart
    interval: 1500
    repeat: false
    onTriggered: {
      if (root && root._alive && !watchProc.running) watchProc.running = true
    }
  }

  Process {
    id: actionProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: if (root && root._alive) root.applyLine(text)
    }
    stderr: StdioCollector {
      id: actionErr
      waitForEnd: true
    }
    onRunningChanged: {
      if (!root || !root._alive) return
      if (!running) {
        root.busy = false
        Qt.callLater(root._drainPending)
      }
    }
    onExited: function(code) {
      if (!root || !root._alive) return
      root.busy = false
      if (code !== 0 && actionErr.text)
        root.lastError = String(actionErr.text).trim()
    }
  }

  Process {
    id: udevProc
    stdout: StdioCollector { waitForEnd: true }
    stderr: StdioCollector {
      id: udevErr
      waitForEnd: true
    }
    onExited: function(code) {
      if (!root || !root._alive) return
      if (code !== 0)
        root.lastError = String(udevErr.text || "Could not install the udev rule").trim()
      else
        root.lastError = ""
    }
  }

  Commons.ShellIpc {
    target: "contra.jabra"
    function open(): void {
      var p = root._primaryPanel()
      if (p) p.open()
    }
    function close(): void {
      for (var i = 0; i < root._panels.length; i++) {
        if (root._panels[i]) root._panels[i].close()
      }
    }
    function show(): void {
      var p = root._primaryPanel()
      if (p) p.open()
    }
    function hide(): void {
      for (var i = 0; i < root._panels.length; i++) {
        if (root._panels[i]) root._panels[i].close()
      }
    }
    function toggle(): void {
      var p = root._primaryPanel()
      if (p) p.toggle()
    }
  }

  Component.onCompleted: {
    if (!watchProc.running) watchProc.running = true
  }
}
