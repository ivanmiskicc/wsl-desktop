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

`integration/launcher/hyprland`, in order:

1. Refuses to start without `WAYLAND_DISPLAY` set.
2. Loads vgem if `/dev/dri/card0` is missing — `sudo -n modprobe vgem`,
   which never prompts and never blocks the launch. On failure it prints
   the permanent fix (`/etc/modules-load.d/vgem.conf` + `wsl --shutdown`)
   and a sudoers rule, and carries on. If the node exists but isn't
   readable, it names the group that *actually* owns it rather than
   assuming `video`, because WSL's default DRI GIDs map to unrelated
   groups on Ubuntu.
3. Converges `/tmp/.X11-unix` on a real, writable 1777 directory,
   whichever of four layouts it finds. Only two of the four bind-mount
   anything: WSLg's original symlink (replaced with a real directory, with
   WSLg's socket directory bound back inside) and a read-only mount, the
   Ubuntu 26.04+ layout (bound aside to preserve its sockets, a fresh
   tmpfs stacked over the path, then every preserved entry bound back in
   individually). An absent path is a plain `mkdir`, and a writable
   directory with the wrong mode is a plain `chmod` — no mount in either.
4. Exports `AQ_NO_KMS_REQUIREMENT` and `AQ_DRM_DEVICES`.
5. Queries the Windows primary display's mode via `EnumDisplaySettings`
   (`get-display-mode.ps1`), unless `WSLDESK_MODE` overrides it, and
   exports it as `AQ_WAYLAND_MODE`.
6. Probes `libaquamarine.so` for the dumb-allocator marker and writes
   `~/.config/hypr/wsl-generated.conf` (monitor + cursor blocks) from what
   it finds.
7. Auto-detects the GPU: d3d12 when `/dev/dxg` and the driver are both
   present, llvmpipe otherwise.
8. Backgrounds a retry loop that un-minimizes and positions the WSLg host
   window (`restore-window.ps1`), then hands off to `winmode.ps1` for
   borderless fullscreen.
9. Execs `start-hyprland` if it is on `PATH`, otherwise `Hyprland`.

`integration/launcher/sway` (the wlroots family) is a shorter list on the
same plumbing, `integration/launcher/wsl-common.sh`: steps 1, 5 and 8, plus
`WLR_BACKENDS=wayland`/`WLR_RENDERER=pixman`, its own generated config, and
`exec sway`. It has no steps 2, 3, 6 or 7 — pixman is a CPU renderer that
needs no DRM node, and v1 ships `xwayland disable`, so there is nothing to
modprobe, no group to join, no X11 socket to converge and no GPU to pick.
See `adapters/wlroots/README.md`.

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
