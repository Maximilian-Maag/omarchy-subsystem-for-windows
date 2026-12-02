import Quickshell
import QtQuick

// Drives the bar widget's own decisions without a compositor: which row a key
// reaches, what Edit and New machine put in the dialog, the exact argument list
// each button hands the engine, and the delete that has to be asked for twice.
// None of that needs pixels, and all of it is wrong silently.
//
// The engine on PATH is a stub (see tests/qml_logic.py), so a stray spawn here
// records an argument list instead of touching a real VM.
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
      panel.moveCursor(1)
      check("j reaches the next machine", panel.selected.name, "work")
      panel.moveCursor(1)
      check("the cursor wraps", panel.selected.name, "games")

      console.log("delete asks twice")
      panel.cursor = 1
      panel.askRemove()
      check("the first press only asks", panel.pendingRemove, "work")
      check("and runs nothing", JSON.stringify(panel.lastCommand), "[]")
      panel.doRemove()
      check("the second press removes it", JSON.stringify(panel.lastCommand), '["remove","work"]')
      check("and forgets the question", panel.pendingRemove, "")
      panel.askRemoveFor(0, "games")
      check("a row's Delete asks too", panel.pendingRemove, "games")
      panel.askRemoveFor(0, "games")
      check("a second press on the same row deletes it", JSON.stringify(panel.lastCommand), '["remove","games"]')

      console.log("edit dialog")
      panel.cursor = 0
      panel.openEditFor(1)
      check("Edit opens the dialog for that row", panel.mode, "edit")
      check("on that machine", panel.editingName, "work")
      check("its settings are the draft", JSON.stringify(panel.draft),
            '{"version":"11","ram":8,"cores":2,"disk":64,"internet":true,"gpu":true,"audio":false}')
      check("the fields are the ones that take effect", labels(panel.fields),
            "RAM|Cores|Internet|GPU|Sound")
      check("the first field is under the cursor", panel.currentField.key, "ram")
      check("values are shown with their unit", panel.fieldText(panel.currentField), "8G")

      panel.activateField()
      check("Space steps the value", panel.draft.ram, 10)
      check("only the change is sent", JSON.stringify(panel.configArgs()),
            '["config","work","ram=10G"]')

      console.log("typing a number")
      panel.typeInto("1")
      check("a prefix waits for the rest", panel.draft.ram, 10)
      panel.typeInto("6")
      check("the digits replace the value", panel.draft.ram, 16)
      panel.moveField(3)
      check("j reaches GPU", panel.currentField.key, "gpu")
      check("a switch reads as a word", panel.fieldText(panel.currentField), "On")
      panel.adjust(-1)
      check("h turns it off", panel.draft.gpu, false)

      console.log("saving")
      panel.submit()
      check("Save sends only what changed", JSON.stringify(panel.lastCommand),
            '["config","work","ram=16G","gpu=off"]')
      check("the dialog closes", panel.mode, "list")
      check("and says what is left to do", panel.notice, "Saved; restart to apply")

      console.log("saving nothing")
      panel.openEdit()
      panel.submit()
      check("an unchanged draft is not a command", JSON.stringify(panel.lastCommand),
            '["config","work","ram=16G","gpu=off"]')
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
      check("the name starts empty", panel.fieldText(panel.fields[0]), "—")
      panel.typeInto("W")
      panel.typeInto("o")
      panel.typeInto("r")
      panel.typeInto("k")
      panel.typeInto("\b")
      check("backspace edits the name", panel.nameBuffer, "wor")
      panel.typeInto("k")
      check("typing names the machine", panel.nameBuffer, "work")
      check("a name is lowercased", panel.validName(panel.nameBuffer), true)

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

      console.log(failures === 0 ? "ALL OK" : failures + " FAILED")
      Qt.exit(failures === 0 ? 0 : 1)
    }
  }

  BarPanel {
    id: barPanel
  }
}
