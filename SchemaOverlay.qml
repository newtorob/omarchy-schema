import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Hyprland
import QtQuick
import QtQuick.Effects
import qs.Commons as Commons
import "SandboxData.js" as Sandbox

// SchemaOverlay — Live interactive SQLite ER-diagram graph, visual EXPLAIN
// QUERY PLAN debugger, missing foreign-key index detector, and B-Tree storage
// map built natively inside omarchy-shell.
//
// Strictly read-only SQLite URI (mode=ro + query_only + trusted_schema=OFF +
// explicit SQLite set_authorizer allowlist), zero network egress, zero daemons,
// zero temp files, with built-in Rails 8 / Solid Queue Sandbox datasets.
Item {
  id: root

  property var shell: null
  property var manifest: null

  property bool opened: false
  property string viewMode: "graph"        // "graph" | "query" | "storage"
  property string inspectorTab: "cols"     // "cols" | "rows" | "ddl"

  // Discovered live SQLite DBs & Sandbox state
  property var discoveredDbs: []
  property bool liveMode: false
  property bool _autoLoadedLive: false
  property string sandboxKey: "rails"
  property var activeDb: null
  property string selectedTableId: ""
  property bool highlightMissingFk: false
  property bool animateJoin: true
  property bool simulateFix: false

  // Live sample rows cache for selected table
  property var sampleCols: []
  property var sampleRows: []
  property bool loadingRows: false

  // Query X-Ray (EXPLAIN QUERY PLAN) state
  property string activeQueryKey: ""
  property string querySqlText: ""
  property var explainSteps: []
  property var explainFixedSteps: []
  property var explainTouchedTables: []
  property var explainScannedTables: []
  property var explainSuggestions: []
  property string explainError: ""
  property bool runningExplain: false

  // Toast status
  property string statusToast: ""
  property bool toastVisible: false

  property var _activeScreen: Quickshell.screens.length > 0 ? Quickshell.screens[0] : null
  readonly property string stateDir: Quickshell.env("HOME") + "/.local/state/omarchy-schema"
  readonly property string statePath: stateDir + "/state.json"
  readonly property string helperScriptPath: {
    var u = String(Qt.resolvedUrl("schema_helper.py"))
    return u.indexOf("file://") === 0 ? u.substring(7) : u
  }
  readonly property int maxHelperBytes: 524288

  // ---- Reactive user settings from shell.barConfig ----
  readonly property var widgetSettings: {
    var cfg = root.shell && root.shell.barConfig ? root.shell.barConfig : null
    var layout = cfg && cfg.layout ? cfg.layout : null
    var sections = ["left", "center", "right"]
    var targetId = root.manifest && root.manifest.id ? String(root.manifest.id) : "newtorob.schema"
    if (layout) {
      for (var s = 0; s < sections.length; s++) {
        var arr = layout[sections[s]]
        if (!Array.isArray(arr)) continue
        for (var i = 0; i < arr.length; i++) {
          if (arr[i] && String(arr[i].id || "") === targetId) return arr[i]
        }
      }
    }
    return ({})
  }

  readonly property string defaultView: {
    var v = String(widgetSettings.defaultView || "graph")
    return (v === "query" || v === "storage") ? v : "graph"
  }
  readonly property string pinnedDbPath: String(widgetSettings.dbPath || "").trim()
  readonly property string extraSearchRoot: String(widgetSettings.searchRoot || "").trim()

  // ---- All-4-edge bar clearance ----
  readonly property string barPosition: (root.shell && root.shell.bar && root.shell.bar.position)
    ? String(root.shell.bar.position) : "top"
  readonly property real barSize: (root.shell && root.shell.bar && !root.shell.bar.barHidden && root.shell.bar.barSize > 0)
    ? Number(root.shell.bar.barSize) : 0
  readonly property real barTop: barPosition === "top" ? barSize : 0
  readonly property real barBottom: barPosition === "bottom" ? barSize : 0
  readonly property real barLeft: barPosition === "left" ? barSize : 0
  readonly property real barRight: barPosition === "right" ? barSize : 0

  // ---- Adaptive Dark/Light Omarchy Theme Tokens ----
  readonly property color bgColor: Commons.Color.menu.background
  readonly property color fgColor: Commons.Color.menu.text
  readonly property color borderColor: Commons.Color.menu.border
  readonly property color scrimColor: Commons.Color.menu.scrim
  readonly property color accentColor: Commons.Color.accent
  readonly property color urgentColor: Commons.Color.urgent
  readonly property bool isLightTheme: (bgColor.r * 0.299 + bgColor.g * 0.587 + bgColor.b * 0.114) > 0.5
  readonly property color okColor: isLightTheme ? "#15803d" : "#9ece6a"
  readonly property color warnColor: isLightTheme ? "#b45309" : "#e0af68"
  readonly property color errColor: isLightTheme ? "#be123c" : "#f7768e"
  readonly property color fkColor: isLightTheme ? "#7c3aed" : "#bb9af7"
  readonly property string uiFont: Commons.Style.font.menuFamily

  // ---- Derived Active Table & Totals ----
  readonly property var activeTables: (root.activeDb && Array.isArray(root.activeDb.tables)) ? root.activeDb.tables : []

  readonly property var selectedTable: {
    var list = root.activeTables
    for (var i = 0; i < list.length; i++) {
      if (list[i].id === root.selectedTableId) return list[i]
    }
    return list.length > 0 ? list[0] : null
  }

  readonly property int totalRowsCount: {
    var list = root.activeTables
    var sum = 0
    for (var i = 0; i < list.length; i++) sum += Number(list[i].rows || 0)
    return sum
  }

  readonly property int effectiveMissingFks: {
    if (root.simulateFix) return 0
    return root.activeDb ? Number(root.activeDb.missingFkCount || 0) : 0
  }

  readonly property var storageSortedTables: {
    var list = root.activeTables.slice()
    list.sort(function (a, b) {
      return (Number(b.dataMb || 0) + Number(b.idxMb || 0)) - (Number(a.dataMb || 0) + Number(a.idxMb || 0))
    })
    return list.slice(0, 12)
  }

  FileView {
    id: stateWriter
    path: root.statePath
    atomicWrites: true
    printErrors: false
  }

  // -------------------------------------------------------------------------
  // Lifecycle — Omarchy shell overlay contract
  // -------------------------------------------------------------------------

  Component.onCompleted: {
    root.loadSandbox("rails")
    root.triggerDiscover()
  }

  Component.onDestruction: {
    root.stopAllProcesses()
  }

  function open(payloadJson) {
    var action = "open"
    var requestedView = ""
    var requestedDb = ""
    var requestedTable = ""
    var requestedTab = ""
    if (payloadJson && String(payloadJson).trim() !== "") {
      try {
        var obj = JSON.parse(String(payloadJson))
        if (obj && typeof obj === "object") {
          if (obj.action) action = String(obj.action)
          if (obj.view) requestedView = String(obj.view)
          if (obj.db) requestedDb = String(obj.db)
          if (obj.table) requestedTable = String(obj.table)
          if (obj.tab) requestedTab = String(obj.tab)
        }
      } catch (e) {}
    }

    if (action === "highlightMissing") {
      root.highlightMissingFk = !root.highlightMissingFk
      return
    }
    if (action === "traceJoin") {
      root.animateJoin = !root.animateJoin
      return
    }
    if (action === "simulateFix") {
      root.simulateFix = !root.simulateFix
      return
    }
    if (action === "sandbox" && requestedDb !== "") {
      root.loadSandbox(requestedDb)
      return
    }
    if (action === "select" && requestedTable !== "") {
      root.selectTable(requestedTable)
      if (requestedTab === "cols" || requestedTab === "rows" || requestedTab === "ddl") {
        root.inspectorTab = requestedTab
      }
      return
    }

    if (requestedView === "graph" || requestedView === "query" || requestedView === "storage") {
      root.viewMode = requestedView
    } else if (!root.opened) {
      root.viewMode = root.defaultView
    }
    if (requestedTab === "cols" || requestedTab === "rows" || requestedTab === "ddl") {
      root.inspectorTab = requestedTab
    }

    root.resolveFocusedScreen()
    root.opened = true
    root.triggerDiscover()
    if (!root.activeDb) root.loadSandbox("rails")
    if (requestedTable !== "") root.selectTable(requestedTable)
  }

  function close() {
    root.opened = false
    root.stopAllProcesses()
    root.syncStateFile()
  }

  function resolveFocusedScreen() {
    var mon = Hyprland.focusedMonitor
    var screens = Quickshell.screens
    if (mon) {
      for (var i = 0; i < screens.length; i++) {
        if (screens[i] && screens[i].name === mon.name) {
          root._activeScreen = screens[i]
          return
        }
      }
    }
    if (screens.length > 0) root._activeScreen = screens[0]
  }

  function showToast(msg) {
    root.statusToast = String(msg || "")
    root.toastVisible = true
    toastTimer.restart()
  }

  Timer {
    id: toastTimer
    interval: 2800
    onTriggered: root.toastVisible = false
  }

  function syncStateFile() {
    stateWriter.setText(JSON.stringify({
      liveDb: root.liveMode,
      dbName: root.activeDb ? String(root.activeDb.name || "").slice(0, 48) : "",
      tableCount: Math.max(0, Math.min(512, root.activeTables.length)),
      missingFkCount: Math.max(0, Math.min(512, root.effectiveMissingFks)),
      journalMode: root.activeDb ? String(root.activeDb.journal || "").slice(0, 16) : ""
    }))
  }

  function forceKillProcess(proc) {
    if (!proc || !proc.running) return
    if (typeof proc.signal === "function") {
      try { proc.signal(9) } catch (e) {}
    }
    proc.running = false
  }

  function stopAllProcesses() {
    discoverWatchdog.stop(); discoverForceKill.stop(); discoverRestartTimer.stop()
    inspectWatchdog.stop(); inspectForceKill.stop(); inspectRestartTimer.stop()
    rowsWatchdog.stop(); rowsForceKill.stop(); rowsRestartTimer.stop()
    explainWatchdog.stop(); explainForceKill.stop(); explainRestartTimer.stop()
    copyWatchdog.stop(); copyForceKill.stop()

    discoverProc.queuedStdin = ""; discoverProc.aborted = true
    if (discoverProc.running) { discoverProc.running = false; discoverForceKill.restart() }
    inspectProc.queuedStdin = ""; inspectProc.aborted = true
    if (inspectProc.running) { inspectProc.running = false; inspectForceKill.restart() }
    rowsProc.queuedStdin = ""; rowsProc.aborted = true
    if (rowsProc.running) { rowsProc.running = false; rowsForceKill.restart() }
    explainProc.queuedStdin = ""; explainProc.aborted = true
    if (explainProc.running) { explainProc.running = false; explainForceKill.restart() }
    copyProc.queuedStdin = ""
    root.loadingRows = false
    root.runningExplain = false
  }

  // -------------------------------------------------------------------------
  // Sandbox & Live Database Selection
  // -------------------------------------------------------------------------

  function loadSandbox(key) {
    var db = Sandbox.getSandboxDb(key)
    root.liveMode = false
    root.sandboxKey = db.key
    root.activeDb = db
    root.simulateFix = false
    root.explainError = ""

    // Prefer selecting a table with an unindexed FK so the hero highlight shines immediately
    var defaultTbl = db.tables.length > 0 ? db.tables[0].id : ""
    for (var i = 0; i < db.tables.length; i++) {
      var cols = db.tables[i].cols || []
      for (var c = 0; c < cols.length; c++) {
        if (cols[c].fk && !cols[c].indexed) { defaultTbl = db.tables[i].id; break }
      }
      if (defaultTbl === db.tables[i].id && i > 0) break
    }
    root.selectTable(defaultTbl)
    if (db.queries && db.queries.length > 0) {
      root.loadSandboxQuery(db.queries[0])
    }
    if (erGraph) erGraph.resetLayout()
    root.syncStateFile()
  }

  function loadSandboxQuery(q) {
    if (!q) return
    root.activeQueryKey = String(q.key || "")
    root.querySqlText = String(q.sql || "")
    if (sqlEditor) sqlEditor.text = root.querySqlText
    root.explainSteps = Array.isArray(q.steps) ? q.steps : []
    root.explainFixedSteps = Array.isArray(q.fixedSteps) ? q.fixedSteps : []
    root.explainTouchedTables = Array.isArray(q.touchedTables) ? q.touchedTables : []
    root.explainScannedTables = Array.isArray(q.scannedTables) ? q.scannedTables : []
    root.explainSuggestions = Array.isArray(q.suggestions) ? q.suggestions : []
    root.explainError = ""
    root.simulateFix = false
  }

  function selectTable(tableId) {
    root.selectedTableId = String(tableId || "")
    var t = root.selectedTable
    if (!t) return
    if (!root.liveMode) {
      root.sampleCols = Array.isArray(t.sampleCols) ? t.sampleCols : []
      root.sampleRows = Array.isArray(t.sampleRows) ? t.sampleRows : []
      root.loadingRows = false
    } else if (root.activeDb && root.activeDb.path) {
      root.fetchLiveRows(root.activeDb.path, t.id)
    }
  }

  function setView(v) {
    if (root.viewMode === v) return
    root.viewMode = v
    if (v === "graph" && erGraph) erGraph.repaint()
  }

  // -------------------------------------------------------------------------
  // Helper Process 1: Discover local .sqlite3 / .db files (read-only)
  // -------------------------------------------------------------------------

  Timer {
    id: discoverWatchdog
    interval: 4500
    onTriggered: {
      if (discoverProc.running) {
        discoverProc.aborted = true
        discoverProc.running = false
        discoverForceKill.restart()
      }
    }
  }
  Timer { id: discoverForceKill; interval: 500; onTriggered: root.forceKillProcess(discoverProc) }
  Timer {
    id: discoverRestartTimer
    interval: 20
    onTriggered: {
      if (!discoverProc.running && discoverProc.queuedStdin !== "" && root.opened) {
        var next = discoverProc.queuedStdin
        discoverProc.queuedStdin = ""
        root._launchDiscover(next)
      }
    }
  }

  function _launchDiscover(payloadStr) {
    discoverRestartTimer.stop()
    discoverForceKill.stop()
    discoverProc.aborted = false
    discoverProc.pendingStdin = payloadStr
    discoverProc.command = ["python3", root.helperScriptPath, "discover"]
    discoverProc.stdinEnabled = true
    discoverWatchdog.restart()
    discoverProc.running = true
  }

  function triggerDiscover() {
    var payloadStr = JSON.stringify({
      dbPath: root.pinnedDbPath,
      searchRoot: root.extraSearchRoot
    })
    if (discoverProc.running) {
      discoverProc.queuedStdin = payloadStr
      return
    }
    root._launchDiscover(payloadStr)
  }

  Process {
    id: discoverProc
    property string pendingStdin: ""
    property string queuedStdin: ""
    property bool aborted: false
    stdinEnabled: true

    onStarted: {
      if (pendingStdin !== "") { write(pendingStdin); pendingStdin = "" }
      stdinEnabled = false
    }

    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        if (discoverProc.aborted) return
        var raw = String(text || "").trim()
        if (raw.length === 0 || raw.length >= root.maxHelperBytes) return
        try {
          var res = JSON.parse(raw)
          if (!res || res.ok !== true) return
          var dbs = Array.isArray(res.databases) ? res.databases : []
          root.discoveredDbs = dbs
          if (res.pinnedError && String(res.pinnedError) !== "") {
            root.showToast(String(res.pinnedError))
          }
          // Auto-open pinned or discovered live DB once on initial discovery
          if (dbs.length > 0 && !root.liveMode && !root._autoLoadedLive) {
            root._autoLoadedLive = true
            root.inspectLiveDb(dbs[0].path)
          }
        } catch (e) {}
      }
    }

    onExited: {
      discoverWatchdog.stop()
      discoverForceKill.stop()
      if (discoverProc.queuedStdin !== "" && root.opened) {
        discoverRestartTimer.restart()
      }
    }
  }

  // -------------------------------------------------------------------------
  // Helper Process 2: Inspect a live SQLite DB read-only
  // -------------------------------------------------------------------------

  Timer {
    id: inspectWatchdog
    interval: 5500
    onTriggered: {
      if (inspectProc.running) {
        inspectProc.aborted = true
        inspectProc.running = false
        inspectForceKill.restart()
        root.showToast("SQLite inspect timed out")
      }
    }
  }
  Timer { id: inspectForceKill; interval: 500; onTriggered: root.forceKillProcess(inspectProc) }
  Timer {
    id: inspectRestartTimer
    interval: 20
    onTriggered: {
      if (!inspectProc.running && inspectProc.queuedStdin !== "" && root.opened) {
        var next = inspectProc.queuedStdin
        inspectProc.queuedStdin = ""
        root._launchInspect(next)
      }
    }
  }

  function _launchInspect(payloadStr) {
    inspectRestartTimer.stop()
    inspectForceKill.stop()
    inspectProc.aborted = false
    inspectProc.pendingStdin = payloadStr
    inspectProc.command = ["python3", root.helperScriptPath, "inspect"]
    inspectProc.stdinEnabled = true
    inspectWatchdog.restart()
    inspectProc.running = true
  }

  function inspectLiveDb(dbPath) {
    var payloadStr = JSON.stringify({ path: String(dbPath || "") })
    if (inspectProc.running) {
      inspectProc.queuedStdin = payloadStr
      inspectProc.aborted = true
      inspectProc.running = false
      inspectForceKill.restart()
      return
    }
    root._launchInspect(payloadStr)
  }

  Process {
    id: inspectProc
    property string pendingStdin: ""
    property string queuedStdin: ""
    property bool aborted: false
    stdinEnabled: true

    onStarted: {
      if (pendingStdin !== "") { write(pendingStdin); pendingStdin = "" }
      stdinEnabled = false
    }

    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        if (inspectProc.aborted) return
        var raw = String(text || "").trim()
        if (raw.length === 0 || raw.length >= root.maxHelperBytes) return
        try {
          var res = JSON.parse(raw)
          if (!res || res.ok !== true || !res.db) {
            if (res && res.error) root.showToast("Inspect error: " + String(res.error).slice(0, 80))
            return
          }
          root.liveMode = true
          root.activeDb = res.db
          root.simulateFix = false
          root.explainFixedSteps = []
          root.explainError = ""
          var tbls = Array.isArray(res.db.tables) ? res.db.tables : []
          var firstTbl = tbls.length > 0 ? tbls[0].id : ""
          for (var i = 0; i < tbls.length; i++) {
            var cols = tbls[i].cols || []
            for (var c = 0; c < cols.length; c++) {
              if (cols[c].fk && !cols[c].indexed) { firstTbl = tbls[i].id; break }
            }
          }
          root.selectTable(firstTbl)
          if (erGraph) erGraph.resetLayout()
          if (Array.isArray(res.db.queries) && res.db.queries.length > 0) {
            root.activeQueryKey = res.db.queries[0].key
            root.querySqlText = res.db.queries[0].sql
            if (sqlEditor) sqlEditor.text = root.querySqlText
            root.runExplainQuery(root.querySqlText)
          }
          root.showToast("Loaded " + res.db.name + " (" + tbls.length + " tables · read-only)")
          root.syncStateFile()
        } catch (e) {}
      }
    }

    onExited: {
      inspectWatchdog.stop()
      inspectForceKill.stop()
      if (inspectProc.queuedStdin !== "" && root.opened) {
        inspectRestartTimer.restart()
      }
    }
  }

  // -------------------------------------------------------------------------
  // Helper Process 3: Fetch bounded sample rows (<= 20 rows, read-only)
  // -------------------------------------------------------------------------

  Timer {
    id: rowsWatchdog
    interval: 3500
    onTriggered: {
      if (rowsProc.running) {
        rowsProc.aborted = true
        rowsProc.running = false
        rowsForceKill.restart()
      }
      root.loadingRows = false
    }
  }
  Timer { id: rowsForceKill; interval: 500; onTriggered: root.forceKillProcess(rowsProc) }
  Timer {
    id: rowsRestartTimer
    interval: 20
    onTriggered: {
      if (!rowsProc.running && rowsProc.queuedStdin !== "" && root.opened) {
        var next = rowsProc.queuedStdin
        rowsProc.queuedStdin = ""
        root._launchRows(next)
      }
    }
  }

  function _launchRows(payloadStr) {
    rowsRestartTimer.stop()
    rowsForceKill.stop()
    rowsProc.aborted = false
    rowsProc.pendingStdin = payloadStr
    rowsProc.command = ["python3", root.helperScriptPath, "rows"]
    rowsProc.stdinEnabled = true
    root.loadingRows = true
    rowsWatchdog.restart()
    rowsProc.running = true
  }

  function fetchLiveRows(dbPath, tableName) {
    var payloadStr = JSON.stringify({ path: String(dbPath || ""), table: String(tableName || "") })
    if (rowsProc.running) {
      rowsProc.queuedStdin = payloadStr
      rowsProc.aborted = true
      rowsProc.running = false
      rowsForceKill.restart()
      return
    }
    root._launchRows(payloadStr)
  }

  Process {
    id: rowsProc
    property string pendingStdin: ""
    property string queuedStdin: ""
    property bool aborted: false
    stdinEnabled: true

    onStarted: {
      if (pendingStdin !== "") { write(pendingStdin); pendingStdin = "" }
      stdinEnabled = false
    }

    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        if (rowsProc.aborted) return
        root.loadingRows = false
        var raw = String(text || "").trim()
        if (raw.length === 0 || raw.length >= root.maxHelperBytes) return
        try {
          var res = JSON.parse(raw)
          if (res && res.ok === true) {
            root.sampleCols = Array.isArray(res.columns) ? res.columns : []
            root.sampleRows = Array.isArray(res.rows) ? res.rows : []
          }
        } catch (e) {}
      }
    }

    onExited: {
      rowsWatchdog.stop()
      rowsForceKill.stop()
      root.loadingRows = false
      if (rowsProc.queuedStdin !== "" && root.opened) {
        rowsRestartTimer.restart()
      }
    }
  }

  // -------------------------------------------------------------------------
  // Helper Process 4: Read-only EXPLAIN QUERY PLAN
  // -------------------------------------------------------------------------

  Timer {
    id: explainWatchdog
    interval: 3500
    onTriggered: {
      if (explainProc.running) {
        explainProc.aborted = true
        explainProc.running = false
        explainForceKill.restart()
      }
      root.runningExplain = false
      root.explainError = "EXPLAIN timed out"
    }
  }
  Timer { id: explainForceKill; interval: 500; onTriggered: root.forceKillProcess(explainProc) }
  Timer {
    id: explainRestartTimer
    interval: 20
    onTriggered: {
      if (!explainProc.running && explainProc.queuedStdin !== "" && root.opened) {
        var next = explainProc.queuedStdin
        explainProc.queuedStdin = ""
        root._launchExplain(next)
      }
    }
  }

  function _launchExplain(payloadStr) {
    explainRestartTimer.stop()
    explainForceKill.stop()
    explainProc.aborted = false
    explainProc.pendingStdin = payloadStr
    explainProc.command = ["python3", root.helperScriptPath, "explain"]
    explainProc.stdinEnabled = true
    root.runningExplain = true
    explainWatchdog.restart()
    explainProc.running = true
  }

  function runExplainQuery(sqlStr) {
    var trimmed = String(sqlStr || "").trim()
    root.querySqlText = trimmed
    if (!root.liveMode || !root.activeDb || !root.activeDb.path) {
      // Match Sandbox preset or evaluate simple sandbox scan check
      if (root.activeDb && Array.isArray(root.activeDb.queries)) {
        for (var i = 0; i < root.activeDb.queries.length; i++) {
          if (root.activeDb.queries[i].sql.trim() === trimmed) {
            root.loadSandboxQuery(root.activeDb.queries[i])
            return
          }
        }
      }
      root.showToast("Sandbox mode: pick a preset query or connect a live .sqlite3 file")
      return
    }
    var payloadStr = JSON.stringify({ path: root.activeDb.path, sql: trimmed })
    if (explainProc.running) {
      explainProc.queuedStdin = payloadStr
      explainProc.aborted = true
      explainProc.running = false
      explainForceKill.restart()
      return
    }
    root._launchExplain(payloadStr)
  }

  Process {
    id: explainProc
    property string pendingStdin: ""
    property string queuedStdin: ""
    property bool aborted: false
    stdinEnabled: true

    onStarted: {
      if (pendingStdin !== "") { write(pendingStdin); pendingStdin = "" }
      stdinEnabled = false
    }

    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        if (explainProc.aborted) return
        root.runningExplain = false
        var raw = String(text || "").trim()
        if (raw.length === 0 || raw.length >= root.maxHelperBytes) return
        try {
          var res = JSON.parse(raw)
          if (!res || res.ok !== true) {
            root.explainError = String(res && res.error ? res.error : "EXPLAIN failed")
            return
          }
          root.explainError = ""
          root.explainSteps = Array.isArray(res.steps) ? res.steps : []
          root.explainFixedSteps = []
          root.explainTouchedTables = Array.isArray(res.touchedTables) ? res.touchedTables : []
          root.explainScannedTables = Array.isArray(res.scannedTables) ? res.scannedTables : []
          root.explainSuggestions = Array.isArray(res.suggestions) ? res.suggestions : []
          root.simulateFix = false
          if (erGraph) erGraph.repaint()
        } catch (e) {}
      }
    }

    onExited: {
      explainWatchdog.stop()
      explainForceKill.stop()
      root.runningExplain = false
      if (explainProc.queuedStdin !== "" && root.opened) {
        explainRestartTimer.restart()
      }
    }
  }

  // -------------------------------------------------------------------------
  // Safe Clipboard Copy (wl-copy via stdin — zero argv leaks)
  // -------------------------------------------------------------------------

  Timer {
    id: copyWatchdog
    interval: 2500
    onTriggered: {
      if (copyProc.running) {
        copyProc.running = false
        copyForceKill.restart()
      }
    }
  }
  Timer { id: copyForceKill; interval: 500; onTriggered: root.forceKillProcess(copyProc) }

  function _launchCopy(txt) {
    copyForceKill.stop()
    copyProc.pendingStdin = txt
    copyProc.command = ["wl-copy"]
    copyProc.stdinEnabled = true
    copyWatchdog.restart()
    copyProc.running = true
  }

  function copyTextSafe(txt, toastLabel) {
    var s = String(txt || "").trim()
    if (s === "") {
      root.showToast("Nothing to copy")
      return
    }
    if (copyProc.running) {
      copyProc.queuedStdin = s
      copyProc.running = false
      copyForceKill.restart()
    } else {
      root._launchCopy(s)
    }
    root.showToast(toastLabel || ("Copied (" + s.length + " chars)"))
  }

  Process {
    id: copyProc
    property string pendingStdin: ""
    property string queuedStdin: ""
    stdinEnabled: true

    onStarted: {
      if (pendingStdin !== "") { write(pendingStdin); pendingStdin = "" }
      stdinEnabled = false
    }

    onExited: {
      copyWatchdog.stop()
      copyForceKill.stop()
      if (copyProc.queuedStdin !== "") {
        var next = copyProc.queuedStdin
        copyProc.queuedStdin = ""
        root._launchCopy(next)
      }
    }
  }

  function formatCompactInt(n) {
    var v = Number(n || 0)
    if (v >= 1000000) return (v / 1000000).toFixed(1) + "M"
    if (v >= 1000) return (v / 1000).toFixed(1) + "k"
    return String(Math.round(v))
  }

  function buildMissingIndexSqlForTable(tbl) {
    if (!tbl || !Array.isArray(tbl.cols)) return ""
    var lines = []
    for (var i = 0; i < tbl.cols.length; i++) {
      var c = tbl.cols[i]
      if (c.fk && !c.indexed) {
        lines.push('CREATE INDEX idx_' + tbl.id + '_' + c.name + ' ON "' + tbl.id + '"("' + c.name + '");')
      }
    }
    return lines.join("\n")
  }

  // -------------------------------------------------------------------------
  // Overlay Window UI
  // -------------------------------------------------------------------------

  PanelWindow {
    id: overlayWin
    screen: root._activeScreen
    visible: root.opened

    WlrLayershell.namespace: "omarchy-schema"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: root.opened ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None
    exclusionMode: ExclusionMode.Ignore
    color: "transparent"
    anchors { top: true; bottom: true; left: true; right: true }

    // Click-outside dismiss scrim
    Rectangle {
      anchors.fill: parent
      color: root.scrimColor
      MouseArea {
        anchors.fill: parent
        onClicked: root.close()
      }
    }

    FocusScope {
      id: deckFocus
      anchors.fill: parent
      focus: root.opened

      Keys.onPressed: function (event) {
        if (event.key === Qt.Key_Escape) {
          if (sqlEditor.activeFocus) {
            deckFocus.forceActiveFocus()
          } else {
            root.close()
          }
          event.accepted = true
          return
        }
        if (sqlEditor.activeFocus) return

        if (event.key === Qt.Key_1) {
          root.setView("graph"); event.accepted = true
        } else if (event.key === Qt.Key_2) {
          root.setView("query"); event.accepted = true
        } else if (event.key === Qt.Key_3) {
          root.setView("storage"); event.accepted = true
        } else if (event.key === Qt.Key_M) {
          root.highlightMissingFk = !root.highlightMissingFk; event.accepted = true
        } else if (event.key === Qt.Key_J) {
          root.animateJoin = !root.animateJoin; event.accepted = true
        } else if (event.key === Qt.Key_R) {
          if (erGraph) erGraph.resetLayout(); event.accepted = true
        } else if (event.key === Qt.Key_C) {
          if (root.selectedTable) root.copyTextSafe(root.selectedTable.ddl, "Copied DDL for " + root.selectedTable.id)
          event.accepted = true
        }
      }

      readonly property real usableW: Math.max(720, parent.width - root.barLeft - root.barRight - 44)
      readonly property real usableH: Math.max(500, parent.height - root.barTop - root.barBottom - 44)
      readonly property real deckW: Math.min(1540, usableW * 0.94)
      readonly property real deckH: Math.min(900, usableH * 0.91)

      Rectangle {
        id: deckShadowCaster
        x: deck.x; y: deck.y; width: deck.width; height: deck.height
        radius: 16
        color: root.bgColor
        layer.enabled: true
        visible: false
      }

      MultiEffect {
        anchors.fill: deckShadowCaster
        source: deckShadowCaster
        shadowEnabled: true
        shadowBlur: 0.9
        shadowVerticalOffset: 14
        shadowOpacity: root.isLightTheme ? 0.25 : 0.65
        shadowColor: "#000000"
      }

      Rectangle {
        id: deck
        x: root.barLeft + (parent.width - root.barLeft - root.barRight - width) / 2
        y: root.barTop + (parent.height - root.barTop - root.barBottom - height) / 2
        width: parent.deckW
        height: parent.deckH
        radius: 16
        color: Qt.rgba(root.bgColor.r, root.bgColor.g, root.bgColor.b, 0.97)
        border.width: 1
        border.color: Qt.rgba(root.borderColor.r, root.borderColor.g, root.borderColor.b, 0.72)

        MouseArea { anchors.fill: parent; onClicked: deckFocus.forceActiveFocus() }

        // ===================================================================
        // HEADER: Brand + Live/Sandbox DB Picker + 1/2/3 View Tabs + Close
        // ===================================================================
        Item {
          id: headerBar
          anchors.top: parent.top
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.margins: 16
          anchors.bottomMargin: 0
          height: 36

          Row {
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            spacing: 10

            // 3-node ER emblem
            Item {
              width: 20; height: 16
              anchors.verticalCenter: parent.verticalCenter
              Rectangle { x: 5; y: 5; width: 2; height: 5; rotation: -32; color: root.accentColor; opacity: 0.8 }
              Rectangle { x: 13; y: 5; width: 2; height: 5; rotation: 32; color: root.accentColor; opacity: 0.8 }
              Rectangle { x: 0; y: 0; width: 8; height: 5; radius: 2; color: root.okColor }
              Rectangle { x: 12; y: 0; width: 8; height: 5; radius: 2; color: root.accentColor }
              Rectangle { x: 6; y: 11; width: 8; height: 5; radius: 2; color: root.effectiveMissingFks > 0 ? root.errColor : root.warnColor }
            }

            Text {
              anchors.verticalCenter: parent.verticalCenter
              text: "Schema"
              textFormat: Text.PlainText
              color: root.fgColor
              font.family: root.uiFont
              font.pixelSize: 16
              font.weight: Font.Bold
            }

            // Discovered live SQLite DB pills (up to 3 shown in header)
            Repeater {
              model: root.discoveredDbs.slice(0, 3)
              delegate: SmallPillBtn {
                required property var modelData
                label: modelData.name
                active: root.liveMode && root.activeDb && root.activeDb.path === modelData.path
                accentCol: root.okColor
                onTriggered: root.inspectLiveDb(modelData.path)
              }
            }

            // Built-in Sandbox pills
            Repeater {
              model: Sandbox.SANDBOX_DBS
              delegate: SmallPillBtn {
                required property var modelData
                label: modelData.name
                active: !root.liveMode && root.sandboxKey === modelData.key
                accentCol: root.fkColor
                onTriggered: root.loadSandbox(modelData.key)
              }
            }

            SmallPillBtn {
              label: "Rescan"
              active: false
              onTriggered: {
                root.triggerDiscover()
                root.showToast("Scanning project directories for local .sqlite3 / .db files…")
              }
            }
          }

          Row {
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            spacing: 6

            ViewTabBtn {
              label: "1  ER Graph"
              sub: root.effectiveMissingFks > 0 ? (root.effectiveMissingFks + " no-idx") : "clean"
              subColor: root.effectiveMissingFks > 0 ? root.errColor : root.okColor
              active: root.viewMode === "graph"
              onTriggered: root.setView("graph")
            }
            ViewTabBtn {
              label: "2  Query X-Ray"
              sub: (!root.simulateFix && root.explainScannedTables.length > 0) ? "SCAN" : ""
              subColor: root.errColor
              active: root.viewMode === "query"
              onTriggered: root.setView("query")
            }
            ViewTabBtn {
              label: "3  Storage Map"
              sub: root.activeDb ? (Number(root.activeDb.sizeMb || 0).toFixed(1) + "M") : ""
              subColor: root.accentColor
              active: root.viewMode === "storage"
              onTriggered: root.setView("storage")
            }

            Rectangle {
              height: 30; width: 30; radius: 8
              color: closeMouse.containsMouse ? Qt.rgba(root.urgentColor.r, root.urgentColor.g, root.urgentColor.b, 0.24) : "transparent"
              border.width: 1
              border.color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.18)

              Text {
                anchors.centerIn: parent
                text: "×"
                textFormat: Text.PlainText
                color: closeMouse.containsMouse ? root.urgentColor : root.fgColor
                font.pixelSize: 15
              }
              MouseArea {
                id: closeMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: root.close()
              }
            }
          }
        }

        // ===================================================================
        // ENGINE HEALTH & PROPORTIONAL B-TREE BAR STRIP
        // ===================================================================
        Rectangle {
          id: healthBar
          anchors.top: headerBar.bottom
          anchors.topMargin: 10
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.leftMargin: 16
          anchors.rightMargin: 16
          height: 46
          radius: 10
          color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, root.isLightTheme ? 0.04 : 0.035)
          border.width: 1
          border.color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.11)

          // Left: Path + Proportional Data / Index / WAL / Freelist bar
          Item {
            anchors.left: parent.left
            anchors.leftMargin: 12
            anchors.verticalCenter: parent.verticalCenter
            width: Math.min(460, parent.width * 0.39)
            height: 32

            Row {
              anchors.top: parent.top
              anchors.left: parent.left
              anchors.right: parent.right
              spacing: 8

              Text {
                text: root.activeDb ? String(root.activeDb.shortPath || root.activeDb.name || "") : "—"
                textFormat: Text.PlainText
                color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.72)
                font.family: root.uiFont
                font.pixelSize: 11
                elide: Text.ElideMiddle
                width: Math.min(implicitWidth, 290)
              }

              Text {
                text: root.activeDb
                  ? (Number(root.activeDb.sizeMb || 0).toFixed(1) + " MB · " + String(root.activeDb.journal || "WAL"))
                  : ""
                textFormat: Text.PlainText
                color: root.fgColor
                font.family: root.uiFont
                font.pixelSize: 11
                font.weight: Font.DemiBold
              }
            }

            Rectangle {
              anchors.bottom: parent.bottom
              anchors.left: parent.left
              anchors.right: parent.right
              height: 7
              radius: 3
              color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.12)
              clip: true

              readonly property real dataSum: {
                var s = 0
                for (var i = 0; i < root.activeTables.length; i++) s += Number(root.activeTables[i].dataMb || 0)
                return Math.max(0.01, s)
              }
              readonly property real idxSum: {
                var s = 0
                for (var i = 0; i < root.activeTables.length; i++) s += Number(root.activeTables[i].idxMb || 0)
                return s
              }
              readonly property real walVal: root.activeDb ? Number(root.activeDb.walMb || 0) : 0
              readonly property real freeVal: root.activeDb ? Number(root.activeDb.freeMb || 0) : 0
              readonly property real tot: Math.max(0.01, dataSum + idxSum + walVal + freeVal)

              Row {
                anchors.fill: parent
                Rectangle { width: parent.width * (parent.parent.dataSum / parent.parent.tot); height: parent.height; color: root.accentColor }
                Rectangle { width: parent.width * (parent.parent.idxSum / parent.parent.tot); height: parent.height; color: root.okColor }
                Rectangle { width: parent.width * (parent.parent.walVal / parent.parent.tot); height: parent.height; color: root.warnColor }
                Rectangle { width: parent.width * (parent.parent.freeVal / parent.parent.tot); height: parent.height; color: root.errColor }
              }
            }
          }

          // Right: Key SQLite Metrics
          Row {
            anchors.right: parent.right
            anchors.rightMargin: 14
            anchors.verticalCenter: parent.verticalCenter
            spacing: 22

            VitalsMini {
              label: "TABLES"
              value: String(root.activeTables.length)
              valColor: root.fgColor
            }
            VitalsMini {
              label: "ROWS"
              value: root.formatCompactInt(root.totalRowsCount)
              valColor: root.fgColor
            }
            VitalsMini {
              label: "INDEXES"
              value: root.activeDb ? String(Number(root.activeDb.totalIndexes || 0) + (root.simulateFix ? 1 : 0)) : "0"
              valColor: root.okColor
            }
            VitalsMini {
              label: "UNINDEXED FKs"
              value: String(root.effectiveMissingFks)
              valColor: root.effectiveMissingFks > 0 ? root.errColor : root.okColor
            }
            VitalsMini {
              label: "ACCESS"
              value: root.liveMode ? "READ-ONLY" : "SANDBOX"
              valColor: root.liveMode ? root.okColor : root.fkColor
            }
          }
        }

        // ===================================================================
        // QUICK GRAPH CONTROLS BAR
        // ===================================================================
        Item {
          id: controlStrip
          anchors.top: healthBar.bottom
          anchors.topMargin: 10
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.leftMargin: 16
          anchors.rightMargin: 16
          height: 30

          Row {
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            spacing: 8

            SmallPillBtn {
              label: root.highlightMissingFk ? "Missing FKs: ON (M)" : "Highlight Missing FKs (M)"
              active: root.highlightMissingFk
              accentCol: root.errColor
              onTriggered: root.highlightMissingFk = !root.highlightMissingFk
            }
            SmallPillBtn {
              label: root.animateJoin ? "JOIN Flow: ON (J)" : "Animate JOIN Path (J)"
              active: root.animateJoin
              accentCol: root.okColor
              onTriggered: root.animateJoin = !root.animateJoin
            }
            SmallPillBtn {
              label: "Reset Layout (R)"
              active: false
              onTriggered: if (erGraph) erGraph.resetLayout()
            }
          }

          Row {
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            spacing: 14

            LegendDot { col: root.warnColor; label: "Primary Key" }
            LegendDot { col: root.accentColor; label: "Indexed FK" }
            LegendDot { col: root.errColor; label: "Unindexed FK (Scan Risk)" }
            LegendDot { col: root.okColor; label: "Indexed Column / Hop" }
          }
        }

        // ===================================================================
        // BODY AREA: Left Stage (Views 1/2/3) + Right Inspector
        // ===================================================================
        Item {
          id: bodyArea
          anchors.top: controlStrip.bottom
          anchors.topMargin: 10
          anchors.bottom: footerBar.top
          anchors.bottomMargin: 10
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.leftMargin: 16
          anchors.rightMargin: 16

          readonly property real inspectorW: Math.min(410, Math.max(330, width * 0.28))

          // ---- LEFT MAIN STAGE ----
          Rectangle {
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            anchors.left: parent.left
            anchors.right: inspectorPanel.left
            anchors.rightMargin: 12
            radius: 12
            color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, root.isLightTheme ? 0.035 : 0.03)
            border.width: 1
            border.color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.12)
            clip: true

            // VIEW 1: HERO INTERACTIVE ER GRAPH
            ErGraphCanvas {
              id: erGraph
              visible: root.viewMode === "graph"
              anchors.fill: parent
              tables: root.activeTables
              selectedTableId: root.selectedTableId
              highlightMissingFk: root.highlightMissingFk
              animateJoin: root.animateJoin
              simulateFix: root.simulateFix
              queryTouchedTables: root.explainTouchedTables
              queryScannedTables: root.explainScannedTables
              isLightTheme: root.isLightTheme
              onTableSelected: function (tid) { root.selectTable(tid) }
            }

            // VIEW 2: QUERY X-RAY (READ-ONLY EXPLAIN QUERY PLAN)
            Item {
              visible: root.viewMode === "query"
              anchors.fill: parent
              anchors.margins: 16

              Item {
                id: qHead
                anchors.top: parent.top
                anchors.left: parent.left
                anchors.right: parent.right
                height: 30

                Text {
                  anchors.left: parent.left
                  anchors.verticalCenter: parent.verticalCenter
                  text: "READ-ONLY EXPLAIN QUERY PLAN"
                  textFormat: Text.PlainText
                  color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.62)
                  font.family: root.uiFont
                  font.pixelSize: 11
                  font.weight: Font.Bold
                }

                Row {
                  anchors.right: parent.right
                  anchors.verticalCenter: parent.verticalCenter
                  spacing: 6

                  Repeater {
                    model: (root.activeDb && Array.isArray(root.activeDb.queries)) ? root.activeDb.queries : []
                    delegate: SmallPillBtn {
                      required property var modelData
                      label: modelData.label
                      active: root.activeQueryKey === modelData.key
                      onTriggered: {
                        if (!root.liveMode) {
                          root.loadSandboxQuery(modelData)
                        } else {
                          root.activeQueryKey = modelData.key
                          root.querySqlText = modelData.sql
                          sqlEditor.text = modelData.sql
                          root.runExplainQuery(modelData.sql)
                        }
                      }
                    }
                  }

                  Rectangle {
                    height: 30
                    width: runQBtnTxt.implicitWidth + 18
                    radius: 8
                    color: Qt.rgba(root.accentColor.r, root.accentColor.g, root.accentColor.b, 0.25)
                    border.width: 1
                    border.color: root.accentColor

                    Text {
                      id: runQBtnTxt
                      anchors.centerIn: parent
                      text: root.runningExplain ? "Running…" : "▶ Explain"
                      textFormat: Text.PlainText
                      color: root.fgColor
                      font.family: root.uiFont
                      font.pixelSize: 11
                      font.weight: Font.DemiBold
                    }
                    MouseArea {
                      anchors.fill: parent
                      cursorShape: Qt.PointingHandCursor
                      onClicked: {
                        deckFocus.forceActiveFocus()
                        root.runExplainQuery(sqlEditor.text)
                      }
                    }
                  }
                }
              }

              // SQL Editor Box (read-only EXPLAIN only)
              Rectangle {
                id: sqlBox
                anchors.top: qHead.bottom
                anchors.topMargin: 10
                anchors.left: parent.left
                anchors.right: parent.right
                height: 152
                radius: 10
                color: Qt.rgba(root.bgColor.r, root.bgColor.g, root.bgColor.b, 0.78)
                border.width: 1
                border.color: sqlEditor.activeFocus ? root.accentColor : Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.16)

                Flickable {
                  anchors.fill: parent
                  anchors.margins: 10
                  contentHeight: sqlEditor.paintedHeight + 8
                  clip: true

                  TextEdit {
                    id: sqlEditor
                    width: parent.width
                    text: root.querySqlText
                    color: root.fgColor
                    selectionColor: Qt.rgba(root.accentColor.r, root.accentColor.g, root.accentColor.b, 0.35)
                    selectedTextColor: root.fgColor
                    font.family: root.uiFont
                    font.pixelSize: 13
                    wrapMode: TextEdit.Wrap
                    onTextChanged: root.querySqlText = text
                  }
                }
              }

              // Execution Plan Header + Simulate Fix toggle
              Item {
                id: planHead
                anchors.top: sqlBox.bottom
                anchors.topMargin: 14
                anchors.left: parent.left
                anchors.right: parent.right
                height: 28

                Text {
                  anchors.left: parent.left
                  anchors.verticalCenter: parent.verticalCenter
                  text: root.explainError !== "" ? ("ERROR: " + root.explainError) : "EXECUTION PLAN PIPELINE"
                  textFormat: Text.PlainText
                  color: root.explainError !== "" ? root.errColor : Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.62)
                  font.family: root.uiFont
                  font.pixelSize: 11
                  font.weight: Font.Bold
                }

                Row {
                  anchors.right: parent.right
                  anchors.verticalCenter: parent.verticalCenter
                  spacing: 8

                  SmallPillBtn {
                    visible: root.explainFixedSteps.length > 0
                    label: root.simulateFix ? "Show Original Plan" : "Simulate Suggested Index"
                    active: root.simulateFix
                    accentCol: root.okColor
                    onTriggered: root.simulateFix = !root.simulateFix
                  }

                  SmallPillBtn {
                    label: "Trace on ER Graph →"
                    active: false
                    onTriggered: {
                      root.animateJoin = true
                      root.setView("graph")
                    }
                  }
                }
              }

              // Plan Steps List
              Flickable {
                anchors.top: planHead.bottom
                anchors.topMargin: 8
                anchors.bottom: fixSuggestCard.visible ? fixSuggestCard.top : parent.bottom
                anchors.bottomMargin: fixSuggestCard.visible ? 12 : 0
                anchors.left: parent.left
                anchors.right: parent.right
                contentHeight: planCol.implicitHeight + 6
                clip: true

                Column {
                  id: planCol
                  width: parent.width
                  spacing: 8

                  Repeater {
                    model: (root.simulateFix && root.explainFixedSteps.length > 0) ? root.explainFixedSteps : root.explainSteps
                    delegate: Rectangle {
                      required property var modelData
                      required property int index
                      readonly property color rCol: modelData.risk === "high"
                        ? root.errColor
                        : (modelData.risk === "med" ? root.warnColor : root.okColor)
                      readonly property string badgeLbl: modelData.risk === "high"
                        ? "FULL SCAN"
                        : (modelData.risk === "med" ? "TEMP SORT" : "INDEX HIT")

                      width: planCol.width
                      height: 44
                      radius: 9
                      color: Qt.rgba(rCol.r, rCol.g, rCol.b, 0.11)
                      border.width: 1
                      border.color: Qt.rgba(rCol.r, rCol.g, rCol.b, 0.65)

                      Row {
                        anchors.fill: parent
                        anchors.leftMargin: 12
                        anchors.rightMargin: 12
                        spacing: 10

                        Rectangle {
                          anchors.verticalCenter: parent.verticalCenter
                          height: 22
                          width: stepBadgeTxt.implicitWidth + 14
                          radius: 5
                          color: Qt.rgba(rCol.r, rCol.g, rCol.b, 0.22)
                          Text {
                            id: stepBadgeTxt
                            anchors.centerIn: parent
                            text: (index + 1) + ". " + badgeLbl
                            textFormat: Text.PlainText
                            color: rCol
                            font.family: root.uiFont
                            font.pixelSize: 10
                            font.weight: Font.Bold
                          }
                        }

                        Text {
                          anchors.verticalCenter: parent.verticalCenter
                          width: parent.width - 130
                          text: String(modelData.detail || "")
                          textFormat: Text.PlainText
                          color: root.fgColor
                          font.family: root.uiFont
                          font.pixelSize: 12
                          elide: Text.ElideRight
                        }
                      }

                      MouseArea {
                        anchors.fill: parent
                        cursorShape: modelData.table ? Qt.PointingHandCursor : Qt.ArrowCursor
                        onClicked: {
                          if (modelData.table && String(modelData.table) !== "") {
                            root.selectTable(String(modelData.table))
                          }
                        }
                      }
                    }
                  }
                }
              }

              // Suggested Index Card at bottom of Query X-Ray
              Rectangle {
                id: fixSuggestCard
                visible: root.explainSuggestions.length > 0
                anchors.bottom: parent.bottom
                anchors.left: parent.left
                anchors.right: parent.right
                height: 82
                radius: 10
                color: Qt.rgba(root.bgColor.r, root.bgColor.g, root.bgColor.b, 0.82)
                border.width: 1
                border.color: root.simulateFix ? root.okColor : root.warnColor

                Item {
                  anchors.fill: parent
                  anchors.margins: 12

                  Text {
                    anchors.top: parent.top
                    anchors.left: parent.left
                    text: root.simulateFix ? "INDEX APPLIED (SIMULATED) — ZERO FULL SCANS" : "SUGGESTED MISSING FOREIGN-KEY INDEX"
                    textFormat: Text.PlainText
                    color: root.simulateFix ? root.okColor : root.warnColor
                    font.family: root.uiFont
                    font.pixelSize: 10
                    font.weight: Font.Bold
                  }

                  Rectangle {
                    anchors.top: parent.top
                    anchors.right: parent.right
                    height: 24
                    width: copyIdxTxt.implicitWidth + 16
                    radius: 6
                    color: Qt.rgba(root.okColor.r, root.okColor.g, root.okColor.b, 0.18)
                    border.width: 1
                    border.color: root.okColor

                    Text {
                      id: copyIdxTxt
                      anchors.centerIn: parent
                      text: "Copy CREATE INDEX"
                      textFormat: Text.PlainText
                      color: root.fgColor
                      font.family: root.uiFont
                      font.pixelSize: 10
                      font.weight: Font.DemiBold
                    }
                    MouseArea {
                      anchors.fill: parent
                      cursorShape: Qt.PointingHandCursor
                      onClicked: root.copyTextSafe(root.explainSuggestions.join("\n"), "Copied CREATE INDEX SQL")
                    }
                  }

                  Text {
                    anchors.bottom: parent.bottom
                    anchors.left: parent.left
                    anchors.right: parent.right
                    text: root.explainSuggestions.length > 0 ? String(root.explainSuggestions[0]) : ""
                    textFormat: Text.PlainText
                    color: root.okColor
                    font.family: root.uiFont
                    font.pixelSize: 12
                    font.weight: Font.DemiBold
                    elide: Text.ElideRight
                  }
                }
              }
            }

            // VIEW 3: PROPORTIONAL B-TREE STORAGE MAP + PRAGMA CARDS
            Item {
              visible: root.viewMode === "storage"
              anchors.fill: parent
              anchors.margins: 16

              Item {
                id: stHead
                anchors.top: parent.top
                anchors.left: parent.left
                anchors.right: parent.right
                height: 28

                Text {
                  anchors.left: parent.left
                  anchors.verticalCenter: parent.verticalCenter
                  text: root.activeDb && root.activeDb.hasDbstat
                    ? "BYTE-EXACT B-TREE STORAGE MAP (dbstat · TABLES VS INDEXES)"
                    : "PROPORTIONAL STORAGE MAP (TABLES VS INDEXES)"
                  textFormat: Text.PlainText
                  color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.62)
                  font.family: root.uiFont
                  font.pixelSize: 11
                  font.weight: Font.Bold
                }

                Rectangle {
                  anchors.right: parent.right
                  anchors.verticalCenter: parent.verticalCenter
                  height: 24
                  width: freeBadgeTxt.implicitWidth + 16
                  radius: 6
                  color: Qt.rgba(root.warnColor.r, root.warnColor.g, root.warnColor.b, 0.16)
                  border.width: 1
                  border.color: root.warnColor
                  Text {
                    id: freeBadgeTxt
                    anchors.centerIn: parent
                    text: root.activeDb
                      ? ("Freelist: " + Number(root.activeDb.freeMb || 0).toFixed(2) + " MB  ·  WAL: "
                        + Number(root.activeDb.walMb || 0).toFixed(2) + " MB"
                        + (root.activeDb.walUncheckpointed ? " (snapshot)" : ""))
                      : ""
                    textFormat: Text.PlainText
                    color: root.warnColor
                    font.family: root.uiFont
                    font.pixelSize: 11
                    font.weight: Font.DemiBold
                  }
                }
              }

              // Proportional Table Storage Grid
              Flickable {
                anchors.top: stHead.bottom
                anchors.topMargin: 12
                anchors.bottom: pragmaRow.top
                anchors.bottomMargin: 12
                anchors.left: parent.left
                anchors.right: parent.right
                contentHeight: storageGrid.implicitHeight + 8
                clip: true

                Grid {
                  id: storageGrid
                  width: parent.width
                  columns: 3
                  spacing: 10
                  readonly property real cardW: (width - 20) / 3

                  Repeater {
                    model: root.storageSortedTables
                    delegate: Rectangle {
                      required property var modelData
                      readonly property real totMb: Math.max(0.001, Number(modelData.dataMb || 0) + Number(modelData.idxMb || 0))
                      readonly property real idxFrac: Math.min(1.0, Number(modelData.idxMb || 0) / totMb)
                      readonly property bool isSel: modelData.id === root.selectedTableId
                      width: storageGrid.cardW
                      height: 116
                      radius: 10
                      color: isSel
                        ? Qt.rgba(root.accentColor.r, root.accentColor.g, root.accentColor.b, 0.14)
                        : Qt.rgba(root.bgColor.r, root.bgColor.g, root.bgColor.b, 0.72)
                      border.width: isSel ? 2 : 1
                      border.color: isSel ? root.accentColor : Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.15)

                      Item {
                        anchors.fill: parent
                        anchors.margins: 12

                        Text {
                          anchors.top: parent.top
                          anchors.left: parent.left
                          anchors.right: stMbTxt.left
                          anchors.rightMargin: 6
                          text: modelData.id
                          textFormat: Text.PlainText
                          color: root.fgColor
                          font.family: root.uiFont
                          font.pixelSize: 13
                          font.weight: Font.Bold
                          elide: Text.ElideRight
                        }

                        Text {
                          id: stMbTxt
                          anchors.top: parent.top
                          anchors.right: parent.right
                          text: totMb.toFixed(2) + " MB"
                          textFormat: Text.PlainText
                          color: root.accentColor
                          font.family: root.uiFont
                          font.pixelSize: 12
                          font.weight: Font.Bold
                        }

                        Text {
                          anchors.verticalCenter: parent.verticalCenter
                          anchors.left: parent.left
                          text: root.formatCompactInt(modelData.rows) + " rows  ·  " + Number(modelData.indexCount || 0) + " idx"
                          textFormat: Text.PlainText
                          color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.65)
                          font.family: root.uiFont
                          font.pixelSize: 11
                        }

                        Column {
                          anchors.bottom: parent.bottom
                          anchors.left: parent.left
                          anchors.right: parent.right
                          spacing: 4

                          Text {
                            text: "Data " + Number(modelData.dataMb || 0).toFixed(2) + "M  /  Idx " + Number(modelData.idxMb || 0).toFixed(2) + "M"
                            textFormat: Text.PlainText
                            color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.56)
                            font.family: root.uiFont
                            font.pixelSize: 10
                          }

                          Rectangle {
                            width: parent.width; height: 7; radius: 3
                            color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.12)
                            clip: true
                            Row {
                              anchors.fill: parent
                              Rectangle { width: parent.width * (1.0 - idxFrac); height: parent.height; color: root.accentColor }
                              Rectangle { width: parent.width * idxFrac; height: parent.height; color: root.okColor }
                            }
                          }
                        }
                      }

                      MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.selectTable(modelData.id)
                      }
                    }
                  }
                }
              }

              // Bottom PRAGMA Telemetry Strip
              Row {
                id: pragmaRow
                anchors.bottom: parent.bottom
                anchors.left: parent.left
                anchors.right: parent.right
                height: 54
                spacing: 10
                readonly property real cw: (width - 30) / 4

                MiniStatCard {
                  width: pragmaRow.cw; height: 54
                  label: "JOURNAL_MODE"
                  value: root.activeDb ? String(root.activeDb.journal || "WAL") : "—"
                  valColor: root.activeDb && root.activeDb.journal === "WAL" ? root.okColor : root.warnColor
                }
                MiniStatCard {
                  width: pragmaRow.cw; height: 54
                  label: "FOREIGN_KEYS"
                  value: root.activeDb && root.activeDb.foreignKeys ? "ON (ENFORCED)" : "OFF"
                  valColor: root.activeDb && root.activeDb.foreignKeys ? root.okColor : root.warnColor
                }
                MiniStatCard {
                  width: pragmaRow.cw; height: 54
                  label: "PAGE_SIZE"
                  value: root.activeDb ? (String(root.activeDb.pageSize || 4096) + " B") : "—"
                  valColor: root.fgColor
                }
                MiniStatCard {
                  width: pragmaRow.cw; height: 54
                  label: "SYNCHRONOUS"
                  value: root.activeDb ? String(root.activeDb.synchronous || "NORMAL") : "—"
                  valColor: root.accentColor
                }
              }
            }
          }

          // ---- RIGHT TABLE INSPECTOR ----
          Rectangle {
            id: inspectorPanel
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            anchors.right: parent.right
            width: bodyArea.inspectorW
            radius: 12
            color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, root.isLightTheme ? 0.045 : 0.035)
            border.width: 1
            border.color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.12)

            Item {
              anchors.fill: parent
              anchors.margins: 14

              // Table Header
              Item {
                id: inspHead
                anchors.top: parent.top
                anchors.left: parent.left
                anchors.right: parent.right
                height: 46

                Column {
                  anchors.left: parent.left
                  anchors.verticalCenter: parent.verticalCenter
                  spacing: 2
                  Text {
                    text: "SELECTED TABLE"
                    textFormat: Text.PlainText
                    color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.50)
                    font.family: root.uiFont
                    font.pixelSize: 10
                    font.weight: Font.DemiBold
                  }
                  Text {
                    text: root.selectedTable ? root.selectedTable.id : "—"
                    textFormat: Text.PlainText
                    color: root.fgColor
                    font.family: root.uiFont
                    font.pixelSize: 16
                    font.weight: Font.Bold
                  }
                }

                Column {
                  anchors.right: parent.right
                  anchors.verticalCenter: parent.verticalCenter
                  spacing: 2
                  Text {
                    anchors.right: parent.right
                    text: root.selectedTable ? (root.formatCompactInt(root.selectedTable.rows) + " rows") : "—"
                    textFormat: Text.PlainText
                    color: root.accentColor
                    font.family: root.uiFont
                    font.pixelSize: 14
                    font.weight: Font.Bold
                  }
                  Text {
                    anchors.right: parent.right
                    text: root.selectedTable
                      ? ((Number(root.selectedTable.dataMb || 0) + Number(root.selectedTable.idxMb || 0)).toFixed(2) + " MB · " + Number(root.selectedTable.indexCount || 0) + " idx")
                      : ""
                    textFormat: Text.PlainText
                    color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.56)
                    font.family: root.uiFont
                    font.pixelSize: 10
                  }
                }
              }

              // Inspector Sub-Tabs: Columns / Sample Rows / DDL
              Row {
                id: inspTabRow
                anchors.top: inspHead.bottom
                anchors.topMargin: 10
                anchors.left: parent.left
                anchors.right: parent.right
                height: 30
                spacing: 6
                readonly property real tw: (width - 12) / 3

                SmallPillBtn { width: inspTabRow.tw; label: "Columns"; active: root.inspectorTab === "cols"; onTriggered: root.inspectorTab = "cols" }
                SmallPillBtn { width: inspTabRow.tw; label: "Sample Rows"; active: root.inspectorTab === "rows"; onTriggered: root.inspectorTab = "rows" }
                SmallPillBtn { width: inspTabRow.tw; label: "DDL"; active: root.inspectorTab === "ddl"; onTriggered: root.inspectorTab = "ddl" }
              }

              // Inspector Content Body
              Flickable {
                anchors.top: inspTabRow.bottom
                anchors.topMargin: 10
                anchors.bottom: inspActionRow.top
                anchors.bottomMargin: 10
                anchors.left: parent.left
                anchors.right: parent.right
                contentHeight: {
                  if (root.inspectorTab === "cols") return colsListCol.implicitHeight + 6
                  if (root.inspectorTab === "rows") return rowsListCol.implicitHeight + 6
                  return ddlTxt.implicitHeight + 24
                }
                clip: true

                // TAB A: Columns & Index Badges
                Column {
                  id: colsListCol
                  visible: root.inspectorTab === "cols"
                  width: parent.width
                  spacing: 6

                  Repeater {
                    model: (root.selectedTable && Array.isArray(root.selectedTable.cols)) ? root.selectedTable.cols : []
                    delegate: Rectangle {
                      required property var modelData
                      readonly property bool isMiss: modelData.fk && !modelData.indexed && !root.simulateFix
                      readonly property color bCol: isMiss
                        ? root.errColor
                        : (modelData.pk ? root.warnColor : (modelData.fk ? root.accentColor : (modelData.indexed ? root.okColor : Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.45))))

                      width: colsListCol.width
                      height: 38
                      radius: 8
                      color: isMiss
                        ? Qt.rgba(root.errColor.r, root.errColor.g, root.errColor.b, 0.12)
                        : Qt.rgba(root.bgColor.r, root.bgColor.g, root.bgColor.b, 0.64)
                      border.width: 1
                      border.color: isMiss ? root.errColor : Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.13)

                      Item {
                        anchors.fill: parent
                        anchors.leftMargin: 10
                        anchors.rightMargin: 10

                        Row {
                          anchors.left: parent.left
                          anchors.verticalCenter: parent.verticalCenter
                          spacing: 6
                          Text {
                            text: String(modelData.name || "")
                            textFormat: Text.PlainText
                            color: root.fgColor
                            font.family: root.uiFont
                            font.pixelSize: 12
                            font.weight: (modelData.pk || modelData.fk) ? Font.Bold : Font.Normal
                          }
                          Text {
                            text: String(modelData.type || "")
                            textFormat: Text.PlainText
                            color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.48)
                            font.family: root.uiFont
                            font.pixelSize: 10
                            anchors.verticalCenter: parent.verticalCenter
                          }
                        }

                        Rectangle {
                          anchors.right: parent.right
                          anchors.verticalCenter: parent.verticalCenter
                          height: 20
                          width: colBadgeTxt.implicitWidth + 10
                          radius: 5
                          color: Qt.rgba(bCol.r, bCol.g, bCol.b, 0.18)

                          Text {
                            id: colBadgeTxt
                            anchors.centerIn: parent
                            text: isMiss
                              ? "MISSING IDX"
                              : (modelData.pk ? "PK" : (modelData.fk ? ("FK → " + modelData.fk) : (modelData.indexed ? "INDEXED" : "COL")))
                            textFormat: Text.PlainText
                            color: bCol
                            font.family: root.uiFont
                            font.pixelSize: 10
                            font.weight: Font.Bold
                          }
                        }
                      }

                      MouseArea {
                        anchors.fill: parent
                        cursorShape: isMiss ? Qt.PointingHandCursor : Qt.ArrowCursor
                        onClicked: {
                          if (isMiss && root.selectedTable) {
                            var sql = 'CREATE INDEX idx_' + root.selectedTable.id + '_' + modelData.name + ' ON "' + root.selectedTable.id + '"("' + modelData.name + '");'
                            root.copyTextSafe(sql, "Copied CREATE INDEX for " + root.selectedTable.id + "." + modelData.name)
                          }
                        }
                      }
                    }
                  }
                }

                // TAB B: Sample Rows Preview
                Column {
                  id: rowsListCol
                  visible: root.inspectorTab === "rows"
                  width: parent.width
                  spacing: 6

                  Text {
                    visible: root.loadingRows || root.sampleRows.length === 0
                    text: root.loadingRows ? "Reading top rows…" : "No sample rows available"
                    textFormat: Text.PlainText
                    color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.55)
                    font.family: root.uiFont
                    font.pixelSize: 11
                  }

                  Repeater {
                    model: root.sampleRows
                    delegate: Rectangle {
                      id: rowCardItem
                      required property var modelData
                      required property int index
                      width: rowsListCol.width
                      height: rowCardCol.implicitHeight + 14
                      radius: 8
                      color: Qt.rgba(root.bgColor.r, root.bgColor.g, root.bgColor.b, 0.65)
                      border.width: 1
                      border.color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.12)

                      Column {
                        id: rowCardCol
                        anchors.fill: parent
                        anchors.margins: 7
                        spacing: 3

                        Repeater {
                          model: root.sampleCols.slice(0, 6)
                          delegate: Row {
                            required property var modelData
                            readonly property string colKey: String(modelData || "")
                            readonly property var rawVal: rowCardItem.modelData ? rowCardItem.modelData[colKey] : null
                            spacing: 6
                            Text {
                              text: colKey + ":"
                              textFormat: Text.PlainText
                              color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.52)
                              font.family: root.uiFont
                              font.pixelSize: 10
                              font.weight: Font.DemiBold
                            }
                            Text {
                              width: rowsListCol.width - 110
                              text: rawVal === null || rawVal === undefined ? "NULL" : String(rawVal)
                              textFormat: Text.PlainText
                              color: rawVal === null ? root.warnColor : root.fgColor
                              font.family: root.uiFont
                              font.pixelSize: 11
                              elide: Text.ElideRight
                            }
                          }
                        }
                      }
                    }
                  }
                }

                // TAB C: Raw Table + Index DDL
                Rectangle {
                  visible: root.inspectorTab === "ddl"
                  width: parent.width
                  height: ddlTxt.implicitHeight + 20
                  radius: 8
                  color: Qt.rgba(root.bgColor.r, root.bgColor.g, root.bgColor.b, 0.74)
                  border.width: 1
                  border.color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.14)

                  Text {
                    id: ddlTxt
                    anchors.fill: parent
                    anchors.margins: 10
                    text: root.selectedTable ? String(root.selectedTable.ddl || "") : ""
                    textFormat: Text.PlainText
                    color: root.fgColor
                    font.family: root.uiFont
                    font.pixelSize: 11
                    wrapMode: Text.WrapAnywhere
                  }
                }
              }

              // Bottom Inspector Action Buttons
              Row {
                id: inspActionRow
                anchors.bottom: parent.bottom
                anchors.left: parent.left
                anchors.right: parent.right
                height: 32
                spacing: 6
                readonly property real bw: (width - 6) / 2

                ActionBtn {
                  width: inspActionRow.bw
                  label: "Copy DDL (C)"
                  accent: root.accentColor
                  onTriggered: {
                    if (root.selectedTable) root.copyTextSafe(root.selectedTable.ddl, "Copied DDL for " + root.selectedTable.id)
                  }
                }
                ActionBtn {
                  width: inspActionRow.bw
                  label: {
                    var sql = root.buildMissingIndexSqlForTable(root.selectedTable)
                    return sql !== "" ? "Copy Missing Idx" : "Open Query X-Ray"
                  }
                  accent: root.buildMissingIndexSqlForTable(root.selectedTable) !== "" ? root.errColor : root.okColor
                  onTriggered: {
                    var sql = root.buildMissingIndexSqlForTable(root.selectedTable)
                    if (sql !== "") {
                      root.copyTextSafe(sql, "Copied CREATE INDEX for " + root.selectedTable.id)
                    } else {
                      root.setView("query")
                    }
                  }
                }
              }
            }
          }
        }

        // ===================================================================
        // FOOTER: Shortcuts + Toast
        // ===================================================================
        Item {
          id: footerBar
          anchors.bottom: parent.bottom
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.leftMargin: 16
          anchors.rightMargin: 16
          anchors.bottomMargin: 12
          height: 22

          Text {
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            text: "1-3 view  ·  Drag tables  ·  M missing FKs  ·  J JOIN flow  ·  R reset layout  ·  C copy DDL  ·  Esc close"
            textFormat: Text.PlainText
            color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.50)
            font.family: root.uiFont
            font.pixelSize: 11
          }

          Text {
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            visible: root.toastVisible && root.statusToast !== ""
            text: root.statusToast
            textFormat: Text.PlainText
            color: root.accentColor
            font.family: root.uiFont
            font.pixelSize: 11
            font.weight: Font.Medium
          }
        }
      }
    }
  }

  // -------------------------------------------------------------------------
  // Reusable Helper UI Components
  // -------------------------------------------------------------------------

  component ViewTabBtn: Rectangle {
    id: tabBtn
    property string label: ""
    property string sub: ""
    property color subColor: root.accentColor
    property bool active: false
    signal triggered()

    height: 30
    width: tabRow.implicitWidth + 18
    radius: 8
    color: active
      ? Qt.rgba(root.accentColor.r, root.accentColor.g, root.accentColor.b, 0.24)
      : (tabMouse.containsMouse ? Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.08) : "transparent")
    border.width: 1
    border.color: active ? root.accentColor : Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.16)

    Row {
      id: tabRow
      anchors.centerIn: parent
      spacing: 6
      Text {
        anchors.verticalCenter: parent.verticalCenter
        text: tabBtn.label
        textFormat: Text.PlainText
        color: tabBtn.active ? root.fgColor : Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.72)
        font.family: root.uiFont
        font.pixelSize: 11
        font.weight: tabBtn.active ? Font.DemiBold : Font.Medium
      }
      Text {
        visible: tabBtn.sub !== ""
        anchors.verticalCenter: parent.verticalCenter
        text: tabBtn.sub
        textFormat: Text.PlainText
        color: tabBtn.subColor
        font.family: root.uiFont
        font.pixelSize: 10
        font.weight: Font.DemiBold
      }
    }

    MouseArea {
      id: tabMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: tabBtn.triggered()
    }
  }

  component SmallPillBtn: Rectangle {
    id: spBtn
    property string label: ""
    property bool active: false
    property color accentCol: root.accentColor
    signal triggered()

    height: 30
    width: Math.max(implicitWidth, spTxt.implicitWidth + 16)
    radius: 8
    color: active
      ? Qt.rgba(accentCol.r, accentCol.g, accentCol.b, 0.22)
      : (spMouse.containsMouse ? Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.08) : "transparent")
    border.width: 1
    border.color: active ? accentCol : Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.16)

    Text {
      id: spTxt
      anchors.centerIn: parent
      text: spBtn.label
      textFormat: Text.PlainText
      color: spBtn.active ? root.fgColor : Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.78)
      font.family: root.uiFont
      font.pixelSize: 11
      font.weight: spBtn.active ? Font.DemiBold : Font.Normal
    }
    MouseArea {
      id: spMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: spBtn.triggered()
    }
  }

  component VitalsMini: Column {
    property string label: ""
    property string value: ""
    property color valColor: root.fgColor
    spacing: 1
    Text {
      text: label
      textFormat: Text.PlainText
      color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.48)
      font.family: root.uiFont
      font.pixelSize: 9
      font.weight: Font.DemiBold
    }
    Text {
      text: value
      textFormat: Text.PlainText
      color: valColor
      font.family: root.uiFont
      font.pixelSize: 12
      font.weight: Font.DemiBold
    }
  }

  component MiniStatCard: Rectangle {
    property string label: ""
    property string value: ""
    property color valColor: root.fgColor
    height: 48
    radius: 8
    color: Qt.rgba(root.bgColor.r, root.bgColor.g, root.bgColor.b, 0.68)
    border.width: 1
    border.color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.13)

    Column {
      anchors.centerIn: parent
      spacing: 2
      Text {
        anchors.horizontalCenter: parent.horizontalCenter
        text: label
        textFormat: Text.PlainText
        color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.50)
        font.family: root.uiFont
        font.pixelSize: 9
        font.weight: Font.DemiBold
      }
      Text {
        anchors.horizontalCenter: parent.horizontalCenter
        text: value
        textFormat: Text.PlainText
        color: valColor
        font.family: root.uiFont
        font.pixelSize: 12
        font.weight: Font.Bold
      }
    }
  }

  component LegendDot: Row {
    property color col: root.okColor
    property string label: ""
    spacing: 5
    Rectangle {
      width: 8; height: 8; radius: 4
      anchors.verticalCenter: parent.verticalCenter
      color: col
    }
    Text {
      anchors.verticalCenter: parent.verticalCenter
      text: label
      textFormat: Text.PlainText
      color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.68)
      font.family: root.uiFont
      font.pixelSize: 10
    }
  }

  component ActionBtn: Rectangle {
    id: aBtn
    property string label: ""
    property color accent: root.accentColor
    signal triggered()
    height: 32
    radius: 8
    color: aMouse.containsMouse
      ? Qt.rgba(accent.r, accent.g, accent.b, 0.24)
      : Qt.rgba(accent.r, accent.g, accent.b, 0.12)
    border.width: 1
    border.color: Qt.rgba(accent.r, accent.g, accent.b, 0.58)

    Text {
      anchors.centerIn: parent
      text: aBtn.label
      textFormat: Text.PlainText
      color: root.fgColor
      font.family: root.uiFont
      font.pixelSize: 11
      font.weight: Font.DemiBold
    }
    MouseArea {
      id: aMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: aBtn.triggered()
    }
  }
}
