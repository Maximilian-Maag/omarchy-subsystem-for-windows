# Architecture

The plugin is one bash engine (`bin/omarchy-subsystem-for-windows`) plus an
installer. Every invariant below names the test that proves it.

## The privilege boundary

**The compose file is root-owned and written only by the elevated writer.**
`write_compose` always elevates; the user-side command never writes into the
runtime directory. The privileged writer validates every value again, because the
user-side prompt and the root-side writer are separate processes and the argument
list crosses the boundary. `tests/shell/test_windows_vm_compose.sh` drives the
writer and asserts the produced YAML.

**The elevated target is a regular root-owned file.** `priv_target()` accepts only
an installed file that is not a symlink, whose canonical path equals its own path,
and whose ancestors are root-owned and not group- or world-writable. A PATH shim or
a dev checkout is refused. `tests/shell/test_windows_vm_compose.sh` hides the
installed candidates and asserts that a PATH symlink cannot become the target.

**Mount anchors are validated, not trusted.** The container's storage and shared
folders are bind-mounted from the caller's home; the writer refuses a path that is
a symlink, a mount point, or outside the expected pair, and removal proves there
are no bind aliases before deleting anything. `test_windows_vm_compose.sh` and
`test_windows_vm_mount_boundary.sh` cover the writer and the EUID-0 boundary.

**Clearing an unfinished instance never crosses a mount.** A directory with no
settings is the debris of an interrupted create or remove, and clearing it runs
`find -delete` as root. `-xdev` stops at a filesystem boundary but follows a bind
mount of the same filesystem, so the clear derives the caller's storage and shared
paths (the privileged entry starts with them empty), releases both anchors, refuses
while anything else is still mounted below the tree, and takes the instance lock,
re-reading the settings under it: a create that published them meanwhile is a
machine, not debris. `tests/shell/test_windows_vm_clear_runtime.sh` builds real
binds in a mount namespace and proves both the refusal and that the caller's data
survives.

**The container image is immutable.** `IMAGE` is a `repo:tag@sha256:<digest>`
pin, and the privileged writer refuses to emit a compose for anything else. The
container gets `/dev/kvm`, `/dev/net/tun`, `NET_ADMIN` and writable guest storage
and share mounts, so a mutable tag (`dockurr/windows`, `:latest`) would let a
registry-side change introduce host-facing code while every commit here stayed
identical. A compose written before the pin existed still names the mutable
reference, and `up` would start exactly that, so bring-up re-pins it in place
first: `ensure_compose_image_pinned` runs in both up paths, refuses an untrusted
compose, refuses to rewrite without root, and replaces the single `image:` line
with the constant while leaving the settings, mounts and password untouched. The
user side forces that one elevation through `compose_needs_security_migration`.
Nothing resolves a tag at install or launch time: a pin update is a review step —
`tools/pin-image-digest.sh <tag>` resolves the digest, rewrites the single line
and leaves the diff to be read, tested and committed.
`tests/shell/test_image_pin.sh` asserts the pin's shape, the writer's refusal,
the repository parse and that the tool rewrites exactly the `IMAGE=` line;
`test_windows_vm_compose.sh` asserts the re-pin of an older compose and the
refusal of one with no image line.

## Instances

**One VM per instance, and every derived path follows the name.** An instance name
selects the runtime directory, compose file, container name, Docker project, port
pair, lock directory and storage folders. The default instance keeps the historical
layout so an install created before instances existed still matches.
`tests/shell/test_windows_vm_instances.sh` checks name validation, the derived
paths and ports, and the read-only listing.

**The settings are the instance; the compose is generated from them.** The
privileged writer publishes the compose first and the settings second, so a kill
between the two renames leaves a compose with no settings. Either file counts as
the instance, so a create refuses instead of overwriting the half-made machine,
and `remove` clears it. A compose is only rebuilt from a settings file that has
every field the writer emits: a missing `INTERNET` line used to fall back to `on`,
which could put a damaged offline instance back on the network.
`tests/shell/test_windows_vm_instances.sh` covers the interrupted write, a missing
line and the credentials refusal.

**A name is a path, a container name and a lock name.** It is validated as
`^[a-z0-9]([a-z0-9-]{0,30}[a-z0-9])?$` on the user side and again in the
privileged writer. `test_windows_vm_instances.sh` rejects dots, slashes, uppercase
and leading or trailing hyphens.

## The panel's dialogs

**The panel never holds a setting of its own.** Edit and New machine open one
dialog, and every value it offers ends up in the engine's own argument list: a
save is `config <name> KEY=VALUE` with only the fields that changed, a create is
`create <name> --version … --ram … --cores … --disk … [--no-internet] --gpu|--no-gpu
--audio|--no-audio`. A setting the panel wrote into an instance itself would be a
second source of truth beside the compose that root writes, so `configArgs()` and
`createArgs()` are the only producers of an argument list and `tests/qml_logic.py`
asserts them verbatim.

**Only what takes effect on the instance is offered.** The Windows version and
the disk size are read when the guest disk is created, so they belong to the New
machine dialog; offering them for an instance that already has a disk would
promise a change that never happens. That is why the edit dialog carries RAM,
cores, internet, GPU and sound and nothing else.

**Delete asks for the machine's name, typed.** Deleting destroys a disk, and the
list's bin sits one control away from a running machine's Stop, so a press there
opens a confirmation instead of acting: it names the machine under the cursor and
offers a text field, and only that exact name removes it. A double click, a
bouncing pointer or a stray letter can therefore delete nothing, and Enter on a
near miss says "Typed name does not match" and leaves the dialog open. The field
is a real editor rather than a key buffer, because the panel's dispatcher reads
`j`/`k`/`h`/`l`/`x` as list shortcuts: a name containing one could otherwise not
be typed at all. `tests/qml_logic.py` drives both halves — the wrong name runs
nothing, the right one hands the engine `remove --yes <name>` — and that the
confirmation's focus blocks the list's shortcuts.

**A panel has no terminal, so it never waits on a prompt it cannot answer.** The
engine's `remove` asked `gum confirm`, which opens `/dev/tty`; under the panel
that call can only fail, and the failure reads as "cancelled by user" — the whole
delete appeared dead. The panel therefore passes `--yes` (the typed name is the
confirmation), and the engine keeps the prompt for a person at a shell. The flag
is parsed before the instance name and an unknown option is refused, so a typo
cannot become an instance name. `tests/shell/test_windows_vm_remove.sh` asserts
both halves against a stub `gum` that fails when called.

**Pointer and keyboard are the same path.** Each control calls the function its
key calls, so a verb that exists only as a remembered letter is a missing
control, and `tests/shell/test_bar_widget.sh` checks that the words are present
in the panel that ships — as icon tooltips now, since the controls themselves are
glyphs. A number is reachable both ways too: `-` and `+` step it
for the pointer, `h`/`l`, Space and digits for the keyboard.

**The label is laid out for the bar it sits in, not for the one on the bottom edge.** Omarchy
4.5 / 4.6 can put the bar on a left or right edge, where a widget slot is one icon wide and as
tall as the label it holds. A count beside the mark then overflows the bar (the marketplace calls
that `bar-widget-no-vertical-support`), so the panel asks `bar.vertical` and `barLabel()` stacks
the count underneath the mark there. `qs.Ui`'s `Panel` is a popup base and does not lift `vertical`
off the host the way `BarWidget` does, which is why the panel derives it itself. The orientation is
a parameter of `barLabel()` rather than a property it reads, so `tests/qml/shell.qml` checks both
layouts with no bar to own one, and `tests/shell/test_bar_widget.sh` keeps the wiring honest: the
label is built from the count and that answer.

**A palette lookup goes through the alias, never the bare singleton name.** Qt 6.12
(Omarchy 4.5 / 4.6+) ships a `QtQuick.Color` value type, and a bare `Color.foreground`
imported from `qs.Commons` then resolves against that type instead of the theme: the
bar label loses its colour and the shell reports `qt612-unqualified-color`. The panel
therefore imports `qs.Commons as Commons` and asks for `Commons.Color.*`, and
`tests/shell/test_bar_widget.sh` refuses any bare palette key in the shipped QML, so
the regression cannot come back through a copy-pasted line.

**A row offers only the actions its state allows.** A stopped machine gets a play
triangle; a running one gets stop and restart. Start is the engine's `launch`,
because that is what starting a machine means here — it boots and connects over
RDP, the same call `Enter` makes — and restart is `relaunch`, which stops and
launches again. Showing a stop square on a stopped machine would be a control
that does nothing, and the panel's rule is that a click always does something.
`tests/qml_logic.py` drives start/stop/restart against the fixture and asserts
that a stopped machine ignores stop.

**A save is called saved only when the engine said so.** The submitted draft is
held until the process exits; exit 0 closes the dialog, and any other exit puts it
back with exactly the values that were sent and the engine's stderr still on the
error line. The panel shows `Saving …` in between, so a refused `config` can never
read as a saved one.

**A number is committed only when it is legal, and shown while it is not.** Digits
are displayed as typed, so a value outside the field's range stays visible and is
refused by Enter rather than silently saving the prefix that happened to parse
("90" over a 64 GB maximum must not become 9). Backspace edits the digits, and
the draft never holds a value the engine would reject.

**The name is a text field; everything after it is the panel's own cursor.** The
panel's key dispatcher owns single letters — `j`, `k`, `h`, `l` and `x` move the
cursor or delete — which is right for a list and wrong for a name. The name is
therefore a real `TextField` that takes the keyboard when the dialog opens, and
the dispatcher is `blocked` while it has focus. `nameEditing` (the intent) and
`nameFocused` (the fact) are separate: a field that never got focus must not
leave the panel keyless. `Tab` hands the keys back and moves to the first
setting, `Enter` creates from inside the field, and a click on another row does
the same.

**An icon is built from its code point, not from a `\u` escape.** A Material
Design glyph sits above U+FFFF, and `"\uf012c"` in QML is U+F012 followed by a
literal `c`: it draws two characters, not a check. `String.fromCodePoint(0xF012C)`
is the only form that survives, so each glyph is a named property (`iconEdit`,
`iconRemove`, `iconAdd`, `iconSave`, `iconCancel`) with its MDI name in a
comment. Every one keeps its word as a tooltip; the bar label stays a word.

The dialog runs on the panel's keyboard cursor rather than Qt's focus chain:
`test_bar_widget_dialogs.sh` -> `tests/qml_logic.py` loads the real
`Panel.qml` offscreen against stubbed `qs.Ui` and a stub engine on `PATH`, so a
check that could rewrite a VM is impossible and none of the panel's decisions
need a compositor. The suite emits the panel's key dispatcher signals (j/k, Tab,
Enter, Space, Escape, a typed letter, Delete), so the handlers behind the keys
are covered and not only the functions they call; the key-to-signal mapping is
Omarchy's `PanelKeyCatcher`, not this repository's. The one thing offscreen
cannot produce is an active window, so the name field's focus is modelled
(`nameFocused`) and what is asserted is the wiring, not the compositor's gift.

The one decision the harness cannot hold still is the queued listing refresh in
`Service.qml`: a probe cannot be kept in flight in a synchronous offscreen run,
so `refreshQueued` is reasoned rather than asserted.

## A double-clicked .exe

**The desktop cannot run it, and the panel says why instead of failing.** The
`.desktop` entry installed by `install.sh` claims the Windows program types and
calls `osw-open-exe`, a script rather than the widget, because the widget may not
be there: the handler asks the panel when its plugin directory exists and
`omarchy-shell` answers, and otherwise asks the same question with `gum` in a
terminal. It resolves the path first — the panel is another process with another
working directory — and it refuses a missing file before anything starts.

**Offering the handler is separate from defaulting to it.** Installing the entry
only adds a candidate; `--associate-exe` is the explicit choice that writes it
into `mimeapps.list` for the four executable and installer types. Before it does,
the handler each type had is recorded in
`~/.config/omarchy-subsystem-for-windows/exe-associations`, and `--uninstall`
restores it — but only while this install still holds the type, so a choice made
afterwards is never overwritten. The record is written before a single default
changes, and a record that cannot be written stops the takeover: an undoable
change or none. `--uninstall` keeps any entry whose handler it could not put
back, says which one, and finishes the rest of the removal, so a later uninstall
can retry rather than losing the way back. `tests/shell/test_install.sh` plants a
competing entry, takes the type over, re-runs the install and proves the original
survives the record, then uninstalls and proves it is back. It also proves a
takeover whose record cannot be written changes nothing, and that a handler that
cannot be restored keeps its record and is restored by the next uninstall.

**One request, one completion.** The engine is one process with one completion
callback, and every panel command runs through a guard that refuses a second one
while the first is alive. A save or create also carries a token: the draft in
flight is remembered only after its command actually started, and a completion
carrying a different token is dropped, so a stale draft can never be closed by,
or reopened against, another command's exit. The `launch` IPC entry goes through
the same guard instead of calling the service directly, and answers `busy` rather
than claiming a launch it did not start. `tests/qml/shell.qml` asserts both the
refusal and the ignored stale token.

**The dialog is a mode of the same panel, not a second window.** `openExe <file>`
sets the mode, stores the file's base name for display, and the panel renders the
pick list with the rows' controls hidden: in this mode a row is a button, not a
machine to manage. The heading and the one body line exist to answer the question
the file manager raises — *this is a Windows program; Linux cannot run it* — so the
choice reads as a choice about where, not whether.

**The run is the engine's own `--install`.** `runExe` calls `--install <file>
--instance <name>`, so the file is copied into that instance's shared folder and
started inside the guest, and a machine that is down is started first; the panel
never mounts a disk or reaches into the guest itself. The installer is published
as a one-shot RemoteApp: `wscript.exe` runs a hidden launcher from the share that
copies the file to `%TEMP%` — run straight from the UNC path, Windows puts its
"Open File - Security Warning" prompt in front of it and blocks the launch —
waits for the installer and exits with it, so the installer's window is the only
one that opens. An RDP alternate shell cannot do that here — the image autologons
a console session, and Windows ignores the alternate shell when a client
reconnects to an existing session, so the connection shows the desktop instead.
`tests/qml_logic.py` asserts the argument list, and `tests/shell/test_open_exe.sh`
covers the handler's four paths with stubs for `omarchy-shell`, `gum` and the
engine; `tests/shell/test_windows_vm_accel.sh` holds the RemoteApp arguments and
the generated launcher, and forbids a return to `/shell:`.

## Settings and the compose

**`instance.conf` is the instance; the compose is generated from it.** The disk,
the credentials and the settings are the machine — the compose is one derivation
of them, and nothing in it is data that exists nowhere else. So the two files can
part without the VM being lost: a writer killed between them, a crash, an
interrupted remove.

**A missing compose is rebuilt, not reported as missing settings.** `status`,
`launch` and `stop` ask `instance_exists()` for `instance.conf`, then
`ensure_compose()` regenerates the compose when it is absent, re-reading the file
rather than trusting whatever the shell last held — create, config and a rebuild
can run in one process, and a compose built from stale globals would be the
previous settings under the current machine's name. `TZ` is part of
`instance.conf` for that reason: a rebuild that defaulted to UTC would move a
guest's clock without saying so. Without credentials the rebuild refuses and
names the command that recreates the machine, because a compose with a guessed
password is a different machine wearing this one's name.

**Clearing what no instance owns.** A `remove` interrupted between its writes, or
a create killed before its settings landed, leaves a runtime directory with no
`instance.conf` in it. Nothing lists it, so `remove` is the only command that can
reach it, and until now the only way out was `rm -rf` by hand on a root-owned
directory. `remove` clears it through `__priv_clear_runtime`: no lock, because
the lock belongs to a machine and this is not one; a refusal if a container still
exists; a refusal if the storage anchor still holds files, because settings-less
storage cannot prove whose data it is; otherwise the anchors are unmounted and the
directory emptied depth-first — `rmdir` alone cannot clear the temp file a killed
writer left, and failing quietly there is what stranded directories in the first
place. `status` names the command for a stranded directory instead of only saying
"not configured".

`tests/shell/test_windows_vm_instances.sh` removes the compose from a created
instance and asserts the rebuilt file is byte-identical to the original, and that
a rebuild with no credentials writes nothing.

## Programs as windows

`osw app` publishes a guest program through RemoteApp. The constraint that shapes
it is the session: an RDP connection carries one, and a second `/app:` connection
takes it from the first, so the first program's windows disappear (FreeRDP 3.32
cannot send a further `RAIL_ORDER_EXEC` over an open connection; upstream PR
#13247 adds that behind `+rail-multi-exec` and is not merged). mstsc gets its
"one workspace, many apps" from exactly that channel.

So each instance has one long-lived connection, the hub, whose published program
is `wscript.exe` running `osw-hub.vbs` from the shared folder — a windowless host,
so no console window of its own appears on the desktop. The VBS copies
`osw-hub.ps1` out of the share into `%TEMP%` (the redirected drive is mounted only
after the session starts, so it cannot be the script's own path) and starts it
hidden. The loop polls a queue on the connection's redirected drive — a FUSE
filesystem on the host, so a poll costs microseconds, where the same poll over the
Samba share cost seconds and made a launch take most of a minute.

Starting a program writes one record (`exe=`, `args=`) into that queue. The loop
renames it (so a reconnect that re-executes the launcher cannot start the same
program twice), starts it, and writes the outcome beside the record; the record
vanishing is the host's acknowledgement, the `.result` file is whether Windows
actually started anything. Programs started that way belong to the same session,
so their windows arrive over the connection that is already open.

Liveness is two-sided: the guest rewrites `hub.heartbeat` every cycle and the host
reads its mtime, while the host owns the client's pid and checks that the pid is an
`xfreerdp3` of ours whose start time matches the one recorded beside the pid.
Neither side trusts a clock of the other. The loop exits on a `quit` record or when
its drive disappears, which is what a dropped connection leaves behind, and a stale
`hub.alive` pid from a previous boot never resolves.

The pid record lives beside `hub/`, not inside it: `hub/` is the redirected drive
the guest mounts, so a file there is guest input, and a pid read back out of guest
input would be a pid this side signals. Only what the guest must read or write —
the two payloads, the queue and the heartbeat — belongs in the drive. Nothing
signals a pid without first asking whether it is still ours: the command line says
`xfreerdp3`, and the start time from `/proc/<pid>/stat` says it is not a process
that inherited a recycled pid.

The desktop session is tracked the same way, in `desktop-<instance>.pid`, so the
hub can refuse while the desktop window is open: a Windows client edition has one
interactive session, and RemoteApp needs a new one.

## Launch

**A session that connected stops the VM; a session that never connected leaves it
running.** FreeRDP exits 0 for a closed window and 2, 4 or 12 for a logoff or the
server's session limit: those mean the session connected. Denied connections,
credential failures and transport errors never connected. `test_windows_vm_launch.sh`
covers both sets, and the readiness timeout reports "still booting" without
stopping the VM.

**A machine that has no guest yet is not waited for.** The container is reported
`running` while the image is still downloading the installation media and
installing Windows into a disk, and in that state nothing can answer on the RDP
port — on a first install it lasts tens of minutes. Polling it for the whole
two-minute readiness bound was a silence that ended in "did not report ready",
which reads as a broken button rather than an unfinished install. `up_wait` asks
the container's own process table (`docker top`, no exec, no extra elevation)
whether QEMU exists: a normal start brings it up within a second or two, so a
short grace is allowed and then the action returns at once, naming the instance
as still being prepared and the console that shows the progress. Once the guest
exists, the wait announces itself on stdout before polling, because the panel
shows the engine's last line and a silently waited bound looks dead.
`test_windows_vm_readiness.sh` pins the grace's length, the number of probes, that
a machine with no guest is never scanned for a boot line, and that a start which
is merely slow is still waited for.

**A launch without a terminal still reports failure.** A launcher (desktop entry,
keybinding) has no terminal to print into, so the failure goes through
`omarchy-notification-send`. `test_windows_vm_launch.sh` asserts the notification.

## Networking

**An internet-off instance cannot reach the network.** The container is attached to
a dedicated bridge with masquerading disabled, so the guest reaches the host's
published web console and RDP port but nothing beyond. The toggle recreates the
container's network attachment, which is a restart, not a live switch.
`test_windows_vm_compose.sh` asserts the network block in the compose.

## Installation

**The engine is copied, not symlinked.** `install.sh` copies the engine to
`$PREFIX/bin` and `--uninstall` removes only a copy identical to the checkout, so a
modified copy is reported and left alone. `tests/shell/test_install.sh` covers the
copy, idempotence and both uninstall paths.

## Audio

**Guest audio only reaches the host when the instance has a sound device and the
client names a real backend.** Both halves are required and neither is implicit:

- The image attaches an HDA device only when `AUDIO=Y` is in the container
  environment, so the engine writes it from the instance's `audio` setting and
  omits it entirely when the setting is off. A guest without the device produces
  no audio to redirect, however the client is configured.
- FreeRDP's bare `/sound` resolves to its fake backend on this build: the channel
  opens, the guest plays, and nothing is heard. The launch arguments therefore say
  `/sound:sys:alsa`, which reaches the host through PipeWire's ALSA bridge.

The device the image attaches is `hda-output`: output only. Microphone
redirection is sent (`/microphone:sys:alsa`) but has no capture endpoint to read
from until the guest is given a duplex device, so it is documented as silent
rather than advertised as working.

`test_windows_vm_accel.sh` asserts the compose carries `AUDIO: "Y"` when the
setting is on and omits it when off; `test_windows_vm_launch.sh` asserts the
client receives the ALSA flags.

## What is not covered here

A real Windows guest boot, RDP window and GPU/PCI passthrough are not exercised by
the suite. The tests stop at the compose boundary and at stubbed `docker` and
`xfreerdp3`; a real boot needs a host with KVM and a downloaded Windows image.
