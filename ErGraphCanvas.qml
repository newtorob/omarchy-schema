import QtQuick
import qs.Commons as Commons

// ErGraphCanvas — Interactive draggable SQLite Entity-Relationship node graph.
//
// Renders tables as crisp architectural glass cards connected by curved Bezier
// foreign-key wires:
//   - Gold dot/tag   = Primary Key (PK)
//   - Accent wire    = Indexed Foreign Key (FK)
//   - Dashed rose    = Unindexed Foreign Key (full-table-scan hazard!)
//   - Glowing dots   = Animated query JOIN traversal particles along touched tables
//   - Drag any table card to rearrange live, drag empty canvas or scroll to pan.
Item {
  id: erRoot

  property var tables: []
  property string selectedTableId: ""
  property bool highlightMissingFk: false
  property bool animateJoin: true
  property bool simulateFix: false
  property var queryTouchedTables: []
  property var queryScannedTables: []
  property bool isLightTheme: false

  signal tableSelected(string tableId)

  readonly property color bgColor: Commons.Color.menu.background
  readonly property color fgColor: Commons.Color.menu.text
  readonly property color borderColor: Commons.Color.menu.border
  readonly property color accentColor: Commons.Color.accent
  readonly property color okColor: isLightTheme ? "#15803d" : "#9ece6a"
  readonly property color warnColor: isLightTheme ? "#b45309" : "#e0af68"
  readonly property color errColor: isLightTheme ? "#be123c" : "#f7768e"
  readonly property color fkColor: isLightTheme ? "#7c3aed" : "#bb9af7"
  readonly property string uiFont: Commons.Style.font.menuFamily

  property real panX: 0
  property real panY: 0
  property real animPhase: 0.0
  property var _positions: ({})
  property string _hoverTableId: ""

  onTablesChanged: {
    erRoot.syncDefaultPositions(false)
    erCanvas.requestPaint()
  }
  onSelectedTableIdChanged: erCanvas.requestPaint()
  onHighlightMissingFkChanged: erCanvas.requestPaint()
  onAnimateJoinChanged: erCanvas.requestPaint()
  onSimulateFixChanged: erCanvas.requestPaint()
  onQueryTouchedTablesChanged: erCanvas.requestPaint()
  onQueryScannedTablesChanged: erCanvas.requestPaint()
  onIsLightThemeChanged: erCanvas.requestPaint()
  onPanXChanged: erCanvas.requestPaint()
  onPanYChanged: erCanvas.requestPaint()

  Timer {
    id: flowTimer
    interval: 40
    repeat: true
    running: erRoot.visible && erRoot.animateJoin && erRoot.queryTouchedTables.length >= 2
    onTriggered: {
      erRoot.animPhase = (erRoot.animPhase + 0.018) % 1.0
      erCanvas.requestPaint()
    }
  }

  function syncDefaultPositions(forceReset) {
    var nextPos = forceReset ? ({}) : Object.assign({}, erRoot._positions)
    var list = erRoot.tables || []
    for (var i = 0; i < list.length; i++) {
      var t = list[i]
      if (!t || !t.id) continue
      if (forceReset || !nextPos[t.id]) {
        var dx = (t.x !== undefined) ? Number(t.x) : (32 + (i % 3) * 282)
        var dy = (t.y !== undefined) ? Number(t.y) : (36 + Math.floor(i / 3) * 250)
        nextPos[t.id] = { x: dx, y: dy }
      }
    }
    erRoot._positions = nextPos
    if (forceReset) {
      erRoot.panX = 0
      erRoot.panY = 0
    }
    erCanvas.requestPaint()
  }

  function resetLayout() {
    erRoot.syncDefaultPositions(true)
  }

  function repaint() {
    erCanvas.requestPaint()
  }

  function cardSize(t) {
    var colCount = (t && Array.isArray(t.cols)) ? Math.min(10, t.cols.length) : 0
    var hasExtra = (t && Array.isArray(t.cols) && t.cols.length > 10)
    return {
      w: 232,
      h: 34 + colCount * 24 + (hasExtra ? 20 : 0) + 10
    }
  }

  function posFor(t) {
    if (erRoot._positions && erRoot._positions[t.id]) return erRoot._positions[t.id]
    return { x: Number(t.x || 32), y: Number(t.y || 36) }
  }

  function formatRows(n) {
    var v = Number(n || 0)
    if (v >= 1000000) return (v / 1000000).toFixed(1) + "M"
    if (v >= 1000) return (v / 1000).toFixed(1) + "k"
    return String(Math.round(v))
  }

  function drawRoundedRect(ctx, x, y, w, h, r) {
    var rr = Math.min(r, w / 2, h / 2)
    ctx.beginPath()
    ctx.moveTo(x + rr, y)
    ctx.arcTo(x + w, y, x + w, y + h, rr)
    ctx.arcTo(x + w, y + h, x, y + h, rr)
    ctx.arcTo(x, y + h, x, y, rr)
    ctx.arcTo(x, y, x + w, y, rr)
    ctx.closePath()
  }

  function isInList(arr, name) {
    if (!Array.isArray(arr)) return false
    for (var i = 0; i < arr.length; i++) {
      if (arr[i] === name) return true
    }
    return false
  }

  Canvas {
    id: erCanvas
    anchors.fill: parent
    onWidthChanged: requestPaint()
    onHeightChanged: requestPaint()

    onPaint: {
      var ctx = getContext("2d")
      var W = width
      var H = height
      if (W <= 10 || H <= 10) return

      ctx.reset()
      ctx.clearRect(0, 0, W, H)

      // Subtle architectural blueprint dot-grid background
      ctx.fillStyle = erRoot.isLightTheme ? "rgba(15,23,42,0.03)" : "rgba(10,12,20,0.38)"
      ctx.fillRect(0, 0, W, H)
      ctx.fillStyle = erRoot.isLightTheme ? "rgba(15,23,42,0.09)" : "rgba(122,162,247,0.12)"
      var step = 28
      var ox = ((erRoot.panX % step) + step) % step
      var oy = ((erRoot.panY % step) + step) % step
      for (var gx = ox; gx < W; gx += step) {
        for (var gy = oy; gy < H; gy += step) {
          ctx.fillRect(gx, gy, 1.5, 1.5)
        }
      }

      var list = erRoot.tables || []
      if (list.length === 0) {
        ctx.fillStyle = erRoot.isLightTheme ? "rgba(15,23,42,0.55)" : "rgba(192,202,245,0.55)"
        ctx.font = "13px \"" + erRoot.uiFont + "\", monospace"
        ctx.textAlign = "center"
        ctx.fillText("No tables found in this SQLite database", W / 2, H / 2)
        ctx.textAlign = "start"
        return
      }

      var byId = ({})
      for (var i = 0; i < list.length; i++) byId[list[i].id] = list[i]

      ctx.save()
      ctx.translate(erRoot.panX, erRoot.panY)

      // Step 1: Draw curved luminous Bezier foreign-key wires
      for (var s = 0; s < list.length; s++) {
        var src = list[s]
        var sPos = erRoot.posFor(src)
        var sSz = erRoot.cardSize(src)
        var sCols = Array.isArray(src.cols) ? src.cols : []

        for (var ci = 0; ci < sCols.length; ci++) {
          var col = sCols[ci]
          if (!col || !col.fk || col.fk.indexOf(".") === -1) continue
          var parts = col.fk.split(".")
          var dstName = parts[0]
          var dstColName = parts[1]
          var dst = byId[dstName]
          if (!dst) continue

          var dPos = erRoot.posFor(dst)
          var dSz = erRoot.cardSize(dst)
          var dCols = Array.isArray(dst.cols) ? dst.cols : []
          var dColIdx = 0
          for (var di = 0; di < dCols.length; di++) {
            if (dCols[di].name === dstColName) { dColIdx = di; break }
          }

          var visSrcIdx = Math.min(9, ci)
          var visDstIdx = Math.min(9, dColIdx)
          var sy = sPos.y + 34 + visSrcIdx * 24 + 12
          var dy = dPos.y + 34 + visDstIdx * 24 + 12

          var sameCol = Math.abs(sPos.x - dPos.x) < 120
          var srcIsLeft = (sPos.x + sSz.w / 2) < (dPos.x + dSz.w / 2)
          var sx, dx, cx1, cx2, cy1, cy2
          if (sameCol) {
            // Crisp left-spine C-bracket when parent & child sit in the same column
            sx = sPos.x
            dx = dPos.x
            cx1 = sx - 42
            cx2 = dx - 42
            cy1 = sy
            cy2 = dy
          } else {
            sx = srcIsLeft ? (sPos.x + sSz.w) : sPos.x
            dx = srcIsLeft ? dPos.x : (dPos.x + dSz.w)
            var hDist = Math.abs(dx - sx)
            var ctrl = Math.max(54, hDist * 0.44)
            cx1 = srcIsLeft ? (sx + ctrl) : (sx - ctrl)
            cx2 = srcIsLeft ? (dx - ctrl) : (dx + ctrl)
            // Long skip wire across an intermediate column arcs cleanly underneath
            var skipArc = (hDist > 340 && Math.abs(sy - dy) < 130) ? 148 : 0
            cy1 = sy + skipArc
            cy2 = dy + skipArc
          }

          var isMissing = (!col.indexed) && (!erRoot.simulateFix)
          var isRelated = (src.id === erRoot.selectedTableId || dst.id === erRoot.selectedTableId)
          var onQueryPath = erRoot.animateJoin
            && erRoot.isInList(erRoot.queryTouchedTables, src.id)
            && erRoot.isInList(erRoot.queryTouchedTables, dst.id)
          var isScanHop = onQueryPath && (isMissing || (!erRoot.simulateFix && erRoot.isInList(erRoot.queryScannedTables, src.id)))

          var wireCol = isMissing ? String(erRoot.errColor) : String(erRoot.accentColor)
          if (onQueryPath) wireCol = isScanHop ? String(erRoot.errColor) : String(erRoot.okColor)

          ctx.save()
          ctx.beginPath()
          ctx.moveTo(sx, sy)
          ctx.bezierCurveTo(cx1, cy1, cx2, cy2, dx, dy)

          // Soft glow halo on active query hops or highlighted missing FKs
          if (onQueryPath || (erRoot.highlightMissingFk && isMissing) || isRelated) {
            ctx.strokeStyle = wireCol
            ctx.globalAlpha = onQueryPath ? 0.25 : 0.16
            ctx.lineWidth = onQueryPath ? 9 : 6
            ctx.stroke()
          }

          ctx.globalAlpha = (isRelated || onQueryPath || (erRoot.highlightMissingFk && isMissing)) ? 0.96 : 0.46
          ctx.strokeStyle = wireCol
          ctx.lineWidth = onQueryPath ? 2.8 : (isRelated ? 2.2 : 1.5)
          if (isMissing) ctx.setLineDash([6, 4])
          ctx.stroke()
          ctx.setLineDash([])

          // Port anchor dots
          ctx.globalAlpha = 1.0
          ctx.fillStyle = wireCol
          ctx.beginPath(); ctx.arc(sx, sy, 3.8, 0, Math.PI * 2); ctx.fill()
          ctx.beginPath(); ctx.arc(dx, dy, 3.8, 0, Math.PI * 2); ctx.fill()

          // Animated directional JOIN particle flowing parent -> child
          if (onQueryPath) {
            var u = erRoot.animPhase
            var omt = 1.0 - u
            var px = omt * omt * omt * dx + 3 * omt * omt * u * cx2 + 3 * omt * u * u * cx1 + u * u * u * sx
            var py = omt * omt * omt * dy + 3 * omt * omt * u * cy2 + 3 * omt * u * u * cy1 + u * u * u * sy
            ctx.globalAlpha = 0.32
            ctx.beginPath(); ctx.arc(px, py, 9.5, 0, Math.PI * 2); ctx.fillStyle = wireCol; ctx.fill()
            ctx.globalAlpha = 1.0
            ctx.beginPath(); ctx.arc(px, py, 4.8, 0, Math.PI * 2); ctx.fillStyle = wireCol; ctx.fill()
          }
          ctx.restore()
        }
      }

      // Step 2: Draw Table Cards
      for (var ti = 0; ti < list.length; ti++) {
        var t = list[ti]
        var pos = erRoot.posFor(t)
        var sz = erRoot.cardSize(t)
        var isSel = (t.id === erRoot.selectedTableId)
        var isHov = (t.id === erRoot._hoverTableId)
        var cols = Array.isArray(t.cols) ? t.cols : []

        var hasMissing = false
        for (var m = 0; m < cols.length; m++) {
          if (cols[m].fk && !cols[m].indexed && !erRoot.simulateFix) { hasMissing = true; break }
        }
        var isScanned = erRoot.animateJoin && !erRoot.simulateFix && erRoot.isInList(erRoot.queryScannedTables, t.id)
        var isTouched = erRoot.animateJoin && erRoot.isInList(erRoot.queryTouchedTables, t.id)

        ctx.save()
        // Outer glow for selected or scanned table
        if (isSel || isScanned) {
          erRoot.drawRoundedRect(ctx, pos.x - 2, pos.y - 2, sz.w + 4, sz.h + 4, 12)
          ctx.strokeStyle = isScanned ? String(erRoot.errColor) : String(erRoot.accentColor)
          ctx.globalAlpha = 0.25
          ctx.lineWidth = 4
          ctx.stroke()
          ctx.globalAlpha = 1.0
        }

        erRoot.drawRoundedRect(ctx, pos.x, pos.y, sz.w, sz.h, 10)
        ctx.fillStyle = erRoot.isLightTheme ? "#ffffff" : "#1a1b26"
        ctx.fill()

        ctx.lineWidth = isSel ? 2.2 : (isHov || isScanned || (erRoot.highlightMissingFk && hasMissing) ? 1.8 : 1.1)
        ctx.strokeStyle = isSel
          ? String(erRoot.accentColor)
          : (isScanned || (erRoot.highlightMissingFk && hasMissing)
            ? String(erRoot.errColor)
            : (isTouched ? String(erRoot.okColor) : (erRoot.isLightTheme ? "rgba(15,23,42,0.18)" : "rgba(192,202,245,0.18)")))
        ctx.stroke()

        // Header tint strip
        erRoot.drawRoundedRect(ctx, pos.x + 1, pos.y + 1, sz.w - 2, 30, 9)
        ctx.fillStyle = isSel
          ? (erRoot.isLightTheme ? "rgba(37,99,235,0.09)" : "rgba(122,162,247,0.13)")
          : (isScanned
            ? (erRoot.isLightTheme ? "rgba(190,18,60,0.08)" : "rgba(247,118,142,0.14)")
            : (erRoot.isLightTheme ? "rgba(15,23,42,0.04)" : "rgba(192,202,245,0.05)"))
        ctx.fill()

        ctx.beginPath()
        ctx.moveTo(pos.x, pos.y + 31)
        ctx.lineTo(pos.x + sz.w, pos.y + 31)
        ctx.strokeStyle = erRoot.isLightTheme ? "rgba(15,23,42,0.10)" : "rgba(192,202,245,0.12)"
        ctx.lineWidth = 1
        ctx.stroke()

        // Table name
        var dispName = t.id.length > 18 ? (t.id.slice(0, 17) + "…") : t.id
        ctx.fillStyle = erRoot.isLightTheme ? "#0f172a" : "#e2e8f0"
        ctx.font = "700 13px \"" + erRoot.uiFont + "\", monospace"
        ctx.fillText(dispName, pos.x + 10, pos.y + 20)

        // Live row count pill on top-right
        var rowLbl = (t.rowsEstimated ? "~" : "") + erRoot.formatRows(t.rows)
        ctx.font = "600 11px \"" + erRoot.uiFont + "\", monospace"
        var rw = ctx.measureText(rowLbl).width
        ctx.fillStyle = isScanned ? String(erRoot.errColor) : (erRoot.isLightTheme ? "#475569" : "#9aa5ce")
        ctx.fillText(rowLbl, pos.x + sz.w - rw - 10, pos.y + 20)

        // Columns (up to 10 visible directly on card)
        var maxVis = Math.min(10, cols.length)
        for (var k = 0; k < maxVis; k++) {
          var c = cols[k]
          var cy = pos.y + 34 + k * 24
          var miss = c.fk && !c.indexed && !erRoot.simulateFix

          if (miss) {
            ctx.fillStyle = erRoot.isLightTheme ? "rgba(190,18,60,0.12)" : "rgba(247,118,142,0.18)"
            ctx.fillRect(pos.x + 4, cy + 2, sz.w - 8, 20)
          }

          var dotCol = erRoot.isLightTheme ? "rgba(15,23,42,0.22)" : "rgba(192,202,245,0.22)"
          if (c.pk) dotCol = String(erRoot.warnColor)
          else if (miss) dotCol = String(erRoot.errColor)
          else if (c.fk) dotCol = String(erRoot.accentColor)
          else if (c.indexed) dotCol = String(erRoot.okColor)

          ctx.fillStyle = dotCol
          ctx.beginPath()
          ctx.arc(pos.x + 13, cy + 12, 3.3, 0, Math.PI * 2)
          ctx.fill()

          var colDisp = String(c.name || "")
          if (colDisp.length > 16) colDisp = colDisp.slice(0, 15) + "…"
          ctx.fillStyle = erRoot.isLightTheme ? "#0f172a" : "#d8dee9"
          ctx.font = (c.pk || c.fk ? "600 " : "400 ") + "12px \"" + erRoot.uiFont + "\", monospace"
          ctx.fillText(colDisp, pos.x + 23, cy + 16)

          var tag = miss ? "NO IDX" : (c.pk ? "PK" : (c.fk ? "FK" : String(c.type || "").slice(0, 4)))
          ctx.fillStyle = miss
            ? String(erRoot.errColor)
            : (c.pk ? String(erRoot.warnColor) : (c.fk ? String(erRoot.accentColor) : (erRoot.isLightTheme ? "#64748b" : "#787c99")))
          ctx.font = (miss || c.pk || c.fk ? "700 " : "500 ") + "10px \"" + erRoot.uiFont + "\", monospace"
          var tw = ctx.measureText(tag).width
          ctx.fillText(tag, pos.x + sz.w - tw - 10, cy + 16)
        }

        if (cols.length > 10) {
          ctx.fillStyle = erRoot.isLightTheme ? "#64748b" : "#787c99"
          ctx.font = "10px \"" + erRoot.uiFont + "\", monospace"
          ctx.fillText("+" + (cols.length - 10) + " more columns…", pos.x + 23, pos.y + 34 + 10 * 24 + 12)
        }
        ctx.restore()
      }

      ctx.restore()
    }
  }

  MouseArea {
    id: erMouse
    anchors.fill: parent
    hoverEnabled: true

    property string dragTableId: ""
    property bool panning: false
    property real pressX: 0
    property real pressY: 0
    property real startItemX: 0
    property real startItemY: 0
    property real startPanX: 0
    property real startPanY: 0

    cursorShape: (dragTableId !== "" || panning)
      ? Qt.ClosedHandCursor
      : (erRoot._hoverTableId !== "" ? Qt.PointingHandCursor : Qt.OpenHandCursor)

    function hitTestTable(mx, my) {
      var wx = mx - erRoot.panX
      var wy = my - erRoot.panY
      var list = erRoot.tables || []
      for (var i = list.length - 1; i >= 0; i--) {
        var t = list[i]
        var p = erRoot.posFor(t)
        var sz = erRoot.cardSize(t)
        if (wx >= p.x && wx <= p.x + sz.w && wy >= p.y && wy <= p.y + sz.h) return t
      }
      return null
    }

    onPressed: function (mouse) {
      pressX = mouse.x
      pressY = mouse.y
      var hit = hitTestTable(mouse.x, mouse.y)
      if (hit) {
        dragTableId = hit.id
        panning = false
        var p = erRoot.posFor(hit)
        startItemX = p.x
        startItemY = p.y
        erRoot.tableSelected(hit.id)
      } else {
        dragTableId = ""
        panning = true
        startPanX = erRoot.panX
        startPanY = erRoot.panY
      }
    }

    onPositionChanged: function (mouse) {
      if (dragTableId !== "") {
        var dx = mouse.x - pressX
        var dy = mouse.y - pressY
        var nextPos = Object.assign({}, erRoot._positions)
        nextPos[dragTableId] = {
          x: Math.max(-600, Math.min(2600, startItemX + dx)),
          y: Math.max(-400, Math.min(1800, startItemY + dy))
        }
        erRoot._positions = nextPos
        erCanvas.requestPaint()
        return
      }
      if (panning) {
        erRoot.panX = Math.max(-2200, Math.min(400, startPanX + (mouse.x - pressX)))
        erRoot.panY = Math.max(-1400, Math.min(400, startPanY + (mouse.y - pressY)))
        return
      }
      var h = hitTestTable(mouse.x, mouse.y)
      var nextId = h ? h.id : ""
      if (nextId !== erRoot._hoverTableId) {
        erRoot._hoverTableId = nextId
        erCanvas.requestPaint()
      }
    }

    onReleased: {
      dragTableId = ""
      panning = false
    }

    onExited: {
      if (erRoot._hoverTableId !== "") {
        erRoot._hoverTableId = ""
        erCanvas.requestPaint()
      }
    }

    onWheel: function (wheel) {
      var dx = wheel.angleDelta.x * 0.55
      var dy = wheel.angleDelta.y * 0.55
      if (wheel.modifiers & Qt.ShiftModifier) {
        erRoot.panX = Math.max(-2200, Math.min(400, erRoot.panX + dy))
      } else {
        erRoot.panX = Math.max(-2200, Math.min(400, erRoot.panX + dx))
        erRoot.panY = Math.max(-1400, Math.min(400, erRoot.panY + dy))
      }
      wheel.accepted = true
    }
  }

  // Top-left active Query JOIN Path callout banner (when tracing a query)
  Rectangle {
    visible: erRoot.animateJoin && erRoot.queryTouchedTables.length >= 2
    anchors.left: parent.left
    anchors.top: parent.top
    anchors.margins: 10
    height: 26
    width: traceBannerTxt.implicitWidth + 18
    radius: 7
    color: Qt.rgba(erRoot.bgColor.r, erRoot.bgColor.g, erRoot.bgColor.b, 0.90)
    border.width: 1
    border.color: (!erRoot.simulateFix && erRoot.queryScannedTables.length > 0) ? erRoot.errColor : erRoot.okColor

    Text {
      id: traceBannerTxt
      anchors.centerIn: parent
      text: {
        var pathStr = erRoot.queryTouchedTables.join(" → ")
        if (!erRoot.simulateFix && erRoot.queryScannedTables.length > 0) {
          return "JOIN Path: " + pathStr + "  ·  FULL SCAN on " + erRoot.queryScannedTables.join(", ")
        }
        return "JOIN Path: " + pathStr + "  ·  All hops indexed"
      }
      textFormat: Text.PlainText
      color: (!erRoot.simulateFix && erRoot.queryScannedTables.length > 0) ? erRoot.errColor : erRoot.okColor
      font.family: erRoot.uiFont
      font.pixelSize: 11
      font.weight: Font.DemiBold
    }
  }

  // Bottom-left subtle legend
  Rectangle {
    anchors.left: parent.left
    anchors.bottom: parent.bottom
    anchors.margins: 10
    height: 26
    width: legendTxt.implicitWidth + 18
    radius: 6
    color: Qt.rgba(erRoot.bgColor.r, erRoot.bgColor.g, erRoot.bgColor.b, 0.88)
    border.width: 1
    border.color: Qt.rgba(erRoot.fgColor.r, erRoot.fgColor.g, erRoot.fgColor.b, 0.14)

    Text {
      id: legendTxt
      anchors.centerIn: parent
      text: "Drag any table card  ·  Click to inspect columns, rows & DDL  ·  Dashed rose = missing FK index"
      textFormat: Text.PlainText
      color: Qt.rgba(erRoot.fgColor.r, erRoot.fgColor.g, erRoot.fgColor.b, 0.72)
      font.family: erRoot.uiFont
      font.pixelSize: 11
    }
  }

  // Bottom-right Reset Layout button (visible when panned)
  Rectangle {
    visible: Math.abs(erRoot.panX) > 4 || Math.abs(erRoot.panY) > 4
    anchors.right: parent.right
    anchors.bottom: parent.bottom
    anchors.margins: 10
    height: 26
    width: centerBtnTxt.implicitWidth + 16
    radius: 6
    color: Qt.rgba(erRoot.accentColor.r, erRoot.accentColor.g, erRoot.accentColor.b, 0.22)
    border.width: 1
    border.color: erRoot.accentColor

    Text {
      id: centerBtnTxt
      anchors.centerIn: parent
      text: "Center Graph"
      textFormat: Text.PlainText
      color: erRoot.fgColor
      font.family: erRoot.uiFont
      font.pixelSize: 11
      font.weight: Font.Medium
    }

    MouseArea {
      anchors.fill: parent
      cursorShape: Qt.PointingHandCursor
      onClicked: erRoot.resetLayout()
    }
  }
}
