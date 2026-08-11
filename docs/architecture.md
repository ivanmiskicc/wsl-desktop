# Architecture

```
Windows / DWM
  └─ WSLg's Weston (RAIL, RDP transport)   ← ships with WSL, unmodified
      └─ Hyprland                          ← presents via wl_shm, NO nested compositor
          └─ apps (Wayland native + XWayland)
```

## aquamarine wl_shm presentation

WSLg's Weston advertises `wl_compositor`, `wl_shm`, `wl_seat`, and `xdg_wm_base` — but not `zwp_linux_dmabuf_v1`. Upstream aquamarine's Wayland backend hard-requires dmabuf, so it refuses to run against WSLg unmodified. Rather than interposing a middleman compositor to synthesize dmabuf support, aquamarine is taught a presentation path through `wl_shm` directly: frames are written into shared-memory buffers and submitted with damage-tracked copies, so each frame only re-uploads the regions that actually changed instead of the whole framebuffer.

## vgem allocator + d3d12 renderer split

WSL's kernel ships `CONFIG_DRM_VGEM=m`. Running `modprobe vgem` (a documented step for the user — never a script step, see the no-sudo constraint) creates `/dev/dri/card0`, the DRM node aquamarine's allocator needs; dumb buffers only work on the primary node, not a render node. `/dev/dxg` is not DRM and never will be usable as the allocator, but Mesa's d3d12 gallium driver can serve as the renderer. Because the allocator and the renderer must be the same driver or buffer import fails, vgem stays the device (allocator) while d3d12 becomes the driver bound to it (renderer).

## The launcher's responsibilities

The launcher, in order:

1. Refuses to start without `WAYLAND_DISPLAY` set.
2. Documents the vgem modprobe step for the user (never runs it itself).
3. Ensures `/tmp/.X11-unix` is a real directory and bind-mounts it.
4. Exports the AQ envs.
5. Queries host display mode via `EnumDisplaySettings`.
6. Probes cursor configuration.
7. Auto-detects the GPU.
8. Restores windows via PowerShell.
9. Execs `start-hyprland`.

## Windows companion

A set of Windows-side components that keep the WSL desktop integrated with the host: `super-router` (routes the Windows key into the WSL session instead of opening the Start menu) and `winmode` (drives the WSLg host window between borderless-fullscreen, windowed and minimized, called from Hyprland keybinds). The launcher's host display-mode query is a separate script, `get-display-mode.ps1`. A third component, `clipboard-watch` — the Windows-side half of the clipboard bridge — is designed but **not implemented in v0.1** (see below).

## Clipboard bridge design laws — deferred out of v0.1

Everything in this section and the next describes a component that **does not ship in v0.1**. `integration/bridge/` is empty; nothing in the repo implements any of it. The design is recorded here because it was derived the hard way and shouldn't have to be again, and because the deferral is a scope decision (`docs/roadmap.md`), not an abandonment.

- Suppress echo directionally by time (~2s), not by hashing clipboard contents.
- Never delete freshly staged files; age them out after a day instead.
- Use `flock`, with watchers closing their inherited file descriptor.
- Use `wait -n` to reap whichever background watcher exits first.
- Run each watcher in its own process group; kill groups, never `kill 0`.
- Probe socket liveness by connecting to it; check `wayland-0` last, and self-demote if it's not the live socket.

## Screenshots (`hyprshot`) — deferred out of v0.1

Also unimplemented in v0.1, for the same reason and on the same terms as the clipboard bridge above: it depends on the bridge.

`grim` captures to Windows Pictures, then the bridge sets the result on the Hyprland socket, `wayland-0`, and the X11 selection. It never pushes to the Windows clipboard by hand — WSLg's reverse sync already replaces `image/png` with `image/bmp` on the way across.
