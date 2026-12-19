import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons

// The bar widget's only source of truth is the engine's own `instances --json`:
// it already reports each VM's name, state, ports and storage, so the panel never
// guesses at what the container is doing. One short-lived process per poll, and a
// fast poll while a VM is up because a state that lags behind a click reads as a
// broken button.
Item {
  id: root

  property bool installed: false
  property string lastError: ""
  property var instances: []

  readonly property int count: instances.length
  readonly property int running: countOf("running")

  // A single instance in a state nobody asked for still has to be visible: the
  // list is what the panel renders, so it is rebuilt whole rather than mutated.
  function countOf(state) {
    var n = 0
    for (var i = 0; i < instances.length; i++)
      if (instances[i].status === state) n++
    return n
  }

  // A refresh asked for while a probe is in flight must not be dropped: the
  // caller asked because a write just finished, and a listing that arrives
  // without it would leave the panel editing values the engine no longer has.
  property bool refreshQueued: false

  // What the running command last said, in its own words. A privileged action
  // prints "this may prompt for authorization" and then waits for a prompt that
  // may never come; without this line the panel looks dead while the engine is
  // sitting in pkexec.
  property string progress: ""

  // True while a command the panel started is still running, so the panel can say
  // whose turn it is instead of overwriting the command of a live process.
  readonly property bool busy: action.running

  // Identifies the request in flight. One process carries one command, and the
  // completion it reports belongs to that request and no other: a callback left
  // behind by an earlier request can never be invoked against a later one.
  property int actionToken: 0

  function refresh() {
    if (probe.running) {
      refreshQueued = true
      return
    }
    probe.running = true
  }

  // The engine's stderr is a stream, not a sentence: `up_wait` starting a stopped
  // container first prints docker compose's "Creating / Created" progress and
  // only then the reason it exited. Keeping the head of that stream showed the
  // user the progress and cut the diagnosis off the end; the last lines are the
  // ones that explain the failure. Anything longer than the dialog fits ends on
  // a line boundary with an ellipsis above it.
  function errorExcerpt(raw) {
    var text = String(raw || "").trim()
    if (text.length <= 200) return text
    var lines = text.split("\n")
    var out = ""
    for (var i = lines.length - 1; i >= 0; i--) {
      var line = lines[i].trim()
      if (line === "") continue
      var candidate = out === "" ? line : line + "\n" + out
      if (candidate.length > 200) break
      out = candidate
    }
    if (out === "") out = text.substring(text.length - 200)
    return "…\n" + out
  }

  function apply(raw) {
    var text = String(raw || "").trim()
    // An empty listing is a working engine with no VMs; only the probe's own
    // marker means the engine is missing. Collapsing the two told a user with
    // zero machines to install a command that was already installed.
    if (text === "NOT_INSTALLED") {
      root.installed = false
      root.instances = []
      return
    }
    var rows = []
    var lines = text.split("\n")
    for (var i = 0; i < lines.length; i++) {
      var line = lines[i].trim()
      if (line === "") continue
      try { rows.push(JSON.parse(line)) } catch (e) { continue }
    }
    rows.sort(function (a, b) { return String(a.name).localeCompare(String(b.name)) })
    root.installed = true
    root.instances = rows
  }

  // A command the panel starts itself (launch, stop, remove, create) reports back
  // through this, so a failure shows as a sentence instead of a silent no-op.
  function run(args, onDone) {
    if (busy) return false
    progress = ""
    actionToken += 1
    action.command = ["osw"].concat(args)
    action.requestToken = actionToken
    action.onExit = onDone
    action.running = true
    return true
  }

  Process {
    id: probe
    command: ["sh", "-c",
      "command -v osw >/dev/null 2>&1 || { echo NOT_INSTALLED; exit 0; }; " +
      "osw instances --json"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.apply(text)
    }
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: if (String(text).trim() !== "") root.lastError = root.errorExcerpt(text)
    }
    onExited: (code) => {
      // The listing this probe printed is applied by the collector; the queued
      // refresh now runs against a free probe and reads the post-write state.
      if (root.refreshQueued) {
        root.refreshQueued = false
        root.refresh()
      }
    }
  }

  Process {
    id: action
    property var onExit: null
    // The token of the request this process was started for; onExited reports it
    // back so the caller can tell its own completion from a stale one.
    property int requestToken: 0
    // Read line by line, not at the end: the line that matters ("this may
    // prompt for authorization") is printed before the wait it describes.
    stdout: SplitParser {
      onRead: function (line) {
        var text = String(line).trim()
        if (text === "") return
        root.lastError = ""
        root.progress = text.substring(0, 160)
      }
    }
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: if (String(text).trim() !== "") root.lastError = root.errorExcerpt(text)
    }
    onExited: (code) => {
      if (code !== 0 && root.lastError === "")
        root.lastError = "exit " + code
      root.progress = ""
      var token = action.requestToken
      if (typeof action.onExit === "function") action.onExit(code, token)
      action.onExit = null
      root.refresh()
    }
  }

  Timer {
    interval: 800
    running: true
    repeat: false
    onTriggered: root.refresh()
  }

  Timer {
    interval: root.running > 0 ? 3000 : 15000
    running: true
    repeat: true
    onTriggered: root.refresh()
  }
}
