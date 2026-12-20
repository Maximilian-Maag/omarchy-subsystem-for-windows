import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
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

  // Qualified through the alias on purpose: Qt 6.12 (Omarchy 4.5 / 4.6+) adds a
  // QtQuick.Color value type that shadows a bare `Color` palette lookup, so the
  // fallback would resolve against the wrong type and the label would lose its
  // theme colour (marketplace check: qt612-unqualified-color).
  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property color urgent: bar ? bar.urgent : Commons.Color.urgent
  readonly property color dim: Qt.darker(foreground, 1.55)
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family
  // Omarchy 4.5 / 4.6 can put the bar on a left or right edge, where a slot is one
  // icon wide instead of one line high. `qs.Ui`'s Panel is a popup base and does not
  // lift this off the host the way `BarWidget` does, so the panel asks its bar.
  readonly property bool vertical: bar ? bar.vertical : false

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
  // list    → j/k move, Space/Enter starts, s stops, t restarts, Delete asks for
  //           the machine's name to be typed before removing, e edits, n starts
  //           a new machine.
  // edit    → the selected instance's draft; Space changes the field under the
  //           cursor, digits type a number, Enter saves, Escape discards.
  // create  → the same dialog with a name row; Enter creates.
  // confirm → the machine's own name has to be typed into a field; Enter then
  //           removes it, Escape leaves it alone.
  property int cursor: 0
  // Set while Enter's return signal is being handled; the activate that the
  // catcher sends in the same press then drops itself. closeDialog() clears it
  // so the flag cannot outlive the press that set it.
  property bool enterHandled: false
  property string mode: "list"        // list | edit | create | exe | confirm
  // The program a double-clicked .exe handed to the panel: it is a Windows
  // program, so the panel asks which machine runs it instead of trying to
  // execute it here.
  property string exePath: ""
  property string exeName: ""
  readonly property bool inList: mode === "list" || mode === "exe"
  readonly property bool inDialog: mode === "edit" || mode === "create"
  readonly property bool inConfirm: mode === "confirm"
  property int fieldIndex: 0
  property string pendingRemove: ""
  property string editingName: ""
  // Nerd Font glyphs (Material Design icon names after each). A private-use
  // character above U+FFFF cannot be written as \uXXXX in QML — "\uf012c" is
  // U+F012 plus a literal "c" — so they are built from their code points.
  readonly property string iconEdit: String.fromCodePoint(0xF03EB)      // md-pencil
  readonly property string iconRemove: String.fromCodePoint(0xF0A79)   // md-trash-can
  readonly property string iconAdd: String.fromCodePoint(0xF0415)      // md-plus
  readonly property string iconMinus: String.fromCodePoint(0xF0374)    // md-minus
  readonly property string iconSave: String.fromCodePoint(0xF012C)     // md-check
  readonly property string iconCancel: String.fromCodePoint(0xF0156)   // md-close
  readonly property string iconStart: String.fromCodePoint(0xF040A)    // md-play
  readonly property string iconStop: String.fromCodePoint(0xF04DB)     // md-stop
  readonly property string iconRestart: String.fromCodePoint(0xF0709)  // md-restart
  readonly property string iconConnect: String.fromCodePoint(0xF08B9)  // md-remote-desktop
  readonly property string iconWindows: String.fromCodePoint(0xF05B3)  // md-microsoft-windows
  readonly property string iconRunning: String.fromCodePoint(0xF0379)  // md-monitor
  readonly property string iconStopped: String.fromCodePoint(0xF0408)  // md-pause
  readonly property string iconName: String.fromCodePoint(0xF04F9)     // md-tag
  readonly property string iconRam: String.fromCodePoint(0xF035B)      // md-memory
  readonly property string iconCores: String.fromCodePoint(0xF0638)    // md-cpu-64-bit
  readonly property string iconDisk: String.fromCodePoint(0xF02CA)     // md-harddisk
  readonly property string iconNetwork: String.fromCodePoint(0xF059F)  // md-web
  readonly property string iconGpu: String.fromCodePoint(0xF08AE)      // md-expansion-card
  readonly property string iconSound: String.fromCodePoint(0xF057E)    // md-volume-high
  readonly property string iconDownload: String.fromCodePoint(0xF01DA) // md-download

  // What the bar label says: the Windows mark, and the count of instances running.
  // A horizontal bar has room for both on one line; a vertical slot is one icon
  // wide, so the count goes underneath the mark instead of overflowing the bar.
  // `isVertical` is a parameter rather than `root.vertical` so the offscreen suite
  // can check both layouts without a compositor that owns a bar.
  function barLabel(running, isVertical) {
    if (running <= 0) return iconWindows
    return isVertical ? iconWindows + "\n" + running : iconWindows + " " + running
  }

  // A running container is not a booted guest. Until the engine says the phase
  // is over, the machine is still downloading the ISO image or installing
  // Windows; it must not count as ready or offer Connect.
  function booting(inst) {
    return !!inst && String(inst.status) === "running" && String(inst.phase || "") !== ""
  }

  function readyCount() {
    var n = 0
    for (var i = 0; i < vm.instances.length; i++)
      if (String(vm.instances[i].status) === "running" && !booting(vm.instances[i])) n++
    return n
  }

  function preparingCount() {
    var n = 0
    for (var i = 0; i < vm.instances.length; i++)
      if (booting(vm.instances[i])) n++
    return n
  }

  function phaseText(inst) {
    if (!booting(inst)) return ""
    var phase = String(inst.phase || "")
    var word = phase === "downloading" ? "Downloading"
             : phase === "installing" ? "Installing"
             : phase === "starting" ? "Starting" : "Preparing"
    var detail = String(inst.progressText || "")
    if (detail === "" && inst.progress !== null && inst.progress !== undefined)
      detail = String(Math.floor(Number(inst.progress))) + "%"
    return word + (detail !== "" ? " " + detail : "")
  }

  // -1 means the engine could not compute a percentage (the single-connection
  // fallback only reports bytes); the row then animates an indeterminate bar.
  function progressFraction(inst) {
    if (!inst || inst.progress === null || inst.progress === undefined || inst.progress === "")
      return -1
    var value = Number(inst.progress)
    if (isNaN(value)) return -1
    return Math.max(0, Math.min(100, value))
  }

  property string nameBuffer: ""
  property string numberBuffer: ""
  // True while the name field owns the keys. The panel's dispatcher is blocked
  // then, so the letters it uses as shortcuts are typed into the name instead.
  // `nameEditing` is the intent, `nameFocused` the fact: if the field never got
  // the keyboard (an inactive window, a compositor that did not hand it over)
  // the panel keeps its own keys instead of eating every key press.
  property bool nameEditing: false
  property bool nameFocused: false
  // The delete confirmation's field, kept apart from the create dialog's name
  // field so one dialog's typing cannot appear in the other. Same intent/fact
  // split: `confirmEditing` is what the panel meant, `confirmFocused` what the
  // keyboard actually did.
  property string confirmText: ""
  property bool confirmEditing: false
  property bool confirmFocused: false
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
  property int pendingToken: 0

  readonly property var selected: (vm.instances.length > 0 && cursor >= 0 && cursor < vm.instances.length)
    ? vm.instances[cursor] : null

  // The Windows versions the engine's own catalogue accepts, in the order the
  // dialog cycles them. Only the ones a desktop user picks between.
  readonly property var versions: ["11", "11l", "11e", "10", "10l", "2022", "2019", "tiny11"]

  // One list for both dialogs, so a row renders the same way whichever opened
  // it. `kind` decides what Space does and what the value column shows.
  readonly property var fields: {
    var f = []
    if (mode === "create") f.push({ key: "name", label: "Name", kind: "text", icon: root.iconName })
    f.push({ key: "ram", label: "RAM", kind: "number", min: 2, max: 64, step: 2, unit: "G", icon: root.iconRam })
    f.push({ key: "cores", label: "Cores", kind: "number", min: 1, max: 32, step: 1, unit: "", icon: root.iconCores })
    if (mode === "create") {
      f.push({ key: "version", label: "Windows", kind: "choice", choices: root.versions, icon: root.iconWindows })
      f.push({ key: "disk", label: "Disk", kind: "number", min: 16, max: 1024, step: 16, unit: "G", icon: root.iconDisk })
    }
    f.push({ key: "internet", label: "Internet", kind: "toggle", icon: root.iconNetwork })
    f.push({ key: "gpu", label: "GPU", kind: "toggle", icon: root.iconGpu })
    f.push({ key: "audio", label: "Sound", kind: "toggle", icon: root.iconSound })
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
    nameEditing = false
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
    // The name is the first thing a new machine needs, so the field takes the
    // keys as soon as the dialog exists.
    nameEditing = true
    Qt.callLater(function () { root.focusNameField() })
  }

  // Ask the editor for the keyboard rather than trusting the delegate's focus
  // binding: a panel opened from the bar hands focus over a mapped surface, and
  // this runs after the dialog's rows exist.
  function focusNameField() {
    if (mode !== "create" || fieldRows.count === 0) return
    var row = fieldRows.itemAt(0)
    if (row && row.editor) row.editor.forceActiveFocus()
  }

  // The field reports what was typed; it is the TextField's text, already
  // edited, so nothing here builds a name out of single key presses.
  function nameTyped(text) {
    nameBuffer = String(text).substring(0, 32)
  }

  // Tab out of the name field and back to the panel's own cursor, so j/k walks
  // the settings again instead of typing letters into the name.
  function leaveName(direction) {
    nameEditing = false
    nameFocused = false
    keyCatcher.forceActiveFocus()
    moveField(direction)
  }

  // Escape, Cancel, and the end of a successful save all land here: the dialog
  // is dropped whole so a discarded draft cannot leak into the next machine.
  function closeDialog() {
    mode = "list"
    exePath = ""
    exeName = ""
    fieldIndex = 0
    numberBuffer = ""
    nameEditing = false
    nameFocused = false
    editingName = ""
    nameBuffer = ""
    // The confirmation is part of the dialog: the name, and what was typed
    // against it, go with it, so a second removal starts from an empty field
    // rather than accepting the previous machine's name.
    pendingRemove = ""
    confirmText = ""
    confirmEditing = false
    confirmFocused = false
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

  // Digits only: a name is typed into a real editor, and a switch or a version
  // is not typed at all.
  function typeInto(text) {
    var field = currentField
    if (!field || field.kind !== "number") return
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

  // One command at a time. The engine's privileged half waits in pkexec for an
  // authorization prompt, and a second command started meanwhile would replace
  // the first one's command while its process is still alive — the second press
  // would then look like nothing at all. Say whose turn it is instead.
  function runEngine(args, onDone) {
    if (vm.busy) {
      notice = "Waiting for " + (vm.progress !== "" ? vm.progress : lastCommand.join(" "))
      return false
    }
    lastCommand = args
    return vm.run(args, onDone)
  }

  function submit() {
    // The confirmation has no settings to validate: the only thing that can be
    // submitted is the name, and doRemove compares it.
    if (mode === "confirm") {
      doRemove()
      return
    }
    var field = currentField
    if (invalidNumber()) {
      notice = field.label + ": " + field.min + "-" + field.max + (field.unit || "")
      return
    }
    if (mode === "create") {
      // The engine's names are lowercase; typing "Work" here is not an error,
      // it is a capital that is not part of the name.
      var name = nameBuffer.trim().toLowerCase()
      if (!validName(name)) {
        notice = "Name: 1-32 lowercase letters, digits or hyphens"
        return
      }
      // Built before the dialog drops its draft; the name is already captured.
      var args = createArgs(name)
      var token = vm.actionToken + 1
      // Only a command that actually started has a draft in flight: a second
      // press while the first request runs must not leave a pending create that
      // the first request's completion would then consume.
      if (!runEngine(args, function (code) { root.finishPending(code, token) })) return
      rememberPending(name, "create", token)
      closeDialog()
      notice = "Creating " + name
      return
    }
    if (mode !== "edit") return
    var call = configArgs()
    if (call.length === 2) {
      notice = "No change to save"
      return
    }
    var token = vm.actionToken + 1
    if (!runEngine(call, function (code) { root.finishPending(code, token) })) return
    rememberPending(editingName, "edit", token)
    closeDialog()
    notice = "Saving " + pendingName
  }

  // The draft in flight, so a refusal can hand it back instead of losing it.
  // Its token is the one the engine request was started with; a completion that
  // arrives for any other token is not about this draft and is dropped.
  function rememberPending(name, what, token) {
    pendingName = name
    pendingMode = what
    pendingDraft = draft
    pendingOriginal = original
    pendingToken = token
  }

  // The engine answered. Exit 0 is the only thing that closes a save for good;
  // anything else puts the submitted dialog back with the engine's own message
  // still on the error line.
  function finishPending(code, token) {
    if (pendingMode === "") return
    if (token !== undefined && token !== pendingToken) return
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

  // A digit jumps straight to that row, so a machine can be picked without
  // counting how many j presses it is away. Out-of-range digits do nothing
  // rather than wrap onto a machine the user did not name.
  function selectRow(index) {
    if (index < 0 || index >= vm.instances.length) return
    cursor = index
    pendingRemove = ""
  }

  function launchSelected() {
    if (!selected) return
    runEngine(["launch", String(selected.name)])
  }

  // The row controls and the keys go through the same three calls, so a column
  // of icons cannot drift from what `s` and `t` do.
  function startRow(index) {
    var inst = vm.instances[index]
    if (!inst) return
    cursor = index
    // No notice: the launch stays alive for the whole RDP session, so anything
    // written here would sit on screen until the window closes.
    runEngine(["launch", String(inst.name)], function (code) {
      if (code !== 0) notice = "Could not start " + inst.name
      vm.refresh()
    })
  }

  // Connecting to a VM that is already up is the same engine call as starting
  // one: launch starts it if needed and then opens the session.
  function connectRow(index) {
    if (!vm.instances[index]) return
    startRow(index)
  }

  function stopRow(index) {
    var inst = vm.instances[index]
    if (!inst || String(inst.status) !== "running") return
    cursor = index
    notice = "Stopping " + inst.name
    runEngine(["stop", String(inst.name)], function (code) {
      notice = code === 0 ? "Stopped " + inst.name : "Could not stop " + inst.name
      vm.refresh()
    })
  }

  function restartRow(index) {
    var inst = vm.instances[index]
    if (!inst) return
    cursor = index
    notice = "Restarting " + inst.name
    runEngine(["relaunch", String(inst.name)], function (code) {
      notice = code === 0 ? "" : "Could not restart " + inst.name
      vm.refresh()
    })
  }

  function startSelected() {
    if (!selected) return
    startRow(cursor)
  }

  // The output this copy of the widget is drawn on. Empty offscreen or before
  // its bar window exists.
  readonly property string barScreenName: {
    var window = root.QsWindow ? root.QsWindow.window : null
    var screen = window ? window.screen : null
    return screen ? String(screen.name || "") : ""
  }

  // The bar builds one copy of this widget per monitor, and the shell's IPC
  // reaches only the first copy that claimed the target (ShellIpc /
  // IpcRegistry) — not the output the user is on. This picks the copy drawn on
  // `screenName` that has `method`, so a request can be handed to it. Pure on
  // purpose: the harness checks it with stand-in copies.
  function barCopyOnScreen(widgets, screenName, method) {
    var name = String(screenName || "")
    var fn = String(method || "openExeHere")
    if (name === "" || !widgets) return null
    for (var i = 0; i < widgets.length; i++) {
      var copy = widgets[i]
      if (copy && typeof copy[fn] === "function" && String(copy.barScreenName) === name)
        return copy
    }
    return null
  }

  // The copy on Hyprland's focused output, where the file manager window that
  // launched a .exe sits. Null when there is no bar, no focused monitor or no
  // matching copy; the caller then keeps the request on this copy.
  function focusedBarCopy(method) {
    if (!root.bar || typeof root.bar.moduleWidgets !== "function") return null
    var focused = Hyprland.focusedMonitor ? String(Hyprland.focusedMonitor.name || "") : ""
    return root.barCopyOnScreen(root.bar.moduleWidgets(root.moduleName), focused, method)
  }

  // The copy whose panel is open, preferring the focused monitor's. A panel
  // opened by an openExe that moved to another monitor's copy is not the
  // receiving one, so close has to find it rather than ask this copy.
  function openBarCopy() {
    if (!root.bar || typeof root.bar.moduleWidgets !== "function") return null
    var widgets = root.bar.moduleWidgets(root.moduleName)
    var focused = Hyprland.focusedMonitor ? String(Hyprland.focusedMonitor.name || "") : ""
    var fallback = null
    for (var i = 0; i < widgets.length; i++) {
      var copy = widgets[i]
      if (!copy || typeof copy.closeHere !== "function" || copy.opened !== true) continue
      if (String(copy.barScreenName) === focused) return copy
      if (!fallback) fallback = copy
    }
    return fallback
  }

  // ── a Windows program handed over by a double click ────────────────────────
  function openExe(path) {
    exePath = String(path || "")
    if (exePath === "") return
    var parts = exePath.split("/")
    exeName = parts[parts.length - 1]
    mode = "exe"
    cursor = 0
    pendingRemove = ""
    notice = ""
    vm.refresh()
  }

  // What the IPC answers run on the copy they were handed to: the panel's own
  // open/close, the new-machine dialog, and the .exe picker.
  function openHere() { root.open() }
  function closeHere() { root.close() }
  function toggleHere() { root.toggle() }
  function newMachineHere() { root.open(); root.openCreate(); return "create" }
  function openExeHere(path) {
    root.open()
    root.openExe(path)
    return root.mode === "exe" ? "exe" : "ignored"
  }

  // The engine stages the file in the instance's shared folder and starts it as
  // the RDP session's alternate shell, so the program opens on that machine and
  // never on this one.
  function runExe(index) {
    var inst = vm.instances[index]
    if (!inst || exePath === "") return
    cursor = index
    notice = "Starting " + exeName + " on " + inst.name
    runEngine(["--install", exePath, "--instance", String(inst.name)], function (code) {
      notice = code === 0 ? "" : "Could not run " + exeName + " on " + inst.name
      if (code === 0) { mode = "list"; if (root.opened) root.close() }
      vm.refresh()
    })
  }

  function restartSelected() {
    if (!selected) return
    restartRow(cursor)
  }

  function stopSelected() {
    if (!selected) return
    if (selected.status !== "running") return
    runEngine(["stop", String(selected.name)])
  }

  // Deleting takes the machine's own name, typed. A press that lands on the bin
  // by accident — a double click, a pointer that bounced — has to become a
  // decision: the panel asks for the name and refuses anything but that name, so
  // the cheap gesture cannot destroy a disk. The two-press confirmation this
  // replaces was satisfied by the two clicks of one double click.
  function askRemoveFor(index, name) {
    cursor = index
    pendingRemove = String(name)
    confirmText = ""
    confirmEditing = true
    notice = ""
    mode = "confirm"
    // Ask the editor for the keyboard rather than trusting a focus binding: the
    // dialog's field does not exist yet at this line.
    Qt.callLater(function () { root.focusConfirmField() })
  }

  function askRemove() {
    if (!selected) return
    askRemoveFor(cursor, String(selected.name))
  }

  function focusConfirmField() {
    if (mode !== "confirm") return
    confirmField.forceActiveFocus()
  }

  // The field reports the whole text, already edited by Qt, so a name that
  // contains j, k, h, l or x — letters the panel uses as shortcuts — is no
  // different from any other.
  function confirmTyped(text) {
    confirmText = String(text)
  }

  // The panel has no terminal for the engine's own gum prompt, so it passes
  // --yes; the typed name is the confirmation that stands in for it.
  function doRemove() {
    if (pendingRemove === "") return
    if (confirmText !== pendingRemove) {
      notice = "Typed name does not match"
      return
    }
    var name = pendingRemove
    closeDialog()
    notice = "Removing " + name
    runEngine(["remove", "--yes", name], function (code) {
      notice = code === 0 ? "Removed " + name : "Could not remove " + name
      if (code === 0) vm.refresh()
    })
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
    // The shell's IPC reaches one bar copy of this widget, not the copy on the
    // monitor the user is looking at. open/close/toggle and the dialogs move to
    // the focused copy, and close finds whichever copy is open.
    function open(): void {
      var copy = root.focusedBarCopy("openHere")
      if (copy && copy !== root) copy.openHere()
      else root.openHere()
    }
    function close(): void {
      var copy = root.openBarCopy()
      if (copy && copy !== root) copy.closeHere()
      else root.closeHere()
    }
    function toggle(): void {
      var target = root.openBarCopy()
      if (!target) target = root.focusedBarCopy("toggleHere")
      if (target && target !== root) target.toggleHere()
      else root.toggleHere()
    }
    function refresh(): string { vm.refresh(); return "ok" }
    function status(): string {
      if (!vm.installed) return "engine not installed"
      var preparing = root.preparingCount()
      return vm.count + " instance(s), " + root.readyCount() + " running" +
        (preparing > 0 ? ", " + preparing + " preparing" : "")
    }
    // The panel's own serialisation applies here too: a launch asked for while
    // another command runs is refused rather than queued behind a call the
    // caller cannot see the end of.
    function launch(name: string): string {
      return root.runEngine(["launch", String(name)]) ? "launched" : "busy"
    }
    // Open the new-machine dialog from outside, for a keybinding or a script.
    function newMachine(): string {
      var copy = root.focusedBarCopy("newMachineHere")
      if (copy && copy !== root) return copy.newMachineHere()
      return root.newMachineHere()
    }
    // A .exe the desktop handed over: ask which machine runs it. The argument
    // comes from the .desktop entry, so it is a path, not an argv list. The
    // picker drops down on the focused monitor, over the file manager's screen.
    function openExe(path: string): string {
      var copy = root.focusedBarCopy("openExeHere")
      if (copy && copy !== root) return copy.openExeHere(path)
      return root.openExeHere(path)
    }
    // What the panel is showing and holding, for a script or a person checking
    // it from outside without reading the screen.
    function state(): string {
      return JSON.stringify({
        mode: root.mode, cursor: root.cursor, field: root.fieldIndex,
        name: root.nameBuffer, pending: root.pendingRemove, typed: root.confirmText,
        notice: root.notice, draft: root.draft, last: root.lastCommand,
        busy: vm.busy, progress: vm.progress,
        open: root.opened, nameEditing: root.nameEditing, nameFocused: root.nameFocused,
        confirmEditing: root.confirmEditing, confirmFocused: root.confirmFocused
      })
    }
  }

  // ── Bar button ──────────────────────────────────────────────────────────────
  // The Windows mark, and the number running beside it. The count is the part
  // that changes state, so it stays a digit; the tooltip carries the words.
  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.barLabel(root.readyCount(), root.vertical)
    fontSize: Style.font.body
    foreground: root.readyCount() > 0 ? root.barForeground : Qt.darker(root.barForeground, 1.6)
    tooltipText: {
      var ready = root.readyCount()
      var preparing = root.preparingCount()
      if (ready === 0 && preparing === 0)
        return vm.count + (vm.count === 1 ? " instance" : " instances") + ", none running"
      var out = ready > 0 ? ready + " running" : ""
      if (preparing > 0) out += (out !== "" ? ", " : "") + preparing + " preparing"
      return out + " of " + vm.count + " instance(s)"
    }
    onPressed: function (buttonCode) {
      if (buttonCode === Qt.RightButton) {
        root.close()
        Quickshell.execDetached(["uwsm-app", "--", "foot", "-e",
          "osw", "install"])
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

      // A dialog's text field owns its keys: while it holds the cursor the panel
      // must not read j/k/h/l/x as shortcuts or Enter as Save. Same for the
      // delete confirmation's field, which the panel opened on purpose.
      blocked: (root.nameEditing && root.nameFocused)
               || (root.confirmEditing && root.confirmFocused)

      onCloseRequested: {
        if (root.mode === "exe") { root.closeDialog(); root.close(); return }
        if (root.mode !== "list") { root.closeDialog(); return }
        root.close()
      }
      onMoveRequested: function (dx, dy) {
        // The confirmation has one field and no settings behind it; a direction
        // key must not walk a hidden dialog.
        if (root.inConfirm) return
        if (!root.inList) {
          if (dy !== 0) root.moveField(dy)
          if (dx !== 0) root.adjust(dx)
          return
        }
        if (dx !== 0) root.switchPanel(dx)
        else root.moveCursor(dy)
      }
      // Enter. In a dialog it is the Save/Create button; on a program's machine
      // list it runs the program. The catcher sends Enter as both return and
      // activate (so that Enter in the list reaches the row, where the action
      // is), which would make one press save and then toggle the field it just
      // closed, or launch a machine the save had nothing to do with; the flag
      // marks the press as spent so the second signal is dropped.
      onReturnRequested: {
        if (root.mode === "exe") {
          root.enterHandled = true
          root.runExe(root.cursor)
        } else if (root.mode !== "list") {
          root.enterHandled = true
          root.submit()
        }
      }
      // Space, and Enter in the list.
      onActivateRequested: {
        if (root.enterHandled) {
          root.enterHandled = false
          return
        }
        if (root.inConfirm) return
        if (root.mode === "exe") root.runExe(root.cursor)
        else if (root.mode === "list") root.launchSelected()
        else root.activateField()
      }
      onDeleteRequested: {
        if (root.mode === "list") root.askRemove()
      }
      onTabRequested: function (direction) {
        if (root.inConfirm) return
        if (root.inList) root.switchPanel(direction)
        else root.moveField(direction)
      }
      onTextKey: function (t) {
        if (root.mode === "exe") {
          // The program's machine list has no actions of its own: a digit picks
          // the row and Enter runs it there.
          if (/^[1-9]$/.test(t)) root.selectRow(parseInt(t, 10) - 1)
          return
        }
        if (root.mode !== "list") {
          // A dialog's keys are its own: the list's letters must not act
          // underneath it. The settings dialog types numbers after -/+ have had
          // their turn; the confirmation types into its field.
          if (root.inDialog) {
            if (t === "-") root.adjust(-1)
            else if (t === "+") root.adjust(1)
            else root.typeInto(t)
          }
          return
        }
        if (/^[1-9]$/.test(t)) root.selectRow(parseInt(t, 10) - 1)
        else if (t === "+") root.openCreate()
        else if (t === "s" || t === "S") root.stopSelected()
        else if (t === "t" || t === "T") root.restartSelected()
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
          title: {
            if (root.mode === "exe") return "Run a Windows program"
            if (root.mode === "edit") return "Settings — " + root.editingName
            if (root.mode === "create") return "New machine"
            if (root.mode === "confirm") return "Remove " + root.pendingRemove
            return "Subsystem for Windows"
          }
          meta: {
            if (!vm.installed) return "engine not on PATH"
            if (root.mode === "exe") return "not a Linux program — pick a machine"
            if (root.mode === "confirm") return "type the name to confirm"
            if (root.mode !== "list") return "Enter saves · Esc cancels"
            if (vm.count === 0) return "no instances"
            var ready = root.readyCount()
            var preparing = root.preparingCount()
            return vm.count + (vm.count === 1 ? " instance" : " instances") +
                   (ready > 0 ? " — " + ready + " running" : "") +
                   (preparing > 0 ? (ready > 0 ? " · " : " — ") + preparing + " preparing" : "")
          }
          foreground: root.foreground
          fontFamily: root.fontFamily
        }

        PanelSeparator {
          foreground: root.foreground
          width: column.width - column.padding * 2
        }

        // Why a Windows program is being handed to a virtual machine at all:
        // saying so here is the difference between a picker and a mystery.
        Text {
          textFormat: Text.PlainText
          width: column.width - column.padding * 2
          visible: root.mode === "exe"
          wrapMode: Text.WordWrap
          text: root.exeName + " is a Windows program. Linux cannot run it, so it "
                + "runs on a Windows machine instead. Choose which one:"
          color: root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
        }

        // ── the instances ──────────────────────────────────────────────────
        Text {
          textFormat: Text.PlainText
          width: column.width - column.padding * 2
          visible: root.inList && vm.count === 0
          wrapMode: Text.WordWrap
          text: !vm.installed
            ? "osw is not on PATH. Run ./install.sh in the checkout."
            : (root.mode === "exe"
              ? "No Windows machine to run it on yet. Create one from the panel first."
              : "No instances yet. New machine creates one.")
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
        }

        Column {
          width: column.width - column.padding * 2
          spacing: Style.space(4)
          visible: root.inList && vm.count > 0

          Repeater {
            model: vm.instances

            delegate: Rectangle {
              id: row
              required property var modelData
              required property int index

              readonly property bool current: index === root.cursor
              readonly property bool running: modelData.status === "running"
              readonly property bool preparing: root.booting(modelData)
              readonly property real progressPercent: root.progressFraction(modelData)

              width: parent.width
              height: line.implicitHeight + Style.spacing.rowPaddingX
              radius: Style.cornerRadius
              color: current ? Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.08)
                             : "transparent"

              MouseArea {
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: {
                  root.cursor = row.index
                  // A machine that is still downloading or installing has no
                  // session to hand over yet; selecting it lets Enter/Esc be
                  // tried deliberately, but a click does not launch into a
                  // refusal that only repeats the row's own message.
                  if (row.preparing) return
                  if (root.mode === "exe") root.runExe(row.index)
                  else root.launchSelected()
                }
              }

              RowLayout {
                id: line
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                anchors.leftMargin: Style.space(10)
                anchors.rightMargin: Style.space(10)
                spacing: Style.space(8)

                // The row's number is the shortcut that reaches it; the icon
                // says whether the machine is up without reading a word.
                Text {
                  textFormat: Text.PlainText
                  visible: row.index < 9
                  text: String(row.index + 1)
                  color: root.dim
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                  Layout.alignment: Qt.AlignVCenter
                }

                Text {
                  textFormat: Text.PlainText
                  text: row.preparing
                    ? root.iconDownload
                    : (row.running ? root.iconRunning : root.iconStopped)
                  color: row.running && !row.preparing ? root.foreground : root.dim
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.body
                  Layout.alignment: Qt.AlignVCenter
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

                // First boot progress: the ISO download and the unattended
                // install report a number or a byte count; until the guest
                // exists, "running" would be a lie.
                Item {
                  visible: row.preparing
                  Layout.preferredWidth: Style.space(72)
                  Layout.preferredHeight: Style.space(8)
                  Layout.alignment: Qt.AlignVCenter

                  Rectangle {
                    anchors.fill: parent
                    radius: height / 2
                    color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.18)

                    Rectangle {
                      height: parent.height
                      radius: parent.radius
                      color: root.foreground
                      width: row.progressPercent >= 0
                        ? Math.max(parent.height, parent.width * row.progressPercent / 100)
                        : parent.width * 0.35

                      SequentialAnimation on opacity {
                        running: row.progressPercent < 0
                        loops: Animation.Infinite
                        NumberAnimation { to: 0.3; duration: 700; easing.type: Easing.InOutQuad }
                        NumberAnimation { to: 1.0; duration: 700; easing.type: Easing.InOutQuad }
                      }
                    }
                  }
                }

                Text {
                  textFormat: Text.PlainText
                  text: row.preparing ? root.phaseText(row.modelData) : String(row.modelData.status)
                  color: row.running && !row.preparing ? root.foreground : root.dim
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                }

                // Icons, because a row is read at a glance; the word is the
                // tooltip, and the keys stay where they were. Only the states
                // that apply are offered: play for a stopped machine, stop and
                // restart for a running one.
                PanelActionButton {
                  visible: root.mode === "exe" && !row.preparing
                  iconText: row.running ? root.iconConnect : root.iconStart
                  tooltipText: "Run on " + row.modelData.name
                  foreground: root.foreground
                  onClicked: root.runExe(row.index)
                }

                PanelActionButton {
                  visible: root.mode === "list" && !row.running
                  iconText: root.iconStart
                  tooltipText: "Start"
                  foreground: root.foreground
                  onClicked: root.startRow(row.index)
                }

                PanelActionButton {
                  visible: root.mode === "list" && row.running && !row.preparing
                  iconText: root.iconConnect
                  tooltipText: "Connect"
                  foreground: root.foreground
                  onClicked: root.connectRow(row.index)
                }

                PanelActionButton {
                  visible: root.mode === "list" && row.running
                  iconText: root.iconStop
                  tooltipText: "Stop"
                  foreground: root.foreground
                  onClicked: root.stopRow(row.index)
                }

                PanelActionButton {
                  visible: root.mode === "list" && row.running && !row.preparing
                  iconText: root.iconRestart
                  tooltipText: "Restart"
                  foreground: root.foreground
                  onClicked: root.restartRow(row.index)
                }

                PanelActionButton {
                  visible: root.mode === "list"
                  iconText: root.iconEdit
                  tooltipText: "Edit"
                  foreground: root.foreground
                  onClicked: root.openEditFor(row.index)
                }

                // Delete opens the confirmation rather than acting on this
                // press: the row's bin is one click away from a run's Stop, and
                // what it destroys is a disk.
                PanelActionButton {
                  visible: root.mode === "list"
                  iconText: root.iconRemove
                  tooltipText: "Delete"
                  foreground: root.dim
                  hoverColor: root.urgent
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

          PanelActionButton {
            iconText: root.iconAdd
            tooltipText: "New machine"
            bordered: true
            foreground: root.foreground
            size: Style.space(26)
            fontSize: Style.font.subtitle
            onClicked: root.openCreate()
          }
        }

        // The line that says what the keys do — the panel has no icons to explain
        // itself, so it says it in words.
        Text {
          textFormat: Text.PlainText
          width: column.width - column.padding * 2
          visible: root.inList && vm.count > 0
          wrapMode: Text.WordWrap
          text: root.mode === "exe"
            ? "j/k or 1-9 picks · Enter runs it · Esc cancels"
            : "Enter starts · s stops · t restarts · e edits · r removes · n/+ new · 1-9 picks"
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
        }

        // ── the settings dialog ────────────────────────────────────────────
        Column {
          width: column.width - column.padding * 2
          spacing: Style.space(4)
          visible: root.inDialog

          Repeater {
            id: fieldRows
            model: root.fields

            delegate: Rectangle {
              id: field
              required property var modelData
              required property int index

              readonly property bool current: index === root.fieldIndex

              // The name row's editor, so the dialog can hand it the keys
              // instead of hoping a binding did.
              property alias editor: nameField

              width: parent.width
              height: fieldLine.implicitHeight + Style.spacing.rowPaddingX
              radius: Style.cornerRadius
              color: current ? Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.08)
                             : "transparent"

              // Selecting a row changes nothing; only the controls do, so a
              // click that lands on RAM cannot silently add a gigabyte. It also
              // takes the keys back from the name field.
              MouseArea {
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: {
                  root.nameEditing = false
                  root.fieldIndex = field.index
                  root.numberBuffer = ""
                  if (root.mode !== "list") keyCatcher.forceActiveFocus()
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
                  text: field.modelData.icon || ""
                  visible: text !== ""
                  color: field.current ? root.foreground : root.dim
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.body
                  Layout.alignment: Qt.AlignVCenter
                }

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

                // A real editor, not a buffer the panel types into: the panel's
                // key dispatcher owns j/k/h/l/x for the list, so a name the
                // panel collected as key presses could never contain them.
                // While this field has focus the dispatcher is blocked and Qt
                // handles typing, backspace, paste and cursor moves itself.
                TextField {
                  id: nameField
                  visible: field.modelData.kind === "text"
                  Layout.preferredWidth: Style.space(150)
                  text: root.nameBuffer
                  placeholderText: "name"
                  foreground: root.foreground
                  hasCursor: field.current
                  font.pixelSize: Style.font.body
                  focus: root.nameEditing && field.modelData.kind === "text"
                  onTextEdited: root.nameTyped(text)
                  onActiveFocusChanged: {
                    root.nameFocused = activeFocus
                    if (activeFocus) {
                      root.fieldIndex = field.index
                      root.nameEditing = true
                    } else {
                      root.nameEditing = false
                    }
                  }
                  Keys.onReturnPressed: root.submit()
                  Keys.onEnterPressed: root.submit()
                  Keys.onEscapePressed: root.closeDialog()
                  Keys.onTabPressed: root.leaveName(1)
                  Keys.onBacktabPressed: root.leaveName(-1)
                }

                // A switch is its own button: one press, either direction, by
                // pointer as well as by Space.
                Button {
                  visible: field.modelData.kind === "toggle"
                  iconText: root.draft[field.modelData.key] ? root.iconSave : root.iconCancel
                  text: root.fieldText(field.modelData)
                  tooltipText: field.modelData.label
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
                  iconText: root.iconMinus
                  tooltipText: "Less"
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
                  iconText: root.iconAdd
                  tooltipText: "More"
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

          // A Row, not a RowLayout: two icon buttons are packed by their own
          // width, and a layout with extra space leaves the second one stranded
          // in the middle of the card.
          Row {
            spacing: Style.space(8)

            Button {
              iconText: root.iconSave
              bordered: true
              tooltipText: root.mode === "create" ? "Create" : "Save"
              foreground: root.foreground
              onClicked: root.submit()
            }

            Button {
              iconText: root.iconCancel
              bordered: true
              tooltipText: "Cancel"
              foreground: root.dim
              onClicked: root.closeDialog()
            }
          }
        }

        // ── the delete confirmation ────────────────────────────────────────
        // Deleting is the one action here that cannot be undone, and the list's
        // bin sits beside a running machine's Stop. So it asks for the name: a
        // stray click cannot type "work", and a name containing the letters the
        // list uses as shortcuts still works, because this is a real editor.
        Column {
          width: column.width - column.padding * 2
          spacing: Style.space(6)
          visible: root.inConfirm

          Text {
            textFormat: Text.PlainText
            width: parent.width
            text: "Remove " + root.pendingRemove + " and its disk"
            color: root.urgent
            font.family: root.fontFamily
            font.pixelSize: Style.font.body
            font.weight: Font.DemiBold
            elide: Text.ElideRight
          }

          TextField {
            id: confirmField
            width: Style.space(220)
            text: root.confirmText
            placeholderText: root.pendingRemove
            foreground: root.foreground
            hasCursor: root.inConfirm
            font.pixelSize: Style.font.body
            focus: root.confirmEditing
            onTextEdited: root.confirmTyped(text)
            onActiveFocusChanged: {
              root.confirmFocused = activeFocus
              if (!activeFocus) root.confirmEditing = false
            }
            Keys.onReturnPressed: root.doRemove()
            Keys.onEnterPressed: root.doRemove()
            Keys.onEscapePressed: root.closeDialog()
          }

          Row {
            spacing: Style.space(8)

            Button {
              iconText: root.iconRemove
              bordered: true
              tooltipText: "Delete"
              foreground: root.urgent
              onClicked: root.doRemove()
            }

            Button {
              iconText: root.iconCancel
              bordered: true
              tooltipText: "Cancel"
              foreground: root.dim
              onClicked: root.closeDialog()
            }
          }

          Text {
            textFormat: Text.PlainText
            width: parent.width
            text: "Type the name · Enter deletes · Esc cancels"
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
          }
        }

        // What the last attempt said — a refused name, an unchanged draft, a
        // save that needs a restart — or, while a command runs, the engine's own
        // last line ("this may prompt for authorization"). A privileged action
        // that is waiting for a prompt has to say so somewhere, or the panel
        // looks dead for as long as the wait lasts.
        Text {
          textFormat: Text.PlainText
          width: column.width - column.padding * 2
          visible: root.notice !== "" || (vm.busy && vm.progress !== "")
          wrapMode: Text.WordWrap
          text: vm.busy && vm.progress !== "" ? vm.progress : root.notice
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
        }

        Text {
          textFormat: Text.PlainText
          width: column.width - column.padding * 2
          visible: root.inDialog
          wrapMode: Text.WordWrap
          text: root.nameEditing
            ? "Type the name · Tab for the settings · Enter creates · Esc cancels"
            : "j/k field · Space or -/+ changes · digits type · Enter saves · Esc cancels"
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
