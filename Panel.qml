import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Ui

// The bar entry point for the Subsystem for Windows engine.
//
// It shows one short label rather than a picture of a window: what matters at a
// glance is whether a VM is up, and a word can be read with magnification where a
// glyph has to be recognised. The panel lists the instances the engine reports and
// drives launch / stop / remove; anything that needs an argument the panel cannot
// ask for politely (a version, RAM, ports) is left to the wizard in a terminal,
// which is a sentence and not a form.
Panel {
  id: root
  moduleName: "maximilian-maag.subsystem-for-windows"
  ipcTarget: "maximilian-maag.subsystem-for-windows"
  manageIpc: false

  readonly property color foreground: bar ? bar.foreground : Color.foreground
  readonly property color urgent: bar ? bar.urgent : Color.urgent
  readonly property color dim: Qt.darker(foreground, 1.55)
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  Service { id: vm }

  // ── panel state machine ─────────────────────────────────────────────────────
  // list → move with j/k, Enter launches, s stops, r asks twice before removing,
  // n types a name for a new instance with the engine's defaults.
  property int cursor: 0
  property string mode: "list"        // list | create
  property string nameBuffer: ""
  property string pendingRemove: ""

  readonly property var selected: (vm.instances.length > 0 && cursor >= 0 && cursor < vm.instances.length)
    ? vm.instances[cursor] : null

  function clampCursor() {
    if (vm.instances.length === 0) { cursor = 0; return }
    if (cursor >= vm.instances.length) cursor = vm.instances.length - 1
    if (cursor < 0) cursor = 0
  }

  function moveCursor(dy) {
    if (vm.instances.length === 0) return
    cursor = (cursor + dy + vm.instances.length) % vm.instances.length
  }

  function launchSelected() {
    if (!selected) return
    vm.run(["launch", String(selected.name)])
  }

  function stopSelected() {
    if (!selected) return
    if (selected.status !== "running") return
    vm.run(["stop", String(selected.name)])
  }

  function askRemove() {
    if (!selected) return
    pendingRemove = String(selected.name)
  }

  function doRemove() {
    if (pendingRemove === "") return
    vm.run(["remove", pendingRemove])
    pendingRemove = ""
  }

  function createInstance() {
    var name = nameBuffer.trim()
    mode = "list"
    nameBuffer = ""
    if (name === "") return
    vm.run(["create", name])
  }

  onOpenedChanged: if (opened) {
    vm.refresh()
    clampCursor()
    Qt.callLater(function () { keyCatcher.forceActiveFocus() })
  }

  Connections {
    target: vm
    function onInstancesChanged() { root.clampCursor() }
  }

  IpcHandler {
    target: root.ipcTarget
    function open(): void { root.open() }
    function close(): void { root.close() }
    function toggle(): void { root.toggle() }
    function refresh(): string { vm.refresh(); return "ok" }
    function status(): string {
      if (!vm.installed) return "engine not installed"
      return vm.count + " instance(s), " + vm.running + " running"
    }
    function launch(name: string): string { vm.run(["launch", name]); return "launched" }
  }

  // ── Bar button ──────────────────────────────────────────────────────────────
  // A word, not a glyph: "VM" and the number running is readable with magnification,
  // and it keeps the same width whether or not anything is up.
  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: vm.running > 0 ? "VM " + vm.running : "VM"
    fontSize: Style.font.body
    foreground: vm.running > 0 ? root.barForeground : Qt.darker(root.barForeground, 1.6)
    tooltipText: vm.running > 0
      ? vm.running + " of " + vm.count + " instance(s) running"
      : (vm.count + " instance(s), none running")
    onPressed: function (buttonCode) {
      if (buttonCode === Qt.RightButton) {
        root.close()
        Quickshell.execDetached(["uwsm-app", "--", "foot", "-e",
          "omarchy-subsystem-for-windows", "install"])
      } else {
        root.toggle()
      }
    }
  }

  // ── Panel ───────────────────────────────────────────────────────────────────
  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(360))
    contentHeight: panel.fittedContentHeight(column.implicitHeight, Style.space(420))

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent

      onCloseRequested: {
        if (root.mode === "create") { root.mode = "list"; root.nameBuffer = ""; return }
        if (root.pendingRemove !== "") { root.pendingRemove = ""; return }
        root.close()
      }
      onMoveRequested: function (dx, dy) {
        if (root.mode === "create") return
        if (dx !== 0) root.switchPanel(dx)
        else root.moveCursor(dy)
      }
      onActivateRequested: {
        if (root.mode === "create") root.createInstance()
        else root.launchSelected()
      }
      onDeleteRequested: root.askRemove()
      onTabRequested: function (direction) { root.switchPanel(direction) }
      onTextKey: function (t) {
        if (root.mode === "create") {
          if (t.length === 1 && /[A-Za-z0-9_-]/.test(t)) root.nameBuffer += t
          return
        }
        if (root.pendingRemove !== "") {
          if (t === "y" || t === "Y" || t === "r" || t === "R") root.doRemove()
          else root.pendingRemove = ""
          return
        }
        if (t === "s" || t === "S") root.stopSelected()
        else if (t === "r" || t === "R" || t === "x" || t === "X") root.askRemove()
        else if (t === "n" || t === "N") { root.mode = "create"; root.nameBuffer = "" }
        else if (t === "c" || t === "C") {
          root.close()
          Quickshell.execDetached(["uwsm-app", "--", "foot", "-e",
            "omarchy-subsystem-for-windows", "create", "--help"])
        }
      }

      Column {
        id: column
        width: parent.width
        spacing: Style.space(10)
        padding: Style.space(12)

        PanelHero {
          width: column.width - column.padding * 2
          title: "Subsystem for Windows"
          meta: {
            if (!vm.installed) return "engine not on PATH"
            if (vm.count === 0) return "no instances"
            return vm.count + (vm.count === 1 ? " instance" : " instances") +
                   (vm.running > 0 ? " — " + vm.running + " running" : "")
          }
          foreground: root.foreground
          fontFamily: root.fontFamily
        }

        PanelSeparator {
          foreground: root.foreground
          width: column.width - column.padding * 2
        }

        // Empty list, no engine, or the instances themselves: three states that
        // must not look alike, because only one of them means "press n".
        Text {
          textFormat: Text.PlainText
          width: column.width - column.padding * 2
          visible: vm.count === 0
          wrapMode: Text.WordWrap
          text: !vm.installed
            ? "omarchy-subsystem-for-windows is not on PATH. Run ./install.sh in the checkout."
            : "No instances yet. Press n to create one with the engine's defaults."
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
        }

        Column {
          width: column.width - column.padding * 2
          spacing: Style.space(4)
          visible: vm.count > 0

          Repeater {
            model: vm.instances

            delegate: Rectangle {
              id: row
              required property var modelData
              required property int index

              readonly property bool current: index === root.cursor
              readonly property bool running: modelData.status === "running"

              width: parent.width
              height: line.implicitHeight + Style.spacing.rowPaddingX
              radius: Style.cornerRadius
              color: current ? Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.08)
                             : "transparent"

              MouseArea {
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: { root.cursor = row.index; root.launchSelected() }
              }

              RowLayout {
                id: line
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                anchors.leftMargin: Style.space(10)
                anchors.rightMargin: Style.space(10)
                spacing: Style.space(8)

                Rectangle {
                  width: Style.space(6)
                  height: width
                  radius: width / 2
                  Layout.alignment: Qt.AlignVCenter
                  color: row.running ? root.foreground : root.dim
                }

                Text {
                  textFormat: Text.PlainText
                  Layout.fillWidth: true
                  text: String(row.modelData.name)
                  color: root.foreground
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.body
                  font.weight: row.current ? Font.DemiBold : Font.Normal
                  elide: Text.ElideRight
                }

                Text {
                  textFormat: Text.PlainText
                  text: String(row.modelData.status)
                  color: row.running ? root.foreground : root.dim
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                }

                Text {
                  textFormat: Text.PlainText
                  text: "RDP " + String(row.modelData.rdpPort)
                  color: root.dim
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                }
              }
            }
          }
        }

        // The line that says what the keys do — the panel has no icons to explain
        // itself, so it says it in words.
        Text {
          textFormat: Text.PlainText
          width: column.width - column.padding * 2
          visible: root.mode === "list" && vm.count > 0
          wrapMode: Text.WordWrap
          text: root.pendingRemove !== ""
            ? "Remove " + root.pendingRemove + " and its disk? r or y to confirm, any other key to cancel."
            : "Enter launches · s stops · r removes · n creates · c opens create --help"
          color: root.pendingRemove !== "" ? root.urgent : root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
        }

        Text {
          textFormat: Text.PlainText
          width: column.width - column.padding * 2
          visible: root.mode === "create"
          text: "New instance name: " + (root.nameBuffer === "" ? "—" : root.nameBuffer)
          color: root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
          wrapMode: Text.WordWrap
        }

        Text {
          textFormat: Text.PlainText
          width: column.width - column.padding * 2
          visible: vm.lastError !== ""
          wrapMode: Text.WordWrap
          text: vm.lastError
          color: root.urgent
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
        }
      }
    }
  }
}
