import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons as Commons

// Schema bar widget.
//
// Displays a custom 3-node ER-graph glyph and live local SQLite status.
// Supports horizontal and vertical Omarchy bars.
//
//   Left-click    toggle the interactive Schema ER Graph overlay
//   Right-click   open Query X-Ray view (EXPLAIN QUERY PLAN)
//   Middle-click  open Storage Map view (B-Tree treemap)
Item {
  id: root

  property var bar: null
  property string moduleName: "newtorob.schema"
  property var settings: ({})

  readonly property bool isVertical: !!(bar && bar.vertical)
  readonly property bool showLabel: (settings && settings.showLabel !== undefined)
    ? settings.showLabel === true
    : true
  readonly property bool wantText: showLabel && !isVertical

  readonly property color fg: bar ? bar.foreground : Commons.Color.foreground
  readonly property color accentColor: Commons.Color.accent
  readonly property color bgColor: Commons.Color.menu.background
  readonly property bool isLightTheme: (bgColor.r * 0.299 + bgColor.g * 0.587 + bgColor.b * 0.114) > 0.5
  readonly property color okColor: isLightTheme ? "#15803d" : "#9ece6a"
  readonly property color warnColor: isLightTheme ? "#b45309" : "#e0af68"
  readonly property color errColor: isLightTheme ? "#be123c" : "#f7768e"

  readonly property string statePath: Quickshell.env("HOME") + "/.local/state/omarchy-schema/state.json"
  readonly property int maxStateBytes: 4096

  property bool liveDb: false
  property string dbName: ""
  property int tableCount: 0
  property int missingFkCount: 0
  property string journalMode: ""

  implicitWidth: isVertical ? (bar ? bar.barSize : 28) : Math.max(26, hRow.implicitWidth + 12)
  implicitHeight: isVertical ? Math.max(28, vCol.implicitHeight + 8) : (bar ? bar.barSize : 26)

  function clampInt(v, lo, hi) {
    var n = Math.floor(Number(v))
    if (!isFinite(n)) return lo
    return Math.max(lo, Math.min(hi, n))
  }

  function parseState(raw) {
    var text = String(raw || "")
    if (text.length === 0 || text.length >= root.maxStateBytes) return
    try {
      var obj = JSON.parse(text)
      if (!obj || typeof obj !== "object") return
      root.liveDb = obj.liveDb === true
      root.dbName = String(obj.dbName || "").slice(0, 48)
      root.tableCount = root.clampInt(obj.tableCount, 0, 512)
      root.missingFkCount = root.clampInt(obj.missingFkCount, 0, 512)
      root.journalMode = String(obj.journalMode || "").slice(0, 16)
    } catch (e) {}
  }

  FileView {
    id: stateFile
    path: root.statePath
    watchChanges: true
    printErrors: false
    onLoaded: root.parseState(text())
    onFileChanged: reload()
  }

  Timer {
    interval: 5000
    running: true
    repeat: true
    onTriggered: stateFile.reload()
  }

  function summonPayload(action, view) {
    var rawId = root.moduleName !== "" ? String(root.moduleName) : "newtorob.schema"
    var id = rawId.replace(/[^A-Za-z0-9._-]/g, "")
    if (id === "") id = "newtorob.schema"
    if (!root.bar) return
    if (action === "toggle") {
      root.bar.run("omarchy-shell shell toggle " + id)
      return
    }
    var payload = view ? ('{"action":"' + action + '","view":"' + view + '"}') : ('{"action":"' + action + '"}')
    root.bar.run("omarchy-shell shell summon " + id + " '" + payload + "'")
  }

  function tooltipText() {
    var lines = ["Schema — SQLite ER Graph & Query X-Ray"]
    if (root.liveDb && root.dbName !== "") {
      lines.push("Active DB: " + root.dbName + " (" + root.tableCount + " tables" + (root.journalMode !== "" ? (" · " + root.journalMode) : "") + ")")
    } else if (root.tableCount > 0) {
      lines.push("Interactive Sandbox (" + root.tableCount + " tables) + Auto-Discover Local SQLite")
    } else {
      lines.push("Strictly read-only local SQLite ER graph & EXPLAIN debugger")
    }
    if (root.missingFkCount > 0) {
      lines.push("Unindexed foreign keys: " + root.missingFkCount)
    }
    lines.push("Left-click: ER Graph  ·  Right-click: Query X-Ray  ·  Middle: Storage Map")
    return lines.join("\n")
  }

  // Custom 3-node ER diagram glyph (zero icon font required)
  component SchemaGlyph: Item {
    width: 15
    height: 12

    // Connecting lines
    Rectangle {
      x: 4; y: 4; width: 2; height: 4; rotation: -32
      color: root.missingFkCount > 0 ? root.errColor : root.accentColor
      opacity: 0.78
    }
    Rectangle {
      x: 9; y: 4; width: 2; height: 4; rotation: 32
      color: root.accentColor
      opacity: 0.78
    }
    // Top-left table node
    Rectangle {
      x: 0; y: 0; width: 6; height: 4; radius: 1
      color: root.okColor
    }
    // Top-right table node
    Rectangle {
      x: 9; y: 0; width: 6; height: 4; radius: 1
      color: root.accentColor
    }
    // Bottom child table node
    Rectangle {
      x: 4.5; y: 8; width: 6; height: 4; radius: 1
      color: root.missingFkCount > 0 ? root.errColor : root.warnColor
    }
  }

  Row {
    id: hRow
    visible: !root.isVertical
    anchors.centerIn: parent
    spacing: root.wantText ? 6 : 0

    SchemaGlyph {
      anchors.verticalCenter: parent.verticalCenter
    }

    Text {
      visible: root.wantText
      anchors.verticalCenter: parent.verticalCenter
      text: {
        if (root.tableCount > 0 && root.missingFkCount > 0) {
          return "Schema · " + root.tableCount + "t"
        }
        if (root.liveDb && root.tableCount > 0) {
          return "Schema · " + root.tableCount + "t"
        }
        return "Schema"
      }
      textFormat: Text.PlainText
      color: root.liveDb ? root.okColor : root.fg
      opacity: root.liveDb || root.tableCount > 0 ? 1.0 : 0.88
      font.family: bar ? bar.fontFamily : Commons.Style.font.menuFamily
      font.pixelSize: 12
      font.weight: root.liveDb ? Font.Medium : Font.Normal
    }
  }

  Column {
    id: vCol
    visible: root.isVertical
    anchors.centerIn: parent
    spacing: 2

    SchemaGlyph {
      anchors.horizontalCenter: parent.horizontalCenter
    }

    Text {
      visible: root.tableCount > 0
      anchors.horizontalCenter: parent.horizontalCenter
      text: root.tableCount + "t"
      textFormat: Text.PlainText
      color: root.missingFkCount > 0 ? root.errColor : root.accentColor
      font.family: bar ? bar.fontFamily : Commons.Style.font.menuFamily
      font.pixelSize: 9
      font.weight: Font.DemiBold
    }
  }

  MouseArea {
    anchors.fill: parent
    hoverEnabled: true
    acceptedButtons: Qt.LeftButton | Qt.MiddleButton | Qt.RightButton

    onEntered: if (root.bar) root.bar.showTooltip(root, root.tooltipText())
    onExited: if (root.bar) root.bar.hideTooltip(root)

    onClicked: function (mouse) {
      if (mouse.button === Qt.MiddleButton) {
        root.summonPayload("open", "storage")
        return
      }
      if (mouse.button === Qt.RightButton) {
        root.summonPayload("open", "query")
        return
      }
      root.summonPayload("toggle", "")
    }
  }
}
