# Installing on real WSL2

A full walkthrough for a real Windows 11 (or Windows 10 21H2+ with WSLg
manually installed) machine, WSL2, Fedora. There is no packaged build yet
(COPR/AUR/winget are on the roadmap — `docs/roadmap.md`) — this builds the
whole stack from source, entirely as your own user, no `sudo` in any
project script. The handful of steps that genuinely need root (loading a
kernel module, registering a library path, joining a group) are called out
individually below as commands YOU run by hand; nothing in this repo ever
runs them for you.

This is the **Hyprland** family's walkthrough. For sway and the rest of
the wlroots family — stock upstream, zero patches, CPU-rendered — see
[`docs/install-wsl-sway.md`](install-wsl-sway.md) instead; the two share
the Windows companion, the keymap and the `WSLDESK_HOME` helpers, and
that document links back here for each shared half. A third walkthrough,
[`docs/install-wsl-x11.md`](install-wsl-x11.md), adds a whole X11 world —
a rootful Xwayland with your own window manager inside it — *on top of*
this one rather than instead of it; do this document first either way.

Every step notes what it creates/changes and how to remove it again — see
[Uninstall](#uninstall-everything-from-this-doc) at the end for the full
inventory in one place. Nothing here starts anything automatically the
next time you log in; see each component's own doc for exactly what
"resident" would even mean for it (most of this project is not).

## 0. Prerequisites

- Windows 11, or Windows 10 21H2+ with WSLg installed by hand. WSLg ships
  the Weston/RDP session this project runs inside of — see
  `docs/architecture.md`.
- A Fedora WSL2 distro (`wsl --install -d FedoraLinux-42` or similar from
  an elevated Windows terminal — that install step itself is standard WSL,
  not covered here).
- This project's exact upstream pins are in `docs/upstream-versions.md` —
  worth a skim before you start, especially if you already have a
  system-installed Hyprland: this build is entirely separate from it (own
  `build/prefix`), but both will be findable on `PATH` once this is done.

## 1. System packages (`dnf`)

Run these yourself — no project script ever calls `dnf`. `bootstrap-deps.sh`
(step 3 below) builds from source anything below that turns out to still
be missing or too old on your system; this list is what a real Fedora
WSL install needed on the machine this project was built on, verified
against a real successful build (`rpm -qa` cross-checked against every
library `ldd` reports the built `Hyprland` binary actually links against).
If `bootstrap-deps.sh` or `build-stack.sh` ever reports a *system* library
still missing that isn't in this list, install its `-devel` package and
re-run — that's the fallback for anything this list missed, not a bug.

```sh
sudo dnf install -y \
  gcc-c++ make cmake git ninja-build pkgconf-pkg-config python3-pip \
  bison readline-devel file-devel \
  wayland-devel wayland-protocols-devel libxkbcommon-devel \
  libxkbcommon-x11-devel \
  libdrm-devel mesa-libEGL-devel mesa-libgbm-devel libglvnd-devel \
  pixman-devel cairo-devel cairo-gobject-devel pango-devel \
  libinput-devel libseat-devel systemd-devel \
  libxcb-devel xcb-util-devel xcb-util-wm-devel xcb-util-errors-devel \
  re2-devel tomlplusplus-devel \
  gdk-pixbuf2-devel glib2-devel harfbuzz-devel freetype-devel \
  fontconfig-devel libpng-devel libxml2-devel librsvg2-devel \
  xorg-x11-server-Xwayland-devel
```

Two shapes of entry are mixed in there, deliberately. Most are libraries
the finished compositor links against, and that half of the list was
derived mechanically — `ldd` the built `Hyprland`, map every result back
to its owning package with `rpm -qf`. The others exist for
`bootstrap-deps.sh`'s *from-source fallbacks*: `libxkbcommon-x11-devel`,
`librsvg2-devel` and `file-devel` are the three libraries it most often
ends up rebuilding itself (Fedora ships base `libxkbcommon` without the
x11 half, and neither `librsvg` nor `libmagic` headers are pulled in by
anything else), and `bison` + `readline-devel` are build-time
prerequisites of two of those rebuilds — libxkbcommon's meson build
hard-requires `bison >= 3.6`, and `hyprctl` needs a `readline` with
headers and a `.pc`. Omitting any of them is not an error; the build just
spends the time compiling them from source instead of using yours, and
the librsvg fallback additionally drags in a Rust toolchain.

`ninja-build` matters specifically: every meson-based project this stack
needs (`hyprland-protocols`, plus eight of `bootstrap-deps.sh`'s own
from-source builds) defaults to the Ninja backend, and unlike `meson`
itself (which `bootstrap-deps.sh` `pip3 install --user`s automatically if
missing), nothing here installs `ninja` for you.

Once the desktop is actually running, you'll also want the ordinary
runtime apps a tiling-WM session expects — `docs/upstream-versions.md`
has the list (`waybar`, `wofi`, `kitty`, `grim`, `slurp`, `wl-clipboard`,
`xclip`, `xorg-x11-server-Xwayland`); `dnf install` those the same way,
whenever suits you (not required before the steps below).

## 2. Clone and build

```sh
git clone <this-repo-url> ~/wsl-desktop   # or wherever you like
cd ~/wsl-desktop

source adapters/hyprland/scripts/env.sh   # must be bash, not zsh/sh — see
                                           # that file's own header comment
                                           # if your login shell isn't bash

adapters/hyprland/scripts/fetch-sources.sh    # clone the 9 pinned repos + Lua
adapters/hyprland/scripts/bootstrap-deps.sh   # build whatever the system lacks
adapters/hyprland/scripts/build-stack.sh      # build all 9, in order, into build/prefix
```

Each of these is idempotent — safe to re-run after a partial/failed run;
only what's still missing gets (re)built. `build/` is gitignored and
holds every source clone, object file and installed artifact, so
`rm -rf build/` removes essentially all of it.

Not *quite* all, though — `bootstrap-deps.sh` can reach outside `build/`
in three places, all of them user-level (never system-wide, never
`sudo`), and all of them only when your system is missing something:

| What | Where | When |
|---|---|---|
| `meson` | `~/.local` (`pip3 install --user meson`) | only if `meson` isn't already on `PATH` |
| `cargo-c` (`cargo-cbuild`) | `~/.cargo/bin` (`cargo install cargo-c`) | only on the librsvg from-source fallback |
| a rustup toolchain | `~/.rustup` (`rustup toolchain install <MSRV>`) | same fallback, and only if your `rustc` is older than librsvg's MSRV |

The rustup one is deliberately *scoped*: it installs the MSRV as an
additional toolchain and selects it for that build with
`RUSTUP_TOOLCHAIN`. It never runs `rustup default` or `rustup update
stable`, so your global default toolchain — and what every other Rust
project on the machine compiles with — is left exactly as it was.
Installing `librsvg2-devel` in step 1 keeps the whole Rust path from
firing at all.

This takes a while (`Hyprland` itself is the long pole). When it's done,
`build/prefix/bin/Hyprland` and `build/prefix/bin/hyprctl` should exist and
run:

```sh
build/prefix/bin/hyprctl --help   # sanity check, no session needed for --help
```

## 3. Make the built binaries findable (`PATH` + `ld.so.conf.d`)

Two separate problems, two separate fixes — `env.sh` (sourced above) only
covers the *build*; it's never sourced by anything that actually runs the
desktop, on purpose (see step 5's launcher-install note for why).

**PATH**, so `Hyprland`/`start-hyprland`/`hyprctl` resolve as plain
commands. Add to your shell rc (`~/.bashrc` or equivalent) and re-source
it (or open a new shell):

```sh
export PATH="$HOME/wsl-desktop/build/prefix/bin:$PATH"   # match your actual clone path
```

**Shared libraries** (`docs/traps.md` #9): Fedora's runtime linker doesn't
search `build/prefix/lib`/`lib64` on its own, so the built `Hyprland`
binary reports it "can't find" its own libraries (`libaquamarine.so`,
`libhyprutils.so`, etc.) the moment you run it outside a shell that has
`env.sh`'s `LD_LIBRARY_PATH` sourced — which, per the previous paragraph,
is every real invocation. Register the paths with the system's own dynamic
linker cache instead (a one-time, `sudo`, **manual** step — never scripted):

```sh
printf '%s\n%s\n' "$HOME/wsl-desktop/build/prefix/lib64" "$HOME/wsl-desktop/build/prefix/lib" \
  | sudo tee /etc/ld.so.conf.d/wsl-desktop.conf
sudo ldconfig
```

Confirm both fixes:

```sh
command -v Hyprland          # should print .../build/prefix/bin/Hyprland
ldd "$(command -v Hyprland)" | grep -c "not found"   # should print 0
```

## 4. vgem + video group (only needed for real GPU passthrough)

Skippable if you're fine starting on software rendering (`llvmpipe`) —
the launcher auto-falls-back to it. For hardware rendering:

```sh
# One-time, persists across `wsl --shutdown` (unlike a bare `modprobe`,
# which doesn't survive a WSL VM restart):
echo vgem | sudo tee /etc/modules-load.d/vgem.conf

# So /dev/dri/card0 (the vgem node) is readable by you:
sudo usermod -aG video "$(id -un)"
```

Then, **from Windows PowerShell — not inside WSL**:

```powershell
wsl --shutdown
```

...and start the distro again. Group membership and `modules-load.d`
entries both require a fresh WSL VM boot to take effect — restarting just
the distro's shell session is not enough. The launcher itself
(`integration/launcher/hyprland`) also tries a passwordless
`sudo -n modprobe vgem` as a same-session fallback if `/dev/dri/card0` is
still missing when it starts, but the persistent `modules-load.d` route
above means you only deal with this once.

**On Ubuntu (WSL's default distro),** `usermod -aG video` can silently do
nothing: Ubuntu's kernel hands out different default GIDs for
`/dev/dri/card*` than Fedora's do, so the node may not actually belong to
`video` at all. The launcher detects this and names the node's real
owning group when it's unreadable; if that group is neither `video` nor
`render`, see `recipes/wsl-dri-udev/` for the udev rule that fixes it.

## 5. Install the launcher

```sh
mkdir -p ~/.local/bin
cp integration/launcher/hyprland      ~/.local/bin/hyprland
cp integration/launcher/wsl-common.sh ~/.local/bin/wsl-common.sh
chmod +x ~/.local/bin/hyprland
```

Both files, together. `wsl-common.sh` is the plumbing the launcher shares
with the sway one (the WSLg guard, the display-mode query, the PowerShell
interop, the window-restore loop); the launcher resolves it relative to
its own location and refuses to start with a clear message if it isn't
there. It is sourced, not executed, so it needs no `chmod +x`.

**`docs/traps.md` #1 — do not put this anywhere else.** Hyprland's own
cmake install step (step 2, above) writes a *lowercase* `hyprland` symlink
next to the real `Hyprland` binary (`build/prefix/bin/hyprland ->
build/prefix/bin/Hyprland`). `cp` onto an *existing* symlink follows it and
overwrites its *target* — copying this launcher onto that path would
silently replace the actual compositor binary with the launcher script.
`~/.local/bin` is a completely different directory the build never
touches, which is exactly why the launcher installs there and nowhere
else. Make sure `~/.local/bin` precedes `build/prefix/bin` on `PATH` (step
3's export puts `build/prefix/bin` at the very front — if you're
following these steps in order, add the `~/.local/bin` step to your rc
*after* it, or reorder so `~/.local/bin` wins); the launcher never invokes
the lowercase `hyprland` name itself (only `Hyprland`/`start-hyprland`), so
there's no risk of it recursing into itself either way.

## 6. Install the `.ps1` companions and the `winmode` wrapper

```sh
mkdir -p ~/.local/share/wsl-desktop
cp integration/launcher/get-display-mode.ps1 ~/.local/share/wsl-desktop/
cp integration/launcher/restore-window.ps1   ~/.local/share/wsl-desktop/
cp integration/windows/winmode.ps1           ~/.local/share/wsl-desktop/
cp integration/windows/winmode               ~/.local/share/wsl-desktop/
chmod +x ~/.local/share/wsl-desktop/winmode
```

This is `WSLDESK_HOME` (the launcher's default; override with the
`WSLDESK_HOME` env var if you want it elsewhere — see the launcher's own
header comment — and update this task's config binds to match, see step
8). All four files live together on purpose: `winmode` (the bash wrapper
Hyprland's keybinds call, step 8) resolves `winmode.ps1` relative to its
own location, not via `WSLDESK_HOME`, so both must stay in the same
directory.

> **Steps 5 and 6 are one version-locked set. Upgrade them together.**
> `wsl-common.sh` calls both `restore-window.ps1` and `winmode.ps1`
> directly, with `-TitlePattern`, on every launch. Those parameters were
> added in this release, alongside the sway adapter. Copy a new
> `wsl-common.sh` next to a v0.1-era `restore-window.ps1` or `winmode.ps1`
> and PowerShell rejects the call as an unknown parameter — and since the
> restore loop runs backgrounded with its output discarded, you get no
> error at all: Hyprland starts and the WSLg window silently stays
> minimized. Your `winmode` keybinds keep working (step 8 binds them
> through the `winmode` wrapper in its one-argument form, which passes no
> `-TitlePattern` at all); what you lose is the launcher's automatic
> restore-then-fullscreen handoff, so you land on a minimized window with
> working keys rather than a broken session. The set is
> `~/.local/bin/hyprland`, `~/.local/bin/wsl-common.sh`, and all four files
> in `~/.local/share/wsl-desktop/` (`restore-window.ps1`, `winmode.ps1`,
> `winmode`, `get-display-mode.ps1`). Re-run both steps' `cp` commands
> whenever you update the repo. If you also installed the sway launcher
> (`docs/install-wsl-sway.md` step 3), it copies from these same source
> files and belongs to the same set — one pass covers both.

## 7. Install the Windows companion

`super-router.ps1` (the keyboard router that gets Super/Alt-Tab/Alt-F4/
Ctrl-Esc working through WSLg's RDP session) installs on the **Windows**
side, not here. Full instructions, what it touches, autostart (opt-in),
and the `powercfg` sleep fix are all in `integration/windows/README.md` —
follow that document rather than this one duplicating it. Come back here
once it's installed and you've confirmed it starts.

## 8. Install and source the config

```sh
mkdir -p ~/.config/hypr
cp integration/keymap/wsl-keymap.xkb    ~/.config/hypr/wsl-keymap.xkb
cp integration/config/hyprland-wsl.conf ~/.config/hypr/hyprland-wsl.conf
```

Then, in your own `~/.config/hypr/hyprland.conf`, add:

```
source = ~/.config/hypr/hyprland-wsl.conf
```

If you don't have that file yet, don't write one from scratch: Hyprland
generates its own default config at that exact path the first time it
starts without one. Let it, then append the `source =` line to what it
wrote.

That is deliberate, and it is the whole shipped-appearance stance in one
step. What you run is **Hyprland's own default look**, unmodified, plus
this project's WSL wiring as a single sourced snippet — the keymap, the
router binds, the `winmode` binds, and the launcher's generated monitor
rule. `hyprland-wsl.conf` sets no colors, fonts, gaps, animations, bar or
wallpaper, and replaces nothing you already had; the sway adapter's
snippet follows the same rule one compositor over
(`docs/install-wsl-sway.md` step 5). Taste is yours to bring; only the
load-bearing WSL machinery is ours to ship. See
`docs/discussions/convenience-vs-freedom.md`, decided position #4.

`hyprland-wsl.conf` itself sources a THIRD file,
`~/.config/hypr/wsl-generated.conf` — don't create that one yourself, the
launcher writes it fresh (monitor mode + cursor config, from the real
Windows host display) on every start. See that file's own comments in
`integration/config/hyprland-wsl.conf` for what it contains and why.

If you set a custom `WSLDESK_HOME` in step 6, edit the three `winmode`
bind lines in your copy of `hyprland-wsl.conf` to match (they default to
`~/.local/share/wsl-desktop/winmode`).

Two optional recipes, each with its own install/uninstall doc — not
required for the desktop to work, but worth doing:

- `recipes/xdg-open-shim/` — links opened from inside the session go to a
  Linux browser instead of Windows' (`docs/traps.md` #8).
- `recipes/fontconfig/` — subpixel font rendering to match Windows'
  ClearType instead of WSL's default greyscale antialiasing
  (`docs/traps.md` #10).

## 9. First run

From a WSL shell (Windows Terminal, or `wsl` from an ordinary PowerShell
window):

```sh
hyprland
```

The first time any GUI app runs in a WSL2 session, Windows transparently
starts WSLg's own RDP-backed desktop session behind the scenes — you don't
launch that separately, it's what `WAYLAND_DISPLAY` being set already
implies. This project's compositor is what ends up running inside it. A
window titled `aquamarine - WAYLAND-1` (or similar) should appear and,
within a few seconds, go fullscreen automatically (the launcher's own
background retry loop, step 8 of `integration/launcher/hyprland`, calling
into `winmode.ps1 fullscreen`).

If `super-router.ps1` (step 7) is running and its own message-loop process
has focus tracking working, Super and the winmode keybinds should work
immediately — run through `integration/windows/README.md`'s manual test
checklist to confirm the Windows side end to end.

## 10. Troubleshooting

**Nothing seems to happen, or bindings silently don't work, and there's no
error anywhere.** Two traps.md items, both worth checking together before
anything else:

- `docs/traps.md` #3 — hyprlang *silently* ignores a one-line
  `block { key = val }`; the option just never takes effect, no error at
  all. Check every block in your own `hyprland.conf` (not just this
  project's shipped files, which are already multi-line) is written across
  multiple lines.
- Debug logs are OFF by default. An empty log is expected in that state,
  not evidence nothing happened. Uncomment the `debug { disable_logs =
  false }` block already present (commented) in `hyprland-wsl.conf`,
  restart, and re-check.

**Changed a config option with `hyprctl keyword` and it didn't take
effect.** `docs/traps.md` #4 — `hyprctl keyword` does NOT run Hyprland's
full config-reload path; some options (e.g. `xwayland:enabled`) only
actually apply on a real reload. Edit the config file directly (Hyprland
auto-reloads on save) or fully restart instead.

**A monitor size you pinned by hand doesn't match what actually shows
up, or the display looks stuck after a Windows-side resize/DPI change.**
`wsl-generated.conf`'s monitor line is generated to match the Windows
host's real mode on every launch — if you've overridden it (or set
`WSLDESK_MODE` to something that doesn't match the actual host size),
aquamarine withholds the mismatched buffer rather than crashing, and
recovers once the sizes agree again (a bounded, self-healing wait, not a
hang — see `docs/verification.md` §5 for the mechanism). `WSLDESK_MODE`
and `WSLDESK_SCALE` (env vars the launcher reads) are the supported way to
override the generated monitor line; editing `wsl-generated.conf` by hand
is pointless, it's overwritten on the next launch. Separately: if you use
`wlr-randr`/`kanshi` or similar to inspect outputs, be aware they report
the monitor's *initial* mode for the life of the session — they don't
reflect a mode that changed after startup (documented limitation, not
something this project can fix from the client side).

**Writing your own script to check whether something from this project
(the compositor, `super-router.ps1`, anything else) is already running,
using `pgrep -f` or similar command-line matching.** `docs/traps.md` #5 —
this bit two different implementers of this project itself: `pgrep -f`
matches against the FULL command line, including the querying process's
own (the pattern you're searching for is often present in your own
invocation of `pgrep`). Anchor your pattern and exclude your own PID.

**A file you just wrote or edited from a Windows tool under `/mnt/c/...`
doesn't show up in a `find -newermt ...` scan run from WSL.**
`docs/traps.md` #6 — the 9p filesystem WSL uses to reach `/mnt/c` doesn't
reliably surface fresh mtimes to `find`'s `-newermt` filter. List the
directory instead of relying on mtime-based filtering through `/mnt`.

**Network operations (this project's own `fetch-sources.sh`, plain `dnf`,
anything) suddenly can't resolve hostnames, mid-session, with no config
change on your end.** `docs/traps.md` #7 — WSL's own DNS proxy
(`10.255.255.254`) is known to intermittently die. For the rest of the
session:

```sh
echo 'nameserver 1.1.1.1' | sudo tee /etc/resolv.conf
```

(WSL may regenerate `/etc/resolv.conf` on the next restart unless you've
set `generateResolvConf = false` under `[network]` in `/etc/wsl.conf` —
out of scope here, just worth knowing if this recurs.)

**Something behaves differently than described here, and it's not covered
by any of the above.** `docs/verification.md` §6 is the explicit,
itemized list of everything about this stack that could NOT be verified
without a real Windows host + real WSLg RDP session (this document's
context is exactly that machine — if you hit one of those items, you're
the first real signal on it; consider filing what you saw).

## 11. Daily driving: the five keys

Once it is running, these are the keys that matter. The first three drive the
**Windows** window your whole Linux session lives in; the last two are routed in
from Windows and handled by Hyprland.

| Key | What it does | Bound in |
|---|---|---|
| **Super+F9** | minimize the WSLg window back to Windows | `hyprland-wsl.conf` → `winmode minimize` |
| **Super+F11** | borderless fullscreen over the taskbar | `hyprland-wsl.conf` → `winmode fullscreen` |
| **Super+Shift+F11** | back to a normal window | `hyprland-wsl.conf` → `winmode windowed` |
| **Alt+Tab** | arrives as the chord `Alt`+`F13` → `cyclenext` | `hyprland-wsl.conf` |
| **Alt+F4** | arrives as the chord `Alt`+`F14` → `killactive` | `hyprland-wsl.conf` |

**Super+Shift+F11 is the one to remember.** Borderless fullscreen removes the
title bar, so that bind is your only way back out of it from the Linux side.

All five depend on both halves of the Super-key contract: `super-router.ps1`
(step 7) turning the physical key into F24 on the Windows side, and
`wsl-keymap.xkb` (step 8) turning F24 back into `Super_L`/Mod4 and restoring the
plain `F13`/`F14` keysyms. If every one of them is dead at once, check those two
before anything else. Everything else in the session is stock Hyprland's own
default binds — this project rebinds nothing you already had.

## Uninstall (everything from this doc)

Reverses each numbered step above, in the same order. Skip any row for a
step you didn't do (e.g. step 4's vgem/video-group work, if you stayed on
software rendering).

| What | Where | From step |
|---|---|---|
| Repo clone + all build artifacts | wherever you cloned it (e.g. `~/wsl-desktop`) | 2 |
| `meson` (only if it installed one) | `~/.local` — `pip3 uninstall meson` | 2 |
| `cargo-c` (only on the librsvg fallback) | `~/.cargo/bin` — `cargo uninstall cargo-c` | 2 |
| An extra rustup toolchain (same fallback) | `~/.rustup` — `rustup toolchain uninstall <version>`; your default was never changed | 2 |
| `PATH` line in your shell rc | `~/.bashrc` or equivalent (your own edit) | 3 |
| `/etc/ld.so.conf.d/wsl-desktop.conf` | system, `sudo`-owned | 3 |
| `/etc/modules-load.d/vgem.conf` | system, `sudo`-owned | 4 |
| `video` group membership | system account state | 4 |
| The `wsl-dri-udev` recipe's rule (if installed) | `/etc/udev/rules.d/99-wsl-dri.rules` — system, `sudo`-owned (the copy under `recipes/` goes with the clone, row 1) | 4 |
| `~/.local/bin/hyprland`, `~/.local/bin/wsl-common.sh` | your `PATH` dir — `wsl-common.sh` is shared with the sway launcher, keep it if that one stays | 5 |
| `~/.local/share/wsl-desktop/` (`get-display-mode.ps1`, `restore-window.ps1`, `winmode.ps1`, `winmode`) | `WSLDESK_HOME` — shared with the sway adapter, keep it if that one stays | 6 |
| Windows companion (`super-router.ps1` etc.) | Windows-side, see its own doc | 7 |
| `~/.config/hypr/wsl-keymap.xkb`, `~/.config/hypr/hyprland-wsl.conf`, `~/.config/hypr/wsl-generated.conf` | your Hyprland config dir | 8 |
| `source = ...` line in your own `hyprland.conf` | inside `~/.config/hypr/hyprland.conf` (your own file, your own edit) | 8 |
| `~/.config/hypr/hyprland.conf` itself | your Hyprland config dir — only if Hyprland generated it for this install (step 8) and you want nothing of it left; keep it if it was already yours | 8 |
| The `xdg-open-shim` recipe's shim (if installed) | `~/.local/bin/xdg-open` — see its own README | 8 |
| The `fontconfig` recipe's rule (if installed) | `~/.config/fontconfig/conf.d/99-wsl-cleartype.conf` — see its own README | 8 |

```sh
# 2: build artifacts (only if you're removing the whole checkout)
rm -rf ~/wsl-desktop   # match your actual clone path

# 2: the three user-level things bootstrap-deps.sh can install outside
#    build/ — each only if it installed it for you, and each safe to leave
#    in place if you use it for anything else.
pip3 uninstall meson
cargo uninstall cargo-c
rustup toolchain list                    # then, for one this build added:
# rustup toolchain uninstall <version>

# 3
sudo rm -f /etc/ld.so.conf.d/wsl-desktop.conf
sudo ldconfig
# ...and remove the PATH export line from your shell rc by hand.

# 4 (only if you did this step)
sudo rm -f /etc/modules-load.d/vgem.conf
sudo gpasswd -d "$(id -un)" video
# From Windows PowerShell: wsl --shutdown

# 5
rm -f ~/.local/bin/hyprland ~/.local/bin/wsl-common.sh

# 6
rm -rf ~/.local/share/wsl-desktop

# 8
rm -f ~/.config/hypr/wsl-keymap.xkb ~/.config/hypr/hyprland-wsl.conf ~/.config/hypr/wsl-generated.conf
# ...and remove the `source = ...` line from your own hyprland.conf by hand.
```

Step 7 (Windows companion) and the two optional recipes each reverse via
their own documented uninstall section —
`integration/windows/README.md`, `recipes/xdg-open-shim/README.md`,
`recipes/fontconfig/README.md`.

Runtime packages installed via `dnf` in step 1 are ordinary system
packages; remove them with `sudo dnf remove ...` if you want them gone
too, same as any other package — nothing here manages them beyond the
initial `dnf install`.
