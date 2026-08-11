# Research: the wlroots adapter (Sway, river, Wayfire, labwc)

Groundwork for the second adapter in `docs/roadmap.md`. Read-only research —
no repo files touched. Source read from clean clones:

- **wlroots** `0.20.2` (`git clone --depth 1 --branch 0.20.2
  https://gitlab.freedesktop.org/wlroots/wlroots.git`) — current stable as of
  this session (tags checked: `0.18.3` … `0.20.2`).
- **sway** `1.12` (`git clone --depth 1 --branch 1.12
  https://github.com/swaywm/sway.git`) — current stable; its
  `meson.build:42` pins `wlroots_version = ['>=0.20.0', '<0.21.0']`, matching
  the wlroots tag above exactly.
- Clones live at `/tmp/claude-1000/.../scratchpad/wlroots-research/{wlroots,sway}`
  (scratch, not part of this repo).

All file:line references below are against these two trees.

---

## 0. Headline answer: is GPU acceleration possible without dmabuf?

**No, not out of the box, and the reason is architectural, not a missing
flag.** wlroots cleanly separates **renderer** (GLES2/Vulkan/pixman),
**allocator** (gbm/shm/drm-dumb/udmabuf), and **backend** (the Wayland nested
backend). The backend's presentation code already has a complete,
already-correct wl_shm path (shared with the CPU/pixman case) — but the
GLES2 and Vulkan renderers declare `render_buffer_caps = WLR_BUFFER_CAP_DMABUF`
only (`render/gles2/renderer.c:528`), and the GBM allocator's buffer only
implements `get_dmabuf` (`render/allocator/gbm.c:150-152`) — no
`begin_data_ptr_access`, no `get_shm`. `wlr_allocator_autocreate()`
(`render/allocator/allocator.c:104-166`) has **no branch** that pairs a
DMABUF-only renderer with an SHM-only backend: gbm needs `backend_caps &
WLR_BUFFER_CAP_DMABUF` (absent on a WSLg-like host), the shm branch needs
`renderer_caps & shm_caps` (GLES2 never sets that bit), and drm-dumb needs
`drmIsMaster()` (never true for a nested Wayland client). **Forcing
`WLR_RENDERER=gles2` plus `WLR_RENDER_DRM_DEVICE=/dev/dri/card0` against a
no-dmabuf host produces exactly the same class of failure as unpatched
aquamarine**: `renderer_autocreate()` would successfully build a GLES2
context on vgem+d3d12, but `wlr_allocator_autocreate()` returns `NULL` —
"Failed to create allocator" (`allocator.c:165`) — a clean equivalent of
`CBackend::create() failed!`.

The good news for patch scope: **the backend-side presentation loop (attach
/ damage / commit / frame-callback, xdg-shell configure handling, buffer
lifetime) needs zero changes** — it is generic over any `wlr_buffer` that
answers `get_shm`, already exercised today by the pixman+shm combination.
The entire gap is two layers up, at the allocator/buffer level, and is
narrower than aquamarine's A5: aquamarine had to invent shm presentation
*and* damage tracking *and* protocol-ack sequencing from nothing inside a
single monolithic backend; wlroots already has all three generically, gated
by a renderer/allocator capability negotiation that simply has no rule for
"GPU-rendered, shm-presented." See §2 for the concrete patch shape.

---

## 1. Nested Wayland backend + shm — confirmed, and it needs zero patches for the CPU path

`wlr_wl_backend_create()` (`backend/wayland/backend.c:589-739`) never
requires `zwp_linux_dmabuf_v1`. The only two hard-fail checks after the
registry roundtrip are `wl->compositor` and `wl->xdg_wm_base`
(`backend.c:633-642`); dmabuf absence only skips the feedback branch
(`backend.c:648-677`) and leaves `wl->drm_render_name == NULL`, so
`wl->drm_fd = -1` (`backend.c:695-705`) — no error, no fallback logic
needed, no equivalent of aquamarine's A1 (`AQ_DRM_DEVICES` fallback) exists
because nothing here *requires* a DRM fd to start.

`wl->backend.buffer_caps` is built purely from what the host actually
offers: `WLR_BUFFER_CAP_DMABUF` if `zwp_linux_dmabuf_v1` bound,
`WLR_BUFFER_CAP_SHM` if `wl_shm` bound (`backend.c:679-684`) — on a WSLg-like
host only the SHM bit is set.

**Renderer selection:** `renderer_autocreate()` (`render/wlr_renderer.c:219-288`)
tries GLES2/Vulkan only `if (is_auto && WLR_HAS_..._RENDERER)`, and each
attempt calls `open_preferred_drm_fd()` (`backend.c:142-196` in
`render/`... actually `render/wlr_renderer.c:142`) which returns false when
there's no `WLR_RENDER_DRM_DEVICE` override and `backend->buffer_caps` lacks
`WLR_BUFFER_CAP_DMABUF` — so both GPU renderers cleanly decline
(`log_creation_failure`, debug-level, "Skipping!"). The pixman branch then
fires: `if ((is_auto && !has_render_node(backend)) || ...)`
(`render/wlr_renderer.c:268`), and `has_render_node()` returns false because
`wlr_backend_get_drm_fd()` is -1. `wlr_pixman_renderer_create(void)`
(`render/pixman/renderer.c:322`) takes **zero arguments** — no DRM fd, no
device of any kind.

**Env vars, confirmed by grep, not guessed:**
- `WLR_BACKENDS` (`backend/backend.c:340`) — comma list, e.g.
  `WLR_BACKENDS=wayland`. Not even required: `wlr_backend_autocreate()`
  auto-picks the Wayland backend whenever `WAYLAND_DISPLAY` or
  `WAYLAND_SOCKET` is set (`backend.c:367-376`), *before* it ever tries DRM —
  which the launcher already guarantees (`architecture.md`'s launcher step 1,
  "Refuses to start without `WAYLAND_DISPLAY` set"). So the wlroots adapter's
  launcher needs **no equivalent of `AQ_FORCE_SHM`/backend-selection env var
  at all** for backend choice.
- `WLR_RENDERER` (`render/wlr_renderer.c:228`) — `auto|gles2|vulkan|pixman`.
- `WLR_RENDER_DRM_DEVICE` (`render/wlr_renderer.c:155`) — explicit render
  node override, directly analogous to `AQ_DRM_DEVICES`.
- `WLR_RENDERER_FORCE_SOFTWARE` (`render/wlr_renderer.c:148`) — forces no DRM
  fd lookup at all, functionally close to a hypothetical `AQ_FORCE_SHM` but
  for the renderer layer, not presentation.

**Damage tracking — better than our A5, not worse.** `damage_surface()`
(`backend/wayland/output.c:613-628`) iterates every rect in the compositor's
own `pixman_region32_t` damage and calls `wl_surface_damage_buffer()` once
per rect. This is **native rectangle-granular damage**, sourced from
wlroots' own scene-graph damage tracking (arbitrary axis-aligned rects, not
rows) — strictly finer than our A5's row-granular copy-and-report scheme,
which was hand-built inside aquamarine because aquamarine has no generic
output-damage abstraction to draw from. wlroots' compositors (Sway
included) get this for free from `wlr_output_state.damage`; nothing here is
WSLg-specific or needs porting.

---

## 2. GPU path — the actual patch shape (this is the differentiator question)

Confirmed unreachable today (§0). To ship "d3d12-rendered, shm-presented"
wlroots — our differentiator versus every other nested-Wayland compositor,
none of which do this — the patch needs to touch exactly two places, not
rewrite the backend:

**2a. A hybrid GBM buffer that also exposes CPU access.**
`render/allocator/gbm.c`'s `buffer_impl` (line 150) needs
`begin_data_ptr_access`/`end_data_ptr_access` added, implemented via
`gbm_bo_map()`/`gbm_bo_unmap()` — this is a near-direct port of what
aquamarine's `CGBMBuffer::beginDataPtr()` already does (Task 8 report, `A5`).
Small, self-contained, one commit.

**2b. A shm-presentation path in the Wayland backend for buffers that are
GPU-only.** This is the real work, and it's the direct architectural analog
of A5, but *narrower* because the surrounding plumbing (configure-ack
ordering, damage regions, frame callbacks, buffer lifetime/release tracking)
is already correct and shared with the pixman path — see §1 and §3. The
patch is confined to `create_wl_buffer()` (`backend/wayland/output.c:280-315`)
and `test_buffer()` (`output.c:192-206`):

```c
static bool test_buffer(struct wlr_wl_backend *wl,
        struct wlr_buffer *wlr_buffer) {
    struct wlr_dmabuf_attributes dmabuf;
    struct wlr_shm_attributes shm;
    if (wlr_buffer_get_dmabuf(wlr_buffer, &dmabuf)) {
        return wlr_drm_format_set_has(&wl->linux_dmabuf_v1_formats,
            dmabuf.format, dmabuf.modifier);
    } else if (wlr_buffer_get_shm(wlr_buffer, &shm)) {
        ...
```

Note the `if`/`else if`: a buffer that answers `get_dmabuf` is tested
*only* against `wl->linux_dmabuf_v1_formats` (empty on a no-dmabuf host,
so it fails outright) — it never falls through to try shm even if the same
buffer also happens to answer `get_shm`. Two viable patch shapes, in order
of how closely they mirror A5:

1. **Own staging pool, mirroring aquamarine exactly.** When
   `wl->zwp_linux_dmabuf_v1 == NULL` (host has no dmabuf) and the outgoing
   `wlr_buffer` only exposes `get_dmabuf` (i.e. it's a GBM buffer from a
   GLES2/Vulkan render), map it via the new `begin_data_ptr_access` (2a),
   memcpy the *damaged region only* (the state's own `pixman_region32_t`,
   already available at `output_commit()`, `output.c:781-795`) into a
   triple-buffered `wl_shm_pool` this patch owns, and attach that shm
   `wl_buffer` instead of trying `import_dmabuf()`. This is the same shape
   as aquamarine's `presentSHM`, but it inherits wlroots' already-correct
   damage region for free instead of hand-rolling `missedDamage`/slot
   bookkeeping from scratch — A5's hardest-won property (round 2's
   skip-path damage bug, Task 8 report §F.7) is structurally harder to
   reintroduce here because the damage region is computed once, generically,
   before this code runs.
2. **Fix `test_buffer`'s fall-through** so a buffer offering both
   capabilities tries shm when dmabuf isn't usable, *if* a future allocator
   ever produces a buffer with both `get_dmabuf` and `get_shm` backed by the
   same memory. Not recommended as the primary route: nothing in wlroots'
   buffer model keeps a GBM mapping and an independent shm memfd
   automatically coherent without an explicit copy step, so this alone
   doesn't remove the need for (1)'s copy; it would just be a smaller,
   optional cleanup on top.

**Patch-scope estimate:** roughly 3-5 commits (CPU-map on the GBM buffer;
the shm staging pool + copy-on-commit; pool resize/format-mismatch handling
mirroring A5 fix rounds 1-2's SKIP/FATAL split; a cursor-buffer variant of
the same fallback, since `output_set_cursor()` reuses `get_or_create_wl_buffer()`
— see §4). That is smaller than aquamarine's total A1-A8 (21 patches) because:
protocol-ack sequencing (§3), damage regions (§1), and no-seat tolerance (§5)
are already solved generically and need **no equivalent patches at all** —
the wlroots port only has to write the *copy loop*, not rebuild the whole
presentation contract around it. This would live as a wlroots patch, not a
Sway patch (Sway links wlroots, doesn't reimplement backend internals) —
same shape as us patching aquamarine, not Hyprland, for the shm path.

---

## 3. Protocol strictness — largely already correct, no A6-shaped patch needed

Checked each item from the brief against `backend/wayland/output.c`:

- **Attach before first configure:** structurally impossible.
  `output_commit()`'s enable path *blocks* on the event loop until the first
  `xdg_surface.configure` arrives, before any attach is possible:
  ```c
  wl_display_flush(wl->remote_display);
  while (!output->configured) {
      if (wl_display_dispatch_queue(...) == -1) { ... break; }
  }
  ...
  if (!output->configured) {
      return false;
  }
  ```
  (`output.c:764-777`). No code path can reach the `WLR_OUTPUT_STATE_BUFFER`
  attach block (`output.c:781-795`) before this returns.
- **ack_configure ordering:** `xdg_surface_ack_configure()` is called from
  inside `output_commit()` (`output.c:871-874`, immediately before
  `wl_surface_commit()`), correctly late — not from the async
  `xdg_surface_handle_configure` listener, so it can't race a resize.
- **0x0 configures:** `xdg_surface_handle_configure()`
  (`output.c:1034-1069`) falls back to the *previous* `output->wlr_output.width/height`
  if `requested_width`/`requested_height` weren't set by a role configure
  (`output.c:1039-1048`) — i.e., it never propagates a literal 0x0 the way
  aquamarine had to be taught to substitute a hardcoded 1280x720 for. If no
  role configure has ever landed, `wlr_output`'s own construction default
  (`output.c:1113`: `wlr_output_state_set_custom_mode(&state, 1280, 720, 0)`)
  is the fallback — same 1280x720 default aquamarine converged on
  independently, for the same reason (a sane nonzero starting size).
- **Maximized/fullscreen mandatory sizes:** `xdg_toplevel_handle_configure()`
  (`output.c:1075-1087`) only *records* `requested_width`/`requested_height`
  from whatever the host sends — it does not special-case the `states`
  array at all (mandatory-size withholding is a host-side xdg-shell
  behavior, and wlroots just takes whatever width/height the host supplies,
  0 meaning "no opinion", handled by the same fallback as the 0x0 case
  above). This is untested against a real WSLg host here for the identical
  reason `docs/verification.md` §6 lists it as golden-device-only for
  aquamarine — weston headless never sends non-zero mandatory sizes either.
- **Preferred-mode tracking of host resizes:** `xdg_toplevel_handle_configure`
  updates `requested_width`/`requested_height` on every configure
  (`output.c:1081-1086`), and the surface configure handler turns that into
  a `wlr_output_send_request_state()` call with `WLR_OUTPUT_STATE_MODE_CUSTOM`
  (`output.c:1064-1068`) — a first-class "the host asked for a resize"
  signal Sway's own output-management code consumes generically, structurally
  the mature version of the `modes[0]` weak-pointer problem
  `docs/verification.md` §6 flags as an aquamarine-side gap for Task 16 to
  route onward. **No patch needed here** — this is the thing our own
  carry-forward list says we don't have a cheap Hyprland-side fix for; wlroots
  already has the generic mechanism.

**Net: A6 (aquamarine's protocol-strictness patch) has essentially no
wlroots equivalent to write.** This was upstream's own hardening, already
built to nested-backend-under-any-host generality (wlroots itself uses this
backend for its own X11/headless-under-Wayland dev workflows, so the edge
cases were already exercised before WSLg was ever a consideration).

---

## 4. Cursor — same buffer path as the main surface, no separate landmine

`output_set_cursor()` (`output.c:906-938`) does not implement a distinct
cursor pipeline: it creates a plain `wl_surface`
(`wl_compositor_create_surface`, `output.c:915-916`) and calls the **same**
`get_or_create_wl_buffer()` used for the primary output surface
(`output.c:921`, vs. `output.c:788` for the main frame) — so whatever
buffer-import logic exists for the frame (shm today, the §2 hybrid path
once patched) is exactly what serves the cursor too. It always does a full
`wl_surface_damage_buffer(surface, 0, 0, INT32_MAX, INT32_MAX)`
(`output.c:928`) rather than incremental damage — correct and sufficient,
since cursor surfaces are tiny (no equivalent of our A7's ARGB/stride
concern is introduced by this code, because it never touches pixel format
conversion itself — that's `convert_drm_format_to_wl_shm()`/
`convert_wl_shm_format_to_drm()`, `render/pixel_format.c:236,247`, the same
conversion table used for the main surface, not a cursor-specific one).
Format negotiation for the cursor buffer is driven by `output_get_formats()`
(`output.c:940-949`), which returns `linux_dmabuf_v1_formats` or
`shm_formats` depending on `buffer_caps` — same source as the primary
surface's format set. **No A7-shaped patch is needed at the backend layer**;
if a cursor rendering issue exists, it would be Sway's own cursor-manager
logic (software cursor rendering into a buffer, unrelated to this backend),
out of scope for a wlroots-adapter port and not something this backend
introduces.

---

## 5. Seat/input — no host wl_seat tolerated by construction, unlike aquamarine pre-A5

`create_wl_seat()` is only ever called from `registry_global()`'s
`wl_seat_interface` branch (`backend.c:360-372`) — if the host never
advertises `wl_seat`, `wl->seats` simply stays an empty list
(`wl_list_init(&wl->seats)`, `backend.c:603`). `backend_start()`
(`backend.c:448-474`) iterates that list to initialize keyboard/touch/tablet
per seat (`backend.c:454-467`) — an empty list means the loop body never
runs, no error, no assertion, no special-cased guard anywhere.
`registry_global_remove()` (`backend.c:425-436`) handles a seat disappearing
mid-session the same way, generically. **This backend never hard-required a
seat to begin with** — unlike upstream aquamarine, which needed an explicit
new patch (Task 8's A5 commit `aedb3fa`, "allow starting without a host
wl_seat") to tolerate exactly this case. wlroots' Wayland backend was
already written assuming a seat is optional.

With a real seat (the rig's `--rdp` mode once a peer connects), input flows
through the standard `wl_pointer`/`wl_keyboard`/`wl_touch` listeners in
`backend/wayland/pointer.c` and `seat.c` (`seat_handle_capabilities`,
`seat.c:320-370`) into `wlr_keyboard_notify_key`/`wlr_touch_*` events —
ordinary wlroots input events Sway's own input pipeline already consumes;
nothing WSLg-specific here.

---

## 6. vgem/DRM node needs — pixman: none at all; GLES2: only via an explicit override

Directly answered by §1 and §2: `wlr_pixman_renderer_create(void)`
(`render/pixman/renderer.c:322`) takes no device argument whatsoever — the
CPU path needs **zero** DRM nodes, zero vgem, nothing. This mirrors
aquamarine's *allocator* need (Task 6/8: aquamarine still needs a DRM fd for
its GBM allocator even in shm-presentation mode, hence `AQ_DRM_DEVICES` /
vgem) but is actually **simpler** on the wlroots side for the CPU-only
case — pixman doesn't allocate through GBM at all; the paired allocator is
`wlr_shm_allocator_create()` (`render/allocator/shm.c:117`,
`WLR_BUFFER_CAP_DATA_PTR | WLR_BUFFER_CAP_SHM`), which is a pure
`memfd`/`mmap` allocator (`shm.c:90-96`) — no DRM device, no vgem, no `card0`
needed for the CPU path at all.

The GLES2/vgem story only exists for the §2 GPU-accelerated patch: exactly
like aquamarine, `open_preferred_drm_fd()` needs an explicit
`WLR_RENDER_DRM_DEVICE=/dev/dri/card0` (the vgem node) to hand the GLES2
renderer a DRM fd at all (`render/wlr_renderer.c:155-173`), since the
backend itself supplies none (`wl->drm_fd == -1`, §1) and
`backend->buffer_caps` never includes `WLR_BUFFER_CAP_DMABUF` on this host
(so the "arbitrary render node" fallback at `render/wlr_renderer.c:183-193`
also never fires). Once that fd is supplied, Mesa's d3d12 gallium driver
binds to it exactly as it does for aquamarine today — this part of the
vgem/d3d12 story (architecture.md's "vgem allocator + d3d12 renderer split")
carries over unchanged; it's a launcher-level env var, not new wlroots code.

---

## 7. Integration deltas — launcher, keymap, router, monitor sizing

`docs/roadmap.md` already asserts the integration layer (launcher, keymap,
Super-key router, winmode) is compositor-agnostic; this research narrows
what actually differs:

- **Launcher env vars:** drop the `AQ_*` family, export `WLR_BACKENDS=wayland`
  (optional — §1 shows it's auto-selected, but explicit is safer/clearer),
  `WLR_RENDERER=pixman` for v1 (mirrors `AQ_FORCE_SHM=1`'s role: an explicit,
  documented choice rather than relying on auto-detection during bring-up),
  and eventually `WLR_RENDERER=gles2` + `WLR_RENDER_DRM_DEVICE=/dev/dri/card0`
  once §2's patch exists — directly analogous to today's `AQ_DRM_DEVICES`.
  No `AQ_TRACE`-equivalent is strictly needed; wlroots' own `WLR_LOG_LEVEL=debug`
  (probed via `wlr_log_init` at startup) already carries the same class of
  detail we relied on `AQ_TRACE=1` for.
- **Config generation:** Sway's config format is line-oriented, not
  hyprlang. The monitor-sizing equivalent of a generated `monitor=` line is
  `output <name> mode <W>x<H>[@<Hz>]` (or `mode --custom` for a size the host
  didn't report as a standard mode, `sway/commands/output/mode.c:14-19`,
  `:5-40`) — the launcher's `EnumDisplaySettings` probe (architecture.md
  step 5) feeds this the same numbers, just formatted differently.
- **Keymap:** the direct analog of Hyprland's `kb_file` is `input * xkb_file
  <path>` (`sway/commands/input/xkb_file.c:8-43`, config storage in
  `sway/config/input.c:46,116-119,360`) — same "point at a compiled keymap
  file" shape, different command name and a `input <identifier>` scoping
  prefix Hyprland doesn't have (Sway's input config is per-device-or-`*`,
  not global).
- **Super-key router / winmode:** per roadmap's own framing, these operate
  below the compositor (Windows-side process routing, display-mode query) —
  nothing here is Hyprland-specific in the first place, so no delta is
  expected; worth a one-line confirmation pass when the adapter task
  actually runs rather than a structural change.
- **hyprctl-equivalent for scripted checks:** `swaymsg` (Sway's IPC client)
  is the direct analog used throughout Task 12-style rig checks
  (`swaymsg -s <socket> ...` vs. `hyprctl -i <sig> ...`); the socket
  discovery shape (`SWAYSOCK` env var vs. `hypr/<sig>/.socket.sock`) is
  simpler — one well-known env var, not a runtime-dir scan.

---

## 8. Xwayland — a real gap, sized like H3

wlroots' `xwayland/server.c` builds a fixed argv for the Xwayland child
process (`exec_xwayland()`, `server.c:27-135`): `-rootless -core -terminate
[delay] -listenfd/-listen ... -displayfd ... [-wm ...] [-noTouchPointerEmulation]
[-force-xrandr-emulation]` (`server.c:48-100`). **There is no `-shm` flag, and
no field in `struct wlr_xwayland_server_options`**
(`include/wlr/xwayland/server.h:17-23`: `lazy`, `enable_wm`,
`no_touch_pointer_emulation`, `force_xrandr_emulation`, `terminate_delay` —
nothing else) to request one through the public API sway links against.
This is the same class of gap H3 exists to close for Hyprland: Xwayland's
GLAMOR-accelerated rendering path assumes a working DRI3/dmabuf import, and
without an explicit `-shm`, its runtime fallback behavior on a genuinely
dmabuf-less host is exactly the kind of thing our own H3 report found worth
not trusting. Sway itself (`sway/server.c:760-766`,
`wlr_xwayland_create(server->wl_display, server->compositor, ...)`) passes
no options that would add it either — this has to be a wlroots patch (like
aquamarine A-series, not a Hyprland/Sway-level one), narrowly scoped:
add `-shm` unconditionally to `exec_xwayland()`'s argv (H3's own approach —
"unconditional `-shm`", `architecture.md`... actually `docs/architecture.md`
doesn't spell out H3's rationale, but Task 11's H3 brief did — same shape:
one line added to a fixed argv array, one commit). **Estimated: 1 commit,
directly analogous to H3.**

---

## 9. Rig compatibility — works as-is; a `run-sway.sh` needs less than `run-hyprland.sh`

The parity rig's contract is purely: bind a Wayland socket at a name the
client honors via `WAYLAND_DISPLAY`, offering `wl_compositor`/`wl_shm`/
`xdg_wm_base` and never `zwp_linux_dmabuf_v1`. `wlr_wl_backend_create()`
calls `wl_display_connect(NULL)` when not handed an existing display
(`backend.c:610`), which honors `WAYLAND_DISPLAY` identically to
aquamarine's own connection path — `tools/parity-rig/rig.sh` needs **zero
changes** to serve a sway/wlroots client; only a new `run-sway.sh` wrapper
is needed, and it's simpler than `run-hyprland.sh`:

- No `AQ_DRM_DEVICES`/`AQ_FORCE_SHM` unset/export dance (§1: backend
  selection is automatic from `WAYLAND_DISPLAY`, renderer selection is
  automatic from absent dmabuf → pixman, no env var required for the v1
  CPU-only path at all).
- No custom `hyprctl -i <sig>` runtime-dir-diff dance for liveness/IPC
  checks — `SWAYSOCK` is set by sway itself in its own environment and
  discoverable the ordinary way (or via `swaymsg` against the process's own
  env), removing the entire `wait_for_signature`/`is_our_hyprland()`
  identity-check apparatus `docs/verification.md` §4/§8.2 had to build
  precisely because `hyprctl` silently falls back to an ambient signature —
  worth checking whether `swaymsg` has the same ambient-fallback trap before
  assuming it's simpler in practice, but structurally there's less surface
  for it.
- The `xwayland-argv-shm` check (`docs/verification.md` §2, check 5) has a
  direct analog once §8's patch lands: same `pgrep`-diff technique, looking
  for `-shm` in the spawned Xwayland's argv.
- `assert-baseline.sh` and the dmabuf-probe technique
  (`docs/parity-rig.md`'s `wl-paste -l`/`WAYLAND_DEBUG=1` trick) are
  compositor-agnostic already — no changes needed there at all.

## 10. Version/packaging

- **Upstream stable:** wlroots `0.20.2`, sway `1.12` (sway's own
  `meson.build` pins the exact wlroots minor it needs — `>=0.20.0,<0.21.0`,
  so the pair must be upgraded together, same discipline as this project's
  Hyprland/aquamarine tag pinning).
- **Fedora packaging (this machine, `dnf repoquery`):** `sway-1.10.1-1.fc42`
  depends on `wlroots-0.19.2-1.fc42` — **one wlroots minor behind** upstream
  stable, and wlroots itself is not currently installed on this machine
  (`rpm -q wlroots` → not installed; only the `.i686`/`.x86_64` repo entries
  exist). This is the same "Fedora trails upstream by one tag" situation
  this project already navigates for Hyprland.
- **Packaging strategy implication:** because §1's CPU/pixman path needs
  *zero* patches to either wlroots or sway — confirmed by the roadmap's own
  claim and now backed by source reading — the **v1 (CPU-rendered) wlroots
  adapter could plausibly ship as pure integration** (launcher + config
  generation + docs) **against Fedora's stock `sway`/`wlroots` packages,
  with no COPR compositor build at all**, unlike the Hyprland adapter which
  had to patch and rebuild aquamarine. The GPU-accelerated variant (§2) is
  the one that would need a COPR-built, patched `wlroots` (not `sway`
  itself — same division of labor as patching aquamarine, not Hyprland) —
  and at that point, matching this project's own version-pin discipline
  probably means pinning to `0.20.2` specifically rather than tracking
  Fedora's `0.19.2`, to avoid patching a package Fedora will silently
  update out from under a COPR build.

---

## Proposed task breakdown for a wlroots adapter plan

Ordering mirrors what's independent vs. dependent; task numbers are
suggestions for whoever writes the actual plan, not commitments.

1. **Parity-rig sway smoke test.** Add `tools/parity-rig/run-sway.sh`
   (§9) against the *unpatched*, Fedora-packaged `sway`/`wlroots`
   (`WLR_BACKENDS=wayland WLR_RENDERER=pixman`), confirm it survives on the
   rig the way our unpatched-Hyprland baseline documents *failing* — this
   baseline should instead **pass immediately**, which is itself the
   headline finding worth recording formally (roadmap's "no compositor
   patches" claim, empirically confirmed, not just asserted).
2. **v1 integration layer.** Launcher variant (env vars per §7), sway config
   generation (output/mode + xkb_file per §7), `run-sway.sh` hardened to
   `e2e.sh`-equivalent rigor (adapting `docs/verification.md`'s checklist,
   dropping the signature-diff apparatus per §9). No compositor patches in
   this task at all.
3. **Xwayland `-shm` patch (§8).** One wlroots patch, one commit, directly
   modeled on H3; needs its own COPR-buildable patched wlroots the moment
   this lands (breaks the "zero patches" packaging story from §10, scoped
   narrowly).
4. **GPU path — allocator/buffer hybrid (§2a).** `begin_data_ptr_access`/
   `end_data_ptr_access` on the GBM buffer. Buildable and testable in
   isolation (a buffer that can be CPU-mapped, independent of whether
   anything presents it via shm yet).
5. **GPU path — shm staging presentation (§2b).** The `create_wl_buffer()`/
   `test_buffer()` patch that actually routes a GPU-rendered, dmabuf-only
   buffer through a copy-to-shm-pool loop when the host has no dmabuf. This
   is the task that most resembles aquamarine's A5 in spirit and risk
   profile (damage-region correctness, SKIP/FATAL-style partial-failure
   handling per A5's own fix-round lessons) — budget review rounds
   accordingly.
6. **Cursor GPU-path coverage.** Confirm §4's shared-buffer-path claim holds
   once (5) exists — i.e. that the cursor surface's `get_or_create_wl_buffer()`
   call correctly picks up the new shm-staging path with no separate patch.
   Likely a verification-only task, not a code task, unless testing proves
   otherwise.
7. **E2E hardening pass**, sway-flavored analog of Task 12, covering both
   the v1 (pixman) and GPU-accelerated builds on the rig.
8. **Docs + packaging decision.** Record the "stock Fedora packages suffice
   for v1, COPR needed only for GPU accel" finding from §10 as the shipping
   plan, update `docs/roadmap.md`'s adapter entry with the confirmed patch
   count once (3)-(5) land.

Everything above is scoped to **wlroots patches only** — nothing here
requires patching Sway itself, matching the Hyprland-adapter precedent of
patching the backend library (aquamarine) and leaving the compositor
(Hyprland) that links it alone, except where the compositor's own code has
to change (there, Hyprland's H1-H4; here, nothing identified — Sway's
config/IPC layer is orthogonal to all of §1-§6 and §8-§9's findings).
