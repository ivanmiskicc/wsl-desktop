# xdg-open shim

Fixes `docs/traps.md` #8: stock WSL's `xdg-open` detects it's running under
WSL and opens links in the **Windows** browser, even once a real Linux
Wayland/X11 display (WSLg's own, or this project's Hyprland session) is up
and could show a Linux one instead. `xdg-open` here is a small script, not
a resident process — nothing about this recipe stays running or watches
anything.

## What it does

If a Linux display exists (`WAYLAND_DISPLAY` or `DISPLAY` is set), this
shim strips every `/mnt/*` entry out of `PATH` before handing off to the
real `xdg-open` — with `cmd.exe`/`powershell.exe`/`wslview.exe` no longer
reachable, the real script's own WSL-detection fails and it falls through
to opening a Linux browser instead. With no Linux display (a bare shell —
e.g. SSH'd in without WSLg), it changes nothing and Windows-open behavior
is preserved exactly as stock WSL ships it.

It only ever re-execs the next `xdg-open` it finds on `PATH` — it never
reimplements URL-opening itself, so it inherits whatever the real
`xdg-open`/your desktop's MIME associations already do correctly.

## Install

This only works if the shim is found **before** the real `xdg-open` on
`PATH` — put it in a directory your shell already prefers, such as
`~/.local/bin` (the same location this project's launcher installs to,
docs/install-wsl.md):

```sh
mkdir -p ~/.local/bin
cp recipes/xdg-open-shim/xdg-open ~/.local/bin/xdg-open
chmod +x ~/.local/bin/xdg-open
```

Confirm the ordering:

```sh
type -a xdg-open
# ~/.local/bin/xdg-open should be listed FIRST. If it isn't, your shell's
# rc file needs ~/.local/bin ahead of the rest of PATH — most distro
# default .bashrc/.zshrc already do this for a plain user install.
```

## What this touches

| What | Where | Created by |
|---|---|---|
| `xdg-open` | `~/.local/bin/xdg-open` | manual copy, above |

Nothing else — no config files, no registry, no autostart. It only ever
reads `PATH`/`WAYLAND_DISPLAY`/`DISPLAY` and execs another program.

## Uninstall

```sh
rm ~/.local/bin/xdg-open
```

Confirm it's gone: `type -a xdg-open` should no longer list
`~/.local/bin/xdg-open`, and the system's original `xdg-open` behavior
(Windows-browser-by-default under WSL) returns unchanged.

## Test by hand

```sh
# With a Linux display up (e.g. inside the Hyprland session):
xdg-open https://example.com
# -> should open in a Linux browser running inside the session.

# From a bare shell with no WAYLAND_DISPLAY/DISPLAY set:
env -u WAYLAND_DISPLAY -u DISPLAY xdg-open https://example.com
# -> should behave exactly like stock WSL (Windows browser), unchanged.
```
