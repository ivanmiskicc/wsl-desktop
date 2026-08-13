# Architecture

```
Windows / DWM
  └─ WSLg's Weston (RAIL, RDP transport)   ← ships with WSL, unmodified
      ├─ Hyprland                          ← presents via wl_shm, NO nested compositor
      │   ├─ apps (Wayland native + rootless XWayland)
      │   └─ rootful Xwayland (-shm)       ← x11shim, optional: a whole X screen in one window
      │       └─ a window manager you chose, and its X11 apps
      └─ kwin_wayland (QPainter/wl_shm)    ← KWin, an alternative: stock, unpatched, standalone
          └─ the session command you named
```

The first three families and the fourth are alternatives at the top level, not
layers: sway occupies the same slot as Hyprland, and so does `kwin_wayland`.
Only x11shim is a layer, and only on top of Hyprland.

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

`integration/launcher/xwayland-wsl` (the x11shim family) shares only the top
of that plumbing — step 1, the diagnostics and the dry-run contract — because
it starts no compositor and touches nothing Windows-side. It has none of steps
2 through 9: by the time it runs, the Hyprland launcher has already loaded
vgem, converged `/tmp/.X11-unix`, queried the host mode, picked a GPU and
restored the host window, and this one is a layer on top of that. Its own list
is different in kind:

1. Refuses to start without `WAYLAND_DISPLAY`, and refuses to nest inside a
   session it started itself.
2. Scans for a genuinely free X display number and takes it explicitly. Never
   lets `-displayfd` choose — see below.
3. Writes a per-run `0600` MIT-MAGIC-COOKIE-1 cookie under `XDG_RUNTIME_DIR`
   with `xauth`. Never `-ac`.
4. Registers the fullscreen window rule with `hyprctl keyword` *before* the
   server starts, if the host is a Hyprland (a rule is matched at MAP time, so
   a later one would do nothing, and dispatching fullscreen at a live window is
   a toggle). Advisory: a non-Hyprland host just gets an ordinary window.
5. Spawns `Xwayland :<N> -displayfd 1 -shm -noreset -geometry WxH -auth <file>`,
   waits for the server to report its display number back, and asserts the
   socket at that number is held by its own pid.
6. Exports `DISPLAY` and `XAUTHORITY` — to the session command's children and
   to nothing else.
7. Loads `wsl-keymap.xkb` with `xkbcomp` only if the compositor's keymap did
   not already arrive. Advisory, never fatal.
8. Runs the session command as a **supervised child**, then TERMs the
   identity-checked X server when it exits. Supervision rather than `exec`
   because `-terminate`'s last-client-disconnect heuristic cannot be
   identity-checked, and this project signals nothing it has not identified.

See `adapters/x11shim/README.md` and `docs/install-wsl-x11.md`.

`integration/launcher/kwin-wsl` (the KWin family) is a third shape again: it
starts a compositor like the first two, and supervises a session command like
the third. Its list, in order:

1. Refuses to start without `WAYLAND_DISPLAY`, refuses to nest inside a session
   it started itself, and refuses if either the session command or the
   compositor binary resolves back to the launcher.
2. Picks this run's Wayland socket name (`wsl-kwin-<pid>`), proves it free, and
   refuses rather than walking up to another. This step runs with the other
   preconditions rather than later, because a refusal must not leave the
   backgrounded window-restore loop of step 5 running.
3. Prepends one directory to `XDG_CONFIG_DIRS` — the whole config mechanism,
   because KWin has no `source`/`include` directive and KConfig cascades. Only
   when a readable `kwinrc` is in it; otherwise it says so and starts KWin on
   stock defaults. It never reads or writes the user's own `kwinrc`.
4. Exports `XKB_DEFAULT_OPTIONS=wsl:fkeys`, appended to any existing value —
   only when both user-tree XKB files are readable *and* the rules file really
   maps the option. KWin ignores keyboard options in `kxkbrc` entirely, so this
   is the one piece of the keymap that has to be an environment variable.
5. Queries the Windows primary display's mode (`get-display-mode.ps1`, unless
   `WSLDESK_KWIN_GEOMETRY` overrides it) and backgrounds the same host-window
   restore/fullscreen retry loop the first two families use, with this
   family's own title pattern.
6. Spawns `kwin_wayland --wayland-display <host> -s <our socket> --width W
   --height H --no-lockscreen`, under `dbus-run-session` when there is no
   session bus and directly when there is, with `QT_FORCE_STDERR_LOGGING=1` in
   the compositor's environment only. On the private-bus path it reads the new
   bus' address back from a sidecar file and exports it for the session, so
   both ends share one bus.
7. Exports `WAYLAND_DISPLAY` (KWin's own socket) for the session command and
   nothing else, leaves `DISPLAY` alone and says so, then runs the session as a
   **supervised child** — argv directly, a `WSLDESK_KWIN_SESSION` string
   through `bash -c` — and tears down session first, compositor second, both
   identity-checked, plus the three per-run files.

It exports **no** compositor variable at all: KWin selects QPainter from the
host's own globals, so unlike sway there is nothing to select.

See `adapters/kwin/README.md` and `docs/install-wsl-kwin.md`.

## KWin: a cascade instead of a snippet, and an identity that cannot use `exe`

Two properties of KWin shape that family more than anything about rendering
does, and both are the opposite of what the other three taught.

**Config is a cascade, so the danger runs backwards.** The other three ship a
snippet you include from your own config, and their hazard is that our lines
might override yours — which is why those files care about include order.
KConfig has no include directive at all; instead a `kwinrc` in a directory
named by `$XDG_CONFIG_DIRS` supplies keys and the user's own
`$XDG_CONFIG_HOME/kwinrc` overrides it, key by key. So the launcher prepends
one directory and does nothing else, our file is the weaker one by
construction, and uninstall is deleting a directory. The measurable caveat is
the *system's* file rather than the user's: prepending outranks `/etc/xdg`, so
a system-configured keyboard layout is replaced for this session, recoverable
only with a `kxkbrc` of the user's own. What that directory may contain is
constrained by a second finding: KConfig accepts any group or key silently at
exit 0 with no error channel anywhere (`docs/traps.md` #26), so a key that does
nothing is indistinguishable from one that works, and this family ships only
settings with a demonstrated effect and a negative control. Under that rule the
shipped `kwinrc` sets nothing at all, and the screen locker — the one thing
that had to be turned off — is a command-line flag instead (#34).

**Identity cannot use `/proc/<pid>/exe`.** `/usr/bin/kwin_wayland` carries
`cap_sys_nice`, which makes the process non-dumpable and `exe`, `environ`,
`fd` and `maps` root-owned. The exe-equality check the other three families use
does not merely fail to help here — it *inverts*, reporting a live compositor
as dead, and it did exactly that before it was understood. What replaces it is
stricter: `comm`, plus a socket name we generated ourselves appearing in the
process' cmdline, plus `stat` field 22 to defend against pid reuse, plus ppid
where a parent-child relationship exists (`docs/traps.md` #27). The same
property is why the x11shim launcher's fd-based proof that a socket is ours is
unavailable in this family, and why the launcher documents its weaker
replacement as weaker.

## The rootful Xwayland is a client, not a display owner

Two decisions define the x11shim family, and both are the opposite of what the
prior art in this space does.

**It presents through `-shm`, for the same reason aquamarine does.** Xwayland's
`glamor-gbm` backend negotiates a render device over `wl_drm` or
`zwp_linux_dmabuf_v1`'s `main_device` and has no fallback when neither yields
one; against WSLg's vgem-backed main device it initializes and then dies on the
first `wl_surface.attach`. That failure is already fixed one layer up, by
passing `-shm` to Hyprland's own rootless Xwayland
(`adapters/hyprland/patches/hyprland/0003-...`), and the same upstream flag
fixes it here — which is why this family needs no patch of its own. It
constrains how the server's own window reaches the compositor and nothing else:
applications inside the X screen render with whatever Mesa driver the session
gave them, and can be genuinely accelerated.

**It never takes over a display number.** The obvious implementation hands
Xwayland `-displayfd` and lets it choose, and that silently steals the display
of the X server the session already runs: a rootful Xwayland writes no lock
file and consults nobody else's, and Xtrans unlinks an existing pathname socket
before binding its own. The only thing that actually protects a display is an
abstract socket, which a rootless Xwayland started with `-listenfd` may not
have (`docs/traps.md` #18). So the launcher scans `/proc/net/unix` for abstract
sockets first, socket files second and lock files last, passes the free number
explicitly, and keeps `-displayfd` purely as the readiness barrier. The
session's own X11 keeps working; only the session command started by the
launcher ever sees the new `DISPLAY`.

The consequence for the rest of the stack is that this family reimplements
nothing. Because the X server is one more Hyprland client rather than a second
WSLg-presented window, there is still exactly one WSLg host window, so the
Super-key router, `winmode`, host display-mode probing, the vgem setup and the
`/tmp/.X11-unix` converger are all inherited from family 1 unchanged. And
because it is a client, its size is set by an ordinary window rule rather than
by owning the output: `-geometry` (never `-fullscreen`, which pins the X screen
at 640x480 and stretches it through a viewport) makes the X screen resize for
real on every `xdg_toplevel.configure`, so fullscreening the toplevel makes the
X screen exactly the monitor's logical size at 1:1.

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
