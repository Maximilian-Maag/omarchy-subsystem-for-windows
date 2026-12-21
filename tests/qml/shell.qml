import Quickshell
import QtQuick

// Drives the bar widget's own decisions without a compositor: which row a key
// reaches, what Edit and New machine put in the dialog, the exact argument list
// each button hands the engine, the delete that only the machine's own typed
// name confirms, and that a save is only called saved once the engine said so.
//
// Keys go through the panel's real dispatcher (PanelKeyCatcher) as signal
// emissions, so the handler wiring is covered and not just the functions it
// calls. The key-to-signal mapping itself is Omarchy's code.
//
// The engine on PATH is a stub (see tests/qml_logic.py), so a stray spawn here
// records nothing instead of touching a real VM.
ShellRoot {
  Item {
    id: harness

    property int failures: 0
    function check(name, got, want) {
      if (String(got) === String(want)) {
        console.log("  ok   " + name)
      } else {
        failures++
        console.log("  FAIL " + name + ": got " + JSON.stringify(got)
                    + ", wanted " + JSON.stringify(want))
      }
    }

    function fixture() {
      return [
        { name: "games", version: "10", ram: "16G", cores: "4", disk: "128G",
          internet: "off", webPort: 8007, rdpPort: 3390, status: "running",
          gpu: "off", audio: "on" },
        { name: "work", version: "11", ram: "8G", cores: "2", disk: "64G",
          internet: "on", webPort: 8008, rdpPort: 3391, status: "stopped",
          gpu: "on", audio: "off" }
      ]
    }

    // What a real Enter emits: PanelKeyCatcher sends return and then activate
    // for the same press (so that Enter in the list reaches the row). Emitting
    // only one of them would hide a press that acts twice.
    //
    // activateRequested carries the modifiers the shell's PanelKeyCatcher declares
    // (Ui/PanelKeyCatcher.qml: `signal activateRequested(int modifiers)`); emitting
    // it with no argument is a QML error that kills the harness, not a failed check.
    // 0 is "no modifier" — the same value a bare Enter sends.
    function pressEnter(thePanel) {
      thePanel.keys.returnRequested()
      thePanel.keys.activateRequested(0)
    }

    function joined(rows) {
      var lines = []
      for (var i = 0; i < rows.length; i++) lines.push(JSON.stringify(rows[i]))
      return lines.join("\n")
    }

    function labels(fields) {
      var out = []
      for (var i = 0; i < fields.length; i++) out.push(fields[i].label)
      return out.join("|")
    }

    Component.onCompleted: {
      var panel = barPanel
      panel.service.apply(joined(fixture()))

      console.log("listing")
      check("both machines are listed", panel.service.count, 2)
      check("the running one is counted", panel.service.running, 1)
      check("the cursor starts on the first", panel.selected ? panel.selected.name : "-", "games")

      console.log("a machine still downloading is not ready")
      panel.service.apply(joined([
        { name: "boot", version: "11", ram: "4G", cores: "2", disk: "64G",
          internet: "on", webPort: 8009, rdpPort: 3392, status: "running",
          ready: false, phase: "downloading", progress: 42, progressText: "42%",
          gpu: "off", audio: "off" },
        { name: "ready", version: "11", ram: "4G", cores: "2", disk: "64G",
          internet: "on", webPort: 8007, rdpPort: 3390, status: "running",
          ready: true, phase: "", progress: null, progressText: "",
          gpu: "off", audio: "off" }
      ]))
      check("only the booted guest counts as ready", panel.readyCount(), 1)
      check("the downloading one counts as preparing", panel.preparingCount(), 1)
      check("the row text names the download", panel.phaseText(panel.service.instances[0]),
            "Downloading 42%")
      check("a ready machine has no phase text", panel.phaseText(panel.service.instances[1]), "")
      check("a percentage becomes a fraction", panel.progressFraction(panel.service.instances[0]), 42)
      check("a size-only download has no fraction",
            panel.progressFraction({ status: "running", phase: "downloading", progress: null,
                                     progressText: "5.4 GB" }), -1)
      panel.service.apply(joined(fixture()))

      console.log("the keys reach the panel")
      panel.keys.moveRequested(0, 1)
      check("j reaches the next machine", panel.selected.name, "work")
      panel.keys.moveRequested(0, 1)
      check("the cursor wraps", panel.selected.name, "games")
      panel.keys.tabRequested(1)
      check("Tab stays in the list without a sibling panel", panel.mode, "list")
      panel.keys.textKey("2", 0)
      check("2 jumps straight to the second machine", panel.selected ? panel.selected.name : "-", "work")
      panel.keys.textKey("9", 0)
      check("a digit past the list leaves the cursor alone", panel.selected ? panel.selected.name : "-", "work")
      panel.keys.textKey("+", 0)
      check("+ opens the new-machine dialog", panel.mode, "create")
      panel.closeDialog()
      panel.cursor = 0
      panel.keys.textKey("e", 0)
      check("e opens the edit dialog", panel.mode, "edit")
      check("on the machine under the cursor", panel.editingName, "games")
      panel.keys.closeRequested()
      check("Esc is a cancel", panel.mode, "list")
      panel.keys.textKey("n", 0)
      check("n opens the new machine dialog", panel.mode, "create")
      panel.keys.closeRequested()
      check("Esc leaves it too", panel.mode, "list")

      console.log("an empty listing")
      panel.service.apply("")
      check("a working engine with no VMs is installed", panel.service.installed, true)
      check("and lists nothing", panel.service.count, 0)
      panel.service.apply("NOT_INSTALLED")
      check("the probe's marker is what means missing", panel.service.installed, false)
      panel.service.apply(joined(fixture()))

      console.log("start, stop and restart")
      panel.cursor = 1
      var before = JSON.stringify(panel.lastCommand)
      panel.stopRow(1)
      check("Stop does nothing to a stopped machine", JSON.stringify(panel.lastCommand), before)
      panel.startRow(1)
      check("Start launches that machine", JSON.stringify(panel.lastCommand), '["launch","work"]')
      panel.stopRow(0)
      check("Stop stops a running one", JSON.stringify(panel.lastCommand), '["stop","games"]')
      check("and says it is stopping", panel.notice, "Stopping games")
      panel.connectRow(0)
      check("Connect launches the running one", JSON.stringify(panel.lastCommand), '["launch","games"]')

      console.log("Enter and a row press reach the same call")
      panel.cursor = 0
      panel.keys.moveRequested(0, 1)
      check("j moves to work", panel.selected ? panel.selected.name : "-", "work")
      pressEnter(panel)
      check("Enter starts the machine under the cursor", JSON.stringify(panel.lastCommand),
            '["launch","work"]')
      panel.cursor = 0
      panel.launchSelected()
      check("a press on the row does the same", JSON.stringify(panel.lastCommand),
            '["launch","games"]')
      panel.restartRow(0)
      check("Restart relaunches it", JSON.stringify(panel.lastCommand), '["relaunch","games"]')
      check("and says it is restarting", panel.notice, "Restarting games")
      panel.cursor = 0
      panel.keys.textKey("t", 0)
      check("t restarts the machine under the cursor", JSON.stringify(panel.lastCommand), '["relaunch","games"]')

      console.log("a double-clicked Windows program")
      panel.openExe("/tmp/Downloads/setup.exe")
      check("the picker opens", panel.mode, "exe")
      check("and names the program", panel.exeName, "setup.exe")
      check("a machine is under the cursor", panel.selected ? panel.selected.name : "-", "games")
      panel.cursor = 1
      pressEnter(panel)
      check("Enter runs it on that machine", JSON.stringify(panel.lastCommand),
            '["--install","/tmp/Downloads/setup.exe","--instance","work"]')
      check("and says where it is starting", panel.notice, "Starting setup.exe on work")
      panel.openExe("/tmp/other.exe")
      panel.keys.textKey("s", 0)
      check("letters do not act on the picker", JSON.stringify(panel.lastCommand),
            '["--install","/tmp/Downloads/setup.exe","--instance","work"]')
      panel.keys.textKey("2", 0)
      check("a digit picks that machine in the picker", panel.selected ? panel.selected.name : "-", "work")
      panel.keys.textKey("1", 0)
      check("and another digit moves the picker back", panel.selected ? panel.selected.name : "-", "games")
      panel.runExe(0)
      check("a row starts it too", JSON.stringify(panel.lastCommand),
            '["--install","/tmp/other.exe","--instance","games"]')
      panel.keys.closeRequested()
      check("Esc closes the picker", panel.mode, "list")
      check("and forgets the file", panel.exePath, "")
      panel.service.apply(joined(fixture()))

      console.log("the failure shown is the one the engine ended with")
      var noise = " Network omarchy-windows-teams_default Creating\n " +
                  "Network omarchy-windows-teams_default Created\n " +
                  "Container omarchy-windows-teams Creating\n " +
                  "Container omarchy-windows-teams Created\n " +
                  "Container omarchy-windows-teams Starting\n " +
                  "Container omarchy-windows-teams Started"
      var diagnosis = "osw: 'teams' is still being prepared (downloading or installing Windows); it has no session to connect to yet.\n" +
                      "osw: watch it at http://127.0.0.1:8008 and connect again once Windows has booted."
      check("docker progress does not push the reason out of the excerpt",
            panel.service.errorExcerpt(noise + "\n" + diagnosis), "…\n" + diagnosis)
      check("a short error is left as it was",
            panel.service.errorExcerpt("osw: no such file"), "osw: no such file")
      var wide = new Array(251).join("x")
      check("one overlong line keeps its end, marked as cut",
            panel.service.errorExcerpt(wide), "…\n" + new Array(201).join("x"))

      console.log("the picker opens on the focused monitor")
      var copyCalls = []
      var standInCopy = function (name) {
        return { barScreenName: name, openExeHere: function (path) {
          copyCalls.push(name + ":" + path)
          return "exe"
        } }
      }
      var copies = [standInCopy("DP-1"), standInCopy("DP-2")]
      check("the copy on the focused screen is chosen",
            panel.barCopyOnScreen(copies, "DP-2") === copies[1], true)
      check("a copy on another screen is not chosen",
            panel.barCopyOnScreen(copies, "DP-1") === copies[0], true)
      check("no focused screen leaves the request here",
            panel.barCopyOnScreen(copies, ""), null)
      check("an unknown screen leaves the request here",
            panel.barCopyOnScreen(copies, "HDMI-A-9"), null)
      check("the picker answers exe from the target copy",
            copies[1].openExeHere("/tmp/a.exe"), "exe")
      check("and it was handed the path", copyCalls.join("|"), "DP-2:/tmp/a.exe")
      check("a copy without the asked method is passed over",
            panel.barCopyOnScreen([{ barScreenName: "DP-1" }], "DP-1"), null)
      check("the IPC path lands on this copy without a bar",
            panel.focusedBarCopy("openExeHere"), null)
      check("and close finds no open copy without a bar",
            panel.openBarCopy(), null)
      panel.closeDialog()
      check("openExeHere opens this copy's picker",
            panel.openExeHere("/tmp/b.exe"), "exe")
      check("in exe mode", panel.mode, "exe")
      panel.keys.closeRequested()

      console.log("delete asks for the machine's name")
      panel.cursor = 1
      var idle = JSON.stringify(panel.lastCommand)
      panel.askRemove()
      check("Delete opens the confirmation", panel.mode, "confirm")
      check("for the machine under the cursor", panel.pendingRemove, "work")
      check("and runs nothing", JSON.stringify(panel.lastCommand), idle)
      check("with an empty field", panel.confirmText, "")
      // A letter the list uses as a shortcut must not reach the confirmation: it
      // is typed into the field, or it is nothing.
      panel.keys.textKey("y", 0)
      check("a stray y is not a confirmation", JSON.stringify(panel.lastCommand), idle)
      check("and the dialog stays open", panel.mode, "confirm")
      panel.confirmTyped("wor")
      panel.keys.returnRequested()
      check("a name that is not the machine's deletes nothing",
            JSON.stringify(panel.lastCommand), idle)
      check("and the panel says why", panel.notice, "Typed name does not match")
      check("the dialog stays", panel.mode, "confirm")
      panel.keys.closeRequested()
      check("Esc is a cancel", panel.mode, "list")
      check("and forgets the question", panel.pendingRemove, "")
      panel.keys.deleteRequested()
      check("Delete asks again", panel.pendingRemove, "work")
      panel.confirmTyped("work")
      // Offscreen has no active window, so the focus the field would take is
      // modelled here; what is asserted is that focus and the dispatcher agree.
      panel.confirmFocused = true
      check("the field blocks the list's shortcuts", panel.keys.blocked, true)
      pressEnter(panel)
      check("the machine's own name deletes it", JSON.stringify(panel.lastCommand),
            '["remove","--yes","work"]')
      check("and the dialog is gone", panel.mode, "list")
      check("and it says it is removing", panel.notice, "Removing work")

      panel.askRemoveFor(0, "games")
      check("a row's Delete asks the same way", panel.pendingRemove, "games")
      check("and no typed name is carried over", panel.confirmText, "")
      panel.confirmTyped("games")
      var armed = JSON.stringify(panel.lastCommand)
      // A double click on the bin is one gesture: the second press reopens the
      // confirmation with an empty field instead of deleting anything.
      panel.askRemoveFor(0, "games")
      check("a double click deletes nothing", JSON.stringify(panel.lastCommand), armed)
      check("and asks again from an empty field", panel.confirmText, "")
      panel.confirmTyped("games")
      panel.doRemove()
      check("the name typed out removes it", JSON.stringify(panel.lastCommand),
            '["remove","--yes","games"]')

      console.log("edit dialog")
      panel.cursor = 1
      panel.openEditFor(1)
      check("Edit opens the dialog for that row", panel.mode, "edit")
      check("on that machine", panel.editingName, "work")
      check("its settings are the draft", JSON.stringify(panel.draft),
            '{"version":"11","ram":8,"cores":2,"disk":64,"internet":true,"gpu":true,"audio":false}')
      check("the fields are the ones that take effect", labels(panel.fields),
            "RAM|Cores|Internet|GPU|Sound")
      var fieldIcons = []
      for (var fi = 0; fi < panel.fields.length; fi++)
        fieldIcons.push(panel.fields[fi].icon ? "y" : "n")
      check("every setting row carries an icon", fieldIcons.join(""), "yyyyy")
      check("the first field is under the cursor", panel.currentField.key, "ram")
      check("values are shown with their unit", panel.fieldText(panel.currentField), "8G")

      panel.keys.activateRequested(0)
      check("Space steps the value", panel.draft.ram, 10)
      check("only the change is sent", JSON.stringify(panel.configArgs()),
            '["config","work","ram=10G"]')
      panel.adjust(-1)
      check("the pointer's minus steps back", panel.draft.ram, 8)
      panel.keys.textKey("-", 0)
      check("the - key steps down", panel.draft.ram, 6)
      panel.keys.textKey("+", 0)
      check("the + key steps up", panel.draft.ram, 8)

      console.log("typing a number")
      panel.typeInto("1")
      check("a prefix is displayed, not applied", panel.fieldText(panel.currentField), "1G")
      check("and the draft keeps the old value", panel.draft.ram, 8)
      panel.typeInto("6")
      check("the digits apply once they are legal", panel.draft.ram, 16)
      panel.typeInto("0")
      check("an illegal number stays on screen", panel.fieldText(panel.currentField), "160G")
      check("and is marked invalid", panel.invalidNumber(), true)
      panel.submit()
      check("Enter refuses it", JSON.stringify(panel.lastCommand), '["remove","--yes","games"]')
      check("and names the range", panel.notice, "RAM: 2-64G")
      panel.typeInto("\b")
      check("backspace corrects it", panel.fieldText(panel.currentField), "16G")
      check("no longer invalid", panel.invalidNumber(), false)

      panel.keys.moveRequested(0, 1)
      panel.keys.moveRequested(0, 1)
      panel.keys.moveRequested(0, 1)
      check("j reaches GPU", panel.currentField.key, "gpu")
      check("a switch reads as a word", panel.fieldText(panel.currentField), "On")
      panel.keys.moveRequested(-1, 0)
      check("h turns it off", panel.draft.gpu, false)

      console.log("saving waits for the engine")
      pressEnter(panel)
      check("Save sends only what changed", JSON.stringify(panel.lastCommand),
            '["config","work","ram=16G","gpu=off"]')
      check("and says it is still saving", panel.notice, "Saving work")
      check("the dialog is closed while it runs", panel.mode, "list")
      panel.finishPending(0)
      check("a confirmed save says so", panel.notice, "Saved; restart to apply")
      check("and the draft it sent is forgotten", panel.pendingMode, "")

      console.log("a save the engine refuses")
      panel.openEdit()
      panel.fieldIndex = 0
      panel.adjust(1)
      panel.submit()
      check("the refused change was sent", JSON.stringify(panel.lastCommand),
            '["config","work","ram=10G"]')
      // The draft in flight belongs to one request. A completion carrying
      // another request's token must not consume it.
      var liveToken = panel.pendingToken
      check("the draft in flight carries its request token", liveToken > 0, true)
      panel.finishPending(1, liveToken + 1)
      check("a completion for another request is ignored", panel.pendingMode, "edit")
      panel.finishPending(1, liveToken)
      check("the dialog comes back", panel.mode, "edit")
      check("with the draft that was refused", panel.draft.ram, 10)
      check("and says it was not saved", panel.notice, "Not saved")
      panel.closeDialog()

      console.log("saving nothing")
      panel.openEdit()
      panel.submit()
      check("an unchanged draft is not a command", JSON.stringify(panel.lastCommand),
            '["config","work","ram=10G"]')
      check("it says so", panel.notice, "No change to save")
      check("and keeps the dialog open", panel.mode, "edit")
      panel.closeDialog()
      check("Escape closes the dialog", panel.mode, "list")

      console.log("new machine")
      panel.openCreate()
      check("the dialog opens", panel.mode, "create")
      check("with a name field first", panel.fields[0].key, "name")
      check("and the create-only settings", labels(panel.fields),
            "Name|RAM|Cores|Windows|Disk|Internet|GPU|Sound")
      check("the name field takes the keys", panel.nameEditing, true)
      // Offscreen has no active window, so the focus the field would take is
      // modelled here; what is asserted is that focus and the dispatcher agree.
      panel.nameFocused = true
      check("so the list shortcuts are blocked", panel.keys.blocked, true)
      check("the name starts empty", panel.nameBuffer, "")
      // The field reports what Qt put in it; j, k, h, l and x reach it as text
      // because the dispatcher is blocked, which a single-key buffer could not.
      panel.nameTyped("klo-xj")
      check("letters the list uses are name characters here", panel.nameBuffer, "klo-xj")
      panel.nameTyped("-x")
      check("a leading hyphen is not a name", panel.validName(panel.nameBuffer), false)
      panel.nameTyped("Work")
      check("a capital is accepted as a name", panel.validName(panel.nameBuffer.toLowerCase()), true)

      panel.leaveName(1)
      check("Tab leaves the name field", panel.nameEditing, false)
      check("the dispatcher is live again", panel.keys.blocked, false)
      check("and the cursor is on the next field", panel.currentField.key, "ram")

      panel.fieldIndex = 3
      check("the Windows field cycles", panel.fieldText(panel.currentField), "11")
      panel.adjust(1)
      check("l picks the next version", panel.draft.version, "11l")
      panel.fieldIndex = 5
      panel.activateField()
      check("Internet flips off", panel.draft.internet, false)

      console.log("creating with the dialog's values")
      panel.submit()
      check("Create sends every chosen setting", JSON.stringify(panel.lastCommand),
            '["create","work","--version","11l","--ram","4G","--cores","2","--disk","64G","--no-internet","--no-gpu","--no-audio"]')
      check("and waits for the engine", panel.notice, "Creating work")
      panel.finishPending(0)
      check("the confirmed create says so", panel.notice, "Created work")
      check("the dialog closes", panel.mode, "list")

      console.log("a name the engine would refuse")
      panel.openCreate()
      panel.typeInto("-")
      panel.typeInto("x")
      check("a leading hyphen is not a name", panel.validName(panel.nameBuffer), false)
      panel.submit()
      check("nothing is created", JSON.stringify(panel.lastCommand),
            '["create","work","--version","11l","--ram","4G","--cores","2","--disk","64G","--no-internet","--no-gpu","--no-audio"]')
      check("the reason is shown", panel.notice !== "", true)
      check("and the dialog stays open", panel.mode, "create")
      panel.closeDialog()

      // The bar label, both ways. A vertical bar gives each widget one icon's
      // width, so a count beside the mark would overflow the bar; it goes
      // underneath. `barLabel` takes the orientation as an argument because the
      // harness has no bar to own one.
      var mark = barPanel.iconWindows
      check("no instance running leaves just the mark", barPanel.barLabel(0, false), mark)
      check("a horizontal bar puts the count beside the mark", barPanel.barLabel(2, false), mark + " 2")
      check("a vertical bar stacks the count under the mark", barPanel.barLabel(2, true), mark + "\n2")
      check("a vertical bar with nothing running is still the mark", barPanel.barLabel(0, true), mark)

      console.log(failures === 0 ? "ALL OK" : failures + " FAILED")
      Qt.exit(failures === 0 ? 0 : 1)
    }
  }

  BarPanel {
    id: barPanel
  }
}
