# Installing KWin (the KWin/Plasma family) on real WSL2

The fourth compositor family's walkthrough, for the same machine class as
[`docs/install-wsl.md`](install-wsl.md): real Windows 11 (or Windows 10 21H2+
with WSLg installed by hand), WSL2, Fedora. Read that document's §0 for the
host prerequisites — they are identical and not repeated here.

Like the sway and x11shim walkthroughs, this one has **nothing to build**.
KWin's nested Wayland backend offers OpenGL only when the host advertises
`zwp_linux_dmabuf_v1`, and against a host without it falls through to its own
QPainter/`wl_shm` software path — which is exactly what WSLg is. So v1 is pure
integration: your distro's stock `kwin` package, a launcher, a small config
directory, two keymap files, and the same Windows companion the other three
families use. **Zero compositor patches, zero Xwayland patches, nothing
compiled** ([`adapters/kwin/README.md`](../adapters/kwin/README.md)).

## What you actually get, said plainly

**This is standalone `kwin_wayland`, not the Plasma desktop.** There is no
panel, no `plasmashell`, no KRunner, no System Settings, no wallpaper and no
theme. What appears on screen is a window manager and whatever you run inside
it: KWin's own stock title bars, borders, Alt+Tab switcher and window
management, plus your applications. If you start it with no session command,
you get an empty grey compositor — that is correct, not broken.

That is the whole scope of v1 and it is a deliberate call, not an omission.
The full Plasma shell comes up through a systemd **user** unit graph, which
inside WSL means `[boot] systemd=true` and a distro-wide change to PID 1 —
something this project does not do to an existing WSL setup by default
([`docs/discussions/convenience-vs-freedom.md`](discussions/convenience-vs-freedom.md),
position #1). It is deferred rather than descoped, and
[`adapters/kwin/README.md`](../adapters/kwin/README.md) records the one
experiment that would settle it. The rice you get is stock KWin's, because
this project ships none of its own (position #4).

**Status, stated plainly.** Everything below is verified on this project's
parity rig (a headless Weston reproducing WSLg's no-dmabuf, `wl_shm`-only
protocol surface, with a nested sway supplying the `wl_seat` KWin requires at
connect time) and cross-checked against the shipped files. **None of it has
been run on a real Windows host with a real WSLg session yet** — the
golden-device pass has not happened. [`docs/verification.md`](verification.md)
§13 has this family's results in full and §14 the itemized list of what real
WSLg still has to confirm. Two categories on this page are unmeasurable here
rather than merely untested: **anything Windows-side**, and **anything
involving a keystroke** — the rig's host seat advertises `capabilities(0)`, so
no key on this page has ever been physically pressed against this stack. The
*keymap* KWin serves its clients is measured; the keypress is not.

**Use a different walkthrough if** you need X11 apps (§8 — v1 runs no Xwayland,
and there are two routes to X11 that do not involve waiting for v2), you want
GPU acceleration (§9 — v1 is CPU-composited; GPU needs a patched KWin and is
v2), or you want a desktop that comes with a panel and a launcher menu
(nothing in this project ships one, but the Hyprland family at least ships
keybind wiring: [`docs/install-wsl.md`](install-wsl.md)).

Everything each step creates — every file, every path, on both sides of the WSL
boundary, including the three the launcher creates and removes at runtime — is
inventoried in [Uninstall](#uninstall-everything-from-this-doc) at the end,
with the rows shared with the other adapters marked as such, and with the files
**KWin itself writes** listed separately as what they are: not ours, and not
ours to delete. Nothing here starts anything automatically at login. And once
it is running, [§11 Daily driving: the five keys](#11-daily-driving-the-five-keys)
is the cheatsheet — read it first if you already know this project's keys from
another family, because this is the one family where they work differently.

## 1. Get KWin

```sh
sudo dnf install kwin
```

That is the whole step, and it is the **only** command in this document that
needs root. On Fedora 42 it resolves to `kwin-6.6.4-2.fc42` from `updates` and
is a 24-package transaction: **14 MiB to download, 47 MiB on disk once
installed** (dnf reports both numbers and they are not the same one). It pulls
`kwin-common`, `kwin-libs`, `kglobalacceld`, `kscreenlocker`, `libkscreen`,
`kwayland`, `libplasma` and `qt6-qttools` — and **not** `plasma-workspace`,
which is the standalone scope showing up in the dependency graph.

**Install `kwin`, never `kwin-wayland`.** The binary this family runs,
`/usr/bin/kwin_wayland`, ships in the main `kwin` package at 6.6.4. A separate
`kwin-wayland` subpackage still exists in the base `fedora` repo but only at
the stale **6.3.4**. Typing `dnf install kwin-wayland` happens to resolve
correctly today anyway — `kwin` 6.6.4 carries
`Obsoletes: kwin-wayland < 6.3.90`, so both spellings produce a byte-identical
transaction — but on a distro without that obsoletes line the second spelling
gets you 6.3.4 (`docs/traps.md` #30).

Version note, measured rather than assumed: this project developed and tested
against `kwin-6.6.4-2.fc42` (`rpm -q kwin`), recorded in
[`docs/upstream-versions.md`](upstream-versions.md). There is no pin to match —
every flag the launcher passes is in that build's own `--help` — but 6.6.4 is
the only version any of this has run on, and one behaviour it depends on
(KWin ignoring keyboard options in `kxkbrc` while honouring
`XKB_DEFAULT_OPTIONS` from the environment, §5) is a 6.6.4 measurement rather
than a documented upstream contract.

One thing the package puts on disk that looks like a contradiction and is not:
`/usr/lib/systemd/user/plasma-kwin_wayland.service`. It has **no `[Install]`
section**, so nothing enables or starts it; it runs only if something
`BindsTo` it, and the target that does ships in `plasma-workspace`, which this
transaction does not install. This family neither enables nor starts it, and
its `ExecStart` (`/usr/bin/kwin_wayland_wrapper --xwayland`) is not the command
we run.

## 2. Install the launcher and its Windows-side helpers

```sh
mkdir -p ~/.local/bin ~/.local/share/wsl-desktop

cp integration/launcher/kwin-wsl              ~/.local/bin/kwin-wsl
cp integration/launcher/wsl-common.sh         ~/.local/bin/wsl-common.sh
chmod +x ~/.local/bin/kwin-wsl

cp integration/launcher/get-display-mode.ps1  ~/.local/share/wsl-desktop/
cp integration/launcher/restore-window.ps1    ~/.local/share/wsl-desktop/
cp integration/windows/winmode.ps1            ~/.local/share/wsl-desktop/
cp integration/windows/winmode                ~/.local/share/wsl-desktop/
chmod +x ~/.local/share/wsl-desktop/winmode
```

**The launcher is called `kwin-wsl` in the repo as well as on install, and that
break from the pattern is the point.** Families 1 and 2 keep the compositor's
name in the repo (`integration/launcher/hyprland`, `.../sway`) and rename on
install. Here the `kwin` package owns `/usr/bin/kwin` — a symlink to
`kwin_wayland` in 6.6.4, but a distro-owned path either way — so a
`~/.local/bin/kwin` would **shadow a distro binary** for anyone whose `PATH`
puts `~/.local/bin` first. Position #1 forbids that, so there is no name under
which this file can be installed that shadows anything. This is the same family
of hazard as `docs/traps.md` #1 and #17 approached from the other side: those
are about a launcher finding *itself*, this one is about a launcher hiding
*someone else's* program. The self-exec guard (`refuse_self_exec` in
`wsl-common.sh`) is still there as the backstop for a misnamed copy.

`wsl-common.sh` is the plumbing all four launchers share. It is *sourced*, so
it needs no `chmod +x`, and it must sit in the same directory as the launcher,
which resolves it relative to its own path and refuses to start with a clear
message if it is missing.

`~/.local/share/wsl-desktop` is `WSLDESK_HOME` (override with the env var of
that name). The four files there are the Windows-interop half: this launcher
uses `get-display-mode.ps1` to size the nested output and `restore-window.ps1`
+ `winmode.ps1` to un-minimize and fullscreen the WSLg host window. `winmode`
(the bash wrapper) resolves `winmode.ps1` relative to *itself*, not via
`WSLDESK_HOME`, which is why all four live together.

> **These files are one version-locked set. Upgrade them together.** The set
> for this family is `~/.local/bin/kwin-wsl`, `~/.local/bin/wsl-common.sh`,
> **both** files in `~/.local/share/wsl-desktop/kwin/` (`kwinrc` and `kxkbrc`,
> step 4), **both** keymap files in `~/.config/xkb/` (`symbols/wsl` and
> `rules/evdev`, step 5), and all four files in `~/.local/share/wsl-desktop/`.
> Three separate couplings make that a hard requirement rather than tidiness:
>
> * `kwinrc` is what **gates** the whole config directory. The launcher
>   prepends the directory to `XDG_CONFIG_DIRS` only when a readable `kwinrc`
>   is in it, so a `kxkbrc` sitting there without one is never read at all —
>   a session that starts fine with a dead Super key. The launcher does
>   announce the missing `kwinrc`, but as a config problem, without naming
>   that consequence; only the reverse case (`kwinrc` without `kxkbrc`) gets
>   an error that says in words the Super key will not work. Both measured.
> * The keymap needs **three** pieces to work and any one alone is inert:
>   `symbols/wsl`, the `wsl:fkeys` mapping in `rules/evdev`, and the launcher's
>   export. Two of the three fail *silently* (§5).
> * `wsl-common.sh` calls `restore-window.ps1` and `winmode.ps1` with
>   `-TitlePattern`, a parameter added in this release, and the restore loop
>   runs backgrounded with its output discarded — so a new `wsl-common.sh`
>   beside v0.1-era `.ps1` files produces **no error at all**: the compositor
>   starts and the WSLg window silently stays minimized. And
>   `~/.local/bin/wsl-common.sh` is **one file serving all four launchers**, so
>   copying it in for this family also changes what `~/.local/bin/hyprland`,
>   `sway-wsl` and `xwayland-wsl` source. **If you have any other adapter
>   installed, re-run its copy step in the same pass:**
>   [`docs/install-wsl.md`](install-wsl.md) steps 5 and 6,
>   [`docs/install-wsl-sway.md`](install-wsl-sway.md) step 3, or
>   [`docs/install-wsl-x11.md`](install-wsl-x11.md) step 2 — they copy from the
>   same source files, so one pass covers everything.

## 3. Install the Windows companion

`super-router.ps1` — the keyboard router that makes Super, Alt+Tab, Alt+F4 and
Ctrl+Esc reach this session instead of Windows — installs on the **Windows**
side and is shared verbatim with all three other families. Follow
[`integration/windows/README.md`](../integration/windows/README.md) (what it
touches, the opt-in autostart, and the `powercfg` sleep fix from
`docs/traps.md` #2), then come back.

Without it the Super key is dead in this session — not just for anything you
bind, but for KWin's own `Meta+` shortcuts — because WSLg's RDP client
(`msrdc.exe`) swallows the physical Super key before any compositor on this
side sees a scancode. The router sends F24 instead, and step 5's keymap turns
F24 back into `Super_L`/Mod4. It also swallows Alt+Tab and Alt+F4 (so Windows
does not act on them) and delivers `Alt+F13` and `Alt+F14` in their place —
see step 5 and the cheatsheet in §11 for what that means on this family
specifically, because it differs from the other three.

## 4. Install the config directory — a cascade, not a snippet you include

```sh
mkdir -p ~/.local/share/wsl-desktop/kwin

cp integration/config/kwin/kwinrc ~/.local/share/wsl-desktop/kwin/
cp integration/config/kwin/kxkbrc ~/.local/share/wsl-desktop/kwin/
```

**Your own `~/.config/kwinrc` is never read, written, moved or backed up by
anything in this project.** That is the promise, and the mechanism is what
makes it structural rather than a matter of care.

KWin has no `source`/`include` directive, so the pattern the other three
families use — you add one line to your own config that pulls ours in — cannot
work here. KConfig instead **cascades**: a `kwinrc` in a directory named by
`$XDG_CONFIG_DIRS` supplies keys, and your own `$XDG_CONFIG_HOME/kwinrc`
**overrides it, key by key**. So the launcher prepends one directory to
`XDG_CONFIG_DIRS` and does nothing else at all. The hazard runs the opposite
way from the other three families: our file is the **weaker** one by
construction, and anything you set yourself wins without you doing anything.

That is measured against a running `kwin_wayland` 6.6.4, not asserted: with our
directory on `XDG_CONFIG_DIRS` our value reaches KWin; with it absent KWin uses
its own default; with a *third* value of yours in `$XDG_CONFIG_HOME/kwinrc`
KWin uses yours — the third value matters, because it makes "you won"
distinguishable from "our file did nothing". Uninstall is deleting one
directory.

> **The one place this can surprise you: a *system-wide* layout.** Prepending
> puts our directory ahead of `/etc/xdg`, so where we do set a key we outrank a
> default your distribution or your administrator put there — and `kxkbrc` sets
> a keyboard layout. If your system is configured for, say, `de`, the session
> this launcher starts comes up on `wsl` instead, silently. Only a file of your
> own outranks us, so the fix is one file:
>
> ```sh
> printf '[Layout]\nLayoutList=de,wsl\nVariantList=,super\n' > ~/.config/kxkbrc
> ```
>
> `wsl` composes as an additional group, so both layouts stay available and the
> Super wiring still applies. The "your file always wins" promise is about
> **your** file; it was never a promise about the system's.

The shipped `kwinrc` **sets nothing** — zero keys — and that is a finding
rather than an oversight. KConfig has no config-error channel whatsoever: a
bogus group and a bogus key produce no warning, no log line, no D-Bus signal
and no exit code anywhere, while the valid keys in the same file still work
(`docs/traps.md` #26). A key that does nothing is therefore indistinguishable
from a key that works, so this family only ships a setting that can be shown to
have an observable effect with a negative control — and under that rule nothing
survived. The screen locker, the one key class that was expected to land there,
turned out to need a command-line flag instead (§7). The file still ships
because its presence is what turns the cascade on for the whole directory, and
`kxkbrc` beside it carries the wiring that is left.

## 5. Install the keymap — two files, and one of them is a **merge**

```sh
mkdir -p ~/.config/xkb/symbols ~/.config/xkb/rules

cp integration/keymap/wsl-symbols ~/.config/xkb/symbols/wsl
cp integration/keymap/wsl-rules   ~/.config/xkb/rules/evdev   # ONLY if you have no such file — see below
```

Both file **names** are load-bearing: `wsl` is the layout name step 4's
`kxkbrc` asks for, and `evdev` is the rules set KWin asks libxkbcommon for.
libxkbcommon 1.8.1 searches `$XDG_CONFIG_HOME/xkb` ahead of the system tree, so
this needs no root and touches nothing under `/usr/share/X11/xkb`.

> **If `~/.config/xkb/rules/evdev` already exists, do NOT copy over it.** This
> is the one path this project ships that lands in a namespace that is not
> ours and that you may already own. Everything else we install goes into our
> own directory or under a name only we use. Merge instead: copy the two
> mapping lines from the bottom of `integration/keymap/wsl-rules` into your
> file, keeping **your** `! include` first. That is all our file adds. And if
> your own file has no `! include %S/evdev` line at all, add one at the top
> before merging, or your rules replace the system's instead of extending them.

**Why the split, and why the launcher rather than the config file.** The evdev
rules resolve a layout to `pc+wsl(super)+inet(evdev)`, and `inet` merges
*after* the layout component. So:

- **FK24 → `Super_L`/Mod4** lives in the layout section of `symbols/wsl` and
  survives, because `inet` never mentions FK24. This is the Super key.
- **FK13 → `F13` and FK14 → `F14`** cannot live there — `inet` takes them
  straight back to `XF86Tools` and `XF86Launch5`. They live in an `fkeys`
  section reached as an XKB **option**, because options are the one component
  class XKB merges last. `rules/evdev` is what maps the option name
  `wsl:fkeys` to that section, and `kwin-wsl` is what requests it, by exporting
  `XKB_DEFAULT_OPTIONS=wsl:fkeys` — only when both files are present *and* the
  rules file really carries the mapping.

The export exists because **KWin 6.6.4 ignores keyboard options set in
`kxkbrc` entirely**. That is not a fact about our file: a stock option defined
in the system rules and needing nothing of ours (`caps:swapescape`) also does
nothing there, under both `Options=` and `X11Options=`, while the same option
set in the environment works. The three pieces only work together, and
`integration/keymap/wsl-symbols`' own bottom section is the map of all three
plus the three routes that were measured dead on the way to this one.

**What this actually delivers, read out of the keymap KWin serves its clients**
(not out of its config, and never out of a byte count — see `docs/traps.md`
#32 for why a size comparison is blind to half of it): with the pack installed,
`FK13=F13`, `FK24=Super_L` folded into Mod4, `FK14=F14`. With it absent, on an
otherwise identical host and launcher: `FK13=XF86Tools`, `FK24` absent,
`FK14=XF86Launch5`.

**A missing piece is silent, and this is the failure most likely to happen to
you.** If `kxkbrc` is installed but `symbols/wsl` is not, KWin falls back to
exactly the stock keymap and starts normally — it does **not** refuse to start
the way sway does with an unreadable `xkb_file`, and it says nothing at all.
If the rules file exists but the merge never happened, libxkbcommon prints
`Unrecognized RMLVO option "wsl:fkeys" was ignored` once and carries on with
the two keys dead. The launcher is the thing that will actually tell you: it
refuses to export an option nothing can resolve and names the file that is
missing or unmapped. If your Super key is dead, look for a missing file rather
than an error message that is never coming.

## 6. Choose and install a session command — we ship none

This project ships **no terminal, no panel, no desktop environment and no
rice**, permanently (position #4). KWin with nothing running in it is a real,
working compositor, but it is an empty grey rectangle. So pick something and
install it yourself:

```sh
sudo dnf install konsole      # or: foot, kitty, alacritty, xfce4-terminal, ...
```

Then either pass it as the launcher's argument (`kwin-wsl konsole`) or set
`WSLDESK_KWIN_SESSION='konsole'` in the environment you launch from. With
neither, KWin comes up bare and the launcher prints the exact
`WAYLAND_DISPLAY=` line to run things against it by hand.

The two forms are not equivalent, on purpose. An **argument** runs directly,
with no shell interposed. A **string** in `WSLDESK_KWIN_SESSION` runs through
`bash -c`, so environment prefixes, quoting and pipelines work the way you
already expect (`WSLDESK_KWIN_SESSION='GDK_BACKEND=wayland foot'` is an
ordinary thing to write and does what it looks like). The launcher supervises
whichever you use and its own exit status is the session's; when the session
exits, the compositor is stopped.

## 7. First run

Do a dry run first. `WSLDESK_DRY_RUN=1` makes the launcher print every variable
it would export and every side effect it would perform, then exit 0 having done
none of them. The *decisions* still run for real — the socket-name check reads
`$XDG_RUNTIME_DIR` and the config check stats one path — because a dry run that
guessed would be announcing an argv the real run would not use:

```
$ WSLDESK_DRY_RUN=1 kwin-wsl foot
[kwin-wsl] socket: KWin will serve wsl-kwin-1067527 (never its own 'wayland-0' default), and that name is this run's identity token.
EXPORT XDG_CONFIG_DIRS=/home/you/.local/share/wsl-desktop/kwin:/etc/xdg
[kwin-wsl] cascaded config: /home/you/.local/share/wsl-desktop/kwin prepended to XDG_CONFIG_DIRS (your own $XDG_CONFIG_HOME/kwinrc still wins over it, and is never read or written by this launcher).
EXPORT XKB_DEFAULT_OPTIONS=wsl:fkeys
[kwin-wsl] keymap: XKB_DEFAULT_OPTIONS=wsl:fkeys exported — this is what makes F13/F14 (Alt+Tab, Alt+F4) reach the session; KWin ignores the same option set in kxkbrc.
ACTION query the Windows primary display's real mode via powershell.exe -File get-display-mode.ps1 (EnumDisplaySettings, not WMI)
[kwin-wsl] geometry: asking for 1920x1080 (host reports 1920x1080@60; the refresh rate is not a KWin argument).
[kwin-wsl] geometry: --width/--height are a request — KWin's nested output is an xdg_toplevel and the host's configure() has the last word (measured: three different requests, one identical nested size).
ACTION background retry loop (up to 30x, 1s apart): restore-window.ps1 (find 'KDE Wayland Compositor*', SW_RESTORE, position, foreground), then winmode.ps1 fullscreen
ACTION spawn dbus-run-session -- /usr/bin/kwin_wayland --wayland-display wayland-0 -s wsl-kwin-1067527 --width 1920 --height 1080 --no-lockscreen (QT_FORCE_STDERR_LOGGING=1 in its environment; no compositor env var of any kind), private bus, dies with the run
ACTION once that private bus is up: read its address back from /run/user/1000/wsl-kwin-1067527.dbusaddr and export DBUS_SESSION_BUS_ADDRESS for the session, so the session and the compositor share ONE bus
ACTION wait up to 10s for /run/user/1000/wsl-kwin-1067527 to appear, then re-check the identity conjunction (comm kwin_wayland + our own -s wsl-kwin-1067527 + starttime)
EXPORT WAYLAND_DISPLAY=wsl-kwin-1067527
[kwin-wsl] your WSLg session is untouched: it keeps WAYLAND_DISPLAY=wayland-0, and only the session started here sees wsl-kwin-1067527.
ACTION run the session command as a supervised child: foot
ACTION when it exits: TERM the identity-checked kwin_wayland (comm + our own -s wsl-kwin-1067527 + starttime), never the dbus-run-session wrapper, then remove /run/user/1000/wsl-kwin-1067527{,.lock} if KWin left them behind
```

Five things there are worth reading twice.

**There is no `EXPORT` line for a compositor variable, and that is the entire
"GPU story" of v1.** sway needs `WLR_RENDERER=pixman`; KWin selects its
compositing path itself from what the host advertises, so there is nothing to
select and nothing to force. No `KWIN_*`, no `AQ_*`, no `HYPRLAND_*` and no
`WLR_*` variable is set on this path, and the dry-run suite asserts all four
namespaces are empty.

**`-s wsl-kwin-<pid>`, always.** `kwin_wayland` runs *two* sockets: the host
one it connects to (`--wayland-display`) and the one its **own** embedded
compositor serves. Left alone the second defaults to the literal name
`wayland-0` — a name a live session can already hold. The launcher always
passes a per-run name, refuses rather than walking up to the next one if that
name is somehow taken, and uses the same name as this run's identity token when
it comes time to signal anything.

**The private bus, and the hand-back.** KWin wants a session bus (it is not
fatal without one, measured, but half of KDE's plumbing is D-Bus). A plain WSL
shell usually has no `DBUS_SESSION_BUS_ADDRESS`, so the common path is the one
above: `dbus-run-session` starts a bus that lives exactly as long as the
compositor and leaves nothing resident — never `dbus-launch`, whose own man
page says the daemon "will not be terminated automatically on logout". The
second `ACTION` line is the launcher handing that bus' address to **your
session** as well, so an application you start can actually reach KWin. If you
already have a session bus, it is reused and no second bus is started.

**`--no-lockscreen`, and it is not a preference.** A standalone KWin registers
a working screen locker — it owns `org.freedesktop.ScreenSaver`, so any
application on the bus can lock it — but the locker's *greeter* needs QML from
`plasma-workspace`, the package this scope deliberately does not install. When
it collapses it takes the session with it: 6 measured runs out of 6 ended with
SIGUSR1 across the whole session at exit 138, and a client that connected
during the locked window hung instead of being served. A config key cannot fix
that (a cascaded `kscreenlockerrc` disabling autolock was run three times
against three stock runs and was byte-identical); a key can stop a timer, it
cannot unregister a D-Bus method. The flag removes the mechanism outright.

**`--width`/`--height` are a request.** KWin's nested output is an
`xdg_toplevel` and the host's `configure()` has the last word: three different
requested geometries (1024x768, 800x600, 1280x720) all produced one identical
nested output size on the rig. The flags are passed because they are the
initial ask and cost nothing. Nothing anywhere should assert an exact nested
resolution, including you.

Then, for real, from a WSL shell:

```sh
kwin-wsl konsole
```

The first GUI program in a WSL2 session makes Windows start WSLg's own
RDP-backed desktop behind the scenes; this compositor runs inside it. A window
titled **`KDE Wayland Compositor WL-0 — ...`** should appear and, within a few
seconds, go fullscreen — that is the background retry loop above. The title is
KWin's own, taken from its real `set_title` request on the rig; KWin **rewrites
it at runtime** (a second title, `KDE Wayland Compositor WL-0- Output disabled`,
appeared in the same run), which is why the pattern the Windows helpers are
given stops at the stable prefix `KDE Wayland Compositor*`. Every family needs
its own pattern and getting it wrong is invisible until a real Windows box.

Ctrl-C in the launcher's terminal stops a bare compositor; with a session
command, exiting the session stops it. Either way the launcher stops the
compositor it started — identity-checked first, so it never signals a process
it cannot prove is its own — and removes the three per-run files. Nothing it
made outlives it.

## 8. Xwayland is off in v1 — and X11 apps have two routes today

`kwin_wayland` spawns Xwayland only when `--xwayland` is passed, and this
launcher never passes it. Turning it on would not give you working X11 apps; it
would give you the failure the Hyprland adapter's patch 0003 exists to fix.
KWin's `XwaylandLauncher::start()` builds a hardcoded argv with **no `-shm`
flag and no setter to request one**, so on a genuinely dmabuf-less host its
glamor path dies on the first `wl_surface.attach`. Family 2 made exactly this
call (`xwayland disable`) and shipped it. The one-commit KWin patch that would
fix it is v2 scope, alongside GPU.

Two routes to X11 apps that do not involve waiting:

- **Layer the x11shim family on top.** A rootful `-shm` Xwayland
  ([`docs/install-wsl-x11.md`](install-wsl-x11.md)) is an ordinary Wayland
  client and needs only `wl_shm` + `xdg_wm_base` from its host. Running one
  inside a KWin session should work the same way it does inside Hyprland — but
  nobody has run that combination, it is on the deferred list rather than in
  the tested set, and one rig run would settle it. Do not read this bullet as a
  tested configuration.
- **Use the X server your outer session already has.** And note this, because
  it will otherwise surprise you: **`DISPLAY` is deliberately left exactly as
  it was.** An X11 application started inside the nested KWin session reaches
  your *outer* session's X server, not one of ours — its window appears
  alongside your WSLg session's other windows rather than inside the KWin
  window. That is a consequence of running no Xwayland here, not a bug, and the
  launcher prints a line saying so on every start. If you would rather it not
  happen, `env -u DISPLAY <app>` per application.

## 9. GPU

Read [`docs/hardware-support.md`](hardware-support.md) first if you have not;
all three of its guarantees apply here unchanged.

**The compositor itself is CPU-side by construction in v1.** KWin auto-selects
its QPainter path against a host with no dmabuf and presents through `wl_shm`,
which the rig confirmed directly from KWin's own D-Bus (`Compositing Type:
QPainter`) with the wire log agreeing (`wl_shm_pool.create_buffer` > 0, zero
`zwp_linux_buffer_params_v1.create`). That is the whole architecture of this
adapter, and it is why it needs no patch. GPU compositing needs a patched,
COPR-built KWin and is v2 ([`adapters/kwin/README.md`](../adapters/kwin/README.md)
sizes the series at three commits).

**Your applications are a separate question.** The launcher forces nothing —
no vendor detection, no driver override, no `GALLIUM_DRIVER` of our own
(guarantee 2) — so apps inside the session inherit whatever the environment you
started the launcher from has. On a box where the Hyprland adapter's
auto-detection has already pinned `GALLIUM_DRIVER=d3d12`, GL apps in here take
that path too, which on Intel Arc / Xe is the known-broken one that renders
black at a full frame rate. The escape is Mesa's own and it is **not** the
one-variable form you would expect:

```sh
env -u GALLIUM_DRIVER -u MESA_LOADER_DRIVER_OVERRIDE LIBGL_ALWAYS_SOFTWARE=1 <your app>
```

Adding `LIBGL_ALWAYS_SOFTWARE=1` on top of a pin does not compose —
`docs/traps.md` #21 has the mechanism and the measurements. Strip the pins as
well as setting the escape, or set it once in the environment you start
`kwin-wsl` from and let everything inside inherit it.

## 10. Troubleshooting

**KWin exits immediately and the terminal says
`wl_seat isn't supported by the host compositor`.** KWin hard-fails at connect
time if its host advertises no `wl_seat` — a stricter requirement than either
wlroots or Xwayland. Real WSLg does advertise one, so this is mostly a sign
that `WAYLAND_DISPLAY` is pointing somewhere unexpected (a headless or nested
compositor of your own, for instance). It is also the exact failure this
project's rig reproduces deliberately, as a negative control.

**The window appears, then everything dies at once with status 138.** That is
the screen locker collapsing, i.e. `--no-lockscreen` is not on the command
line — which means your `kwin-wsl` is older than this release. Re-copy it
(step 2). Nothing you can put in a config file substitutes for the flag.

**`kwin_wayland` died and printed nothing at all.** Qt6 on Fedora sends KWin's
messages to the systemd journal when it thinks stderr has no console, and the
failure is worse than an empty log — the log stays *full* while every Qt line,
including the cause of death, vanishes (`docs/traps.md` #28). The launcher sets
`QT_FORCE_STDERR_LOGGING=1` for the compositor precisely so this does not
happen to you; if you are running `kwin_wayland` by hand, set it yourself, or
read `journalctl --user -b` instead.

**The Super key does nothing.** Three things have to be true: the Windows
companion is running (step 3), `~/.config/xkb/symbols/wsl` exists, and
`~/.local/share/wsl-desktop/kwin/kwinrc` exists so the launcher prepends the
directory that `kxkbrc` lives in. The launcher reports the second and third on
every start. Nothing else will report anything — a half-installed keymap is
silent by construction (step 5).

**Super works, Alt+Tab and Alt+F4 do nothing.** Either the `wsl:fkeys` mapping
is not in `~/.config/xkb/rules/evdev` (the launcher says so and refuses to
export the option), or the keys arrive correctly and nothing is bound to them —
which is the default state on this family. See §11; this is the one place where
this family's keyboard story genuinely differs from the other three.

**The launcher refuses: "the per-run socket name this launcher would use is
already taken".** A previous run crashed hard: KWin does **not** remove its own
socket when it dies, so `$XDG_RUNTIME_DIR/wsl-kwin-<pid>` and its `.lock` can
outlive it, and this run happened to get the same pid. The launcher refuses
rather than walking up to another name, because walking up is how a launcher
lands next to a live session's sockets. Check nothing is serving it, then
remove both files.

**Applications in the session cannot reach KWin over D-Bus.** The launcher
prints a loud message if it could not hand the private bus' address back. Check
`echo $DBUS_SESSION_BUS_ADDRESS` inside the session: it should be a
`unix:path=/tmp/dbus-...` address, the same one the compositor has.

**`~/.config/kwinrc` appeared and I never made one.** KWin wrote it, the way
KWin does on any machine — see the uninstall table's second half. Nothing in
this project writes it, and nothing in this project will delete it for you.

**Anything not specific to this compositor** — WSL's DNS proxy dying,
`find -newermt` through `/mnt/c`, `pgrep -f` matching itself, links opening in
the Windows browser, greyscale font rendering — is in
[`docs/install-wsl.md`](install-wsl.md) §10 and [`docs/traps.md`](traps.md),
and applies here unchanged.

## 11. Daily driving: the five keys

The keys that matter once it is running. The first three drive the **Windows**
window your whole Linux session lives in; the last two are routed in from
Windows by `super-router.ps1`.

| Key | What it does | On this family |
|---|---|---|
| **Super+F9** | minimize the WSLg window back to Windows | `winmode minimize 'KDE Wayland Compositor*'` — **you bind it, or run it** |
| **Super+F11** | borderless fullscreen over the taskbar | `winmode fullscreen 'KDE Wayland Compositor*'` — same |
| **Super+Shift+F11** | back to a normal window | `winmode windowed 'KDE Wayland Compositor*'` — same |
| **Alt+Tab** | arrives as the chord `Alt`+`F13` | KWin's *Walk Through Windows*, once you point it at that chord |
| **Alt+F4** | arrives as the chord `Alt`+`F14` | KWin's *Window Close*, once you point it at that chord |

**What is different here, stated first because it is the thing that will
otherwise waste your afternoon.** On the other three families the compositor
config we ship carries these five binds. This family ships **no binds at all**
— its config directory sets a keyboard layout and nothing else — so all five
keys *arrive* correctly and nothing acts on them until you say what should.
That is position #4 applied literally plus this family's own rule that a line
nobody has watched take effect does not ship, and it is why the table above
says "you bind it" rather than naming a file of ours — and a cascaded bind of
ours could not have worked anyway: KWin writes your `~/.config/kglobalshortcutsrc`
**in full on its first run** (measured across four fresh HOMEs —
`.superpowers/sdd/2026-08-13-kwin-adapter-v1/task6-evidence/kwin-authored-files.txt`,
a gitignored workspace capture), and your file outranks our directory in the
cascade, so any default of ours would be shadowed the moment KWin starts.

**Alt+Tab and Alt+F4.** KWin's own defaults for these actions are the physical
chords `Alt+Tab` and `Alt+F4`, which never arrive: the router swallows both on
the Windows side (so Windows does not switch apps or close the WSLg window) and
sends `Alt+F13` / `Alt+F14` instead. Point KWin's own actions at what actually
arrives by adding two lines to `~/.config/kglobalshortcutsrc`, in the `[kwin]`
group KWin itself writes there:

```ini
[kwin]
Walk Through Windows=Alt+F13,Meta+Tab\tAlt+Tab,Walk Through Windows
Window Close=Alt+F14,Alt+F4,Close Window
```

The three fields are *active shortcut*, *default shortcut*, *friendly name* —
that format and those two entry names are copied out of a
`kglobalshortcutsrc` a real nested KWin 6.6.4 wrote for itself on this
project's rig, not from documentation. The middle field is left at KWin's own
default on purpose, so "reset to defaults" still means something. **Two honest
notes:** these two lines have never been pressed — the rig advertises no
keyboard capability, so no keystroke can reach KWin here at all, and this is
the same limit `docs/install-wsl-x11.md` states for its own bind examples. And
`kglobalshortcutsrc` is **your** file, not one this project installs; if you
add these lines, the uninstall table's last row is where they are recorded.

**Super+F9 / F11 / Shift+F11.** These three are not window-management actions,
they are an external command: `winmode` calls PowerShell to drive the WSLg host
window. A full Plasma session has machinery for binding a command to a key
(`khotkeys`); standalone KWin's own shortcut list is internal window actions,
and the standalone scope is exactly what leaves that machinery out. So on this
family, until you install something that binds commands, they are commands you
run rather than keys you press:

```sh
~/.local/share/wsl-desktop/winmode fullscreen 'KDE Wayland Compositor*'
~/.local/share/wsl-desktop/winmode windowed   'KDE Wayland Compositor*'
~/.local/share/wsl-desktop/winmode minimize   'KDE Wayland Compositor*'
```

**The title pattern is not optional on this family.** `winmode.ps1`'s built-in
default is the *Hyprland* adapter's window title; call it with one argument
here and it will look for a window that does not exist. Pass
`'KDE Wayland Compositor*'` every time.

**`windowed` is the one to remember.** Borderless fullscreen removes the title
bar, so from the Linux side that command is your only way back out of it.

All five depend on both halves of the Super-key contract: `super-router.ps1`
(step 3) turning the physical keys into F24/F13/F14 on the Windows side, and
step 5's two keymap files turning them back into `Super_L`/`F13`/`F14` on this
side. If all five are dead, the Windows companion is what to check first.

## What is shared with the other three installs

| Component | Shared? |
|---|---|
| Windows companion (`super-router.ps1`, autostart, `powercfg`) | Shared, identical — [`integration/windows/README.md`](../integration/windows/README.md) |
| `wsl-common.sh` | Shared file, one copy per launcher directory — see step 2's blockquote |
| `WSLDESK_HOME` (`.ps1` helpers + `winmode` wrapper) | Shared directory, one copy serves all families that use it |
| Launcher | Separate: `~/.local/bin/kwin-wsl` |
| Config | Separate **and a different shape**: a directory the launcher points at (`~/.local/share/wsl-desktop/kwin/`), not a snippet you include from your own config |
| Keymap | **Different file, different mechanism.** The other three load a complete keymap (`wsl-keymap.xkb`) from a path; KWin has no such setting, so this family ships an XKB layout component plus a rules mapping into `~/.config/xkb/`. Both trees can coexist — they are different files in different places |
| Compositor package | Separate: `kwin` (this one) vs `sway` vs the built Hyprland stack |
| `vgem`, `video` group, `/tmp/.X11-unix` handling | None of it — like sway v1, this family opens no DRM node and runs no X server |
| XWayland | Off in v1 (§8), same call family 2 made |
| Generated config file | **None.** Every other family writes one on each start; this one passes the host-derived size on the command line instead, so there is no generated file to inventory or to edit by mistake |

All four families can be installed side by side; they share the rows marked
above and nothing else. That also means the uninstall below deletes files the
other adapters still need, if you keep them — the rows say which.

## Uninstall (everything from this doc)

Reverses each step above, in the same order. Skip rows for steps you didn't do.

### Files this project installs

| What | Where exactly | From step |
|---|---|---|
| The `kwin` package and its 23 dependencies | system packages — `sudo dnf remove kwin` (dnf will offer the unused dependencies with it; `dnf history` is the exact-transaction route if you want them all) | 1 |
| `~/.local/bin/kwin-wsl` | your `PATH` dir (KWin-specific, safe to remove) | 2 |
| `~/.local/bin/wsl-common.sh` | your `PATH` dir — **shared with all three other launchers**: keep it if any is still installed | 2 |
| `~/.local/share/wsl-desktop/` (`get-display-mode.ps1`, `restore-window.ps1`, `winmode.ps1`, `winmode`) | `WSLDESK_HOME` — **shared with the Hyprland and sway adapters**: keep the directory if either is still installed | 2 |
| Windows companion (`super-router.ps1`, autostart entry) | Windows side, and **shared with all three other families** — [`integration/windows/README.md`](../integration/windows/README.md) has its own uninstall | 3 |
| `~/.local/share/wsl-desktop/kwin/` (`kwinrc`, `kxkbrc`) | our cascaded config directory — KWin-specific, and deleting it is the whole config uninstall: nothing of ours was ever written anywhere else | 4 |
| `~/.config/xkb/symbols/wsl` | **ours, but in your own XKB tree** — the one file we install outside our own directory that is safe to delete outright, because the name is ours | 5 |
| `~/.config/xkb/rules/evdev` | **ours only if you created it in step 5.** If the file was already yours and you merged, **delete the two `wsl:fkeys` lines, not the file** — deleting it would take your own rules with it | 5 |
| Your session command (`konsole`, `foot`, ...) | system packages — yours, not ours; we never installed one for you | 6 |
| `WSLDESK_KWIN_SESSION` / `WSLDESK_KWIN_GEOMETRY` exports, if you added any | your shell rc (your own edit) | 6, 7 |
| The two `[kwin]` shortcut lines, if you added them | inside `~/.config/kglobalshortcutsrc` (your own file, your own edit) | 11 |

### Files the launcher creates at runtime and removes on its own exit

Listed so the inventory is complete, not because you normally have to do
anything about them. All three share this run's socket name, so a stray set is
easy to spot.

| What | Where exactly |
|---|---|
| The per-run Wayland socket: `wsl-kwin-<pid>` | e.g. `/run/user/1000/` — **removed by the launcher on exit.** KWin does not remove its own socket when it dies, which is why the launcher sweeps exactly the one name it generated, and only once its own compositor is gone |
| Its lock file: `wsl-kwin-<pid>.lock` | same directory, same exit path, same reason |
| The private bus' address file: `wsl-kwin-<pid>.dbusaddr` | same directory, same exit path — written only when a private bus was started |

### Files **KWin** writes, which are not ours and are not ours to delete

Running any KWin writes these, on any machine, exactly as it does outside this
project. This project never creates, reads, modifies or removes them, and the
uninstall above leaves them alone deliberately. Delete them yourself only if
you are sure you have no other use for KWin — they are also where your own KWin
settings live.

| What | What it is |
|---|---|
| `~/.config/kwinrc` | KWin's own config. On a first run in a fresh HOME it is 89 bytes carrying `[Desktops]` and `[Xwayland]` groups nobody in this project wrote. **None of our cascaded keys are ever copied into it** — measured, and it is what makes "delete our directory" a complete config uninstall |
| `~/.config/kwinoutputconfig.json` | KWin's remembered output configuration (~1.9 KB) |
| `~/.config/kglobalshortcutsrc` | KWin's global shortcut list (~9 KB), written in full on first run — including the two entries §11 talks about |
| `~/.cache/ksycoca6_*` | KDE's service cache, rebuilt on demand |

```sh
# 4 first, because it is the only one of these that is unconditionally ours
rm -rf ~/.local/share/wsl-desktop/kwin

# 2 — the launcher is KWin-specific; the other two rows are shared. Drop
#     wsl-common.sh from this line if you keep any other launcher, and skip
#     the WSLDESK_HOME line entirely if you keep the Hyprland or sway adapter
#     (it removes the kwin/ directory above with it either way).
rm -f ~/.local/bin/kwin-wsl ~/.local/bin/wsl-common.sh
rm -rf ~/.local/share/wsl-desktop

# 5 — the symbols file is ours outright; the rules file may not be
rm -f ~/.config/xkb/symbols/wsl
# ...if you created ~/.config/xkb/rules/evdev in step 5, remove it:
#      rm -f ~/.config/xkb/rules/evdev
# ...if you MERGED into a file of your own, edit it instead and remove only:
#      ! option                = symbols
#        wsl:fkeys             = +wsl(fkeys)

# 7: only if a launcher was killed hard and left something behind
ls -l "${XDG_RUNTIME_DIR}"/wsl-kwin-*   # socket, .lock, .dbusaddr; rm the stale ones
```

Step 3 (Windows companion) reverses via its own documented uninstall in
`integration/windows/README.md`. Packages installed with `dnf` are ordinary
system packages; remove them the same way you would any other. Nothing in this
document installs a systemd unit, a service, an autostart entry or anything
else resident, on either side of the WSL boundary — the one unit file that
appears on disk (step 1) ships with the distro's `kwin` package, has no
`[Install]` section, and is never enabled, started or used here.
