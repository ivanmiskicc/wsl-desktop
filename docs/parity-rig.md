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

The x11shim family has a third runner, which brings up a whole **nested
stack** rather than a single compositor — the rig's weston, then our patched
Hyprland as its client, then a rootful Xwayland as *that* compositor's client,
then optionally an X11 client inside that:

```
tools/parity-rig/rig.sh start
tools/parity-rig/run-xwayland.sh --timeout 60 --geometry 800x600 \
                                 --client 'python3 /path/to/stimulus.py'
tools/parity-rig/rig.sh stop
```

It keeps `run-sway.sh`'s exit contract (`124` SURVIVED / `125` IDENTITY-LOST /
anything else DIED) and adds one code, `126`, for the X0 hygiene law below.
`--host <wayland-display>` attaches to an already-running host instead of
launching Hyprland, which is how a config snippet gets exercised without
editing the runner. Its real output is four sidecar files derived from
`--log`: Xwayland's own `WAYLAND_DEBUG` stream, whatever `-displayfd` wrote,
the client's output, and a `KEY=VALUE` state file. The Xwayland stream is the
load-bearing one — every presentation claim about this family is an
`wl_surface.attach` count read off the **X server's own** wire log, never the
compositor's.

Two details of it are worth knowing before writing anything that uses it.
Stimulus clients are spawned with both `WAYLAND_DEBUG` **and**
`WAYLAND_DISPLAY` stripped: the first so two interleaved protocol streams
cannot inflate an attach count, the second so a toolkit that has a Wayland
backend cannot quietly become a compositor client instead of an X11 one, which
is this family's silent-wrong-answer failure mode. And it restores the
pre-`env.sh` `PATH`/`LD_LIBRARY_PATH` before launching the stock `Xwayland` or
any client, because `env.sh` puts `build/prefix/lib64` ahead of the system and
a stock binary must not load our libraries (`docs/traps.md` #24).

The KWin family has a fourth runner, and it needs something none of the others
do — **a host that advertises `wl_seat`**:

```
tools/parity-rig/rig.sh start
tools/parity-rig/run-kwin.sh --timeout 40 --log build/rig/kwin.log \
                             --client /usr/bin/foot
tools/parity-rig/rig.sh stop
```

`kwin_wayland` hard-fails at connect time on a host with no seat
(`wl_seat isn't supported by the host compositor`, exit 1), which the rig's
headless Weston deliberately does not have — see the `wl_seat` section below.
So `run-kwin.sh` launches its own intermediate host: `sway` with
`WLR_RENDERER=pixman` on the rig socket, with KWin nested inside that. This is
not a second compositor the family ships; it is the rig growing a rung. **The
host ladder was measured in full, failures included**, because the negative
control is what makes the working rung mean anything:

| Rung | Host | Result |
|---|---|---|
| H0 | bare headless Weston | **DIED at connect, expected.** Preserved as the negative control, and it produced a finding: KWin binds and announces its own socket *before* checking the host's globals, so a socket appearing proves nothing |
| H1 | `sway` 1.12, `WLR_RENDERER=pixman`, nested on the rig | **The rung everything runs on.** Supplies the seat, withholds dmabuf — WSLg's constraint set |
| H2 | `weston --rdp` with a peer | **Blocked on tooling.** With no peer the RDP backend advertises 18 globals and no `wl_seat`, so KWin dies as on H0; `sdl-freerdp` runs headless but the RDP/TLS handshake never completes against weston 14.0.1's listener, and a half-open peer **wedges the rig** — a plain probe afterwards saw zero globals and timed out. Do not attempt this rung from automation |

Four details of `run-kwin.sh` are worth knowing before writing anything that
uses it, and three of them are laws for this family rather than conveniences.

**Always its own `-s` socket, never KWin's default.** `kwin_wayland` runs two
sockets — the host it connects to and the one its own embedded compositor
serves — and the second defaults to the literal name `wayland-0`, which a live
desktop can already hold. The runner generates a per-run name, refuses `--host`
values that even *spell* a path to the live desktop's socket (compared by
realpath, after `./wayland-1` walked past a literal string comparison once),
and uses that name as the run's identity token. It also sweeps that one name
and its `.lock` afterwards, because KWin does not remove them when it dies.

**Identity is never `/proc/<pid>/exe`.** The binary carries `cap_sys_nice`, so
`exe` is root-owned and reads back empty on a live process — the inherited
check reports a healthy compositor as dead (`docs/traps.md` #27). The runner
uses `comm` + its own socket token in cmdline + `stat` field 22 + ppid.

**`QT_FORCE_STDERR_LOGGING=1` is mandatory, and the reason is not an empty
log.** Without it the capture stays full of libwayland wire trace while every
Qt line — including KWin's cause of death — goes to the journal instead
(#28). Never guard on a log being non-empty here; guard on a line KWin is known
to print.

**Its wire log is the load-bearing output**, like `run-xwayland.sh`'s: every
presentation claim about this family is a count read off **KWin's own**
client-side `WAYLAND_DEBUG` stream. Stimulus clients are spawned with
`WAYLAND_DEBUG` stripped and `WAYLAND_DISPLAY` replaced by KWin's own socket,
so two interleaved streams cannot inflate an attach count — which happened here
once. The client/server split is made on libwayland's own line formatting, and
a **zero on the client side is a hard error rather than a zero**: the three
thesis-negative gates (no dmabuf, no `wl_drm`, no dmabuf buffers) all read as
satisfied on an empty dataset, so absence of data must never be survivable.
That one is not hypothetical — the predicate was padding-fragile at first, and
libwayland's `[%7u.%03u]` timestamps are space-padded for the first 1000
seconds of every 71-minute wrap cycle, i.e. about 23% of runs on any machine at
any uptime (the wlroots family had already recorded that clock's shape).

## The X0-untouched law

This machine's own live desktop has an X server on `:0`, and gdm has two more
at `:1024`/`:1025`, all sharing the one real `/tmp/.X11-unix` that a nested X
server must also bind in. There is no rig-local substitute for that directory,
so the hygiene rule that keeps the rig from touching the live session is
stated as a law and asserted mechanically:

**`/tmp/.X11-unix/X0`'s inode and mtime must be byte-identical before and
after every run.** `run-xwayland.sh` checks it for itself on each individual
run and exits `126` if it changed; `e2e-x11shim.sh` checks it once around the
whole battery as well. It is the X11 analogue of `assert-baseline.sh` still
passing afterwards, and it exists because the failure it guards against is
silent on both sides: Xtrans unlinks an existing pathname socket before
binding its own, so a server that takes a display number in use does not
error — it orphans the previous server on a socket no client can reach by name
(`docs/traps.md` #18). Every run this project has made recorded X0 at
`inode=79 mtime=1786516057`, unchanged.

The same law is why the *shipped launcher* never lets `-displayfd` choose a
display number: it scans `/proc/net/unix` for abstract sockets instead of
trusting lock files, passes `:<N>` explicitly, and keeps `-displayfd` as the
readiness barrier alone.

The rig deliberately keeps the other shape, and it is worth naming rather than
leaving as an inconsistency. `run-xwayland.sh` and the two control servers
`e2e-x11shim.sh` starts itself pass `-displayfd` with **no** explicit number,
because taking a display by bind attempt is the mechanism this family had to
reproduce in order to document it — trap #18 came out of a run where the
runner's own server held `:1` beside the host compositor's rootless one. What
bounds that here is not the number but the `X0` law above (a changed `X0`
exits `126` and overrides the run's outcome), plus a post-start ownership
assertion on the suite side: each control server checks that the socket it
landed on is held by the pid it forked and by nobody else.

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

**The fourth family made that deviation matter, and the fix was a rung rather
than a change to this rig.** `kwin_wayland` treats a missing `wl_seat` as a
connect-time fatal, so bare headless is a guaranteed failure for it. Nesting a
seat-bearing compositor inside the rig supplies the global without giving up
the property the rig exists for: wlroots creates a seat unconditionally, and
its pixman renderer has no dmabuf to advertise. Measured on the rung KWin
actually runs on: 86 globals, `wl_seat=1`, `zwp_linux_dmabuf_v1=0`, `wl_drm=0`.
Note what a seat here still is not — the x11shim family measured a nested
Hyprland host announcing `wl_seat` with `capabilities(0)`, and the sway host is
the same: the global exists, no keyboard or pointer does. That is why every
keystroke in this project is unverified by construction rather than by
omission.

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
