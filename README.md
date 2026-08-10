# wsl-desktop

Real Wayland compositors inside WSL2 — no VM, no nested window. Actual Hyprland with tiling, blur and animations, fullscreen over the taskbar, sharing one clipboard, one filesystem, one keyboard with Windows.

## Status

v0.1 is under construction. It is being re-derived clean-room from a proven implementation: public upstream sources plus this project's own spec text, no code carried over from the original private build.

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

## Repository layout

| Path | Purpose |
| --- | --- |
| `docs/` | Architecture, traps, roadmap, and upstream version pins |
| `integration/launcher/` | The launcher that brings up the compositor inside WSL |
| `integration/bridge/` | The clipboard bridge between WSL and Windows |
| `integration/windows/` | The Windows companion (PowerShell/VBS: super-router, winmode, clipboard-watch) |
| `integration/keymap/` | Shared xkb keymap |
| `integration/config/` | Shipped Hyprland config |
| `adapters/hyprland/patches/aquamarine/` | Committed patch files against pinned aquamarine |
| `adapters/hyprland/patches/hyprland/` | Committed patch files against pinned Hyprland |
| `adapters/hyprland/scripts/` | Build scripts for the aquamarine/Hyprland adapter |
| `tools/parity-rig/` | Headless Weston rig that reproduces WSLg's no-dmabuf constraint for dev-machine testing |
| `recipes/` | Distribution recipes (COPR/AUR/winget) |

License: MIT
