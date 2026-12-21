# Changelog

## [Unreleased]

### Fixed

- **The widget's IPC follows the focused monitor.** Every monitor's bar builds its
  own copy of the widget and the shell's IPC reaches only the first copy that claimed
  the target, so double-clicking a Windows program could drop the picker on another
  screen. `openExe`, `open`, `close`, `toggle` and `newMachine` now hand the call to
  the copy whose bar sits on Hyprland's focused output, and `close` finds whichever
  copy has a panel open. `tests/qml/shell.qml` checks the choice and its fallbacks.

## [0.3.4] - 2026-12-16

### Fixed

- **The app connection no longer kills a process the guest names.** The client's pid was
  written into the redirected drive (`/drive:osw`), which is the same directory the guest
  mounts and may write, and every path that stopped a connection signalled that pid without
  checking what it was: a stale record, or one the guest had rewritten, could take an
  unrelated process down with the user's own privileges (the marketplace reported it as a
  medium finding). The record now lives host-side, beside `hub/` (`hub-<instance>.pid`),
  carries the client's start time from `/proc/<pid>/stat`, and nothing is signalled until the
  command line says `xfreerdp3` and the start time matches — a pid inherited after a reboot
  is recognisably not ours. Only the payloads, the queue and the heartbeat the guest must
  write stay in the drive. `tests/shell/test_app_pid_record.sh` plants a pid in the share, a
  record with a foreign start time, a non-numeric record and a live record of our own, and
  requires exactly one of them to be signalled.

## [0.3.3] - 2026-12-16

### Fixed

- **The bar label fits a vertical bar.** Omarchy 4.5 / 4.6 can put the bar on a left or
  right edge, where each widget gets one icon's width instead of one line's height; the
  count of running instances sat beside the mark on one line and overflowed that slot (the
  marketplace reported the plugin as `bar-widget-no-vertical-support`). The panel now reads
  `bar.vertical` and `barLabel()` stacks the count under the mark there — one line on a
  horizontal bar, two on a vertical one. `tests/qml/shell.qml` checks both layouts at 0 and
  2 running instances, and `tests/shell/test_bar_widget.sh` holds the wiring: the panel asks
  its bar, and the label is built from the count and that answer.

## [0.3.2] - 2026-12-16

### Fixed

- **The bar label no longer loses its theme colour on Qt 6.12.** Qt 6.12 (Omarchy 4.5 /
  4.6+) adds its own `QtQuick.Color` value type, which shadows the bare `Color` singleton
  imported from `qs.Commons`: `Color.foreground` and `Color.urgent` in the panel's two
  fallback bindings then resolved against the wrong type, and the marketplace reported the
  plugin as `qt612-unqualified-color` (compatibility `needs-fixes`). Both lookups now go
  through `import qs.Commons as Commons` and `Commons.Color.*`, and
  `tests/shell/test_bar_widget.sh` fails on any bare palette key in the shipped QML.

- **The panel's offscreen suite runs again.** The shell's `PanelKeyCatcher` now declares
  `activateRequested(int modifiers)`, and the harness emitted it with no argument — a QML error that
  aborts quickshell instead of failing a check, so `make test` was red on `master` and the ~100
  checks behind the first Enter (delete confirmation, save, create, the picker) never ran (#36).
  Both emissions pass `0`, the value a bare Enter sends.
- **A failed handler restore no longer loses the handler on the next uninstall.** `--uninstall`
  removed the desktop entry and its association even when `restore_mime_defaults` could not put the
  replaced handler back; the type then fell to a system fallback, and the retry read that fallback
  as a handler the user had chosen afterwards, skipped every line and deleted the record — the only
  route back (#38, carried over from the marketplace review). The entry and its association now stay
  while a restore is outstanding, and the retry puts the real handler back without a reinstall.
## [0.3.1] - 2026-12-09

### Added

- Windows programs as desktop windows: `osw app add|list|remove|run|stop|doctor`
  runs a guest program through RemoteApp (FreeRDP `/app:`) so it arrives as one
  tiled Hyprland window instead of a whole desktop, and writes a launcher into
  `~/.local/share/applications` for the program picker.
  One RDP connection carries one Windows session, and a second `/app:` connection
  takes that session from the first (FreeRDP 3.32 has no further-launch channel;
  upstream PR #13247 is unmerged), so an instance has exactly one such connection:
  its published program is a hidden PowerShell loop, and starting a program is a
  record dropped into a queue the loop watches, on the connection's own redirected
  drive. `osw launch` refuses while app windows exist and `osw app run` refuses
  while the desktop window is open, because the guest has one session to give.
  `install.sh` writes Hyprland rules for the helper windows such a connection maps.

### Changed

- Installing the `.exe` handler no longer makes it the default for the four
  Windows program types: that replaced whatever the person had (wine, another VM)
  and uninstall never put it back. `./install.sh --associate-exe` is now the
  separate choice that takes the type over, records the handler it replaces in
  `~/.config/omarchy-subsystem-for-windows/exe-associations`, and `--uninstall`
  restores it while this install still holds the type.
- Deleting a machine asks for its name, typed into a field, instead of asking for
  a second press on the same control. The bin sits one key from a running
  machine's Stop, and the old confirmation was satisfied by the two clicks of one
  double click — a bouncing pointer could destroy a disk. Anything but the exact
  name now leaves the machine alone and says "Typed name does not match".

### Fixed

- `--associate-exe` changed the defaults even when the handlers it replaced
  could not be written down, and `--uninstall` deleted the record whether or not
  a handler had been put back. The record is now written and checked in one step
  before anything changes, a takeover that cannot be recorded is refused with
  "nothing was changed", and a handler that cannot be restored keeps its entry
  so the next uninstall can retry.
- The panel remembered a save's or a create's draft before its command had
  started, so a second press could leave a pending draft for a request that was
  never sent, and the next completion would consume it. Every request now carries
  a token, the draft is recorded only once the command started, a completion
  carrying another request's token is ignored, and the panel's `launch` IPC entry
  goes through the same one-command-at-a-time guard and answers `busy` instead of
  reporting a launch it did not start.
- A create killed between publishing the compose and recording the settings left
  an instance the next create treated as absent and overwrote. Either file now
  means the instance exists; create refuses and says a previous create was
  interrupted, and `remove` clears it.
- Rebuilding a missing compose took defaults (4G, 2 cores, 64G, UTC and
  `INTERNET=on`) for every settings line it could not read, so a damaged offline
  instance could come back with network access. The rebuild now requires every
  field it writes and names the ones that are missing or invalid; a guessed
  compose is never produced.
- The plugin's launchers (`osw-windows-program.desktop` and one per
  `osw app add`) carried their marker as `X-Omarchy-Plugin: <id>`. A desktop
  entry is `key=value` lines, so that line was invalid and desktop parsers logged
  it on every read; it is now `X-Omarchy-Plugin=<id>`, and `osw app remove` and
  `--uninstall` still recognise the colon form an earlier release wrote.
- Connect on a machine whose Windows is still being installed looked like a dead
  button: the container is `running` while the image downloads the installation
  media and installs Windows, and `launch` spent its whole two-minute readiness
  bound polling an RDP port nothing could answer on, then reported "did not report
  ready". `up_wait` now asks the container's own process table whether QEMU exists
  and, after a five-second grace for a normal start, returns at once with the
  instance named as still being prepared and the console URL that shows the
  progress. A boot that is being waited for announces itself on stdout, so the
  panel shows that the wait is happening instead of the line from before it.
- `osw remove` on a machine whose compose cannot be rebuilt (damaged settings,
  missing credentials) fell through to the "clear the debris" branch and deleted
  the machine's configuration and disk without ever checking a plan. It stops and
  says what is wrong; only a directory with no settings at all is ever cleared.
- A test or development runtime could not take an instance lock at all: the lock
  path and its ownership were hard-coded for the production `/run/lock` tree. Such
  a runtime now keeps its lock under its own base, owned by the account that runs
  it, so `write_compose` and `remove` work outside a root install.

### Security

- Clearing the debris of an interrupted create runs `find -delete` over a
  root-owned tree. `-xdev` stops at a filesystem boundary but follows a bind mount
  of the same filesystem, so an anchor that was still mounted made the clear walk
  into the caller's live directory. The clear now derives the caller's storage and
  shared paths (they were empty in the privileged entry, which made the storage
  refusal compare against `""`), releases both anchors and refuses if anything is
  still mounted below the tree, and takes the instance lock, re-reading the
  settings under it so a create that finished meanwhile is not deleted.

## [0.3.0] - 2026-12-02

### Fixed

- A `remove` interrupted between its writes left an instance directory with no
  settings in it: nothing listed it, `remove` could not reach it, and it was
  root-owned files a user had to delete by hand. `remove` now clears such a
  directory (`__priv_clear_runtime`) — refusing if a container is still up, and
  refusing if the storage anchor still holds files rather than deleting data it
  cannot attribute. `status` on such a directory names the command that clears it.
  A `.compose.XXXXXX` temp left by a killed writer no longer keeps a removed
  instance's directory alive either, because removal empties the runtime directory
  depth-first instead of relying on `rmdir`.
- An instance whose compose went missing read as "not configured" while its
  disk, its credentials and all of its settings were still on disk: a writer
  killed between the two files — an interrupted create, a crash, an interrupted
  remove — looked like a deleted VM that had come back as a stranger. The
  compose is not the instance; `instance.conf` is, and it is what `status`,
  `launch` and `stop` now ask for. A compose that is absent while its settings
  survive is rebuilt from them (`ensure_compose`), byte for byte the compose
  those settings produced, and the rebuild says so before it happens. Without
  usable credentials it refuses and names the way back rather than guessing a
  password into a root-written compose. `TZ` is now recorded in `instance.conf`
  so the rebuild cannot silently move a guest's clock to UTC.

- A double click on a row's bin deleted the machine. Two presses are the panel's
  confirmation, and a double click delivers exactly two — one gesture, one
  bounce of the pointer, and the machine was gone. The second press now has to
  come more than half a second after the first, which a double click cannot do;
  the keyboard's `y`/`r` answer is unaffected, since typing a letter is already
  deliberate.


- Deleting from the panel did nothing: the panel runs without a terminal and
  `remove` opened `gum`'s confirmation, which needs `/dev/tty` and can only fail
  there ("could not open TTY"), so the engine reported a cancellation nobody
  gave. `remove` now takes `--yes` to skip that prompt, and the panel passes it —
  it has already asked twice, and a refusal by the engine is shown as
  "Could not remove …" with the engine's own message underneath. The prompt
  still guards a person at a shell, and the flag is refused if misspelled rather
  than being read as an instance name.

- A new machine's name could not be typed: the panel collected a name one key at
  a time through the same dispatcher the list uses for `j`, `k`, `h`, `l` and
  `x`, so those letters moved the cursor instead of reaching the name, and there
  was no backspace, no paste and no cursor to correct a typo with. The name is
  now an ordinary text field that takes the keyboard on open (the panel's own
  keys are blocked while it has the cursor), is lowercased when the engine is
  called rather than while typing, and offers `Tab` to reach the settings and
  `Enter` to create.
- The row controls and the dialog's buttons are icons instead of words: a pencil
  and a bin on every row (the bin turns into a check while it waits for the
  second press), a `+` for a new machine, a check for save/create and an ✕ for
  cancel. Each keeps its word as a tooltip. The glyphs are built from their code
  points: `"\uf012c"` in QML is U+F012 followed by a literal `c`, so the first
  attempt drew two stray characters instead of a check and a close.

### Added

- A `.exe` no longer dies at the file manager. `./install.sh` installs
  `osw-open-exe` and a `.desktop` entry that claims the Windows program types;
  a double click opens the bar panel, which states what the file is — *"a Windows
  program; Linux cannot run it, so it runs on a Windows machine"* — and offers
  the machines. The choice becomes the engine's own `--install <file> --instance
  <name>`, so the program is copied into the guest's share, started there, and
  the machine is started first if it was down. Without the widget the handler
  asks the same question in a terminal, and with no machine it says so instead
  of doing nothing. `openExe <file>` on the IPC target is the same dialog for a
  keybinding or a test.
- `SUPER + ALT + W` opens the panel. `install.sh` writes
  `~/.config/hypr/osw-bindings.lua`, includes it from `hyprland.lua` once, and
  `--uninstall` removes both; the entry is marked so a file the user edited is
  left alone.
- A monitor on every running row: a pointer way to open a session, which is what
  `Enter` already did from the keyboard. The running row had stop and restart
  but no way to get back into the machine.
- The bar carries the Windows mark and the number of running instances instead
  of the word `VM`, which is what the bar had room for and what the plugin is.
- Each row carries its own start, stop and restart controls: a play triangle
  while the machine is stopped, a stop square and a restart arrow while it is
  running, so a control that cannot do anything is never shown. `t` restarts the
  machine under the cursor, next to `Enter` (start) and `s` (stop). Start is the
  engine's `launch`, so it connects over RDP as `Enter` always did; restart is
  `relaunch`, stop is `stop`, and each reports `Stopping …` / `Could not stop …`
  rather than failing quietly. `tests/qml_logic.py` asserts the argv of all
  three and that a stopped machine offers no stop.
- `state` on the panel's IPC target returns what it is showing and holding as
  JSON, and `newMachine` opens the new-machine dialog, so a keybinding or a bug
  report does not need the screen.
- The bar panel edits machines instead of only launching them: each row has
  `Edit` and `Delete` controls (a pencil and a bin) and the panel a `+`. Edit
  and New machine open the same settings dialog — name, Windows version, RAM,
  cores, disk, internet, GPU and sound for a new machine; RAM, cores, internet,
  GPU and sound for an existing one, because disk size and version are read only
  when the disk is created. A save sends only what changed through the engine's
  own `config <name> KEY=VALUE`, and a create through `create <name> …`, so the
  panel remains a front end and never writes a setting itself. The panel says
  `Saving …` until the engine exits and reopens the dialog with the submitted
  draft when it refuses, so a failed write never reads as a saved one; numbers
  have `-`/`+` controls for the pointer, and a typed value outside the range is
  shown and refused instead of saving the last legal prefix.
- `tests/qml_logic.py` drives the real `Panel.qml` offscreen with stubbed
  `qs.Ui` and a stub engine on `PATH`: the cursor, both dialogs, the exact
  argument list every control produces and the delete that must be asked for
  twice are checked without a compositor.

### Changed

- The README carries the plugin id, kind, licence and the elevated paths a reader
  has to agree to before installing, and names the real clone URL instead of a
  placeholder: that is what the marketplace listing shows and checks.

### Added

- Hardware acceleration toggles per instance: `gpu` and `audio` settings, `--gpu`
  / `--audio` on `create`, and `config <name> gpu=on audio=on`. GPU hands the
  host's render node to the guest; audio attaches an HDA device and streams guest
  audio back over RDP.
- `--install <installer.exe> [--instance <name>] [--args ...] [--silent]` stages a
  Windows installer in the instance's shared folder and runs it inside the guest.

### Fixed

- A launched RDP session now names FreeRDP's ALSA backend explicitly. The bare
  `/sound` option resolved to the fake backend, so guest audio played and was
  never heard.

### Security

- The Windows image is pinned to an immutable digest
  (`dockurr/windows:6.06@sha256:…`) instead of the mutable `dockurr/windows`
  tag. The container runs with `/dev/kvm`, `/dev/net/tun`, `NET_ADMIN` and the
  guest's storage and share mounted, so a registry-side image change could
  otherwise introduce code with host-facing privileges without any commit here
  changing. The privileged writer now refuses a compose whose image carries no
  digest, a compose written before the pin existed is re-pinned in place the next
  time the VM starts (Docker recreates the container from the pinned digest; the
  guest disk and shared folder are untouched), and `tools/pin-image-digest.sh`
  turns a pin update into a reviewed commit.

## [0.2.0] - 2026-11-29

### Added

- A bar widget (`kinds: ["cli", "bar-widget"]`): a "VM" label that carries the
  number of running instances, and a panel listing every instance the engine
  reports — Enter launches, `s` stops, `r` asks twice before removing, `n` creates
  one with the engine's defaults, right-click opens the install wizard in a
  terminal. The panel reads `instances --json` and nothing else, so a state it
  shows is a state the engine reported.

## [0.1.0] - 2026-11-24

### Added

- The Windows VM engine as an installable Omarchy plugin: `omarchy-subsystem-for-windows`
  with `install`, `create`, `config`, `instances`, `launch`, `stop`, `status`, `remove`
  and `help`.
- One VM per named instance. The default instance keeps the historical
  `~/.windows` / `~/Windows` layout and port pair; named instances get their own
  storage, compose file, lock, ports and container name.
- `instances --json` for scripts and panels.
- `install.sh` copies the engine into `$PREFIX/bin` (default `/usr/local/bin`) as a
  root-owned file, because the privileged re-exec refuses symlinks. `--uninstall`
  removes only an unmodified copy.
- Shell suites for the compose/mount boundary, instance layer, launch/RDP
  readiness, readiness probing and installation; mutation testing over the engine.
