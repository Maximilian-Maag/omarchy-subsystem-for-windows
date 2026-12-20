# Subsystem for Windows

Windows as a KVM guest inside a privileged Docker container, managed from the
Omarchy desktop. One VM per named instance, each with its own disk, ports, network
and settings. This repository packages the engine as an Omarchy plugin.

| Field | Value |
|-------|-------|
| Plugin id | `maximilian-maag.subsystem-for-windows` |
| Kind | `bar-widget` — entry point `Panel.qml` |
| Licence | MIT |
| Call it | `osw` — installed beside the long name, which still works |
| Requires | x86_64 host with KVM, Docker with the compose plugin, polkit **with an authentication agent**, `xfreerdp3` |
| Elevates | `install.sh` writes a root-owned copy to `/usr/local/bin`; the engine re-executes itself through `pkexec` for privileged actions |

## Install

```bash
git clone https://github.com/Maximilian-Maag/omarchy-subsystem-for-windows \
    ~/Work/omarchy-subsystem-for-windows
cd ~/Work/omarchy-subsystem-for-windows
./install.sh
```

Or let the plugin manager clone it, then run the installer it never runs itself
(the engine and the bar widget are two halves of one repo):

```bash
omarchy plugin add https://github.com/Maximilian-Maag/omarchy-subsystem-for-windows --yes
bash ~/.config/omarchy/plugins/maximilian-maag.subsystem-for-windows/install.sh
```

`install.sh` validates the manifest and copies the engine to
`/usr/local/bin/omarchy-subsystem-for-windows` as a root-owned file. The copy is
deliberate: every privileged action re-executes the command through `pkexec`, and
that path refuses a symlink or anything a non-root user could have written. Re-run
`./install.sh` after `git pull`.

## Remove

```bash
omarchy plugin remove maximilian-maag.subsystem-for-windows --yes
./install.sh --uninstall          # removes the copy on PATH and the `osw` alias
```

`./install.sh` also installs the `.exe` handler (`osw-open-exe`), a `.desktop`
entry that claims the Windows program types, and the keybinding above; all three
belong to the user, so run the script as yourself rather than through `sudo`.
Claiming a type is not the same as taking it over: install only offers the entry,
and `./install.sh --associate-exe` is the separate choice that makes it the default
for `.exe` and installer files. That path records the handler it replaced, and
`--uninstall` puts it back while this install still holds the type; a handler the
person chose afterwards is left alone. `--uninstall` removes the installed files
again, and it leaves the engine alone if the file on
PATH differs from this
checkout, so an unrelated command with the same name is never deleted. Instances
are not touched: `osw remove <name>` disposes of one.

An instance is its `instance.conf` — version, RAM, cores, disk, timezone,
internet, ports, GPU, audio, USB. The compose file beside it is generated from
those settings, so a compose that goes missing (an interrupted write, a crash
between the two files) is rebuilt from the settings instead of the instance
reading as gone; the engine says it is rebuilding before it does. The guest's
disk and credentials are never touched by that.

## Bar widget

With the plugin enabled, the bar carries the Windows mark and, while something
is up, how many instances are running; clicking it opens the panel. On a bar on
the left or right edge the count sits under the mark instead of beside it, since
a vertical slot is only one icon wide. Every
machine in the list carries a pencil and a bin (the words `Edit` and `Delete`
are their tooltips), plus a play triangle while it is stopped, or a monitor, a
stop square and a restart arrow while it is running; the panel has a `+` for a
new machine. The monitor is the pointer's way of doing what Enter does to a
running machine: open a session. The same things work from the keyboard:

```
Enter / Space  start the selected instance and connect over RDP
s              stop it
t              restart it (stop, then start and connect again)
e              edit its settings
Delete / r     remove it and its disk (asks for its name)
n / +          start a new machine
1–9            pick a machine by the number beside it
```

The state dot became a monitor for a running machine and a pause mark for a
stopped one, and each row carries its number in front so the digit shortcut is
visible.

A container that is still on its first boot — downloading the Windows ISO,
extracting it, installing Windows — is not shown as running: the row gets a
download icon, a progress bar and what the container itself reports. When the
download has a known total (the multi-connection aria2 path) the bar fills to
the percentage and says so; the single-connection fallback only reports bytes,
so the bar pulses and the downloaded size is printed instead. While a machine
is preparing it is not counted as running in the bar, offers no Connect or
Restart icon, and a click selects it instead of launching into a refusal.
Readiness is proven by the guest answering RDP; QEMU merely booting still
counts as `installing` while the unattended setup runs.
`osw instances` and `instances --json` expose the same state as `phase`
(`downloading`/`installing`/`starting`), `ready`, `progress` and
`progressText`.

`SUPER + ALT + W` opens the panel from anywhere; `./install.sh` writes that
binding into `~/.config/hypr/osw-bindings.lua` and includes it from
`hyprland.lua`.

The pencil and the `+` open the same settings dialog. It offers only what takes
effect on a machine: RAM, cores, internet, GPU and sound for an existing
instance, plus the name, Windows version and disk size for a new one. Disk size
and version are read when the disk is created, so they are not offered for a
machine that already has one. Each row has its own icon (a tag for the name, a
memory chip for RAM, a CPU for cores, a disk, a globe, a graphics card and a
speaker), the stepper buttons are a minus and a plus, and a switch shows a
check or a cross beside its value. The dialog's two buttons are a check (save
or create) and an ✕ (cancel); their words are the tooltips. In the dialog:

```
j / k         field
Space         change the value (a switch flips, a number steps, a version cycles)
h / l, - / +  step the value by one
0-9           type a number
Enter         save (update through `config`) or create (through `create`)
Esc           cancel
```

The name is an ordinary text field with the cursor in it: it takes every letter,
including `j`, `k`, `h`, `l` and `x`, which the list uses as shortcuts, plus
backspace, paste and the arrow keys. While it holds the cursor the panel's own
keys are off; `Tab` moves to the first setting and hands the keys back, and
`Enter` creates even from inside the field.

A save sends only the settings that changed, as `config <name> KEY=VALUE`; a
changed setting takes effect when the machine is restarted. The dialog says
`Saving …` until the engine answers, and a refusal brings the dialog back with
the draft it sent and the engine's own message, instead of reporting a save it
did not get.

The confirmation is the same kind of field: type the name, `Enter` deletes,
`Esc` cancels. It is not the create dialog's field — nothing typed for one
machine can be carried into the next question.

Delete asks for the machine's own name, typed into a field, and removes it only
when the text matches exactly: the bin is one key from a running machine's Stop,
and a press that lands on it by accident — a double click, a bouncing pointer —
has to become a decision. A wrong or half-typed name runs nothing and says
`Typed name does not match`; `Esc` leaves the machine alone.

Each number has `-` and `+` controls for the pointer, and digits typed on the
focused row are shown as typed: `90` in a field that stops at 64 stays on screen
and Enter refuses it, rather than saving the `9` the first digit happened to be.

The panel is built from `instances --json`, so nothing it shows is guessed. Put it
somewhere else in the bar with `omarchy bar move
maximilian-maag.subsystem-for-windows --section right`.

### From a script

The panel answers on its IPC target, so a keybinding can open the dialog it wants:

```
omarchy-shell maximilian-maag.subsystem-for-windows toggle      # open or close
omarchy-shell maximilian-maag.subsystem-for-windows newMachine  # the new-machine dialog
omarchy-shell maximilian-maag.subsystem-for-windows openExe F   # ask which machine runs F
omarchy-shell maximilian-maag.subsystem-for-windows state       # what it is showing, as JSON
```

`state` prints the mode, the cursor, the draft and the last argv it ran, so a
script — or a bug report — can say what the panel was doing without reading the
screen.

## Windows programs

A `.exe` is not a Linux program, so double-clicking one cannot run it here. The
handler `install.sh` installs claims the Windows program types and lands on a
panel that says exactly that — the file's name, one line explaining that it runs
on a Windows machine instead, and the machines to choose from:

```
Enter / click  run it on the selected machine
j / k          choose the machine
1–9            pick a machine by its number
Esc            cancel
```

The chosen machine gets it through the engine's own path (`--install <file>
--instance <name>`): the file is copied into the guest's share and started there,
and the machine is started first if it was down. The handler is a plain script,
so it also works without the widget: it asks in a terminal with `gum`, or says
that there are no machines yet. From a shell the same thing is

```bash
osw --install ~/Downloads/Setup.exe --instance work
```

## Programs as desktop windows

A program can also arrive as one ordinary window, tiled and focused like any
other, with no desktop behind it. That is RemoteApp — FreeRDP's `/app:` — and osw
calls it `osw app`:

```bash
osw app add word --exe 'C:\Program Files\Microsoft Office\root\Office16\WINWORD.EXE'
osw app run word --instance work
osw app list work
osw app stop work                    # close the connection, not the program
osw app doctor --instance work       # is RemoteApp allowed in that Windows?
```

`app add` also writes a launcher into `~/.local/share/applications`, so the
program is in the picker with everything else. A second program opened while the
first is up arrives as a second window over the same connection.

Windows gives an interactive session to one connection, and a published program
needs a fresh session: so `osw launch` (the whole desktop) and the app windows
cannot be open at once. `osw launch` refuses while app windows exist, and
`osw app run` refuses while the desktop window is open — each says which one to
close. `osw app stop` drops the connection, and the programs keep running in
Windows; `osw app run` brings their windows back.

FreeRDP's RemoteApp windows are X11 windows, so under Hyprland they are tiled
through XWayland: they scale with `/scale:` from the monitor, not with per-window
fractional scaling. `install.sh` writes window rules for the two helper windows
every such connection maps (`RemoteApp Marker Window`, `PopupHost`) and sends them
to a hidden special workspace.

## Requirements

- An x86_64 machine with KVM (the guest is x86_64).
- Docker with the compose plugin, and polkit for the elevation prompt — including a
  running agent (`hyprpolkitagent` on Hyprland). Without one, `pkexec` waits for a
  prompt that cannot appear, and every privileged action, in the panel or in a
  terminal, hangs with no message. `pgrep -a polkit-agent-helper-1` shows the
  prompt in progress; no agent process at all is the fault.
- `xfreerdp3` for the RDP window. `install` adds `freerdp`, `openbsd-netcat` and
  `gum` through `omarchy-pkg-add` when they are missing.

The command refuses to run on a non-x86_64 host before it defines anything.

## Commands

```bash
osw install                          # set up the default VM
osw create work --version 11 --ram 8G --cores 4
osw create offline --no-internet --start
osw instances [--json]               # list the VMs
osw config work ram=16G              # change a setting
osw launch work                      # start if needed, connect
osw relaunch work                    # stop, then launch again
osw stop work
osw status work
osw remove work                      # ask, then delete it
osw remove --yes work                # no prompt (the panel's path)
osw app add <name> --exe <path>      # a Windows program as a window
osw app run <name>                   # open it (and the connection it needs)
osw app list | stop | doctor         # what is defined, close, check the guest
```

`launch` starts the VM when it is not running, waits for the RDP port, and opens
the session. A machine that is still downloading or installing Windows has no
session to offer yet, so `launch` says so at once and names the console that
shows the progress rather than waiting out its two-minute bound. A session that
connected but ended (window closed, logoff, session limit) stops the VM; a
connection that never succeeded leaves the VM running and says so. `--keep-alive`
leaves the VM running after the session ends.

## Sound

Guest audio needs two things, and neither is on by default:

```bash
osw config work audio=on   # give the guest a sound card
osw stop work && osw launch work
```

`audio=on` makes the image attach an HDA sound device to the guest. The RDP
session then carries that audio back to the host, where the client plays it
through PipeWire's ALSA bridge. The client must be told the backend explicitly:
a bare `/sound` resolves to FreeRDP's fake backend on this build, so the guest
plays audio and nothing is heard. `launch` therefore passes `/sound:sys:alsa`.

The guest's HDA device is output-only. Microphone capture from the host needs a
duplex device the image does not attach, so `/microphone:sys:alsa` is sent but
yields silence until the guest has a capture endpoint.

## Runtime layout

The plugin shares the runtime namespace with the core `omarchy-windows-vm`
command, so either one manages the same VMs:

| Path | Purpose |
| --- | --- |
| `/var/lib/omarchy/windows/docker-compose.yml` | default instance compose (root-owned) |
| `/var/lib/omarchy/windows/instances/<name>/` | named instance compose and settings |
| `~/.windows`, `~/Windows` | default instance disk and shared folder |
| `~/.config/windows/credentials` | private 0600 copy of the guest password |
| `/run/lock/omarchy-windows-vm` | per-instance lock directory |

Install one of the two commands, not both on `PATH` at once: they would fight over
the same container names.

## Security model

The compose file is root-owned and written only by the elevated, input-validated
`write_compose` action. A root-invoked `docker compose up` must never consume a
file a user process could rewrite into a bind mount of `/`. Values that reach the
compose (version, RAM, cores, disk, ports, username, timezone, password, USB
pairs) are validated on the user side and again in the privileged writer.

The engine re-executes itself through `pkexec` after checking that the target is a
regular, root-owned file whose ancestors are not group- or world-writable. An
instance name is a directory, a container name, a Docker project name and a lock
directory, so it is deliberately narrow: lowercase letters, digits and hyphens.

The container image is pinned to an immutable digest
(`dockurr/windows:6.06@sha256:…`), never a bare name or a plain tag. The
container receives `/dev/kvm`, `/dev/net/tun`, `NET_ADMIN` and the guest's
storage and share mounts, so a tag would let a registry-side change run new code
with host-facing privileges while every commit here stayed identical. The
privileged writer refuses to emit a compose whose image carries no digest, and a
compose written before the pin existed is re-pinned in place the next time the
VM starts (Docker recreates the container from the pinned digest; the guest disk
and shared folder are untouched). Updating the pin is a reviewed commit, not a
runtime resolution:

```bash
tools/pin-image-digest.sh 6.07   # resolve the tag, rewrite the single pin line
git diff bin/omarchy-subsystem-for-windows
make test
```

Removal never trusts a path it can reach through a mount. The storage and shared
folders are bind-mounted from the caller's home into root-owned anchors; removal
re-proves both anchor identities, unbinds them, and deletes only through the
anchors. A directory left behind by an interrupted create is cleared the same way:
the caller's paths are re-derived, the anchors are released, and the clear refuses
while any mount is still present below the tree, so `find -delete` can never walk
into a live directory through a same-filesystem bind alias.

## Tests

```bash
make test          # policy, shell suites, mutation
make check         # policy + two fast suites
SKIP_MUTATION=1 make test
```

The shell suites drive the real engine with stubbed `docker`, `pkexec` and
`xfreerdp3`. The mount-boundary suites run in an unprivileged user namespace and
skip when one is unavailable.

`tests/qml_logic.py` drives the bar panel itself: it loads the real `Panel.qml`
offscreen against Omarchy's `qs.Commons`/`qs.Ui` (with `KeyboardPanel`, a layer
shell window, stubbed for a plain `Item`) and a stub engine on `PATH`, so the
cursor, both dialogs, the argument list every control produces and the delete
that asks for the machine's name are checked without a compositor and without
touching a VM. It needs `quickshell` and `/usr/share/omarchy/shell`; without them
that suite reports a skip.

## Layout

```
bin/omarchy-subsystem-for-windows   the engine (one bash script)
Panel.qml                           the bar widget and its panel (kind: bar-widget)
Service.qml                         polls `instances --json` for the panel
install.sh                          validate + copy the engine onto PATH
manifest.json                       plugin manifest (kind: bar-widget)
policy.json                         policy as code, test kinds, mutation floor
tests/shell/                        shell suites
tests/qml/                          offscreen harness stubs for the panel
tests/qml_logic.py                  drives Panel.qml offscreen (no compositor)
tests/mutation.json                 mutation targets and exemptions
tools/                              run_tests.sh, policy_check.py, mutator.py,
                                    pin-image-digest.sh
docs/architecture.md                the invariants and the test that proves each
```

## Licence

MIT — see [LICENSE](LICENSE).
