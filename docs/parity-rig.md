# Parity rig — a WSLg-equivalent host without WSL

This machine isn't WSL. It has a live Wayland desktop on `wayland-1` that
offers `zwp_linux_dmabuf_v1` — the opposite of the one constraint that
matters most for this project. The parity rig is a second, disposable
Weston instance configured to match WSLg's actual protocol surface instead,
so Tasks 6–11's aquamarine/Hyprland patches can be built and tested against
the real constraint on a box that doesn't otherwise have it.

It lives entirely under `tools/parity-rig/` and `build/rig/` (gitignored),
is strictly session-scoped, and never touches `wayland-1` except one
explicitly read-only comparison probe (see below).

## Why weston + pixman renderer == WSLg's constraint set

WSLg ships its own Weston, RDP-backed, presenting to the Windows host over
RAIL. Its Wayland globals include `wl_compositor`, `wl_shm`, `wl_seat`, and
`xdg_wm_base` — but never `zwp_linux_dmabuf_v1`: there's no real GPU/KMS
device on the compositor side of that hop for it to back dmabuf import
with. Upstream aquamarine's Wayland backend hard-requires dmabuf to build
its GBM allocator, so unpatched Hyprland can't run under WSLg at all.

Weston 14's `--renderer=pixman` (CPU-only rasterization, no EGL/GBM
underneath) reproduces exactly that: it's a real, unmodified upstream
Weston that structurally cannot advertise dmabuf, because pixman has
nothing DRM-backed to advertise. No patching, no fake compositor, no
protocol interception — this is the same shape of "no dmabuf, shm-only, no
KMS" constraint WSLg presents, from a genuinely different underlying cause
(no GPU device at all here, vs. no way to expose the Windows-side GPU
through RDP there) that happens to produce the identical Wayland-protocol
symptom aquamarine has to handle.

## Two modes

**headless** (default) — `weston --backend=headless`, offscreen
framebuffer, no display needed. This is what automation
(`assert-baseline.sh`, `run-hyprland.sh`) always uses.

**`--rdp`** — `weston --backend=rdp`, listening on `127.0.0.1:33890` with a
self-signed TLS cert, driven by an actual `xfreerdp` client via `view.sh`.
This reproduces WSLg's *transport*, not just its protocol surface: WSLg is
also weston-RDP underneath (talking to the Windows-side RDP client instead
of a local `xfreerdp`), so this mode is the closest local analogue to the
real thing, useful for an eyeball check once later tasks land actual pixels
on screen. Both modes bind the identical socket name
(`wsl-parity-0`) — only the backend behind it differs, so every other tool
in this directory works unmodified against either.

## Directory layout

```
build/rig/
├── weston.pid       # pidfile — the only thing rig.sh trusts for liveness
├── weston.log        # weston's own log (--log=)
├── mode               # "headless" or "rdp", written by `start`, read by
│                       # `status`/`view.sh`
├── certs/
│   ├── rig.crt        # generated once by winpr-makecert (openssl fallback),
│   └── rig.key         # reused across every --rdp start after that
└── home/                # scratch HOME for run-hyprland.sh, regenerated
                          # fresh on every run
```

## Running it

```
# automation (headless)
tools/parity-rig/rig.sh start
tools/parity-rig/assert-baseline.sh
tools/parity-rig/run-hyprland.sh --log build/rig/hyprland.log
tools/parity-rig/rig.sh stop

# eyeball checks (RDP transport)
tools/parity-rig/rig.sh start --rdp
tools/parity-rig/assert-baseline.sh   # same checks, same socket name
tools/parity-rig/view.sh              # opens an xfreerdp window; Ctrl+Alt+Enter
                                       # toggles fullscreen, close the window to exit
tools/parity-rig/rig.sh stop
```

`rig.sh status` exits 0 with a `pid=... mode=... socket=...` line if
running, 1 otherwise. `rig.sh stop` is idempotent (safe to call when
already stopped) and always leaves no pid, no socket, no listening port.

Every process this rig starts is pidfile-anchored — `rig.sh` never uses
`pgrep`/`pkill` by name (trap 5 in `docs/traps.md`: name/cmdline matching
finds the querying process itself and has already bitten this project five
times). `weston` is launched via `setsid` so it survives the launching
shell exiting, and its pid is verified both alive (`kill -0`) and identical
in identity (`comm == weston`) before `rig.sh` trusts a stale pidfile.

## The dmabuf probe technique

`assert-baseline.sh` connects a throwaway `wl-paste -l` client with
`WAYLAND_DEBUG=1`, which prints every `wl_registry.global(...)`
announcement the compositor makes during the connection handshake — a
simple, dependency-free way to enumerate a compositor's protocol surface
without writing a custom Wayland client. Counting `zwp_linux_dmabuf_v1`
lines gives the whole test:

```
WAYLAND_DISPLAY=wsl-parity-0 WAYLAND_DEBUG=1 wl-paste -l 2>&1 | grep -c linux_dmabuf
# → 0 on the rig

WAYLAND_DISPLAY=wayland-1 WAYLAND_DEBUG=1 wl-paste -l 2>&1 | grep -c linux_dmabuf
# → 1 on the live desktop (offers zwp_linux_dmabuf_v1 version 5)
```

`assert-baseline.sh` runs the first check as a hard assertion. It also
runs the second, read-only, informationally (never asserted, never
required) whenever `wayland-1`'s socket happens to exist — the one place
this whole toolset touches the live session, purely to show the technique
actually distinguishes the two cases rather than always printing 0.

## Deviation from the original spec: `wl_seat`

The task brief this rig was built from expected `assert-baseline.sh` to
require `wl_seat` alongside `wl_shm`/`wl_compositor`/`xdg_wm_base`. Verified
empirically — both by reading `weston(1)`'s manpage ("[rdp] Each connecting
client has its own seat, making it a cheap way to test multi-seat support")
and by direct testing — that this doesn't hold for either rig mode as
actually run here:

- **headless** has no input source at all — no udev, no libinput, nothing
  a `weston_seat` could ever attach to. It never advertises `wl_seat`,
  under any configuration.
- **`--rdp`** creates a seat *per connecting RDP peer*. With no `xfreerdp`
  attached (which is exactly how `assert-baseline.sh` runs it — see the
  brief's own instruction not to launch `xfreerdp` interactively during
  automated checks), there is no peer yet, so no seat exists either.

So `assert-baseline.sh` treats `wl_seat` as informational (logged, never
failed on) rather than required. This doesn't weaken what the rig is
actually for: aquamarine's allocator failure happens during backend
creation, before Hyprland does anything seat-dependent — confirmed by the
recorded baseline below, which fails for exactly the dmabuf/allocator
reason this rig exists to reproduce, with no seat involved at any point.

(Similarly, the brief's suggested `--backend=headless-backend.so` /
`--backend=rdp-backend.so` don't match weston 14's actual flag values —
`weston --help` takes the short names `headless` / `rdp`, which is what
`rig.sh` uses.)

## Recorded baseline: unpatched Hyprland fails under the rig

This is the task's acceptance test, and it's the expected, documented
failure every later aquamarine/Hyprland patch (Tasks 6–11) exists to move
past. Run with the pinned v0.56.2 Hyprland, unmodified, against the
headless rig:

```
$ tools/parity-rig/rig.sh start
$ tools/parity-rig/assert-baseline.sh   # PASS
$ tools/parity-rig/run-hyprland.sh --log build/rig/unpatched.log
[run-hyprland] launching Hyprland (timeout 10s) — log: build/rig/unpatched.log
...Aborted...
[run-hyprland] DIED: exit status 134 — see build/rig/unpatched.log
```

Exit 134 is `128 + SIGABRT` — Hyprland aborts within about a second of
startup, nowhere near the 10s timeout. The exact captured failure
(`build/rig/unpatched.log`):

```
DEBUG ]: Creating the PointerManager!
DEBUG ]: Creating the AsyncResourceGatherer!
terminate called after throwing an instance of 'std::runtime_error'
  what():  CBackend::create() failed!
failed to mkdir() crash report directory
No such file or directory
timeout: the monitored command dumped core
```

`CBackend::create() failed!` is aquamarine's own uncaught exception: with
no DRM backend available and a Wayland backend that has no dmabuf global to
learn a render device from, nothing offers a DRM fd, so its GBM allocator
construction throws — matching the "no allocator available" failure mode
Task 6's brief describes and sets out to fix (`AQ_DRM_DEVICES` fallback,
A1/A2). The crash-report-directory message underneath is just Hyprland's
own coredump handler failing to create its report dir; it's not part of the
underlying cause.

If a future run of this script shows unpatched (pre-Task-6) Hyprland
surviving instead of dying like this, the rig has stopped reproducing the
constraint — investigate before trusting anything built on top of it (is
weston actually using `--renderer=pixman`? did a dmabuf global sneak back
in?) rather than assuming the patches already landed.

## RDP mode: verified transport

```
$ tools/parity-rig/rig.sh start --rdp
[rig] generating self-signed RDP TLS cert into .../build/rig/certs (one-time)
[rig] starting weston (rdp backend) — socket=wsl-parity-0 listen=127.0.0.1:33890
[rig] started: pid=... socket=/run/user/1000/wsl-parity-0

$ ss -ltnp | grep 33890
LISTEN 0  10  127.0.0.1:33890  0.0.0.0:*  users:(("weston",...))

$ tools/parity-rig/assert-baseline.sh   # PASS — same checks, same socket
$ tools/parity-rig/view.sh --dry-run
xfreerdp /v:127.0.0.1:33890 /cert:ignore /size:1920x1080
```

`view.sh` (no `--dry-run`) execs that command for real and opens an
interactive window — manual use only, never run from an automated check.
Certs are generated once into `build/rig/certs/` and reused on every
subsequent `--rdp` start.

## `wayland-1` is not a substitute for this rig

The live desktop session offers `zwp_linux_dmabuf_v1` — it is the one
property this whole rig exists to *not* have, so it can never stand in for
WSLg during development or baseline testing. It does become useful once
the aquamarine patches land the `AQ_FORCE_SHM=1` diagnostic (Task 8): that
flag forces the shm presentation path even when dmabuf is available, so
`wayland-1` becomes a legitimate way to eyeball a patched build under a
full, real desktop compositor without needing the rig at all — but it
proves nothing about whether the dmabuf-less path itself works. Use the
rig for that.
