# wsl-desktop

Real Wayland compositors inside WSL2 — no VM, no nested window. Two compositor families: Hyprland with tiling, blur and animations, and sway (the wlroots family) running stock and unpatched — fullscreen over the taskbar, sharing one clipboard, one filesystem, one keyboard with Windows.

## Compositor families

| Family | What it ships | Rendering | Compositor patches | Rig result | Next |
|---|---|---|---|---|---|
| **aquamarine / Hyprland** — v0.1 | patched aquamarine + Hyprland built from source, launcher, config snippet, Windows companion — [`docs/install-wsl.md`](docs/install-wsl.md) | GPU (`d3d12` on a vgem node), `llvmpipe` floor | 21 (17 aquamarine + 4 Hyprland) | 15 PASS + 1 XFAIL, `docs/verification.md` §1 | the golden-device pass on real Windows |
| **wlroots / sway** — v1 | *unpatched* upstream sway + wlroots — your distro's package or the pinned pair from source — launcher, config snippet, same Windows companion — [`docs/install-wsl-sway.md`](docs/install-wsl-sway.md) | CPU (`pixman`); no DRM node, no vgem, no `video` group | **0** | 16 PASS + 1 XFAIL, `docs/verification.md` §9 | GPU + Xwayland `-shm` (a ~3–5 commit wlroots series) = v2 |

Both rows say **rig result**, and that is the whole claim: a headless
Weston rig reproducing WSLg's protocol surface (no dmabuf, `wl_shm`-only
presentation), not a real Windows host. Neither family has had its
golden-device pass yet. The sway family in particular is verified against
the pinned sway 1.12 / wlroots 0.20.2 pair built from source; the stock
distro-package path is checked only as far as configuration validating
cleanly (`docs/install-wsl-sway.md` step 1a).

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

The wlroots/sway adapter (v1) is the second family, and it is a different
kind of thing: pure integration, zero compositor patches. wlroots' nested
Wayland backend already presents through `wl_shm` with the pixman CPU
renderer against a dmabuf-less host, which the rig confirmed empirically
with a stock, unpatched build — so what this project adds there is a
launcher, a config snippet and rig coverage, and a distro's own `sway`
package is a supported way to get the compositor. It is CPU-rendered and
ships with XWayland disabled; both are v2 work, not oversights
(`adapters/wlroots/README.md` sizes the patch series). Same caveat as
above applies twice over: rig-verified, not yet WSLg-verified.

```
Windows / DWM
  └─ WSLg's Weston (RAIL, RDP transport)   ← ships with WSL, unmodified
      └─ Hyprland                          ← presents via wl_shm, NO nested compositor
          └─ apps (Wayland native + XWayland)
```

## How it works

Three key insights make the **Hyprland/aquamarine** family possible:

1. WSLg advertises wl_compositor/wl_shm/wl_seat/xdg_wm_base but NO zwp_linux_dmabuf_v1; upstream aquamarine's Wayland backend hard-requires dmabuf; the fix is teaching aquamarine to present through wl_shm, not a middleman compositor.
2. WSL's kernel ships CONFIG_DRM_VGEM=m; `modprobe vgem` gives /dev/dri/card0, the DRM node aquamarine's allocator needs; dumb buffers work only on the primary node.
3. /dev/dxg is not DRM and never will be the allocator, but Mesa's d3d12 gallium driver can be the renderer — allocator + renderer must be the same driver or buffer import fails; vgem stays the device, d3d12 becomes the driver on it.

All three are aquamarine-specific, and so is the performance figure below. The **wlroots/sway** family gets there by a different route and needs none of them: wlroots' nested Wayland backend already presents through wl_shm when the host offers no dmabuf, and its pixman renderer draws on the CPU, so it needs no DRM node, no vgem, and **no patches at all** — the adapter is a launcher, a config snippet and rig coverage. What it does not have yet is GPU rendering or Xwayland; both are v2, and `adapters/wlroots/README.md` sizes the patch series for each.

Prior art exists but ships none of the hard parts. Hyprland discussion #4333 called a real, non-nested compositor on WSLg impossible; this stack runs one anyway — at 119Hz, with a measured 2.05x GPU speedup (57.9 vs 28.4 FPS in es2gears with effects on), both figures from the Hyprland path. The GNOME-nested gist and the tdcosta100 XWayland-as-Xorg gist remain workarounds around the problem rather than solutions to it. jordankoehn/sway-wsl2 is the exception worth naming properly: it is real, still-maintained, zero-patch prior art in the family this project's second adapter now also ships, and it ships a clipboard sync this project has deferred. It runs Sway nested in a window and remaps Super through PowerToys, where this adapter drives the WSLg host window into borderless fullscreen and captures Super at the Windows message loop — `adapters/wlroots/README.md` credits and differentiates it in full.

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

For sway, the short version is genuinely short — nothing to patch, so the
compositor can come from your distro:

```sh
sudo dnf install sway
# ...then docs/install-wsl-sway.md's steps 3-5 (launcher, Windows companion, config).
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
| `integration/config/` | Shipped config snippets, one per family (`source =` from your own `hyprland.conf`, `include` from your own sway `config`) |
| `adapters/hyprland/patches/aquamarine/` | Committed patch files against pinned aquamarine |
| `adapters/hyprland/patches/hyprland/` | Committed patch files against pinned Hyprland |
| `adapters/hyprland/scripts/` | Build scripts for the aquamarine/Hyprland adapter |
| `adapters/wlroots/` | The sway/wlroots adapter: family overview, pinned `sources.lock`, fetch/build scripts — no `patches/` directory, v1 has none |
| `tools/parity-rig/` | Headless Weston rig that reproduces WSLg's no-dmabuf constraint for dev-machine testing, plus one end-to-end battery per family |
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

wlroots was next, and sway is now in as v1 — the prediction that it would
need only the integration layer held: zero compositor patches. What
follows is the wlroots v2 series (GPU rendering plus the Xwayland `-shm`
one-liner), and the rest of the family — river, Wayfire, labwc — which
are the same launcher with a different config pack and are
community-contributable now that sway has landed. Full adapter and
distribution roadmap: [`docs/roadmap.md`](docs/roadmap.md).

License: MIT
