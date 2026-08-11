# wsl-desktop

Real Wayland compositors inside WSL2 — no VM, no nested window. Actual Hyprland with tiling, blur and animations, fullscreen over the taskbar, sharing one clipboard, one filesystem, one keyboard with Windows.

## Status

v0.1 is feature-complete and rig-verified, pending one thing: a
manual pass on a real Windows PC. It was re-derived clean-room from a
proven implementation — public upstream sources plus this project's own
spec text, no code carried over from the original private build — and
everything that CAN be exercised without real WSLg (a headless Weston rig
reproducing WSLg's exact protocol constraints: no dmabuf, wl_shm-only
presentation) has been: 21 compositor patches across aquamarine and
Hyprland, a 16-check end-to-end battery, the launcher, and the Windows
companion scripts (syntax- and compile-verified, since this dev
environment has no Windows box). `docs/verification.md` is the full
accounting — measured numbers, the unpatched-vs-patched baseline this all
sits on, and §6's explicit list of what genuinely needs real hardware
(RAIL window behavior, vgem's specific quirks, real refresh-rate timing,
and a few others) and can't be claimed done until that pass happens.

The clipboard bridge and screenshot tooling (`hyprshot`) are **not** part
of v0.1 — deferred pending the open question in
[Design stance](#design-stance), see `docs/roadmap.md`.

```
Windows / DWM
  └─ WSLg's Weston (RAIL, RDP transport)   ← ships with WSL, unmodified
      └─ Hyprland                          ← presents via wl_shm, NO nested compositor
          └─ apps (Wayland native + XWayland)
```

## How it works

Three key insights make this possible:

1. WSLg advertises wl_compositor/wl_shm/wl_seat/xdg_wm_base but NO zwp_linux_dmabuf_v1; upstream aquamarine's Wayland backend hard-requires dmabuf; the fix is teaching aquamarine to present through wl_shm, not a middleman compositor.
2. WSL's kernel ships CONFIG_DRM_VGEM=m; `modprobe vgem` gives /dev/dri/card0, the DRM node aquamarine's allocator needs; dumb buffers work only on the primary node.
3. /dev/dxg is not DRM and never will be the allocator, but Mesa's d3d12 gallium driver can be the renderer — allocator + renderer must be the same driver or buffer import fails; vgem stays the device, d3d12 becomes the driver on it.

Prior art exists but ships none of the hard parts: jordankoehn/sway-wsl2, the GNOME-nested gist, and the tdcosta100 XWayland-as-Xorg gist are all inferior workarounds, and Hyprland discussion #4333 called a real, non-nested compositor on WSLg impossible. This stack runs it anyway — at 119Hz, with a measured 2.05x GPU speedup (57.9 vs 28.4 FPS in es2gears with effects on).

## Quickstart

Full walkthrough, including every `dnf` package, the vgem/video-group
dance, and a troubleshooting section: **[`docs/install-wsl.md`](docs/install-wsl.md)**.
The short version, once the prerequisites in that doc are met:

```sh
git clone <this-repo-url> && cd wsl-desktop
source adapters/hyprland/scripts/env.sh
adapters/hyprland/scripts/fetch-sources.sh
adapters/hyprland/scripts/bootstrap-deps.sh
adapters/hyprland/scripts/build-stack.sh
# ...then install-wsl.md's remaining steps (launcher, Windows companion, config) — it's not skippable.
```

## Repository layout

| Path | Purpose |
| --- | --- |
| `docs/` | Architecture, traps, roadmap, upstream version pins, install walkthrough, verification results |
| `docs/discussions/` | Open design questions not yet settled (see [Design stance](#design-stance)) |
| `integration/launcher/` | The launcher that brings up the compositor inside WSL |
| `integration/bridge/` | Clipboard bridge — **not yet implemented**, deferred (see [Design stance](#design-stance)) |
| `integration/windows/` | The Windows companion: `super-router.ps1` (keyboard routing), `winmode.ps1` + the `winmode` bash wrapper (fullscreen/windowed/minimize), autostart |
| `integration/keymap/` | Shared xkb keymap |
| `integration/config/` | Shipped Hyprland config (`source =` from your own `hyprland.conf`) |
| `adapters/hyprland/patches/aquamarine/` | Committed patch files against pinned aquamarine |
| `adapters/hyprland/patches/hyprland/` | Committed patch files against pinned Hyprland |
| `adapters/hyprland/scripts/` | Build scripts for the aquamarine/Hyprland adapter |
| `tools/parity-rig/` | Headless Weston rig that reproduces WSLg's no-dmabuf constraint for dev-machine testing |
| `recipes/` | Small standalone fixes (xdg-open, fontconfig) plus, eventually, distribution recipes (COPR/AUR/winget) |

## Design stance

The project's pitch is convenience (one command, everything works), but
its audience — tiling-WM Linux users — tends to want the opposite:
control, transparency, minimal resident machinery. What ships *enabled by
default* once this reaches packaging (COPR/AUR/winget/a turnkey rootfs) is
an open question, tracked for community input in
[`docs/discussions/convenience-vs-freedom.md`](docs/discussions/convenience-vs-freedom.md)
— nothing there is decided yet.

Until that's settled, v0.1's actual engineering behavior (not a promise
about future packaging, just what's true today) is: every component is
independently installable and removable — skipping one degrades nothing
else; nothing installs itself resident or autostarting without an
explicit action you take yourself (one `HKCU` registry key, total, across
the whole project, and only if you add it); and every component's own doc
carries a "what this touches" table and uninstall steps —
`docs/install-wsl.md` included, for the install as a whole.

## Roadmap

wlroots (Sway, river, Wayfire, labwc) is next — first after this Hyprland
adapter lands, since wlroots already has a nested backend built in and
this needs only the integration layer, not compositor patches. Full
adapter and distribution roadmap: [`docs/roadmap.md`](docs/roadmap.md).

License: MIT
