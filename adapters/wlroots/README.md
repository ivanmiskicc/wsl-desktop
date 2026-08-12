# wlroots adapter (Sway, river, Wayfire, labwc)

The second compositor family in `docs/roadmap.md`, after aquamarine/Hyprland
(v0.1, sealed). Where the Hyprland adapter had to teach a real Wayland
backend to present via `wl_shm` because aquamarine hard-requires dmabuf,
wlroots' own nested Wayland backend (`backend/wayland/`) already has a
complete, generic `wl_shm` presentation path — confirmed by reading the
source, not by assumption; see `docs/research/research-wlroots-adapter.md`
for the file:line citations behind every claim in this README. That
difference sets the shape of the whole adapter: v1 ships as pure
integration against unpatched upstream, and only the GPU-accelerated
follow-on (v2) needs any compositor patches at all.

Sway is the only family member built and shipped by this adapter. river,
Wayfire, and labwc are also wlroots-based and would, in principle, benefit
from the same `wl_shm` groundwork, but none of them has any public WSL/WSLg
attempt to build on or differentiate against (see the prior-art survey
below), and none is in scope here — Sway is the reference the plan's tasks
build and verify against.

## v1 — CPU-rendered, zero patches

- **Unpatched** wlroots `0.20.2` + sway `1.12` (the upstream stable pair;
  sway's own `meson.build` pins `wlroots_version = ['>=0.20.0', '<0.21.0']`,
  so the two are upgraded together, same discipline as this project's
  Hyprland/aquamarine tag pinning). Built from source into `build/prefix`
  on this machine (no root for `dnf`); Fedora's own stock `sway`/`wlroots`
  packages are a valid install path for end users per the research, one
  wlroots minor behind upstream at the time it was checked.
- `WLR_BACKENDS=wayland` selects wlroots' nested Wayland backend.
  `WLR_RENDERER=pixman` selects the pure-CPU renderer — `wlr_pixman_renderer_create()`
  takes no DRM fd, no device, nothing; the paired allocator
  (`wlr_shm_allocator_create()`) is a plain `memfd`/`mmap` allocator. Neither
  needs a DRM node, vgem, or `card0` at all for this path.
- Backend selection itself needs no override: `wlr_backend_autocreate()`
  picks the Wayland backend automatically whenever `WAYLAND_DISPLAY` is set,
  before it ever tries DRM — which the launcher already guarantees. No
  `AQ_*`-style env var family exists for the sway path; do not leak
  `AQ_*`/`HYPRLAND_*` vars into it.
- `xwayland disable` ships in the generated/base sway config for v1
  (pinned decision — see v2 below for why, and for the Xwayland-needing
  user's escape hatch).
- Damage tracking is native and rectangle-granular
  (`wlr_output_state.damage`, sourced from wlroots' own scene-graph damage)
  — strictly finer-grained than anything this project had to hand-build for
  aquamarine's shm path, and needs no porting.
- Net result: the CPU/pixman path needs **zero patches to wlroots or
  sway** — confirmed by reading `backend/wayland/backend.c` and
  `render/pixman/renderer.c` directly. The adapter's own work is entirely
  the integration layer: launcher env vars, sway config generation
  (`output * mode <W>x<H>` — the wildcard, and **no refresh rate**: a rate
  here makes wlroots reject the custom mode and sway disable its only
  output while still reporting success, `docs/traps.md` #15 — plus
  `input * xkb_file <path>`), and a
  parity-rig runner — no compositor source changes, no COPR build required
  to ship v1.

## v2 — GPU acceleration + Xwayland `-shm` (scoped, not yet built)

Two independent, narrowly-scoped patch series, both against **wlroots**,
neither against Sway itself (same division of labor as this project
patching aquamarine and leaving Hyprland's own source alone):

- **GPU-rendered, shm-presented** — the differentiator no other
  nested-Wayland compositor in the prior-art survey below has: a real
  d3d12-backed renderer presenting through `wl_shm` on a host with no
  `zwp_linux_dmabuf_v1`. `wlr_allocator_autocreate()` has no branch today
  that pairs a DMABUF-only renderer with an SHM-only backend, so GLES2 and
  the GBM allocator both cleanly decline on a WSLg-like host and
  `wlr_allocator_autocreate()` returns `NULL`. The fix is two small,
  self-contained pieces: (1) `begin_data_ptr_access`/`end_data_ptr_access`
  added to the GBM buffer (`render/allocator/gbm.c`), a near-direct port of
  aquamarine's own `CGBMBuffer::beginDataPtr()`; (2) a shm staging-pool
  presentation path in `create_wl_buffer()`/`test_buffer()`
  (`backend/wayland/output.c`) that copies the damaged region of a
  GPU-only buffer into a triple-buffered `wl_shm_pool` when the host has no
  dmabuf — the same shape as aquamarine's A5 patch, but narrower, because
  the surrounding plumbing (configure-ack ordering, damage regions, frame
  callbacks, buffer lifetime) is already correct and shared with the v1
  pixman path, and needs no patch of its own. Cursor presentation reuses
  the same `get_or_create_wl_buffer()` path as the main surface, so it is
  expected to need no separate patch — a verification task, not a code
  task.
- **Xwayland `-shm`** — wlroots' `exec_xwayland()` builds a fixed argv with
  no `-shm` flag and no options-struct field to request one; without it,
  Xwayland's GLAMOR-accelerated path assumes a working DRI3/dmabuf import
  and risks the same failure class H3 exists to close for Hyprland. One
  line added to the fixed argv, one commit — directly modeled on H3.

Estimated at roughly 3-5 commits total, well under aquamarine's 21 —
protocol strictness (attach-before-configure, `ack_configure` ordering, 0x0
configures, resize tracking) and seat/input tolerance are already solved
generically upstream and need no equivalent patches here. Landing v2 is
what turns this from a zero-patch adapter into a COPR-buildable, patched
one, same as aquamarine; v1 stays shippable against stock packages in the
meantime, and an X11-needing user on sway v1 is pointed at the Hyprland
adapter or told to wait for v2.

## Credit and differentiation: jordankoehn/sway-wsl2

[jordankoehn/sway-wsl2](https://github.com/jordankoehn/sway-wsl2) is the one
real, still-touched prior-art effort for this entire family — across all
four wlroots compositors, it is the only one with a public WSL/WSLg attempt
at all (river, Wayfire, and labwc have none). It gets Sway running nested
inside WSLg's own Weston with **zero compositor patches**, the same
zero-patch foundation this adapter's v1 also relies on, and it ships a real,
if incomplete, Windows-clipboard sync improvement (a mid-2025 changelog
entry adding bidirectional text sync). Credit where it's due: this is
legitimate, working prior art, not a broken tech-demo, and it's the closest
thing to an existing baseline this adapter has anywhere in the survey.

Concretely, what this adapter does differently:

- **Fullscreen-over-taskbar, not nested-in-a-window.** jordankoehn's Sway
  runs as a window inside WSLg's Weston — the same "inferior workarounds"
  limitation this project's Hyprland adapter was built to avoid. This
  adapter reuses the existing `winmode`/window-restore machinery
  (`integration/windows/winmode`) to drive the WSLg host window itself into
  borderless fullscreen, so Sway occupies the whole screen rather than
  living inside one.
- **Full Super-key capture, not a manual remap.** jordankoehn's workaround
  is a manual PowerToys remap (Win → Num Lock, Num Lock as Sway's mod key),
  documented as incomplete — some Windows hotkeys (e.g. Win+D) still don't
  remap. This adapter reuses `super-router` (a resident `WH_KEYBOARD_LL`
  hook, `integration/windows/`), which intercepts Super/Alt+Tab/Alt+F4/
  Ctrl+Esc at the Windows message-loop level only while the WSLg session has
  focus, and the shared `wsl-keymap.xkb` FK13/FK14 contract, rather than
  relying on a global OS-level key remap.
- **Host-mode tracking, not "crashes on sleep/network changes."**
  jordankoehn's own troubleshooting notes list crashes on sleep, network
  changes, and taskbar autohide toggles — symptoms consistent with an
  unaccelerated path with no deliberate handling for host-side state
  changes, not a documented design decision. This adapter's launcher
  inherits the Hyprland adapter's approach of treating host state
  (`/tmp/.X11-unix`, display-mode queries, GPU auto-detect) as something to
  probe and react to on every start, not something assumed static.
  `docs/traps.md` #2 (host sleep killing the WSL VM) is a documented,
  already-fixed trap this project's install docs cover; nothing in
  jordankoehn's README suggests the same root cause was identified there.
- **Verified against a rig, not anecdotal.** This adapter's zero-patch
  claim for v1 is backed by source citations
  (`docs/research/research-wlroots-adapter.md`) and is meant to be
  exercised against `tools/parity-rig/` the same way the Hyprland adapter's
  unpatched-vs-patched baselines are — a scripted SURVIVED-plus-
  presentation-liveness check, not a "seems to work" report.
- **A real, scoped GPU roadmap.** jordankoehn's README addresses no
  GPU-acceleration story at all — Sway there runs unaccelerated with no
  documented path forward. This adapter has a concrete, source-verified v2
  patch series (above) sized and scoped before a line of it is written,
  the same discipline this project applied to aquamarine's A-series.

None of this is a knock on jordankoehn's project for not doing more with
five commits of hobby maintenance — it's real, working, zero-patch prior
art, and it deserves to be named as such rather than folded silently into
"we did it better."
