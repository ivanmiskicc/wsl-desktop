# Research: the KWin/Plasma adapter

Groundwork for adapter #4 in `docs/roadmap.md`. Read-only research — no repo
files touched except this report. Source read from clean clones:

- **KWin** `v6.7.4` (`git clone --depth 1 --branch v6.7.4
  https://invent.kde.org/plasma/kwin.git`) — current upstream stable (tags
  checked: `v6.5.3` … `v6.7.4`; `v6.7.4` itself is an annotated tag with no
  standalone commit object, resolved to `8438567a`).
- **plasma-workspace** (`git clone --depth 1 --filter=blob:none --sparse
  https://invent.kde.org/plasma/plasma-workspace.git`, sparse-checked-out to
  `startkde/`) — for `startplasma-wayland`'s systemd/D-Bus session graph.
- **Weston** `14.0.1` — not cloned; probed empirically via this project's own
  live `tools/parity-rig` instance (already running under another
  concurrent session — never started/stopped here, only read-only-probed)
  and cross-checked against the installed `weston-14.0.1-3.fc42` package,
  the same version `docs/parity-rig.md` documents the rig as using.
- **Plow** (`phil-gg/configure-wsl2`) — graded via a dedicated sub-agent pass
  reading the live GitHub repo (README, `05-configure-plow-WSL-Debian.sh`,
  commit history); findings folded into §9 below.
- Clones live at
  `/tmp/claude-1000/.../scratchpad/kwin-research/{kwin,plasma-workspace}`
  (scratch, not part of this repo).

All file:line references below are against these trees.

---

## 0. Headline answer: GPU acceleration and patch-scope, up front

> **Correction (2026-08-13, kwin v1 Task 1) — every file:line in this
> document is against `v6.7.4`; the version this adapter actually runs is
> `6.6.4`.** Stated once here rather than at each citation, because it
> applies to all of §0, §1, §3 and §6. Fedora 42 ships `kwin-6.6.4-2.fc42`
> (`updates` repo) — one minor behind the upstream stable this research
> cloned, which §8 itself records. v1 reads no source and compiles nothing,
> so nothing in it breaks; but **the deferred v2 patch shape must re-derive
> every file:line against the tag actually pinned** before anyone budgets
> it. A line number from `v6.7.4` is not evidence about the binary a user
> runs. Transcript:
> `.superpowers/sdd/2026-08-13-kwin-adapter-v1/task1-evidence/kwin-package-resolution.txt`
> (that directory is gitignored by design, so the file is local to the
> machine the work was done on rather than part of the commit).

**Same headline conclusion as the wlroots research: no dmabuf, no GPU
acceleration out of the box — but the patch to add it is architecturally
*smaller* for KWin than for wlroots, not larger, because KWin's own buffer
abstraction already contains the one piece wlroots had to invent.**

KWin's nested Wayland backend only ever offers `OpenGLCompositing` when the
host advertises `zwp_linux_dmabuf_v1` (`wayland_backend.cpp:590`,
`supportedCompositors()`) — on a WSLg-like host it falls through to
`QPainterCompositing` only, a genuine, working, unaccelerated software path
(§1). To ship "d3d12-rendered, shm-presented" KWin, the patch has to touch:

1. **Render-device acquisition independent of host dmabuf** —
   `WaylandBackend::initialize()` (`wayland_backend.cpp:441-446`) only opens
   a `DrmDevice`/render device when `m_display->linuxDmabuf()` is non-null.
   Needs an explicit override (a `KWIN_WAYLAND_RENDER_DEVICE=/dev/dri/card0`
   equivalent, directly analogous to aquamarine's `AQ_DRM_DEVICES` and
   wlroots' `WLR_RENDER_DRM_DEVICE`) so the vgem node can be opened even
   though the host offers no dmabuf.
2. **`supportedCompositors()` gating relaxed** to offer `OpenGLCompositing`
   once a render device exists via that override, not only when host-dmabuf
   is present (one-line change at `wayland_backend.cpp:587-595`).
3. **The actual presentation gap** — `WaylandBackend::importBuffer()`
   (`wayland_backend.cpp:644-674`) branches `if (dmabufAttributes()) ... else
   if (shmAttributes())`, exactly wlroots' `test_buffer()` if/else-if shape:
   a GL-rendered buffer answers `dmabufAttributes()` only, so it's routed to
   `m_display->linuxDmabuf()->importBuffer()` — a call through a null
   `unique_ptr` on a no-dmabuf host. **This is the one real patch.** But
   critically: the CPU-mapping capability wlroots' research (§2a of that
   doc) had to propose *adding* from scratch to the GBM buffer already
   **exists, today, unconditionally, in KWin's own core**:
   `GbmGraphicsBuffer::map()` (`core/gbmgraphicsbufferallocator.cpp:245-261`)
   already calls `gbm_bo_map()`/`gbm_bo_unmap()`, is part of the base
   `GraphicsBuffer::map()`/`unmap()` virtual interface every buffer type
   implements (`core/graphicsbuffer.h:86-87`), and `DrmDevice`'s allocator is
   *always* a `GbmGraphicsBufferAllocator`
   (`core/drmdevice.cpp:39,78-80` — no branch, no alternative), so any render
   device KWin opens — including one opened via the vgem override in step 1
   — produces buffers that can already be CPU-mapped with zero new code.
   The patch that remains is narrower than wlroots' §2b: in
   `importBuffer()`, when `linuxDmabuf()` is null and the buffer only
   answers `dmabufAttributes()`, `map()` it (already works), memcpy the
   damaged region (already threaded through as a parameter on
   `doEndFrame()`/`setBuffer()`, e.g. `wayland_egl_backend.cpp:101,109`) into
   an owned `wl_shm_pool`, and attach that instead — reusing the exact
   `importShmBuffer()` code already sitting nine lines above it in the same
   file (`wayland_backend.cpp:617-642`) as the template.
4. **Cursor** needs no separate patch: `WaylandEglCursorLayer::doEndFrame()`
   (`wayland_egl_backend.cpp:193-210`) calls the *same*
   `m_backend->backend()->importBuffer()` function as the primary surface —
   fixing (3) fixes the cursor path automatically, the identical
   "no separate landmine" finding the wlroots doc made at its §4.

**Patch-scope estimate: roughly 3 commits** (render-device override +
compositor-gating relaxation as one commit or two small ones; the
`importBuffer()` shm-staging-pool patch as the real one, budgeted for
fix-round iteration on damage/pool-resize edge cases mirroring aquamarine's
A5 and wlroots' §2b lessons). That is *smaller* than the wlroots estimate
(3-5 commits) for one specific, source-verified reason: KWin's
`GraphicsBuffer` base class already generalizes over dmabuf/shm/single-pixel
buffer *representations* (`shmAttributes()`, `dmabufAttributes()`,
`singlePixelAttributes()`, `core/graphicsbuffer.h:92-95`) and already has a
generic CPU-`map()` primitive on every concrete buffer type — the
GPU-render/shm-present split this project's whole approach depends on isn't
something KWin's architecture has to be taught; it's a dimension the buffer
model already has, just not yet wired through this one backend's import
path. This would be a KWin patch (`src/backends/wayland/` +
`src/core/gbmgraphicsbufferallocator.h` if a convenience helper is added),
not a Plasma/plasmashell patch — same division of labor as this project
patching aquamarine and not Hyprland.

---

## 1. kwin_wayland nested mode today

**Launch flags** — read directly from `main_wayland.cpp`'s
`QCommandLineOption` block (`main_wayland.cpp:323-435`) and backend-selection
switch (`main_wayland.cpp:462-485`):

| Flag | Purpose |
| --- | --- |
| `--wayland-display <name>` | Host socket to **connect to** (nests inside this compositor). Falls back to `$WAYLAND_DISPLAY` if unset (`main_wayland.cpp:574-577`) — this project's launcher already guarantees `WAYLAND_DISPLAY` is set (`architecture.md` step 1), so **no equivalent of a forced backend-selection env var is needed**, same finding as the wlroots doc. |
| `-s`/`--socket <name>` | The socket **kwin_wayland's own embedded compositor** listens on for its clients (plasmashell, apps) — a completely different name from `--wayland-display`. |
| `--xwayland` | Enables Xwayland (`main_wayland.cpp:631`). |
| `--drm` | Forces the real DRM/KMS backend (fatal without a KMS device — not our case). |
| `--virtual` | Offscreen virtual framebuffer backend — no host socket at all, unrelated to nesting. |
| `--width`/`--height`/`--scale`/`--fullscreen`/`--output-count` | Fed straight into `WaylandBackendOptions` (`main_wayland.cpp:579-586`) — direct analog of aquamarine/wlroots' output-sizing options. |
| `--xwayland-fd`/`--xwayland-display`/`--xwayland-xauthority` | For a pre-spawned Xwayland (not the default path). |

> **Partial verification (2026-08-13, kwin v1 Task 1) — not a correction:
> nothing in the table above is shown wrong, and the check that would settle
> it is still outstanding.** The plan's Task 1 gate is a
> `kwin_wayland --help` transcript diffed against this table. `kwin` is not
> installed on the development machine and installing it needs
> sudo, so the gate is **BLOCKED**. What was done instead:
> `dnf download kwin` + `rpm2cpio` into a scratch directory — installing
> nothing — and the CLI literals read out of the shipped
> `kwin-6.6.4-2.fc42.x86_64` binary
> (sha256 `923dcc28a47ebef334a174783958ddc092c845e1ffb178c69b13064dfdd03060`).
>
> **Method limit, stated before the findings:** `strings(1)` over `.rodata`
> proves a literal is *compiled in*. It does not prove an option is
> registered or active, it cannot show short-option spellings (so whether
> `--socket` also answers to `-s` is **unresolved**), and **absence by this
> method is not evidence of absence** — a first pass here wrongly reported
> half the table missing, which turned out to be an artifact of literals
> being concatenated in the pool and of Qt storing `QCommandLineOption`
> names as UTF-16. Both encodings are searched below.
>
> Present in 6.6.4: `wayland-display` ("The Wayland Display to use in
> windowed mode on platform Wayland"), `socket` ("Name of the Wayland socket
> to listen on. If not set `wayland-0` is used" — note the **named default**,
> which is why the launcher always passes its own), `xwayland`,
> `x11-display`, `virtual`, `width`/`height`/`scale`/`fullscreen`/
> `output-count`, `xwayland-fd`/`xwayland-fds`/`xwayland-display`/
> `xwayland-xauthority`. Also present and **not listed in the table above**,
> all four relevant to this adapter: a positional `applications` argument
> ("Applications to start once Wayland and Xwayland server are started" — so
> `kwin_wayland` *can* start the session command itself),
> `exit-with-session` ("Exit after the session application, which is started
> by KWin, closed"), `no-lockscreen` ("Starts the session without lock
> screen support") and `no-global-shortcuts`, plus `replace`, `locale1`,
> `inputmethod` and `no-kactivities`. Not found by this method: `drm` —
> which given the caveat above means *unresolved*, not absent, and the
> binary does still carry the runtime string "No backend specified,
> automatically choosing drm". That same string family independently
> confirms the auto-selection claim below on the shipped version rather than
> on `v6.7.4`: 6.6.4 contains "No backend specified, automatically choosing
> Wayland because WAYLAND_DISPLAY is set". Transcript:
> `.superpowers/sdd/2026-08-13-kwin-adapter-v1/task1-evidence/kwin-wayland-6.6.4-binary-strings.txt`;
> the blocked gate itself is recorded in the same directory as
> `kwin-help-BLOCKED.txt`.

**Backend selection is automatic** exactly like wlroots: if none of
`--drm`/`--x11-display`/`--wayland-display`/`--virtual` is passed, KWin
checks `$WAYLAND_DISPLAY` first and auto-picks the Wayland backend
(`main_wayland.cpp:483-490`) — before ever trying DRM. So an explicit
`--wayland-display` flag is optional-but-clearer, matching the wlroots
doc's `WLR_BACKENDS=wayland` framing.

**Which backend plugin** — there's no separate plugin/module to select; the
Wayland-nested code lives directly in `src/backends/wayland/` and is linked
into the `kwin_wayland` binary unconditionally (confirmed via
`src/backends/CMakeLists.txt` listing `wayland` as a always-built
subdirectory alongside `x11`/`drm`/`virtual`, no `KWIN_BUILD_*` conditional
gating it the way X11 support is gated).

**dmabuf requirement, and the software fallback: confirmed, with one sharp
edge.** `WaylandDisplay::initialize()` (`wayland_display.cpp:220-280`) does
**not** require `zwp_linux_dmabuf_v1` — dmabuf absence just means
`m_linuxDmabuf` stays null, no error. But it **does** hard-`return false`
(fatal, aborts startup) if any of these are missing: `wl_compositor`,
`wl_subcompositor`, `xdg_wm_base`, `wp_single_pixel_buffer_manager_v1`,
`wp_viewporter`, **`wl_seat`**, `zwp_pointer_constraints_v1`,
`wp_presentation` (`wayland_display.cpp:240-271`). Two more
(`xdg_toplevel_icon_manager_v1`, `zwp_keyboard_shortcuts_inhibit_manager_v1`)
warn but are explicitly non-fatal (`wayland_display.cpp:272-279`,
`fractionalScale`/`colorManager` aren't even checked). This is a materially
**stricter fatal-protocol list than wlroots**, which only hard-requires
`wl_compositor`/`xdg_wm_base` (sibling doc §1).

**Empirically resolved, not guessed:** probed this project's own live
`wl-paste -l`/`WAYLAND_DEBUG=1` technique (`docs/parity-rig.md`'s own
method) against the parity rig's actual running Weston 14.0.1 instance
(pixman/headless — same "no GPU, no `zwp_linux_dmabuf_v1`" shape WSLg's
Weston presents). Full global list observed: `wl_compositor`,
`wl_subcompositor`, `wp_viewporter`, `zxdg_output_manager_v1`,
`wp_presentation`, `wp_single_pixel_buffer_manager_v1`,
`wp_tearing_control_manager_v1`, `zwp_relative_pointer_manager_v1`,
`zwp_pointer_constraints_v1`, `zwp_input_timestamps_manager_v1`,
`weston_capture_v1`, `wl_data_device_manager`, `wl_shm`,
`zwp_linux_explicit_synchronization_v1`, `wl_output`, `zwp_input_panel_v1`,
`zwp_text_input_manager_v1`, `xdg_wm_base`, `weston_desktop_shell`. **Every
one of KWin's fatal-required protocols is present** except `wl_seat` — and
that's a rig-mode artifact, not a Weston limitation: `docs/parity-rig.md`
itself documents (§"Deviation from the original spec") that headless mode
has no input source at all so never advertises `wl_seat` under any
configuration, while `--rdp` mode creates a seat per connecting peer. Real
WSLg genuinely has input (RDP-redirected keyboard/mouse, already proven
working for the existing aquamarine/Hyprland target), so this isn't expected
to bite in production — but it **does** bite this project's own headless
automation path (§7).

**Caveat, stated with the same rigor `docs/verification.md` uses
elsewhere:** this confirms stock upstream Weston 14's *default* protocol
registration set, not WSLg's exact fork/build config directly — WSLg's own
architecture doc (per the prior-art survey, §"Official Microsoft channels")
describes its Weston as "effectively unmodified outside of bug fixes," which
is the same assumption `docs/parity-rig.md` already leans on for the
dmabuf-absence property. Golden-device verification (a real WSLg host) is
the only way to fully close this out, exactly as `docs/verification.md` §6
already flags for aquamarine's fullscreen/mandatory-size behavior.

**QPA/renderer: software QPainter compositing genuinely exists.**
`src/backends/wayland/wayland_qpainter_backend.cpp` is a complete, real
compositing path: `WaylandQPainterBackend` allocates via
`ShmGraphicsBufferAllocator` (`wayland_qpainter_backend.cpp:151`), draws with
`QPainter` into a CPU swapchain, and both the primary layer and cursor layer
work through it (`wayland_qpainter_backend.cpp:28-146`). This is
KWin's direct analog of wlroots' pixman renderer — a real, already-shipping,
non-experimental fallback, not something that needs inventing.

---

## 2. GPU path — see §0 (headline). Nothing to add here beyond the
patch-shape detail already given.

---

## 3. Protocol strictness under a strict host — largely fine, with the
xdg-shell configure/fullscreen picture checked directly

Checked `wayland_output.cpp` against the brief's list:

- **Attach before first configure:** structurally impossible, same shape as
  wlroots. `WaylandBackend::createOutput()` (`wayland_backend.cpp:481-492`)
  spins `wl_display_roundtrip()` in a `while (!waylandOutput->isReady())`
  loop before returning the output at all — nothing downstream can attach a
  buffer before the host's first `xdg_surface.configure` lands.
- **ack_configure ordering:** `applyConfigure()`
  (`wayland_output.cpp:460-474`) calls `m_xdgShellSurface->ackConfigure(serial)`
  immediately, driven from `handleConfigure()`'s throttle timer
  (`wayland_output.cpp:443-458`) — not from inside a buffer-commit path, so
  no race with a resize is structurally possible.
- **0x0 / empty configures:** `applyConfigure()` explicitly guards
  `if (!size.isEmpty())` (`wayland_output.cpp:463`) before ever building a
  new `OutputMode` from a configure's size — an empty (0x0) configure is
  silently ignored rather than propagated, leaving the previous mode (set at
  construction time from `--width`/`--height`, `wayland_output.cpp:427-441`)
  in place. Same "never propagate a literal 0x0" property the wlroots doc
  found, arrived at independently.
- **Configure throttling — a KWin-specific wrinkle not present in the
  wlroots doc's findings:** `handleConfigure()` throttles *repeat*
  configures to once per refresh-interval via `m_configureThrottleTimer`
  (`wayland_output.cpp:450-457`), but the **first** configure is applied
  immediately, untouched (`wayland_output.cpp:445-448`). This is a
  deliberate resize-storm mitigation, not a strictness gap — worth noting
  because it means KWin's own output-resize path is *already* more
  defensive than the "does it track host resizes" question implies; nothing
  here needs a patch.
- **Fullscreen at init:** `WaylandOutput::init()`
  (`wayland_output.cpp:427-441`) calls `m_xdgShellSurface->setFullscreen(fullscreen)`
  directly from the `--fullscreen` CLI flag before the first commit — this
  is the direct mechanism for the "fullscreen over the WSLg taskbar" ask in
  §4/§9, already wired, no patch needed to *request* it (whether WSLg's RAIL
  shell *honors* an xdg-shell fullscreen request the way a normal Wayland
  compositor would is the same class of golden-device-only question
  `docs/verification.md` §6 already flags for aquamarine, and Plow's own
  experience (§9) suggests it may not — Plow relies on Weston's
  `kiosk-shell.so` instead of trusting fullscreen requests reaching WSLg
  cleanly).
- **Mandatory maximize/fullscreen sizes:** not separately special-cased in
  `wayland_output.cpp` — the same generic `applyConfigure()` size handling
  above is the only path; KWin doesn't distinguish "the host insists on this
  exact size" from an ordinary resize configure. Same
  golden-device-only caveat as aquamarine's equivalent gap
  (`docs/verification.md` §6).

**Net: no A6-shaped patch needed for xdg-shell strictness itself** — the
same conclusion the wlroots doc reached, for the same reason (this is
generic nested-Wayland-backend hardening these projects built for their own
dev/testing use of a Wayland-nested-in-Wayland backend, predating any WSLg
consideration). **The one genuine strictness gap unique to KWin is the
`wl_seat` hard-requirement at connect time (§1, §7)** — that's not
xdg-shell strictness, it's a connect-time fatal check with no
wlroots-style tolerance for a seat-less host.

---

## 4. Full Plasma session nested: viability, systemd/D-Bus, fixed-size,
fullscreen

**Bare `kwin_wayland` nesting is a one-process, dev-tooling-documented
thing.** The KDE Community Wiki's own nested-instance instructions are
exactly:

```
export $(dbus-launch)
kwin_wayland --xwayland
```

— a D-Bus **session** bus (`dbus-launch`, not systemd --user) is the only
extra requirement beyond what `--wayland-display`/`$WAYLAND_DISPLAY` already
needs. This is close in spirit and cost to Hyprland's single-exec launcher
model.

> **Correction (2026-08-13, kwin v1 Task 1) — `export $(dbus-launch)` leaks a
> resident daemon and this project may not ship it.** The KDE wiki recipe
> quoted above is left standing because it records what the wiki says, but it
> is not what the launcher does. `dbus-launch(1)` on this box
> (`dbus-tools-1.16.0-3.fc42`) is explicit about both halves: for the
> bare-`eval`-into-your-environment usage, "Note that in this case,
> dbus-launch will exit, and dbus-daemon will **not** be terminated
> automatically on logout"; and, in its own words, "To start a D-Bus session
> within a text-mode session, **do not use dbus-launch**. Instead, see
> dbus-run-session(1)." A bus daemon that outlives the session and that
> nothing reaps is exactly what this project's nothing-resident-without-an-
> explicit-act law forbids
> (`docs/discussions/convenience-vs-freedom.md`, positions #3 and #4).
>
> The v1 launcher therefore uses `dbus-run-session -- kwin_wayland ...`,
> whose man page promises the opposite property — "The dbus-daemon will run
> for as long as the program does, after which it will terminate" — and
> reuses an existing `$DBUS_SESSION_BUS_ADDRESS` when one is already set
> rather than nesting a second bus, which is the logic
> `plasma-dbus-run-session-if-needed` (below) already implements. Whether
> `kwin_wayland` is *fatal* without any bus at all is unmeasured; plan Task 2
> measures it. Man-page transcripts:
> `.superpowers/sdd/2026-08-13-kwin-adapter-v1/task1-evidence/dbus-session-tools.txt`.

**Full Plasma (plasmashell + kwin_wayland via `startplasma-wayland`) is a
materially bigger ask — this is the actual scope decision this research
surfaces.** The current upstream startup path
(`plasma-workspace/startkde/systemd/README.md`) is:

```
plasma-core.target → plasma-workspace@.target → graphical-session.target
```

`plasma-workspace@` is a **systemd template unit** instantiated per session
type (`@x11`/`@wayland`) — the current, primary startup mechanism is
systemd-unit-driven, not a flat shell-script exec chain. The specific unit
that owns `kwin_wayland` is `plasma-kwin_wayland.service`, and
`plasma-workspace-wayland.target`'s entire content is:

```ini
[Unit]
Requires=plasma-workspace.target
Requires=plasma-kwin_wayland.service
BindsTo=plasma-kwin_wayland.service
```

(`startkde/systemd/plasma-workspace-wayland.target`, fetched directly).
`BindsTo=` is the load-bearing detail: the whole Plasma session's systemd
target is bound to `kwin_wayland`'s own service lifecycle — if
`plasma-kwin_wayland.service` dies, systemd tears the rest of the session
down with it. This is *exactly* the unit Plow's own `plow-plasma.conf` drop-in
targets to redirect `WAYLAND_DISPLAY` (the sub-agent's independent read of
Plow's script confirms this precisely — see §9), which is strong
cross-confirmation that this is the correct, currently-necessary
integration point for anyone nesting a full Plasma session, not an
implementation detail specific to Plow's approach.

There is a legacy fallback (`plasma-dbus-run-session-if-needed` — a thin
wrapper that only spawns `dbus-run-session` if `$DBUS_SESSION_BUS_ADDRESS`
isn't already set, letting `startplasma-wayland` "plug into your current
login session" per the Community Wiki), but the systemd-target graph above
is the currently-primary, currently-maintained path — the README's own
framing ("This is now only for historical reasons and can be simplified")
is about the historical X11/Wayland split, not about systemd being
optional going forward.

**Practical implication:** running the *full* Plasma desktop shell nested
needs (a) a working D-Bus session bus and (b) a systemd **user** instance
capable of instantiating `plasma-workspace@wayland.target` and its
dependency graph. WSL2 has shipped genuine systemd (PID 1, via
`/etc/wsl.conf`'s `[boot] systemd=true`) since 2022 and this remains the
supported mechanism today, so this is achievable inside the WSL guest —
but it's a fundamentally heavier integration surface than the launcher's
current single-exec model (`architecture.md`'s launcher steps end in "Execs
`start-hyprland`" — one process, no unit graph). **This is the concrete
scope fork the roadmap entry should make explicit**: a "KWin standalone,
nested WM only" adapter (much closer in shape/cost to the Hyprland/wlroots
adapters, arguably not really a "Plasma" adapter at all) versus a "full
Plasma desktop shell" adapter (matches what `docs/roadmap.md`'s "KWin/Plasma"
naming and the prior-art survey's Plow comparison implicitly promise, but
costs a systemd-unit-graph integration layer neither prior adapter needed).

**Fixed-size/fullscreen limits:** nothing found in either codebase suggests
Plasma-the-shell imposes additional size constraints beyond what
`kwin_wayland`'s own `--width`/`--height`/`--fullscreen` already establish
(§1, §3) — `plasmashell` itself is a Wayland client of `kwin_wayland`'s own
embedded compositor (the `-s`/`--socket` socket, §1), so it inherits
whatever output geometry `kwin_wayland` reports, the same way any other
client would.

---

## 5. Integration deltas — launcher, keymap, Super, output sizing

- **Launcher env vars:** drop `AQ_*`; the direct KWin analogs are
  `--wayland-display` (or rely on `$WAYLAND_DISPLAY` auto-detect, §1),
  `--width`/`--height`/`--scale`/`--fullscreen` fed from the launcher's
  existing `EnumDisplaySettings` probe (`architecture.md` step 5) — same
  data, different flag names than Hyprland's generated config. The GPU
  override once §0's patch exists would be a new
  `KWIN_WAYLAND_RENDER_DEVICE`-shaped env var, directly analogous to
  `AQ_DRM_DEVICES`/`WLR_RENDER_DRM_DEVICE`.
- **Output sizing / `kscreen-doctor`:** confirmed as the right tool —
  `kscreen-doctor --outputs` lists connector IDs and modes;
  `kscreen-doctor output.<ID>.mode.<modeID>` or
  `output.<ID>.addCustomMode.<W>.<H>.<Refresh>.<Blanking>` sets a size,
  applied live with no restart. This is KWin/Plasma's `hyprctl`/`swaymsg`
  analog specifically for display geometry (KWin itself doesn't expose a
  `kwinctl`-equivalent single CLI the way Hyprland/Sway do for their whole
  IPC surface — `kscreen-doctor` covers just the output-geometry slice,
  D-Bus (`org.kde.KWin`, seen wired throughout `main_wayland.cpp`, e.g. the
  `--replace` handler at `main_wayland.cpp:449-454`) is the general-purpose
  IPC surface for everything else).
- **Keymap — the one genuine "no direct analog" finding.** KWin's
  `Xkb::loadKeymapFromConfig()` (`xkb.cpp:580-609`) and
  `loadKeymapFromLocale1()` (`xkb.cpp:618-624`) both build an
  `xkb_rule_names{rules, model, layout, variant, options}` struct fed to
  `xkb_keymap_new_from_names()` — sourced from a `KConfigGroup` reading
  `Model`/`LayoutList`/`VariantList`/`Options` (i.e. `kxkbrc`'s actual keys,
  `xkb.cpp:586-589`), or from systemd-logind's `locale1` D-Bus interface.
  **There is no code path that loads an arbitrary pre-compiled `.xkb`
  keymap file by path** — unlike Hyprland's `kb_file` or Sway's
  `input * xkb_file <path>`, both of which point directly at a compiled
  keymap blob. `Xkb::createKeymapFile()` (`xkb.cpp:724-...`) does the
  *opposite* direction — it exports KWin's already-*compiled* keymap out to
  a file for clients (`m_seat->keyboard()->setKeymap(...)`, `xkb.cpp:729`),
  not an input mechanism. **To feed the project's custom F24-injecting
  keymap, the adapter needs one of:** (a) install it as a real
  layout/variant/symbols component in the system's XKB data tree and
  reference it via `kxkbrc`'s `LayoutList`/`VariantList` (no KWin patch,
  but a real XKB-data-tree installation step the other adapters don't need),
  (b) encode the F24 injection as an `Options` component instead (same
  installation cost), or (c) a small KWin patch adding a raw keymap-file-path
  config key alongside the existing rule-based ones. This is a concrete,
  KWin-specific integration cost the Hyprland and (per the sibling doc)
  wlroots adapters don't pay.

  > **Correction (2026-08-13, kwin v1 Task 1) — the three options omit the
  > only one compatible with position #1; call it (d).** Option (a) as
  > written ("install it as a real layout/variant/symbols component in the
  > system's XKB data tree") needs root and writes under
  > `/usr/share/X11/xkb`, which
  > `docs/discussions/convenience-vs-freedom.md` position #1 forbids
  > outright: our packages never change an existing setup. Option (b) pays
  > the same installation cost by this document's own admission, so it is
  > forbidden on the same grounds in its system-wide form. Option (c) is a
  > KWin patch, and v1 ships none.
  >
  > **(d) a per-user XKB include path.** libxkbcommon has honoured
  > `$XDG_CONFIG_HOME/xkb/{symbols,rules,...}` since 1.0 — the same mechanism
  > as (a), with no root, no system change, and a one-directory uninstall.
  > That the installed library really carries it is read from the library
  > itself rather than from documentation: `strings` over
  > `libxkbcommon.so.0` (`libxkbcommon-1.8.1-1.fc42`) contains
  > `XDG_CONFIG_HOME`, `%s/.config/xkb` and `XKB_CONFIG_EXTRA_PATH` beside
  > the system `/usr/share/X11/xkb` and `XKB_CONFIG_ROOT` paths. Referenced
  > from `kxkbrc`'s `LayoutList`/`VariantList` exactly as (a) would be.
  >
  > **Unverified against KWin specifically.** libxkbcommon honouring the path
  > is not the same claim as KWin resolving a `kxkbrc` layout name through
  > it, and neither is measured here. Plan Task 4 probes it, and expects the
  > live-propagation half to XFAIL on the rig with the cause *measured*
  > rather than assumed — the rig's host chain has no keyboard capability, so
  > no keymap ever reaches KWin (family 6 measured `capabilities(0)` on the
  > same rig, `docs/verification.md` §12). If (d) fails, the fallback is (b)
  > in its per-user form, or deferring the keymap to golden-device with the
  > reason written down. Transcript:
  > `.superpowers/sdd/2026-08-13-kwin-adapter-v1/task1-evidence/corrections-crosscheck.txt`.
- **Super/Meta handling:** `Qt::Key_Meta` is tracked as one of KWin's
  recognized modifier keys (`keyboard_input.cpp:270`, the
  `s_modifierKeys` array), and global-shortcut binding runs through
  `KGlobalAccel`/`KGlobalAccelD` (`globalshortcuts.cpp:99-105`, also used
  throughout e.g. `virtualdesktops.cpp:908-931`) — this is Plasma's
  standard modifier-only-shortcut mechanism (bare-Meta-press launches
  the app launcher/overview by default in a real Plasma session), a
  first-class, already-built KWin/kglobalaccel feature, not something
  needing new plumbing. The router's job (per `architecture.md`, routing
  the Windows key into the WSL session instead of opening Start) is
  unchanged in shape from the Hyprland case — it needs to deliver *a* Meta
  keypress into the nested session; what KWin does with it once delivered
  is already-existing Plasma behavior.
- **hyprctl/swaymsg-equivalent for scripted checks:** no single unified CLI
  — `kscreen-doctor` for output geometry (above), D-Bus (`org.kde.KWin`,
  `org.kde.KWin.Compositing`, `org.kde.KWin.VirtualDesktopManager`, per the
  `.xml` interface files at repo root, e.g. `src/org.kde.KWin.xml`) for
  everything else, reachable via `qdbus`/`dbus-send`/`busctl` rather than a
  purpose-built CLI. A rig-check script would need to shape its liveness
  and state checks around D-Bus calls rather than a single `hyprctl -i
  <sig> ...`-style tool.

---

## 6. Xwayland — a real, narrow gap, same shape as H3 and the wlroots
finding

`XwaylandLauncher::start()` (`xwaylandlauncher.cpp:132-236`) builds a fixed
argument list: `<display-name>` `-auth <path>` (if externally managed)
`-listenfd <fd>` `-displayfd <fd>` `-wm <fd>` `-rootless`
(`xwaylandlauncher.cpp:169-193`) — **no `-shm` flag anywhere, and no field
on `XwaylandLauncher` to request one** (its public setters are
`setListenFDs`/`setDisplayName`/`setXauthority`/`addEnvironmentVariables`/
`passFileDescriptors`, `xwaylandlauncher.h`, none shm-related). This is the
identical class of gap H3 exists to close for Hyprland and the wlroots
doc's §8 found for Sway/wlroots — `-shm` is a genuine, existing Xwayland
server flag (this project's own H3 precedent already establishes that), and
the fix is a one-line addition to this already-hardcoded `arguments` list
(`xwaylandlauncher.cpp:169` area), not a change to Xwayland itself. **This
would be a KWin patch** (this file lives in `src/xwayland/` inside the KWin
tree, not a separate library the way aquamarine/wlroots are) — **estimated:
1 commit**, directly analogous to H3.

---

## 7. Rig compatibility

**Socket-connection compatibility: works as-is, zero rig changes for the
connection itself.** `WaylandDisplay::initialize()` calls
`wl_display_connect(socketName.toUtf8())` (`wayland_display.cpp:222`), the
same libwayland-client entry point aquamarine and wlroots both use — honors
`WAYLAND_DISPLAY`/`--wayland-display` identically. `tools/parity-rig/rig.sh`
needs no changes to *accept* a `kwin_wayland` client.

**But the rig's default (headless) mode cannot actually start kwin_wayland
today — this is a real, KWin-specific gap the other two adapters don't
have.** §1 and §3 established `wl_seat` is one of KWin's connect-time fatal
checks (`wayland_display.cpp:260-263`), and §1's live probe against the
running headless rig confirmed `wl_seat` is genuinely absent in that mode
(`docs/parity-rig.md`'s own documented, deliberate behavior — headless has
no input source under any configuration). Unlike wlroots (sibling doc §5:
"never hard-required a seat to begin with") and unlike what would be needed
for aquamarine (which needed an explicit new patch, A5, to tolerate a
seat-less host), **KWin's Wayland backend has no equivalent tolerance
path today** — an unpatched `kwin_wayland --wayland-display=wsl-parity-0`
against the current headless rig would fail its own `initialize()` and
never even reach output creation.

**Practical fix, no rig changes needed:** `docs/parity-rig.md`'s existing
`--rdp` mode already creates "a seat per connecting RDP peer"
(`docs/parity-rig.md` §"Deviation from the original spec") — a
`run-kwin.sh` for this adapter would need to default to `--rdp` mode with
an attached `xfreerdp` peer (or equivalent) rather than the headless mode
`run-hyprland.sh`/`run-sway.sh`(-equivalent) can use, since those
compositors don't hard-require a seat at connect time. This is a testing/
automation-shape delta to flag for whoever writes the actual task plan, not
a rig defect — `assert-baseline.sh`'s existing dmabuf-probe technique
(§1's own method) still applies unchanged for the dmabuf-absence check
itself.

> **Correction (2026-08-13, kwin v1 Task 1) — defaulting `run-kwin.sh` to
> `--rdp` mode is one option, and it is the worst one for automation. A
> third host was never considered.** The seat finding itself is sound and is
> not in dispute: `wl_seat` is a connect-time fatal check
> (`wayland_display.cpp:260-263`, against `v6.7.4`), the headless rig
> genuinely advertises none, and that is why plan Task 2 opens by
> reproducing the bare-weston death as a **negative control** rather than
> skipping it. What does not follow is the `--rdp` conclusion.
>
> An automated suite cannot attach a peer on this machine. FreeRDP 3.24.2 is
> installed and ships exactly three client binaries — `xfreerdp`,
> `wlfreerdp`, `sdl-freerdp` (`rpm -ql freerdp`, plus `winpr-hash` and
> `winpr-makecert`, which are not clients) — and **all three need a display;
> the package ships no headless client**. `tools/parity-rig/view.sh`'s own
> header says it is "Manual use only: this opens a GUI window and blocks
> until it's closed, so it is never run from an automated check." An `--rdp`
> default would make the family's standing suite unrunnable.
>
> **The option this section misses is a nested seat-bearing host.** wlroots
> creates a seat unconditionally, and family 6 measured exactly that on this
> same headless rig: a Hyprland host announcing `wl_seat#17.name("Hyprland")`
> followed by `capabilities(0)` (`docs/verification.md` §12). An intermediate
> compositor therefore supplies the global Weston withholds, without an RDP
> peer and without a display. Plan Task 2 tests that ladder — H0 bare weston
> (expected to die), H1 sway 1.12 with `WLR_RENDERER=pixman`, H2 `--rdp` only
> as a documented manual fallback — and gates the whole thesis on measuring
> **both** halves from the registry globals KWin itself receives: `wl_seat`
> present *and* `zwp_linux_dmabuf_v1` absent. A host that advertises dmabuf
> makes the test vacuous rather than passing. Transcript:
> `.superpowers/sdd/2026-08-13-kwin-adapter-v1/task1-evidence/corrections-crosscheck.txt`.

- **`xwayland-argv-shm` check** (`docs/verification.md` §2, check 5) has a
  direct analog once §6's patch lands — identical `pgrep`-diff technique.
- **`assert-baseline.sh` and the dmabuf-probe technique** are
  compositor-agnostic already, confirmed by directly reusing them in this
  research (§1) — no changes needed.
- **No `hyprctl`/`swaymsg`-shaped identity-check apparatus needed or
  available** — per §5, KWin's scripted-check surface is D-Bus/
  `kscreen-doctor`, not a single runtime-dir-scanning CLI, so a `run-kwin.sh`
  liveness check would look structurally different from both
  `run-hyprland.sh` and a hypothetical `run-sway.sh` (checking for the
  D-Bus service name or the `-s`/`--socket` socket file's existence instead).

  > **Correction (2026-08-13, kwin v1 Task 1) — this conflates identity
  > checking with state querying, and only the second one differs.**
  > Identity checking in this project has never used a compositor's IPC, in
  > any family. It is `/proc/<pid>/exe` plus a `/proc/<pid>/cmdline`
  > discriminator, and it is the same apparatus everywhere: `run-sway.sh:92`,
  > `run-xwayland.sh:67-75,166-203`, and all three standing suites
  > (`e2e.sh`, `e2e-sway.sh`, `e2e-x11shim.sh` carry 2, 8 and 9 such reads
  > respectively). Grepping every script under `tools/parity-rig/` for
  > `hyprctl`/`swaymsg` on an identity line returns **zero** hits. The reason
  > is trap 5: name matching finds the querying process itself, so kills are
  > identity-resolved rather than `pgrep`-resolved, and an IPC handle would
  > not answer the question being asked anyway ("is *this pid* still the
  > program I forked?").
  >
  > So a `run-kwin.sh` identity check is **structurally identical** to the
  > other three, not different: the pid we forked ourselves, `AND` its
  > `/proc/<pid>/exe` realpath, `AND` this run's own `--socket` name in its
  > cmdline. What genuinely differs is *state querying* — D-Bus
  > (`org.kde.KWin`) and `kscreen-doctor` here, where the other families have
  > `hyprctl`/`swaymsg` — and liveness, which in every family is measured
  > from the compositor's own `WAYLAND_DEBUG` wire stream rather than from
  > any IPC. Left uncorrected, this sentence would invite a future plan to
  > invent apparatus it does not need. One real KWin-specific wrinkle the
  > section does not mention: `/usr/bin/kwin_wayland_wrapper` ships beside
  > the binary and may `exec`/fork the real one, so which pid the conjunction
  > must hold on is a thing to measure (plan Task 2), not to assume.
  > Transcript:
  > `.superpowers/sdd/2026-08-13-kwin-adapter-v1/task1-evidence/corrections-crosscheck.txt`.

---

## 8. Versions/packaging

- **Upstream stable:** KWin `v6.7.4` (git tags checked directly against
  `invent.kde.org/plasma/kwin`, `v6.5.3` … `v6.7.4`). Plasma release trains
  version kwin/plasma-workspace/plasma-desktop together, so
  `plasma-workspace` tracks the same `6.7.x` line.
- **Fedora packaging (this machine, `dnf repoquery`):**
  `kwin-6.6.4-2.fc42` / `plasma-workspace-6.6.4-1.fc42` in the `updates`
  repo — **one minor behind** upstream stable (`6.6` vs `6.7`), plus an
  older `kwin-6.3.4-1.fc42` / `plasma-workspace-6.3.4-2.fc42` still present
  in the base `fedora` repo (superseded by `updates`, not installed).
  Neither `kwin` nor `plasma-workspace` is actually installed on this
  machine (`rpm -q` → not installed; `dnf install` of `kwin-wayland` found
  no matching package under this repo configuration — worth a fresh check
  on whatever machine actually builds/tests this adapter, since local repo
  metadata/module-stream configuration can affect what `dnf install`
  resolves even when `repoquery` finds the package). **This is the same
  "Fedora trails upstream by one minor" pattern both the wlroots doc and
  this doc independently found** — a recurring, load-bearing fact for this
  project's version-pinning discipline generally, not a KWin-specific
  surprise.

  > **Correction (2026-08-13, kwin v1 Task 1) — `dnf install kwin-wayland`
  > resolves fine on this box, and the reason it does is load-bearing.** The
  > bullet above reports that it "found no matching package under this repo
  > configuration" and suggests a fresh check elsewhere. Measured here, same
  > machine, same repo configuration, non-root
  > (`dnf install --assumeno` resolves a transaction without installing
  > anything): `dnf install kwin` and `dnf install kwin-wayland` produce a
  > **byte-identical** 24-package / 47 MiB transaction — identical enough
  > that the two transcripts share a sha256 once the echoed command line is
  > stripped. Neither pulls `plasma-workspace` (0 occurrences in either),
  > which is the standalone scope showing up in the dependency graph.
  >
  > The mechanism: `kwin` 6.6.4 carries `Obsoletes: kwin-wayland < 6.3.90`
  > (`dnf repoquery --obsoletes kwin`), so the stale spelling redirects.
  > `/usr/bin/kwin_wayland` now ships in the **main `kwin` package** —
  > `dnf repoquery -l kwin-0:6.6.4-2.fc42.x86_64` lists `/usr/bin/kwin`,
  > `/usr/bin/kwin_wayland` and `/usr/bin/kwin_wayland_wrapper` — while the
  > standalone `kwin-wayland` subpackage survives only at `6.3.4-1.fc42` in
  > the base `fedora` repo. **The docs must still say `kwin`**: a reader who
  > pins `kwin-wayland` on a distro without that obsoletes line gets 6.3.4.
  >
  > Two smaller facts found in the same pass and worth having on record.
  > `/usr/bin/kwin` in the 6.6.4 package is a **symlink to `kwin_wayland`**,
  > not a separate X11 binary — it is still a distro-owned path, which is why
  > this family's launcher is named `kwin-wsl` rather than `kwin`. And the
  > `kwin` package itself installs
  > `/usr/lib/systemd/user/plasma-kwin_wayland.service`; that unit has **no
  > `[Install]` section**, so nothing enables or starts it on its own, and the
  > target that binds it (`plasma-workspace-wayland.target`, §4) ships in
  > `plasma-workspace`, which this transaction does not install. Transcripts:
  > `.superpowers/sdd/2026-08-13-kwin-adapter-v1/task1-evidence/{dnf-assumeno-kwin.txt,dnf-assumeno-kwin-wayland.txt,dnf-transaction-diff.txt,kwin-package-resolution.txt,kwin-systemd-unit.txt}`.
- **Packaging strategy implication:** for a **bare `kwin_wayland`, CPU/
  QPainter-only nested-WM adapter** (§4's narrower scope option), the same
  "stock packages suffice, no COPR needed" story the wlroots doc reached
  plausibly holds *once* the Xwayland `-shm` patch (§6) is accepted as
  unavoidable either way — meaning KWin's v1 packaging story is actually
  closer to "needs one small COPR-built patched `kwin` from day one" than
  wlroots' "zero patches for v1," because unlike wlroots' Xwayland gap
  (which only bites once Xwayland-app support is wanted at all), this
  project's other adapters already treat Xwayland-`-shm` as mandatory
  scope, not an optional add-on. For the **full Plasma desktop shell**
  option (§4's wider scope), packaging must also account for
  `plasma-workspace`, `plasma-desktop`, and their systemd-unit files
  matching whatever `kwin` build is used — a materially larger package set
  than either the Hyprland or wlroots adapters touch. **A patched,
  COPR-built `kwin` (not `plasma-workspace`, matching the "patch the
  backend/compositor library, not the shell around it" precedent
  aquamarine/wlroots both established) is the more likely v1 packaging
  need here**, once §0's GPU patch and §6's Xwayland patch are both
  counted as in-scope for a credible v1, rather than the "pure integration,
  no COPR" story the wlroots doc could plausibly claim for its own CPU-only
  v1.

  > **Correction (2026-08-13, kwin v1 Task 1) — the conclusion is wrong
  > because its premise is wrong about this project's own record. v1 needs
  > no COPR and no patch.** The premise is that "this project's other
  > adapters already treat Xwayland-`-shm` as mandatory scope, not an
  > optional add-on". Two sealed branches say otherwise:
  >
  > - **Family 2 (wlroots/sway) shipped v1 with Xwayland off.**
  >   `integration/config/sway-wsl.conf:132` is literally `xwayland disable`,
  >   and that adapter's own README points an X11-needing user at the
  >   Hyprland family or at v2. Zero patches, shipped, sealed.
  > - **Family 6 (x11shim) shipped an entire X11 world with zero patches on
  >   both sides**, by nesting a *rootful* `-shm` Xwayland inside an existing
  >   session rather than patching any compositor's spawn path.
  >   `find adapters/x11shim -name '*.patch'` returns 0; the host stack's
  >   count stays 21, all of them family 1's.
  >
  > So Xwayland-`-shm` is not mandatory v1 scope in this project, it is a
  > per-family call with precedent both ways, and KWin v1 makes the same call
  > family 2 made: `--xwayland` is never passed, and the X11 story is
  > deferred with **two** patch-free routes named rather than one patched one
  > (wait for v2's 1-commit `-shm` addition, or layer family 6's rootful
  > server on a KWin host — the latter needs no patch at all and is on the
  > plan's deferred list).
  >
  > **What survives from this bullet:** §6's patch-*shape* analysis is right
  > about the patch — one line in `XwaylandLauncher::start()`'s hardcoded
  > argv, one commit — and a COPR does become necessary the moment §0's GPU
  > series or §6's patch lands. It is wrong only about the *necessity* for
  > v1. The "stock packages suffice" story the wlroots doc reached holds here
  > too, and for the same reason. Transcript:
  > `.superpowers/sdd/2026-08-13-kwin-adapter-v1/task1-evidence/corrections-crosscheck.txt`.

---

## 9. Grading "Plow" (phil-gg/configure-wsl2)

Full technical read performed by a dedicated sub-agent pass against the
live repo (README, `05-configure-plow-WSL-Debian.sh`,
`01-configure-repos-update-pkgs-WSL-Debian.sh`, commit history via the
GitHub API); summarized and cross-checked against this doc's own source
reading below.

**Architecture, confirmed:** `{wslg's Weston} → {second Weston,
kiosk-shell.so} → {kwin_wayland, via a systemd drop-in on
plasma-kwin_wayland.service}`. The repo documents *what* it does but not
*why* the second Weston hop exists (its own README has an open
`TO-DO: Document here what the script does`, and 30 commits touching the
setup script are all subject-only with no explanatory bodies). This
research's own reading of `plasma-workspace-wayland.target`
(`BindsTo=plasma-kwin_wayland.service`, §4) independently confirms Plow's
systemd drop-in targets the objectively-correct unit for redirecting a
nested Plasma session's `WAYLAND_DISPLAY` — that part of Plow's mechanism
is sound engineering, not guesswork, even though the repo doesn't say so
itself.

**The most defensible reconstruction of the second-Weston rationale** (this
research's own inference, not stated in Plow's repo): WSLg's RAIL shell
maps one Wayland top-level surface to one native Windows window. A full,
direct Plasma session run as a client of WSLg's own Weston would explode
into many separately-RAIL-mapped native windows (panel, dialogs,
systemsettings, krunner, ...) — Weston's `kiosk-shell.so` collapses the
*entire* nested Plasma session into a single filled surface before it ever
reaches WSLg, at the cost of a whole extra compositor process, an extra
buffer-copy/composite hop per frame, and (per Plow's own open TO-DO items)
no minimize/maximize chrome and cursor ghosting.

**GPU wiring:** genuine, system-wide `GALLIUM_DRIVER=d3d12` +
`MESA_D3D12_DEFAULT_ADAPTER_NAME=<GPU>` via `/etc/environment.d/`, `renderer=gl`
forced in the second Weston's `weston.ini`, plus a Debian-specific
`dri_gbm.so`/`drm_gbm.so` symlink fix for a Mesa packaging path bug — **no
`modprobe vgem`, no manual DRM node creation**, consistent with `/dev/dxg`
(dxgkrnl) being what Mesa's d3d12 driver actually talks to; this matches
`architecture.md`'s own vgem-allocator/d3d12-renderer-split story for the
*renderer* half but confirms Plow doesn't need vgem specifically because
it never needed a *presentation-side* dmabuf-absence workaround the way
this project's whole wl_shm approach does — Plow's second Weston hop
sidesteps the presentation problem entirely rather than solving it, by
making sure a real dmabuf-capable compositor (the second Weston) exists in
the chain regardless of what WSLg's own Weston offers.

**Known limitations, verified live (not secondhand), as of this session:**
cursor ghosting (open, unfixed), no minimize/maximize (only close, window
sizing done via Win+Arrow/Ctrl+Alt+F, pinned on a hoped-for Weston 16
Lua-shell feature), no Windows Start Menu entry for the nested session
itself (open TO-DO). **One correction to the brief's premise:** Plow's
clipboard integration is not absent — a `plow-clippy.service` unit runs
`wl-paste | clip.exe`, but it is **one-way (Linux→Windows only)**,
undocumented in the README's own Known Issues list, with no evidence of a
Windows→Linux direction.

**Maintenance:** last commit `2026-03-31`, ~4.3 months dormant as of this
session (`2026-08-11`); solo-maintainer, issues disabled, 0 forks, 9 stars,
354 commits total but concentrated in a Feb 2026 burst. Hardware-pinned to
one specific device (Surface Laptop Studio 2, Nvidia RTX 4050) by the
maintainer's own explicit framing ("fork and edit... to target other
hardware").

**Grade: C, matching the prior-art survey's independent assessment** — the
most engineered single-DE WSL attempt surveyed, genuine (if narrow) GPU
acceleration, but structurally double-nested, hardware-pinned, and dormant.

**What this adapter should learn vs. differentiate against:**

- **Learn:** the single-surface-collapse problem Plow's second-Weston hop
  solves is real and needs *an* answer — this research's own reading of
  `xdg_toplevel_handle_configure`'s fullscreen path (§3) shows KWin can
  *request* fullscreen directly against a host, but whether WSLg's RAIL
  shell actually honors that the way a real kiosk-shell forces it is an
  open, golden-device-only question (§3) — Plow's choice to not trust that
  path and force it via a second compositor instead is evidence worth
  taking seriously, not dismissing.
- **Differentiate:** if direct fullscreen-request-to-WSLg does work cleanly
  (unverified here), a KWin/Plasma adapter avoids an entire extra
  compositor hop, extra memory, extra latency, and plausibly the cursor
  ghosting (two independent compositors each drawing a cursor sprite is a
  strong structural cause) and one-way-clipboard problems Plow's own
  two-hop shape appears to cause as side effects rather than solve
  directly — WSLg's native clipboard bridge presumably doesn't reach
  through Plow's nested-Weston hop the way it would for a direct client.
  This should be validated empirically (golden device) before claiming it
  as a firm win, same caveat this whole research document applies
  everywhere else it touches real-WSLg-only behavior.
- **Avoid:** Plow's low bus factor (solo maintainer, issues disabled, no
  CI, 4+ months dormant, single-hardware-target) isn't something to emulate
  structurally — it's evidence the *approach* produces a working session on
  real hardware, not a template for a maintained, portable adapter.

---

## Proposed task breakdown for a KWin/Plasma adapter plan

Ordering mirrors the wlroots doc's shape (independent-first, dependent
last); task numbers are suggestions, not commitments. **The first task
below is a real decision point this research can't resolve on its own** —
whoever writes the actual plan needs to pick a scope before the rest of the
ordering makes sense.

1. **Scope decision: bare nested `kwin_wayland` WM vs. full Plasma desktop
   shell (§4).** The former is much closer in cost/shape to the
   Hyprland/wlroots adapters (single-exec launcher, no systemd-unit graph);
   the latter matches what "KWin/Plasma" and the Plow comparison implicitly
   promise but costs a `plasma-core.target`/`plasma-workspace@wayland.target`
   systemd integration layer neither prior adapter needed. Record the
   choice and its rationale before scoping tasks 2+.
2. **Parity-rig kwin smoke test, `--rdp` mode required (§7).** Add
   `tools/parity-rig/run-kwin.sh` against unpatched, Fedora-packaged
   `kwin-wayland` (`QPainterCompositing`, i.e. no GPU flags), using the
   rig's existing `--rdp` mode with an attached peer (**not** headless —
   §7's `wl_seat` finding makes headless a guaranteed, expected failure for
   this specific compositor, unlike the wlroots baseline). Confirm it
   survives; this is the KWin-family analog of the wlroots doc's task 1
   "should pass immediately" baseline claim, with the caveat that "pass"
   requires the RDP-mode rig, not headless.
   *(Corrections, 2026-08-13, kwin v1 Task 1: `--rdp` is not required and is
   the worst option for automation — see §7's correction block, and the
   nested seat-bearing host it names. And the package is `kwin`, not
   `kwin-wayland` — see §8's correction block.)*
3. **Xwayland `-shm` patch (§6).** One-line addition to
   `XwaylandLauncher::start()`'s hardcoded argument list. One commit,
   directly modeled on H3. Needs a COPR-buildable patched `kwin` the moment
   this lands (§8) — this project's other adapters already treat
   Xwayland-shm as in-scope, so budget this into v1, not a stretch goal.
   *(Correction, 2026-08-13, kwin v1 Task 1: they do not — family 2 shipped
   `xwayland disable` and family 6 shipped zero patches on both sides. This
   is v2, and v1 needs no COPR. See §8's correction block.)*
4. **v1 integration layer** (scope depends on task 1): launcher variant
   (env vars per §5), keymap installation path (§5's XKB-data-tree finding
   — budget real setup cost here, not just a config line), output sizing
   via `kscreen-doctor` (§5), `run-kwin.sh` hardened to `e2e.sh`-equivalent
   rigor.
   *(Correction, 2026-08-13, kwin v1 Task 1: the system XKB data tree needs
   root and is forbidden by position #1 — the per-user include path, option
   (d), is the one to budget. See §5's correction block. `kscreen-doctor` is
   deferred: v1 sizes the output with `--width`/`--height` at launch.)* If full-Plasma scope is chosen, this task also covers the
   systemd-unit/D-Bus session bring-up (§4).
5. **GPU path — render-device override + compositor-gating relaxation
   (§0 steps 1-2).** Small, testable independent of the presentation patch.
6. **GPU path — shm staging presentation in `importBuffer()` (§0 step 3).**
   The real patch. Smaller in absolute size than wlroots' §2b equivalent
   because the CPU-map primitive already exists (§0), but still the
   highest-risk task — budget review rounds for damage-region/pool-resize
   correctness the same way aquamarine's A5 and the wlroots doc's §2b both
   flag.
7. **Cursor GPU-path coverage** — verification-only per §0 step 4's
   shared-code-path finding, likely folds into task 6's own testing rather
   than needing a separate task.
8. **E2E hardening pass**, KWin-flavored analog of Task 12, covering the
   QPainter (v1) and GPU-accelerated builds, and — if full-Plasma scope was
   chosen — the complete `plasmashell`+`kwin_wayland` session, not just the
   bare compositor.
9. **Docs + packaging decision.** Record the scope choice from task 1, the
   "COPR needed from v1 (not just for GPU accel)" finding from §8, and
   update `docs/roadmap.md`'s adapter entry with the confirmed patch count
   once tasks 3-6 land.

Everything above is scoped to **KWin patches only** (`src/xwayland/`,
`src/backends/wayland/`, `src/core/gbmgraphicsbufferallocator.h` for a
possible convenience helper) — nothing here requires patching
`plasma-workspace`/`plasma-desktop` themselves, matching the
Hyprland-adapter precedent of patching the backend/compositor and leaving
the shell/session layer around it alone, except for the systemd-unit
*configuration* (not code changes) full-Plasma scope would need per §4.
