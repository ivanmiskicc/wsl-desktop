# Installing sway (the wlroots family) on real WSL2

The second compositor family's walkthrough, for the same machine class as
[`docs/install-wsl.md`](install-wsl.md): real Windows 11 (or Windows 10
21H2+ with WSLg installed by hand), WSL2, Fedora. Read that document's
§0 for the host prerequisites — they are identical and not repeated here.

The two walkthroughs differ in one structural way. The Hyprland adapter
ships 21 compositor patches, so it *has* to build from source. This one
ships **zero**: wlroots' nested Wayland backend already presents through
`wl_shm` with the pixman (CPU) renderer against a host that advertises no
dmabuf, which is exactly what WSLg is. So v1 is pure integration — a
launcher, a config snippet, and the same Windows companion — and your
distro's own `sway` package is a first-class way to get the compositor.
Building the pinned pair from source is the fallback, not the default.

**Status, stated plainly.** Everything below is verified on this project's
parity rig (a headless Weston reproducing WSLg's no-dmabuf, `wl_shm`-only
protocol surface) and cross-checked against the shipped files. **None of
it has been run on a real Windows host with a real WSLg session yet** —
the golden-device pass has not happened. `docs/verification.md`
§9 has the sway results in full and §10 the itemized list of what real
WSLg still has to confirm. Anything on this page that concerns the
*Windows* side (window restore, borderless fullscreen, the Super-key
router) is verified only as far as "the right call is made with the right
arguments", never as "the right window was found".

**Use the Hyprland walkthrough instead if** you need X11/XWayland apps
(v1 ships `xwayland disable` — see step 7 for why, and why turning it on
makes things worse rather than better), or you want GPU acceleration
(sway v1 is CPU-rendered; the GPU work is a v2 wlroots patch series,
`adapters/wlroots/README.md`). If what you want is a whole X11 *world*
rather than the odd X11 app, that is the third family
([`docs/install-wsl-x11.md`](install-wsl-x11.md)) — but it nests inside
Hyprland, so it is not an option on this path either.

Everything each step creates — every file, every path, on both sides of
the WSL boundary — is inventoried in
[Uninstall](#uninstall-everything-from-this-doc) at the end, with the
rows that are shared with the Hyprland adapter marked as such. Nothing
here starts anything automatically at login.

## 1. Get sway

### 1a. Your distro's package — the default path

```sh
sudo dnf install sway
```

That is the whole step. Because v1 patches nothing, a stock package is
not a downgrade: no `-devel` package list, no `ld.so.conf.d` entry, no
`vgem` module, no `video` group. Those exist in the Hyprland walkthrough
(its steps 1, 3 and 4) for a GPU-rendered compositor that needs a DRM
node; `WLR_RENDERER=pixman` is a pure CPU renderer whose allocator is
plain `memfd`/`mmap`, and wlroots' Wayland backend needs no DRM node at
all — nothing on this path ever opens `/dev/dri/card0`.

Two honest notes on versions:

- This project pins **sway 1.12 + wlroots 0.20.2**
  (`adapters/wlroots/sources.lock`), and every rig number in
  `docs/verification.md` §9 was measured against that pair built from
  source. Fedora 42 currently ships **sway 1.10.1** (against
  `wlroots0.18`), one family older.
- What was actually checked against Fedora's stock build: the shipped
  config pack, the launcher-shaped generated file, and the whole
  copy-of-the-default-config-plus-`include` arrangement of step 5 all
  validate clean under `sway --validate` on 1.10.1, exactly as they do
  under the pinned 1.12 build. What was **not** checked: a full parity-rig
  battery against a distro binary. If the stock package misbehaves where
  the pinned pair doesn't, that is a real (and interesting) bug report —
  1b is the fallback.

Fedora's package also installs sway's own default config at
`/etc/sway/config` plus two integration snippets under
`/etc/sway/config.d/` that `exec` its `sway-systemd` helpers. Step 5
keeps all of that as your look-and-feel rather than replacing it. Its
default binds assume `foot` (`$mod+Return`) and `wmenu-run` (`$mod+d`)
exist; install them or edit those two lines. That is stock sway's
business, not this project's.

### 1b. From source — the pinned pair

Same shape as the Hyprland walkthrough's step 2, different scripts. You
need that document's §1 `dnf` list for this path (it was derived for the
Hyprland stack; the one library the wlroots pair needs that isn't in it
is `json-c`, which `bootstrap-deps.sh` builds from source on its own).

```sh
git clone <this-repo-url> ~/wsl-desktop   # or wherever you like
cd ~/wsl-desktop

source adapters/hyprland/scripts/env.sh   # must be bash — see its own header

adapters/wlroots/scripts/fetch-sources.sh     # clone the 2 pinned tags
adapters/hyprland/scripts/bootstrap-deps.sh   # build whatever the system lacks
adapters/wlroots/scripts/build-sway.sh        # wlroots, then sway, into build/prefix
```

`env.sh` and `bootstrap-deps.sh` are the *Hyprland* adapter's on purpose:
one `build/prefix`, one toolchain environment, one set of bootstrapped
libraries shared by both families. `fetch-sources.sh` rewrites
`adapters/wlroots/sources.lock` with the resolved tag and full sha of
each checkout; `build-sway.sh --project wlroots|sway` rebuilds just one.
Both are idempotent. When it finishes, `build/prefix/bin/` holds `sway`,
`swaymsg`, `swaybar` and `swaynag`.

## 2. Make the built binaries findable (from-source path only)

Skip this entirely if you installed the package in 1a.

Two problems, two fixes, both identical to the Hyprland walkthrough's
step 3 — read it there rather than having it restated slightly
differently here: a `PATH` export for `build/prefix/bin` in your shell rc,
and an `/etc/ld.so.conf.d/wsl-desktop.conf` entry (one-time, `sudo`,
manual) registering `build/prefix/lib64` and `lib` with the runtime
linker, per `docs/traps.md` #9. Until that second one is done, the built
binary reports it cannot find its own libraries:

```
build/prefix/bin/sway: error while loading shared libraries: libwlroots-0.20.so: cannot open shared object file: No such file or directory
```

That is the trap, not a broken build. Confirm both fixes:

```sh
command -v sway                                   # .../build/prefix/bin/sway
ldd "$(command -v sway)" | grep -c "not found"    # 0
sway --version                                    # sway version 1.12-...
```

If you have *both* a distro sway and this build, whichever directory
comes first in `PATH` wins — the launcher just runs `sway` and does not
care which one it gets.

## 3. Install the launcher and its Windows-side helpers

```sh
mkdir -p ~/.local/bin ~/.local/share/wsl-desktop

cp integration/launcher/sway                 ~/.local/bin/sway-wsl
cp integration/launcher/wsl-common.sh        ~/.local/bin/wsl-common.sh
chmod +x ~/.local/bin/sway-wsl

cp integration/launcher/get-display-mode.ps1 ~/.local/share/wsl-desktop/
cp integration/launcher/restore-window.ps1   ~/.local/share/wsl-desktop/
cp integration/windows/winmode.ps1           ~/.local/share/wsl-desktop/
cp integration/windows/winmode               ~/.local/share/wsl-desktop/
chmod +x ~/.local/share/wsl-desktop/winmode
```

**Install the launcher as `sway-wsl`, never as `sway`.** This is the
sway-family sibling of `docs/traps.md` #1, and it bites harder. The
launcher's last act is `exec sway` — from `PATH`, deliberately, so the
distro package and a source build both work. Copy it to
`~/.local/bin/sway` with `~/.local/bin` ahead of the real binary and that
`exec` finds *the launcher* instead: it re-runs itself forever, rewriting
the generated config on every pass, never reaching a compositor. Measured
on a scratch `PATH`, not theorised — 833 passes in five seconds, counted
from the launcher's own log lines, before a `timeout` cut it off. The
Hyprland launcher is immune by accident of spelling (it execs
`Hyprland`, capital H, and installs as lowercase `hyprland`); sway has no
such case difference, so the name is the only protection. Any name that isn't `sway` works — `sway-wsl` is what the
rest of these docs assume.

`wsl-common.sh` is the plumbing both launchers share (the WSLg guard, the
display-mode query, the PowerShell interop, the window-restore loop). It
is *sourced*, so it needs no `chmod +x`, and it must sit in the same
directory as the launcher, which resolves it relative to its own path and
refuses to start with a clear message if it is missing.

`~/.local/share/wsl-desktop` is `WSLDESK_HOME` (override with the env var
of that name if you want it elsewhere). All four files there live
together on purpose: `winmode` — the bash wrapper the config's keybinds
call — resolves `winmode.ps1` relative to *itself*, not via
`WSLDESK_HOME`.

> **These six files are one version-locked set. Upgrade them together.**
> `wsl-common.sh` calls both `restore-window.ps1` and `winmode.ps1`
> directly, with `-TitlePattern`, on every launch, for both compositor
> families. Those parameters were added in this release. Copy a
> new `wsl-common.sh` next to a v0.1-era `restore-window.ps1` or
> `winmode.ps1` and PowerShell rejects the call outright as an unknown
> parameter — and because the restore loop runs backgrounded with its
> output discarded, nothing is printed: the compositor starts and the WSLg
> window silently stays minimized. On sway your `winmode` keybinds die
> too, unlike on the Hyprland path — step 3's binds call the `winmode`
> wrapper with the window-title pattern as a second argument, and that is
> exactly the argument the old `winmode.ps1` has no parameter for. The
> set is `~/.local/bin/sway-wsl` (and/or `~/.local/bin/hyprland`),
> `~/.local/bin/wsl-common.sh`, `~/.local/share/wsl-desktop/restore-window.ps1`,
> `winmode.ps1`, `winmode` and `get-display-mode.ps1`. Re-run all of the
> `cp` commands in this step whenever you update the repo — and if you
> also installed the Hyprland adapter, `docs/install-wsl.md` steps 5 and 6
> copy from the same source files, so one pass covers both.

## 4. Install the Windows companion

`super-router.ps1` — the keyboard router that makes Super, Alt+Tab,
Alt+F4 and Ctrl+Esc reach this session instead of Windows — installs on
the **Windows** side. It is shared verbatim with the Hyprland adapter and
is not sway-specific in any way. Follow
[`integration/windows/README.md`](../integration/windows/README.md) (what
it touches, the opt-in autostart, and the `powercfg` sleep fix from
`docs/traps.md` #2), then come back.

Without it, `$mod` is dead — not just for this project's keybinds but for
stock sway's own, since WSLg's RDP client swallows the physical Super key
before the compositor ever sees it. The router sends F24 instead, and
step 5's keymap folds F24 back into `Super_L`/Mod4.

## 5. Install the config: stock sway's own default, plus our snippet

```sh
mkdir -p ~/.config/sway
cp /etc/sway/config ~/.config/sway/config      # skip if you already have one
cp integration/config/sway-wsl.conf  ~/.config/sway/sway-wsl.conf
cp integration/keymap/wsl-keymap.xkb ~/.config/sway/wsl-keymap.xkb

printf 'include ~/.config/sway/sway-wsl.conf\n' >> ~/.config/sway/config
```

That first `cp` is the whole design stance in one line. The rice you get
is **sway's own default rice**, untouched, and this project adds exactly
one `include` at the end of it — one variable, five binds, `xwayland
disable`, and an include of the launcher's generated file. We ship no
theme, no bar, no colors, no wallpaper, and we replace nothing you had.
(`docs/discussions/convenience-vs-freedom.md`, decided position #4 — the
same rule the Hyprland config snippet follows.)

The copy is needed because sway searches `~/.sway/config`,
`$XDG_CONFIG_HOME/sway/config` (i.e. `~/.config/sway/config`),
`~/.i3/config`, `$XDG_CONFIG_HOME/i3/config`, and only then the
system-wide `/etc/sway/config`. Without a user copy you would be running
a root-owned file you cannot add an `include` to. On the from-source path
the same default ships at `build/prefix/etc/sway/config` — copy that one
instead.

Append the `include` at the **end**: sway applies directives in the order
it reads them and the last one wins, so the launcher's host-derived
`output * mode` overrides an earlier one of your own. Including it
earlier is a legitimate choice with the opposite effect — just make it
deliberately.

Three files end up in `~/.config/sway/`, and the third one is not yours
to write: `wsl-generated.conf` is rewritten by the launcher on **every**
start from the real Windows display mode, and `sway-wsl.conf` includes
it. Editing it by hand accomplishes nothing. To override the mode, set
`WSLDESK_MODE=WxH@Hz` (that exact shape, digits only — `1920x1080@60`,
not `@60Hz`) in the environment you launch from.

The generated `output` line carries a resolution and **no refresh rate**,
on purpose, and this is the single most load-bearing detail on the whole
sway path. wlroots' nested Wayland backend rejects any custom mode with a
nonzero refresh; sway responds by disabling its only output and carrying
on — a session that runs, answers `swaymsg`, and presents nothing at all
(`docs/traps.md` #15). The launcher writes the queried rate into the
generated file as a comment instead. **If you pin a mode anywhere in your
own config, leave the rate off it too.**

The keymap directive is conditional for a related reason: naming an
`xkb_file` sway cannot read is not a degraded keymap, it is a dead
compositor (a failed keymap compile fails the config load, and a failed
config load terminates sway). So the launcher writes `input * xkb_file
...` only when the file is actually there, and writes it commented out —
with the `cp` that fixes it — when it isn't. If you skipped the keymap
copy above, you get a desktop with no Super key rather than no desktop.

## 6. First run

Do a dry run first. `WSLDESK_DRY_RUN=1` makes the launcher print every
variable it would export and every side effect it would perform, then
exit 0 having done none of them:

```
$ WSLDESK_DRY_RUN=1 sway-wsl
EXPORT WLR_BACKENDS=wayland
EXPORT WLR_RENDERER=pixman
ACTION query the Windows primary display's real mode via powershell.exe -File get-display-mode.ps1 (EnumDisplaySettings, not WMI)
[sway] keymap: /home/you/.config/sway/wsl-keymap.xkb is installed — wiring it in (input * xkb_file)
ACTION write /home/you/.config/sway/wsl-generated.conf (output * mode 1920x1080, host refresh 60Hz deliberately omitted; input * xkb_file /home/you/.config/sway/wsl-keymap.xkb)
ACTION background retry loop (up to 30x, 1s apart): restore-window.ps1 (find 'wlroots - WL*', SW_RESTORE, position, foreground), then winmode.ps1 fullscreen
ACTION exec sway
```

Those two `EXPORT` lines are the entire "GPU story" of v1: `wayland`
selects wlroots' nested backend, `pixman` the CPU renderer. No `AQ_*` and
no `HYPRLAND_*` variable is set on this path — those belong to
aquamarine and the Hyprland patch series, and the dry-run test suite
asserts their absence.

Then, for real, from a WSL shell:

```sh
sway-wsl
```

The first GUI program in a WSL2 session makes Windows start WSLg's own
RDP-backed desktop behind the scenes; this compositor runs inside it. A
window titled **`wlroots - WL-1`** should appear and, within a few
seconds, go fullscreen — that is the background retry loop above
(`restore-window.ps1`, up to 30 attempts one second apart, then
`winmode.ps1 fullscreen`). The title is wlroots' own: it names
wayland-backend outputs `WL-<n>` off a counter, where aquamarine would
have said `WAYLAND-1`. The window-restore machinery is told that pattern
explicitly, which is why step 3's files have to match each other.

Inside the session, `$mod+Return` (stock sway's terminal bind) is the
quickest proof the router and keymap are both working. `$mod+F11`,
`$mod+Shift+F11` and `$mod+F9` drive the *Windows* window
(fullscreen/windowed/minimize) through `winmode`; `$mod+Shift+F11` is
your only way out of borderless fullscreen from the Linux side, since
fullscreen removes the title bar.

## 7. Xwayland is off in v1 — deliberately

`integration/config/sway-wsl.conf` ships `xwayland disable`, and turning
it on would not give you working X11 apps; it would give you a session
that dies when one starts. wlroots spawns Xwayland with a fixed argument
list that has no `-shm` flag and no API to request one, so on a genuinely
dmabuf-less host its GLAMOR path reproduces the failure class the
Hyprland adapter patches around (`docs/research/research-wlroots-adapter.md`
§8, which reads the actual `exec_xwayland()` argv; the Hyprland side's fix
is H3, "unconditional `-shm`"). The equivalent one-commit wlroots patch is
v2 scope alongside GPU.

Practically: X11-only applications do not run on sway v1. Wayland-native
ones do. If you need X11 today, use the Hyprland adapter — it ships that
fix. Note also that sway can only enable or disable Xwayland **at
launch**: it refuses the change on a config reload ("xwayland can only be
enabled/disabled at launch"), so this is a config-file decision, not
something a keybind can flip.

## 8. Troubleshooting

**sway starts, `swaymsg` answers, and the window is blank.** The
alive-but-blank failure — `docs/traps.md` #15. Something in the config
gave the output a mode with a refresh rate (`output * mode 1920x1080@60Hz`),
wlroots' backend refused it, and sway disabled the output. Check every
`output` line you own, including any you pinned before installing this,
and drop the `@...Hz`. The launcher's own generated line never carries
one.

**`sway --validate` says the config is fine and it plainly isn't.**
`docs/traps.md` #16 — `sway --validate` exits 0 even when an *included*
file has errors; only the file named with `-c` can fail it. Grep the
output for `[ERROR]` instead of trusting the exit code, and validate the
included files by name too:

```sh
sway --validate -c ~/.config/sway/config          2>&1 | grep '\[ERROR\]'
sway --validate -c ~/.config/sway/sway-wsl.conf   2>&1 | grep '\[ERROR\]'
sway --validate -c ~/.config/sway/wsl-generated.conf 2>&1 | grep '\[ERROR\]'
```

Also remember what `--validate` fundamentally cannot see: it parses and
exits before any backend commit, so the alive-but-blank config above
passes it cleanly.

**sway refuses to start at all, right after a config change.** Most
likely an `xkb_file` it cannot read — that is fatal by design in sway,
not a warning. Restore the keymap (`cp integration/keymap/wsl-keymap.xkb
~/.config/sway/wsl-keymap.xkb`) or comment the directive out.

**Every `$mod` bind does nothing.** The Windows companion (step 4) isn't
running, or the keymap isn't installed, or the launcher wrote the
`xkb_file` directive commented out because it wasn't there at launch
time. The launcher says so on stderr when that happens; re-run it after
copying the keymap.

**The WSLg window stays minimized, or `winmode` binds do nothing.**
Either `powershell.exe` isn't reachable (Windows interop disabled — the
launcher logs that and continues), or `WSLDESK_HOME` has a mixed-vintage
file set (step 3's version-locked-set note), or the window title doesn't
match `wlroots - WL*`. That last one is the least-verified claim in this
document: the title comes from a rig capture of the real `set_title`
request, but no Windows host has ever been asked to find that window.

**Errors from `/usr/libexec/sway-systemd/...` on the stock-package path.**
Those two `exec` lines are Fedora's own sway/systemd integration
(`/etc/sway/config.d/`), not this project's, and a WSL distro without
systemd enabled has nothing for them to talk to. They cannot stop sway:
`exec` only fails a config load if `fork()` itself fails, never on the
child's exit status. Removing them means editing files under `/etc` that
this project deliberately does not touch — position #4 cuts both ways.
Untested on real WSLg from here; noted because it is the most likely
source of unfamiliar startup errors on the stock path.

**Anything not specific to this compositor** — WSL's DNS proxy dying,
`find -newermt` through `/mnt/c`, `pgrep -f` matching itself, links
opening in the Windows browser, greyscale font rendering — is in
`docs/install-wsl.md` §10 and `docs/traps.md`, and applies here
unchanged.

## 9. Daily driving: the five keys

Once it is running, these are the keys that matter. The first three drive the
**Windows** window your whole Linux session lives in; the last two are routed in
from Windows and handled by sway.

| Key | What it does | Bound in |
|---|---|---|
| **$mod+F9** | minimize the WSLg window back to Windows | `sway-wsl.conf` → `winmode minimize 'wlroots - WL*'` |
| **$mod+F11** | borderless fullscreen over the taskbar | `sway-wsl.conf` → `winmode fullscreen 'wlroots - WL*'` |
| **$mod+Shift+F11** | back to a normal window | `sway-wsl.conf` → `winmode windowed 'wlroots - WL*'` |
| **Alt+Tab** | arrives as the chord `Alt`+`F13` → `focus next` | `sway-wsl.conf` |
| **Alt+F4** | arrives as the chord `Alt`+`F14` → `kill` | `sway-wsl.conf` |

**$mod+Shift+F11 is the one to remember.** Borderless fullscreen removes the
title bar, so that bind is your only way back out of it from the Linux side.

Two sway-specific notes. The three `winmode` binds pass the window-title
pattern `'wlroots - WL*'` as a second argument, which the Hyprland path does not
— that is the argument an old `winmode.ps1` has no parameter for, and the reason
step 3's version-locked-set note says your `winmode` binds die on this path
where they survive on that one. And all five depend on both halves of the
Super-key contract: `super-router.ps1` (step 4) turning the physical key into
F24, and `wsl-keymap.xkb` (step 5) turning F24 back into `Super_L`/Mod4 and
restoring the plain `F13`/`F14` keysyms. Everything else is stock sway's own
default binds — this project rebinds nothing you already had.

## What is shared with the Hyprland install

| Component | Shared? |
|---|---|
| Windows companion (`super-router.ps1`, autostart, `powercfg`) | Shared, identical — `integration/windows/README.md` |
| `wsl-keymap.xkb` (FK13/FK14/FK24 contract) | Shared file, copied into each compositor's own config dir |
| `WSLDESK_HOME` (`.ps1` helpers + `winmode` wrapper) | Shared directory, one copy serves both |
| `wsl-common.sh` | Shared file, one copy per launcher directory |
| Launcher | Separate: `~/.local/bin/hyprland` vs `~/.local/bin/sway-wsl` |
| Config snippet | Separate: `~/.config/hypr/hyprland-wsl.conf` vs `~/.config/sway/sway-wsl.conf` |
| Generated file | Separate: `~/.config/hypr/wsl-generated.conf` vs `~/.config/sway/wsl-generated.conf` |
| `vgem`, `video` group, `/tmp/.X11-unix` handling | Hyprland only — sway v1 needs none of it |
| XWayland | Hyprland only in v1 (this doc's step 7) |

Both families can be installed side by side; they share the directories
above and nothing else. That also means the uninstall below deletes files
the Hyprland adapter still needs, if you keep it — the rows say which.

## Uninstall (everything from this doc)

Reverses each step above, in the same order. Skip rows for steps you
didn't do.

| What | Where exactly | From step |
|---|---|---|
| The `sway` package (package path only) | system packages — `sudo dnf remove sway` | 1a |
| Repo clone + all build artifacts (source path only) | wherever you cloned it, e.g. `~/wsl-desktop` (`build/` holds every source clone and installed binary) | 1b |
| `meson` / `cargo-c` / an extra rustup toolchain, if `bootstrap-deps.sh` installed them | `~/.local`, `~/.cargo/bin`, `~/.rustup` — see `docs/install-wsl.md`'s uninstall table for the exact commands | 1b |
| `PATH` line for `build/prefix/bin` | `~/.bashrc` or equivalent (your own edit) | 2 |
| `/etc/ld.so.conf.d/wsl-desktop.conf` | system file, `sudo`-owned; `sudo ldconfig` after removing | 2 |
| `~/.local/bin/sway-wsl`, `~/.local/bin/wsl-common.sh` | your `PATH` dir — **`wsl-common.sh` is shared**: keep it if the Hyprland launcher is still installed | 3 |
| `~/.local/share/wsl-desktop/` (`get-display-mode.ps1`, `restore-window.ps1`, `winmode.ps1`, `winmode`) | `WSLDESK_HOME` — **shared with the Hyprland adapter**: keep the directory if it is still installed | 3 |
| Windows companion (`super-router.ps1`, autostart entry) | Windows side, and **shared** — `integration/windows/README.md` has its own uninstall | 4 |
| `~/.config/sway/sway-wsl.conf`, `~/.config/sway/wsl-keymap.xkb`, `~/.config/sway/wsl-generated.conf` | your sway config dir (sway-specific, safe to remove) | 5 |
| The `include ~/.config/sway/sway-wsl.conf` line | inside `~/.config/sway/config` (your own file, your own edit) | 5 |
| `~/.config/sway/config` itself | your sway config dir — only if you created it in step 5 by copying the stock default and want to go back to the system-wide one | 5 |

```sh
# 1b: build artifacts (only if you're removing the whole checkout)
rm -rf ~/wsl-desktop   # match your actual clone path

# 2
sudo rm -f /etc/ld.so.conf.d/wsl-desktop.conf
sudo ldconfig
# ...and remove the PATH export line from your shell rc by hand.

# 3 (drop wsl-common.sh / the WSLDESK_HOME line if you keep the Hyprland adapter)
rm -f ~/.local/bin/sway-wsl ~/.local/bin/wsl-common.sh
rm -rf ~/.local/share/wsl-desktop

# 5
rm -f ~/.config/sway/sway-wsl.conf ~/.config/sway/wsl-keymap.xkb ~/.config/sway/wsl-generated.conf
# ...and remove the `include ...sway-wsl.conf` line from ~/.config/sway/config by hand.
```

Step 4 (Windows companion) reverses via its own documented uninstall in
`integration/windows/README.md`. Packages installed with `dnf` are
ordinary system packages; remove them the same way you would any other.
