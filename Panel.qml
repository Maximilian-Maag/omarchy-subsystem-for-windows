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
// glyph has to be recognised. The panel lists the instances the engine reports
// and gives each row its own Edit and Delete control, plus one New machine
// button. Edit and New both open the same settings dialog; it is the only place
// the panel asks for a value, and it hands the result to the engine's own
// `config` / `create` verbs rather than writing a setting itself.
//
// The dialog holds only what takes effect on an instance that already exists:
// RAM, cores, internet, GPU and sound. Disk size and the Windows version are
// read when the disk is created, so offering them for an existing machine would
// advertise a change that never arrives; they are part of the New machine
// dialog and nothing else.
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

  // The listing the panel renders, reachable from a harness so its decisions can
  // be driven against a fixture instead of a host's real VMs.
  readonly property var service: vm

  // The panel's key dispatcher, for the same reason: the suite emits its
  // signals so the handlers below are covered, not just the functions they call.
  readonly property var keys: keyCatcher

  // ── panel state machine ─────────────────────────────────────────────────────
  // list    → j/k move, Space/Enter launches, s stops, Delete asks twice before
  //           removing, e edits, n starts a new machine.
  // edit    → the selected instance's draft; Space changes the field under the
  //           cursor, digits type a number, Enter saves, Escape discards.
  // create  → the same dialog with a name row; Enter creates.
  property int cursor: 0
  property string mode: "list"        // list | edit | create
  property int fieldIndex: 0
  property string pendingRemove: ""
  property string editingName: ""
  property string nameBuffer: ""
  property string numberBuffer: ""
  property string notice: ""

  // The dialog's working copy and the values it opened with, so Save can send
  // only what actually changed and Cancel can drop the rest.
  property var draft: defaultSettings()
  property var original: defaultSettings()

  // The last command the panel asked the engine to run. Kept as state rather
  // than only handed to the process, so the offscreen suite can assert the
  // exact argument list a button produces without spawning anything.
  property var lastCommand: []

  // What was submitted and not yet answered. The engine's exit code decides
  // whether the dialog is gone for good or comes back with the draft, so the
  // panel never claims a save it has not seen succeed.
  property var pendingDraft: null
  property var pendingOriginal: null
  property string pendingName: ""
  property string pendingMode: ""

  readonly property var selected: (vm.instances.length > 0 && cursor >= 0 && cursor < vm.instances.length)
    ? vm.instances[cursor] : null

  // The Windows versions the engine's own catalogue accepts, in the order the
  // dialog cycles them. Only the ones a desktop user picks between.
  readonly property var versions: ["11", "11l", "11e", "10", "10l", "2022", "2019", "tiny11"]

  // One list for both dialogs, so a row renders the same way whichever opened
  // it. `kind` decides what Space does and what the value column shows.
  readonly property var fields: {
    var f = []
    if (mode === "create") f.push({ key: "name", label: "Name", kind: "text" })
    f.push({ key: "ram", label: "RAM", kind: "number", min: 2, max: 64, step: 2, unit: "G" })
    f.push({ key: "cores", label: "Cores", kind: "number", min: 1, max: 32, step: 1, unit: "" })
    if (mode === "create") {
      f.push({ key: "version", label: "Windows", kind: "choice", choices: root.versions })
      f.push({ key: "disk", label: "Disk", kind: "number", min: 16, max: 1024, step: 16, unit: "G" })
    }
    f.push({ key: "internet", label: "Internet", kind: "toggle" })
    f.push({ key: "gpu", label: "GPU", kind: "toggle" })
    f.push({ key: "audio", label: "Sound", kind: "toggle" })
    return f
  }

  readonly property var currentField: (fieldIndex >= 0 && fieldIndex < fields.length)
    ? fields[fieldIndex] : null

  function defaultSettings() {
    return { version: "11", ram: 4, cores: 2, disk: 64, internet: true, gpu: false, audio: false }
  }

  // An instance's listing values back into the draft's shape: "8G" is 8,
  // "on"/"off" is a boolean. Anything unreadable falls back to the default, so
  // a hand-edited instance.conf cannot leave the dialog with a blank field.
  function settingsOf(instance) {
    var out = defaultSettings()
    if (!instance) return out
    function gigabytes(text) {
      var match = String(text || "").match(/^[0-9]{1,4}/)
      return match ? parseInt(match[0], 10) : 0
    }
    var ram = gigabytes(instance.ram)
    var cores = gigabytes(instance.cores)
    var disk = gigabytes(instance.disk)
    if (ram > 0) out.ram = ram
    if (cores > 0) out.cores = cores
    if (disk > 0) out.disk = disk
    if (instance.version) out.version = String(instance.version)
    out.internet = String(instance.internet) !== "off"
    out.gpu = String(instance.gpu) === "on"
    out.audio = String(instance.audio) === "on"
    return out
  }

  function setDraft(key, value) {
    var next = {}
    for (var k in draft) next[k] = draft[k]
    next[key] = value
    draft = next
  }

  // ── dialog lifecycle ───────────────────────────────────────────────────────
  function openEditFor(index) {
    if (index < 0 || index >= vm.instances.length) return
    cursor = index
    openEdit()
  }

  function openEdit() {
    if (!selected) return
    editingName = String(selected.name)
    original = settingsOf(selected)
    draft = settingsOf(selected)
    fieldIndex = 0
    numberBuffer = ""
    pendingRemove = ""
    notice = ""
    mode = "edit"
  }

  function openCreate() {
    original = defaultSettings()
    draft = defaultSettings()
    nameBuffer = ""
    fieldIndex = 0
    numberBuffer = ""
    pendingRemove = ""
    notice = ""
    mode = "create"
  }

  // Escape, Cancel, and the end of a successful save all land here: the dialog
  // is dropped whole so a discarded draft cannot leak into the next machine.
  function closeDialog() {
    mode = "list"
    fieldIndex = 0
    numberBuffer = ""
    editingName = ""
    nameBuffer = ""
    draft = defaultSettings()
    original = defaultSettings()
  }

  // ── the draft under the cursor ─────────────────────────────────────────────
  function moveField(dy) {
    if (fields.length === 0) return
    fieldIndex = (fieldIndex + dy + fields.length) % fields.length
    numberBuffer = ""
  }

  // The digits typed on the row under the cursor, while they are still being
  // typed. Other rows have none, so a half-typed number cannot leak into them.
  function typedDigits(field) {
    if (!field || field.kind !== "number" || !currentField) return ""
    return field.key === currentField.key ? numberBuffer : ""
  }

  function fieldText(field) {
    if (!field) return ""
    if (field.kind === "text") return nameBuffer === "" ? "—" : nameBuffer
    if (field.kind === "toggle") return draft[field.key] ? "On" : "Off"
    var typed = typedDigits(field)
    return (typed !== "" ? typed : String(draft[field.key])) + (field.unit || "")
  }

  // "90" typed into a field that stops at 64 is shown as 90 and refused, not
  // quietly saved as the 9 the first digit happened to produce.
  function invalidNumber() {
    var field = currentField
    if (!field || field.kind !== "number" || numberBuffer === "") return false
    var value = parseInt(numberBuffer, 10)
    return !(value >= field.min && value <= field.max)
  }

  function adjust(dir) {
    var field = currentField
    if (!field || dir === 0) return
    if (field.kind === "choice") {
      var at = field.choices.indexOf(String(draft[field.key]))
      if (at < 0) at = 0
      setDraft(field.key, field.choices[(at + dir + field.choices.length) % field.choices.length])
    } else if (field.kind === "number") {
      var value = Number(draft[field.key]) || field.min
      setDraft(field.key, Math.min(field.max, Math.max(field.min, value + dir * field.step)))
    } else if (field.kind === "toggle") {
      setDraft(field.key, !draft[field.key])
    }
    numberBuffer = ""
  }

  // Space: change the value under the cursor. Typed characters go through
  // typeInto, because a number is faster typed than stepped and a name can only
  // be typed.
  function activateField() {
    var field = currentField
    if (!field) return
    if (field.kind === "toggle") setDraft(field.key, !draft[field.key])
    else if (field.kind === "choice") adjust(1)
    else if (field.kind === "number") adjust(1)
  }

  function typeInto(text) {
    var field = currentField
    if (!field) return
    if (field.kind === "text") {
      if (text === "\b") nameBuffer = nameBuffer.substring(0, nameBuffer.length - 1)
      else if (/^[A-Za-z0-9-]$/.test(text)) nameBuffer = (nameBuffer + text.toLowerCase()).substring(0, 32)
      return
    }
    if (field.kind !== "number") return
    if (text === "\b") {
      // Backspace edits what is on screen. A prefix that is still below the
      // minimum ("1" of a wanted "16") leaves the applied value alone.
      numberBuffer = numberBuffer.substring(0, numberBuffer.length - 1)
      var back = parseInt(numberBuffer, 10)
      if (!isNaN(back) && back >= field.min && back <= field.max) setDraft(field.key, back)
      return
    }
    if (!/^[0-9]$/.test(text)) return
    // The digits are shown as typed and applied only once they are a legal
    // value, so "1" then "6" becomes 16 and "90" stays visible as a mistake.
    numberBuffer = (numberBuffer + text).substring(0, 5)
    var value = parseInt(numberBuffer, 10)
    if (value >= field.min && value <= field.max) setDraft(field.key, value)
  }

  // ── commands ───────────────────────────────────────────────────────────────
  // The engine's own validators are the contract; this mirrors the instance-name
  // rule so a typo is refused in the panel instead of in a polkit prompt.
  function validName(name) {
    return /^[a-z0-9]([a-z0-9-]{0,30}[a-z0-9])?$/.test(name)
  }

  // Only what changed, in the engine's KEY=VALUE spelling.
  function configArgs() {
    var pairs = []
    var keys = ["ram", "cores", "internet", "gpu", "audio"]
    for (var i = 0; i < keys.length; i++) {
      var key = keys[i]
      if (draft[key] === original[key]) continue
      if (key === "ram") pairs.push("ram=" + draft.ram + "G")
      else if (key === "cores") pairs.push("cores=" + draft.cores)
      else pairs.push(key + "=" + (draft[key] ? "on" : "off"))
    }
    return ["config", editingName].concat(pairs)
  }

  function createArgs(name) {
    var args = ["create", name,
                "--version", String(draft.version),
                "--ram", draft.ram + "G",
                "--cores", String(draft.cores),
                "--disk", draft.disk + "G"]
    if (!draft.internet) args.push("--no-internet")
    args.push(draft.gpu ? "--gpu" : "--no-gpu")
    args.push(draft.audio ? "--audio" : "--no-audio")
    return args
  }

  function runEngine(args, onDone) {
    lastCommand = args
    vm.run(args, onDone)
  }

  function submit() {
    var field = currentField
    if (invalidNumber()) {
      notice = field.label + ": " + field.min + "-" + field.max + (field.unit || "")
      return
    }
    if (mode === "create") {
      var name = nameBuffer.trim()
      if (!validName(name)) {
        notice = "Name: 1-32 lowercase letters, digits or hyphens"
        return
      }
      // Built before the dialog drops its draft; the name is already captured.
      var args = createArgs(name)
      rememberPending(name, "create")
      closeDialog()
      notice = "Creating " + name
      runEngine(args, function (code) { root.finishPending(code) })
      return
    }
    if (mode !== "edit") return
    var call = configArgs()
    if (call.length === 2) {
      notice = "No change to save"
      return
    }
    rememberPending(editingName, "edit")
    closeDialog()
    notice = "Saving " + pendingName
    runEngine(call, function (code) { root.finishPending(code) })
  }

  // The draft in flight, so a refusal can hand it back instead of losing it.
  function rememberPending(name, what) {
    pendingName = name
    pendingMode = what
    pendingDraft = draft
    pendingOriginal = original
  }

  // The engine answered. Exit 0 is the only thing that closes a save for good;
  // anything else puts the submitted dialog back with the engine's own message
  // still on the error line.
  function finishPending(code) {
    if (pendingMode === "") return
    var created = pendingMode === "create"
    if (code === 0) {
      notice = created ? "Created " + pendingName : "Saved; restart to apply"
    } else {
      mode = pendingMode
      editingName = created ? "" : pendingName
      nameBuffer = created ? pendingName : ""
      draft = pendingDraft
      original = pendingOriginal
      fieldIndex = 0
      numberBuffer = ""
      notice = created ? "Not created" : "Not saved"
    }
    pendingDraft = null
    pendingOriginal = null
    pendingName = ""
    pendingMode = ""
  }

  // ── list actions ───────────────────────────────────────────────────────────
  function clampCursor() {
    if (vm.instances.length === 0) { cursor = 0; return }
    if (cursor >= vm.instances.length) cursor = vm.instances.length - 1
    if (cursor < 0) cursor = 0
  }

  function moveCursor(dy) {
    if (vm.instances.length === 0) return
    cursor = (cursor + dy + vm.instances.length) % vm.instances.length
    pendingRemove = ""
  }

  function launchSelected() {
    if (!selected) return
    runEngine(["launch", String(selected.name)])
  }

  function stopSelected() {
    if (!selected) return
    if (selected.status !== "running") return
    runEngine(["stop", String(selected.name)])
  }

  // The row's Delete control asks once and then acts: the second press on the
  // same row removes it, and pressing anywhere else cancels the question.
  function askRemoveFor(index, name) {
    cursor = index
    if (pendingRemove === String(name)) { doRemove(); return }
    pendingRemove = String(name)
  }

  function askRemove() {
    if (!selected) return
    askRemoveFor(cursor, String(selected.name))
  }

  function doRemove() {
    if (pendingRemove === "") return
    var name = pendingRemove
    pendingRemove = ""
    runEngine(["remove", name])
  }

  onOpenedChanged: if (opened) {
    vm.refresh()
    clampCursor()
    Qt.callLater(function () { keyCatcher.forceActiveFocus() })
  } else {
    closeDialog()
    pendingRemove = ""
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
    contentWidth: panel.fittedContentWidth(Style.space(400))
    contentHeight: panel.fittedContentHeight(column.implicitHeight, Style.space(520))

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent

      onCloseRequested: {
        if (root.mode !== "list") { root.closeDialog(); return }
        if (root.pendingRemove !== "") { root.pendingRemove = ""; return }
        root.close()
      }
      onMoveRequested: function (dx, dy) {
        if (root.mode !== "list") {
          if (dy !== 0) root.moveField(dy)
          if (dx !== 0) root.adjust(dx)
          return
        }
        if (dx !== 0) root.switchPanel(dx)
        else root.moveCursor(dy)
      }
      // Enter. In a dialog it is the Save/Create button; in the list it is the
      // launch the row click also does.
      onReturnRequested: if (root.mode !== "list") root.submit()
      // Space, and Enter in the list.
      onActivateRequested: {
        if (root.mode === "list") root.launchSelected()
        else root.activateField()
      }
      onDeleteRequested: {
        if (root.mode === "list") root.askRemove()
      }
      onTabRequested: function (direction) {
        if (root.mode === "list") root.switchPanel(direction)
        else root.moveField(direction)
      }
      onTextKey: function (t) {
        if (root.mode !== "list") {
          root.typeInto(t)
          return
        }
        if (root.pendingRemove !== "") {
          if (t === "y" || t === "Y" || t === "r" || t === "R") root.doRemove()
          else root.pendingRemove = ""
          return
        }
        if (t === "s" || t === "S") root.stopSelected()
        else if (t === "r" || t === "R" || t === "x" || t === "X") root.askRemove()
        else if (t === "e" || t === "E") root.openEdit()
        else if (t === "n" || t === "N") root.openCreate()
      }

      Column {
        id: column
        width: parent.width
        spacing: Style.space(10)
        padding: Style.space(12)

        PanelHero {
          width: column.width - column.padding * 2
          title: root.mode === "list"
            ? "Subsystem for Windows"
            : (root.mode === "edit" ? "Settings — " + root.editingName : "New machine")
          meta: {
            if (!vm.installed) return "engine not on PATH"
            if (root.mode !== "list") return "Enter saves · Esc cancels"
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

        // ── the instances ──────────────────────────────────────────────────
        Text {
          textFormat: Text.PlainText
          width: column.width - column.padding * 2
          visible: root.mode === "list" && vm.count === 0
          wrapMode: Text.WordWrap
          text: !vm.installed
            ? "omarchy-subsystem-for-windows is not on PATH. Run ./install.sh in the checkout."
            : "No instances yet. New machine creates one."
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
        }

        Column {
          width: column.width - column.padding * 2
          spacing: Style.space(4)
          visible: root.mode === "list" && vm.count > 0

          Repeater {
            model: vm.instances

            delegate: Rectangle {
              id: row
              required property var modelData
              required property int index

              readonly property bool current: index === root.cursor
              readonly property bool running: modelData.status === "running"
              readonly property bool confirming: root.pendingRemove === String(modelData.name)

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

                Button {
                  text: "Edit"
                  fontSize: Style.font.caption
                  fontFamily: root.fontFamily
                  foreground: root.foreground
                  horizontalPadding: Style.space(8)
                  verticalPadding: Style.space(2)
                  onClicked: root.openEditFor(row.index)
                }

                Button {
                  text: row.confirming ? "Confirm" : "Delete"
                  fontSize: Style.font.caption
                  fontFamily: root.fontFamily
                  foreground: row.confirming ? root.urgent : root.dim
                  horizontalPadding: Style.space(8)
                  verticalPadding: Style.space(2)
                  onClicked: root.askRemoveFor(row.index, String(row.modelData.name))
                }
              }
            }
          }
        }

        RowLayout {
          width: column.width - column.padding * 2
          visible: root.mode === "list"
          spacing: Style.space(8)

          Button {
            text: "New machine"
            fontSize: Style.font.caption
            fontFamily: root.fontFamily
            foreground: root.foreground
            horizontalPadding: Style.space(10)
            verticalPadding: Style.space(4)
            onClicked: root.openCreate()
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
            ? "Remove " + root.pendingRemove + " and its disk? Delete again, or y, confirms; any other key cancels."
            : "Enter launches · s stops · e edits · r removes · n creates"
          color: root.pendingRemove !== "" ? root.urgent : root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
        }

        // ── the settings dialog ────────────────────────────────────────────
        Column {
          width: column.width - column.padding * 2
          spacing: Style.space(4)
          visible: root.mode !== "list"

          Repeater {
            model: root.fields

            delegate: Rectangle {
              id: field
              required property var modelData
              required property int index

              readonly property bool current: index === root.fieldIndex

              width: parent.width
              height: fieldLine.implicitHeight + Style.spacing.rowPaddingX
              radius: Style.cornerRadius
              color: current ? Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.08)
                             : "transparent"

              // Selecting a row changes nothing; only the controls do, so a
              // click that lands on RAM cannot silently add a gigabyte.
              MouseArea {
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: {
                  root.fieldIndex = field.index
                  root.numberBuffer = ""
                }
              }

              RowLayout {
                id: fieldLine
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                anchors.leftMargin: Style.space(10)
                anchors.rightMargin: Style.space(10)
                spacing: Style.space(8)

                Text {
                  textFormat: Text.PlainText
                  Layout.fillWidth: true
                  text: field.modelData.label
                  color: root.foreground
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.body
                  font.weight: field.current ? Font.DemiBold : Font.Normal
                  elide: Text.ElideRight
                }

                Text {
                  textFormat: Text.PlainText
                  visible: field.modelData.kind === "text"
                  text: root.fieldText(field.modelData)
                  color: field.current ? root.foreground : root.dim
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.body
                }

                // A switch is its own button: one press, either direction, by
                // pointer as well as by Space.
                Button {
                  visible: field.modelData.kind === "toggle"
                  text: root.fieldText(field.modelData)
                  fontSize: Style.font.caption
                  fontFamily: root.fontFamily
                  foreground: field.current ? root.foreground : root.dim
                  horizontalPadding: Style.space(8)
                  verticalPadding: Style.space(2)
                  onClicked: {
                    root.fieldIndex = field.index
                    root.numberBuffer = ""
                    root.activateField()
                  }
                }

                // Steppers, so the pointer can go down as well as up; the value
                // between them is what is on screen, including digits mid-entry.
                Button {
                  visible: field.modelData.kind === "number" || field.modelData.kind === "choice"
                  text: "-"
                  fontSize: Style.font.caption
                  fontFamily: root.fontFamily
                  foreground: root.foreground
                  horizontalPadding: Style.space(8)
                  verticalPadding: Style.space(2)
                  onClicked: {
                    root.fieldIndex = field.index
                    root.adjust(-1)
                  }
                }

                Text {
                  textFormat: Text.PlainText
                  visible: field.modelData.kind === "number" || field.modelData.kind === "choice"
                  text: root.fieldText(field.modelData)
                  color: field.current ? root.foreground : root.dim
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.body
                }

                Button {
                  visible: field.modelData.kind === "number" || field.modelData.kind === "choice"
                  text: "+"
                  fontSize: Style.font.caption
                  fontFamily: root.fontFamily
                  foreground: root.foreground
                  horizontalPadding: Style.space(8)
                  verticalPadding: Style.space(2)
                  onClicked: {
                    root.fieldIndex = field.index
                    root.adjust(1)
                  }
                }
              }
            }
          }

          RowLayout {
            width: parent.width
            spacing: Style.space(8)

            Button {
              text: root.mode === "create" ? "Create" : "Save"
              fontSize: Style.font.caption
              fontFamily: root.fontFamily
              foreground: root.foreground
              horizontalPadding: Style.space(10)
              verticalPadding: Style.space(4)
              onClicked: root.submit()
            }

            Button {
              text: "Cancel"
              fontSize: Style.font.caption
              fontFamily: root.fontFamily
              foreground: root.dim
              horizontalPadding: Style.space(10)
              verticalPadding: Style.space(4)
              onClicked: root.closeDialog()
            }
          }
        }

        // What the last attempt said — a refused name, an unchanged draft, a
        // save that needs a restart. It belongs to the dialog as much as to the
        // list, so it is shown in both.
        Text {
          textFormat: Text.PlainText
          width: column.width - column.padding * 2
          visible: root.notice !== ""
          wrapMode: Text.WordWrap
          text: root.notice
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
        }

        Text {
          textFormat: Text.PlainText
          width: column.width - column.padding * 2
          visible: root.mode !== "list"
          wrapMode: Text.WordWrap
          text: "j/k field · Space changes · digits type · Enter saves · Esc cancels"
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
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
