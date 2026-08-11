# Research: the Smithay adapter (niri, COSMIC)

Groundwork for the fifth adapter in `docs/roadmap.md`. Read-only research —
no repo files touched. Source read from clean clones:

- **Smithay** — no single tag is meaningful here (see below): both niri and
  cosmic-comp pin Smithay by git commit, not the `0.7.0` crate release
  (June 2025, over a year stale). Clones live at
  `/tmp/claude-1000/.../scratchpad/smithay-research/smithay`, with two local
  branches checked out from the same clone:
  - `niri-pin` = `ff5fa7df392cecfba049ffed55cdaa4e98a8e7ef` (2026-04-24), the
    exact commit niri `v26.04`'s `Cargo.lock` pins.
  - `cosmic-pin` = `1ed69cb55e9d0e9f38887c3b7d53d24365c4b14f` (2026-07-20), the
    exact commit cosmic-comp `epoch-1.5.0`'s `Cargo.lock` pins.
- **niri** `v26.04` (`git clone --depth 1 --branch v26.04
  https://github.com/YaLTeR/niri.git`) — current stable, released
  2026-04-25; matches Fedora 42's packaged `niri-26.04-1.fc42` exactly (repo
  `updates`).
- **cosmic-comp** `epoch-1.5.0` (`git clone --depth 1 --branch epoch-1.5.0
  https://github.com/pop-os/cosmic-comp.git`) — current stable, released
  2026-07-29. Reconciling System76's dual numbering: this is the release
  publicly branded "COSMIC 1.0.13" (per System76's own announcement,
  2026-05-12-ish window), matching Fedora 42's `cosmic-comp-1.0.13-1.fc42`
  (repo `updates`).
- **xwayland-satellite** (`git clone --depth 1
  https://github.com/YaLTeR/xwayland-satellite.git`) — niri's out-of-process
  Xwayland launcher as of niri 25.08+ (see §7); Fedora packages
  `xwayland-satellite-0.8.1-1.fc42`.

All file:line references below are against these clones. None of
niri/cosmic-comp/xwayland-satellite/Mesa are installed on this machine
(no sudo, per `global-constraints.md`) — everything here is source-read,
not runtime-tested, same discipline as `research-wlroots-adapter.md`.

---

## 0. Headline answer: GPU/patch-scope first

**This is architecturally a harder problem than the wlroots adapter, not a
smaller version of it, and the reason is that Smithay's nested backend does
not own buffer presentation at all — Mesa does.**

wlroots' Wayland backend is a from-scratch C implementation: it creates
`wl_buffer`s itself, decides shm-vs-dmabuf itself, and the wlroots-adapter
research found a clean 2-spot, 3-5-commit patch inside that backend's own
code (`research-wlroots-adapter.md` §2). **Smithay's `winit` backend is
different in kind**: `WinitGraphicsBackend<R>` is generic only over
`R: From<GlesRenderer> + Bind<EGLSurface>` (`src/backend/winit/mod.rs:66-69,
119-123`), and the host-facing surface is created via
`wayland_egl::WlEglSurface::new_from_raw()` +
`EGLSurface::new()` (`mod.rs:230-247`) — i.e. Smithay hands the actual
`wl_surface` to **Mesa's own `libEGL` Wayland platform code**
(`platform_wayland.c`) via the `wayland-egl` crate, and every subsequent
`eglSwapBuffers` call attaches and commits `wl_buffer`s from inside Mesa,
invisible to any Rust code. Neither niri's `Winit` wrapper
(`niri/src/backend/winit.rs:33`, `WinitGraphicsBackend<GlesRenderer>`) nor
cosmic-comp's (`cosmic-comp/src/backend/winit.rs:42`,
`WinitGraphicsBackend<GlowRenderer>`, where `GlowRenderer: From<GlesRenderer>`,
`smithay/src/backend/renderer/glow.rs:186`) ever touch a `wl_buffer` on the
host-facing surface. `PixmanRenderer` — Smithay's software renderer, the
direct analog of wlroots' pixman path — only implements `Bind<Dmabuf>` and
`Bind<Image>` (`src/backend/renderer/pixman/mod.rs:1210,1270`), **never**
`Bind<EGLSurface>`; it cannot be substituted into the winit backend at all.
There is no Smithay-level "render on GPU, present via shm" hook anywhere in
this backend to patch, unlike wlroots' `create_wl_buffer()`/`test_buffer()`.

**Two consequences for patch scope, in order of how they'd actually get
built:**

1. **The free path (v1, likely zero project-side patches):** Mesa's own EGL
   Wayland platform dispatcher already has a generic hardware→software
   fallback (`dri2_initialize_wayland()`: try `dri2_initialize_wayland_drm()`
   first unless `ForceSoftware`, else fall through to
   `dri2_initialize_wayland_swrast()` — confirmed against Mesa upstream
   source, `src/egl/drivers/dri2/platform_wayland.c`). The swrast path binds
   **only** `wl_shm` (`if (roundtrip(dri2_dpy) < 0 || dri2_dpy->wl_shm ==
   NULL) goto cleanup;`) and allocates/presents buffers via
   `wl_shm_create_pool()`/`wl_shm_pool_create_buffer()` in
   `dri2_wl_swrast_allocate_buffer()` — zero references to
   `zwp_linux_dmabuf_v1` or `wl_drm` anywhere in that path. This means a
   fully CPU-rendered (llvmpipe) nested niri/cosmic-comp session should, in
   principle, come up against a no-dmabuf WSLg host with **no code changes
   at all** — not even a Smithay patch — by forcing `LIBGL_ALWAYS_SOFTWARE=1`
   (sets `disp->Options.ForceSoftware`) or simply letting the hardware
   attempt fail and fall through automatically. This is the single biggest
   piece of good news in this report, and it is **unverified against this
   project's actual host** — see the crash caveat below before treating it
   as safe.
2. **The A5-differentiator path (GPU-rendered, shm-presented — our actual
   "no one else does this" claim) is categorically bigger here than for
   wlroots.** Mesa's swrast/shm path is tied to the llvmpipe *software*
   Gallium driver, not to d3d12; there is no existing "hardware driver,
   shm-transport" combination anywhere in Mesa's `platform_wayland.c` to
   flip on. To get d3d12-rendered content presented via shm (this project's
   own differentiator per `docs/architecture.md`'s "vgem allocator + d3d12
   renderer split"), the only two routes are: (a) patch Mesa itself — a
   dependency this project does not currently touch at all, orders of
   magnitude larger and slower-moving than aquamarine or wlroots, and (b)
   bypass `wayland-egl`/EGL-window presentation entirely and write a **new**
   Smithay backend module (not a patch to `winit/mod.rs`) that manages its
   own off-screen GBM/EGL render target (d3d12-bound, vgem-allocated,
   exactly like aquamarine's own setup) and hand-rolls `wl_shm_pool`
   presentation — i.e. reproduce, in new Rust code, most of what
   `wayland-egl`+Mesa currently does for free. Sized against what exists
   today: niri/cosmic-comp's `winit.rs` wrappers get resize handling, damage
   tracking wiring, and buffer submission almost entirely from the `winit`
   crate + Mesa; a from-scratch backend would have to reimplement input
   plumbing, output/resize handling, and buffer lifetime management that
   Smithay's own `winit` module currently totals only because it delegates
   the hard part (`src/backend/winit/mod.rs` + `input.rs` = 1,173 lines
   combined, and none of those lines do buffer management). **Estimated
   scope: a new backend module, likely comparable in size to
   `winit/mod.rs`+`input.rs` combined, not a 3-5 commit patch** — this is
   the headline delta from the wlroots finding and should set expectations
   before any Smithay-adapter plan is scoped.

**The crash caveat that keeps (1) from being a clean "ship it":** Smithay's
own reference compositor, **anvil**, has an open, unresolved, WSL2-specific
bug — **Smithay issue #1832**, "Anvil aborts when window is maximized in
WSL2" (opened 2025-09-22 by flxzt, still open, no maintainer response as of
this session) — reproducing an EGL surface invalidation during
resize/maximize (`0x300d BAD_SURFACE`, "Failed to query buffer age value for
surface EGLSurface"). The same reporter filed the niri-side twin, **niri
issue #2415** (closed "not niri", traced into Smithay, `BAD_ALLOC`/"waiting
for a free buffer failed", ending in a segfault). **Both reporters' GPUs
(Intel Arc iGPU / an Nvidia-host WSL2 setup elsewhere in this research,
§6) indicate they were very likely exercising the hardware dmabuf-passthrough
path, not the swrast/shm fallback** — WSLg configurations with real GPU
passthrough are common and different from this project's specific target
(architecture.md: this host's Weston advertises no dmabuf at all). So the
known crashes are probably not direct evidence against the swrast/shm path
this project would actually use — **but the underlying bug is in Smithay's
own resize/surface-recreation code** (`src/backend/winit/mod.rs`'s
`EGLSurface` handling on `WindowEvent::Resized`), which is shared,
unconditionally, by *both* the hardware and swrast paths. There is no
evidence either way that the swrast path avoids this class of bug. This is
squarely a "golden-device verification required" item, same caveat class as
`docs/verification.md`'s WSLg-only checks for the Hyprland adapter.

---

## 1. Does the winit backend work against a no-dmabuf host? Renderer requirements

**Hard requirement: `GlesRenderer` (or a thin wrapper like `GlowRenderer`)
via EGL, always.** `init<R>()`/`init_from_attributes<R>()`/
`init_from_attributes_with_gl_attr<R>()` (`src/backend/winit/mod.rs:63,
78-97`) are all bounded `R: From<GlesRenderer> + Bind<EGLSurface>`. There is
**no `WLR_RENDERER=pixman`-equivalent** for this backend — Smithay's own
software renderer (`PixmanRenderer`) structurally cannot be bound to an
`EGLSurface` (§0). Whatever CPU-only story exists for this backend is
entirely Mesa's, invisible to and unconfigurable from Smithay/niri/
cosmic-comp's own code (no env var name defined anywhere in niri or
cosmic-comp source for this — it would be a bare upstream Mesa env var,
`LIBGL_ALWAYS_SOFTWARE` or `MESA_LOADER_DRIVER_OVERRIDE`, not a
niri/cosmic-comp-specific one).

**Buffer transport is 100% delegated, confirmed by absence:** `grep -rn
"shm\|Shm\|SHM" src/backend/winit/` returns **zero matches** in Smithay's
winit backend. Contrast this directly with wlroots' Wayland backend, which
has an entire generic shm-vs-dmabuf negotiation layer
(`research-wlroots-adapter.md` §1) that a patch could hook into. Here there
is nothing to hook into at the Smithay layer at all.

**The Dec 2025 `zwp_linux_dmabuf_v1`-in-winit fix (niri #2944) is a
different axis than "can niri talk to a no-dmabuf host" — re-read
carefully, it's the opposite direction.** Fetched the issue directly: this
is about niri's **own downstream Wayland server**, exposed to niri's own
clients (GTK4/Vulkan apps running *inside* nested niri), not about niri's
upstream EGL connection to the host. Root cause: "Mesa's Vulkan WSI layer
intentionally ignores `wl_shm` when the GPU supports hardware acceleration,
requiring `zwp_linux_dmabuf_v1` instead" — so GTK4's Vulkan GSK renderer and
`vkcube` crashed/failed (`VK_ERROR_SURFACE_LOST_KHR`) inside a nested niri
session because niri, in winit mode, never set up a `dmabuf_global` for its
own clients. Confirmed in current source: `niri/src/backend/winit.rs:180-210`,
`create_dmabuf_global()`, derives the feedback purely from
`EGLDevice::device_for_display(display)` — niri's **own** local EGL device,
obtained *after* niri's upstream connection to the host already succeeded —
so this is entirely orthogonal to what the host offers. **It requires axis
A (niri's own EGL context against the host) to have already worked**, and
says nothing about whether that axis works on a no-dmabuf host. This
correction matters: the prior-art survey's phrasing ("fixed by *adding*
dmabuf support... the opposite direction from this project's wl_shm
approach") is accurate as far as it goes, but conflates the two axes; the
actual no-dmabuf-host question is answered by §0's Mesa-fallback finding,
not by #2944.

**cosmic-comp identically constrained.** `cosmic-comp/src/backend/winit.rs:42`,
same `WinitGraphicsBackend<GlowRenderer>` type, same
`wayland-egl`-via-Smithay delegation. Nothing about the buffer-transport
story differs between the two compositors — they share the exact same
Smithay backend code path.

---

## 2. GPU: A5-pattern feasibility and patch-scope estimate

Covered in full in §0 — this is the differentiator question and the
headline finding. Summary: **no A5-shaped patch exists to write inside
Smithay's `winit` module**, because that module never owns a `wl_buffer`.
The two real options are patching Mesa (large, slow, off this project's
current dependency graph) or writing a new Smithay backend from
near-scratch (large, novel, no existing generic buffer-owning code to
build from, unlike wlroots). **Recommendation for a future plan: do not
scope a Smithay GPU-accelerated adapter task the same size as the wlroots
one (§2 there was 2 focused commits); size it as its own multi-task
sub-effort, or defer it and ship v1 (CPU/swrast) only, pending the golden
device confirming whether Smithay's WSL2 resize/surface bug (§0) also hits
the swrast path.**

**Anvil, checked as the required-reading reference (`anvil/src/winit.rs`):**
it is a thin wrapper around the exact same `smithay::backend::winit` module
niri and cosmic-comp use — same `WinitGraphicsBackend<GlesRenderer>`, same
delegation to `wayland-egl`. Anvil adds no additional nested-Wayland
handling of its own; it is not a richer reference than what's already in
niri/cosmic-comp's own wrappers. Its value here is exactly the WSL2 bug
report against it (**Smithay #1832**, §0) — a *confirmed*, upstream,
compositor-independent reproduction that the bug is in Smithay's own EGL
surface-management code, not something niri or cosmic-comp introduced.

---

## 3. Protocol strictness under a strict host — winit's own decoration layer

The A6-style protocol-strictness checklist (attach-before-configure,
ack_configure ordering, 0x0 configures, mandatory sizes) is **not
Smithay's to get right at all here** — it's the `winit` crate's own
Wayland platform code (a separate Rust dependency, not part of Smithay),
which this research did not clone/audit line-by-line (out of scope: it's a
third dependency layer beneath Mesa). What **is** confirmed, directly from
the community evidence, is winit's decoration behavior:

- **CSD is winit's, not niri's, and it doesn't have an off switch upstream.**
  Confirmed by niri maintainer YaLTeR directly in Discussion #3051
  (2025-12-16): "The decorations on the first and last screenshot are
  niri's CSD (comes from winit)." When the host doesn't support
  `xdg-decoration` with SSD (WSLg's Weston doesn't), winit draws its own
  client-side decoration frame around the nested niri window — this shows
  up doubled with WSLg's own RDP-shell chrome around the same window.
- **Current niri mainline (v26.04) does not call `.with_decorations(false)`
  anywhere** (`grep -n "with_decorations" niri/src/backend/winit.rs` →
  no matches) — the community patch has **not** been upstreamed, six months
  after first reported, and remains a hand-maintained, hand-recompiled
  local patch. Freshest evidence: a **2026-08-03** gist by the same
  reporter (mle98), "WSL2 and true kiosk fullscreen experience with niri"
  (`gist.github.com/mle98/2deb6e0aa1da3aed70a73dad9c29e8f7`), still carries
  the identical one-line diff against `src/backend/winit.rs`:
  ```diff
  @@ -40,6 +40,7 @@ impl Winit {
           let builder = Window::default_attributes()
               .with_inner_size(LogicalSize::new(1280.0, 800.0))
  +            .with_decorations(false)
               // .with_resizable(false)
               .with_title("niri");
  ```
  This is trivially small if the project chooses to carry it as a patch
  (same shape as this project's other one-liner patches), but it is
  **niri-side**, not Smithay-side — the compositor calls `winit`'s builder
  API directly (`niri/src/backend/winit.rs:44-48`), so this would live as a
  niri patch (like Hyprland's H-series), not a Smithay patch.
- **Double-cursor bug, new finding not in the prior survey.** The same
  2026-08-03 gist documents a double-cursor artifact under WSL2 and its
  blunt fix: set `XCURSOR_THEME` to "an arbitrary non-existent value" before
  launching niri to suppress theme lookup. No root-cause diagnosis is given
  (not traced to a specific Smithay/winit code path); flagged here as a
  real, dated, WSL2-specific symptom worth carrying into a launcher env-var
  decision, not yet explained.

---

## 4. niri specifics — the hand-patched WSLg gap list

Enumerated from the niri tracker directly (all fetched and read in full
this session, not summarized secondhand):

1. **niri #2415** — "niri occasionally crashes in WSL2 when being
   fullscreened or resized" (opened 2025-09-19 by flxzt, **closed
   2026-02-25**, "not niri"). `BAD_ALLOC`, "waiting for a free buffer
   failed" on `eglMakeCurrent`/`eglSwapBuffersWithDamageKHR`, ending in
   SIGSEGV. Traced into Smithay; see Smithay #1832 (§0/§2) as the live twin.
2. **niri #2944** — "Add missing `zwp_linux_dmabuf_v1` protocol on winit
   backend" (opened 2025-12-02, closed). Downstream-clients-of-nested-niri
   issue, not upstream-host issue — see §1's correction. Fixed by niri
   itself setting up `create_dmabuf_global()` unconditionally in winit mode
   (`niri/src/backend/winit.rs:175,180-210`, confirmed present in current
   v26.04).
3. **niri #2307** — "Windows Subsystem for Linux (WSL) no GPU detection
   with niri-session" (opened 2025-09-04-ish, closed 2026-09-08 via linked
   PR #2354) — **out of scope for this adapter**: this is niri's TTY/KMS
   session mode (`niri-session`, real DRM master), which this project's
   roadmap correctly excludes (roadmap.md only targets "Smithay (niri,
   COSMIC) — winit backend"). Worth noting only for one data point buried in
   it: the reporter states winit/nested mode "works brilliantly" for them —
   but their environment is NixOS-on-WSL with an **Nvidia Quadro K420 host
   GPU**, i.e. very likely a real dmabuf-passthrough WSL2 configuration,
   not this project's no-dmabuf target host. Positive signal for "the winit
   backend generally works when the host offers a working GPU path," not
   direct evidence for the no-dmabuf case.
4. **niri Discussion #3051**, "Niri window decoration with WSL" (active
   2025-12 through 2026-02, maintainer-engaged throughout) — the richest
   single thread:
   - CSD-from-winit issue and the `with_decorations(false)` patch (§3).
   - **Sticky Ctrl key** — confirmed by YaLTeR as "well known issue," linked
     to **Smithay#1353**. Workaround given: hold the modifier while
     unfocused, click the niri window, release — a real, if awkward,
     user-facing bug, not fixed.
   - **No Windows clipboard sync** — explicitly out of niri's scope per the
     thread; this project's own clipboard-bridge design (architecture.md)
     is the intended answer here, unaffected by anything Smithay-specific.
   - A follow-up (2026-02-10) reports input-box layout shifting on
     fullscreen/resize toggle in Edge — likely a second symptom of the same
     resize-fragility class as #2415/#1832, not independently diagnosed.
5. **`gist.github.com/mle98/2deb6e0aa1da3aed70a73dad9c29e8f7`** (freshest
   artifact, 2026-08-03) — adds the WSLg-Weston-side patch (Ctrl+Alt+
   Backspace fullscreen keybinding in `rdprail-shell/shell.c`) and the
   double-cursor `XCURSOR_THEME` workaround (§3). **Flag: this patches
   WSLg's own Weston**, which directly conflicts with this project's own
   architectural law (`docs/architecture.md`: "WSLg's Weston ... ships with
   WSL, unmodified"). This project cannot reuse that half of the community
   workaround as-is; an in-niri-config alternative (e.g. a niri keybind
   toggling a maximized/fullscreen-equivalent layout) would need to be
   designed instead if the "true fullscreen" behavior is wanted.

**Would our adapter carry these as patches?** Only #4's decoration diff and
possibly a keybind-based fullscreen alternative would be niri-side patches
in this project's own patch series (same shape/size as Hyprland's H-series
one-liners); #1353 (sticky modifier) and #2415/#1832 (resize crash) are
upstream bugs to track, not patches this project can write correctly
without a fix landing in Smithay first — flag as carry-forward risk, not
patch-series scope, exactly like `docs/verification.md`'s golden-device-only
items for the Hyprland adapter.

---

## 5. COSMIC — nested state and plausibility

**A nested/windowed COSMIC session is real, wired-up, first-class code
today — not aspirational.** `cosmic-comp` has a genuine three-backend
architecture (`src/backend/mod.rs:14-15`, `pub mod kms; pub mod winit;`,
plus `x11.rs`), and backend selection is env-var-driven and
auto-detecting, directly analogous to wlroots' `WLR_BACKENDS` story:

```rust
// src/backend/mod.rs:20-43 (init_backend_auto)
match std::env::var("COSMIC_BACKEND") {
    Ok(x) if x == "winit" => winit::init_backend(...),
    Ok(x) if x == "kms" => kms::init_backend(...),
    _ => {
        if std::env::var_os("DISPLAY").is_some()
            || std::env::var_os("WAYLAND_DISPLAY").is_some() {
            // ... "Falling back to winit backend."
            winit::init_backend(...)
        } else {
            kms::init_backend(...)
        }
    }
}
```

This is corroborated independently by DeepWiki's cosmic-comp architecture
page (third-party but consistent with source read directly): "Kms(KmsState)
- Native DRM/KMS backend for production use · X11(X11State) - Nested
compositor running in X11 (for testing) · Winit(WinitState) - Windowed
backend using winit library (for development)." **`COSMIC_BACKEND=winit` is
the direct analog of a hypothetical launcher env var — cleaner than
niri's, which has no equivalent selection knob at all (niri's binary is
built as either the session entrypoint or exposes `--winit`/similar at the
CLI layer, not surfaced via an env var).**

**But: identical underlying risk to niri, same Smithay dependency, zero
WSL-specific validation anywhere.** `cosmic-comp/src/backend/winit.rs:42`
uses the exact same `smithay::backend::winit::WinitGraphicsBackend`
(wrapped as `GlowRenderer`, itself `From<GlesRenderer>`) — everything in
§0-§2 applies identically. Tracker sweep (`pop-os/cosmic-comp` issues
matching "winit"/"nested"/"WSL") returned **zero WSL-relevant results** —
confirms the prior survey's Grade D holds; nothing has changed since. No
System76 blog post, doc page, or DeepWiki page mentions WSL/WSLg at all
(only "development testing" framing for the winit backend generally). **A
full nested COSMIC session is plausible in the same sense niri's is — same
architecture, same gaps, same unverified crash exposure — but with strictly
less community mileage exercising it under WSLg specifically than niri has
(niri has a maintainer-engaged thread; COSMIC has nothing).**

---

## 6. Integration deltas — launcher, keymap, Super, output sizing

- **Launcher backend selection:** cosmic-comp gets a clean env var
  (`COSMIC_BACKEND=winit`, auto-detected from `WAYLAND_DISPLAY` even
  without it — §5). niri has no equivalent env var; backend choice is a
  build/CLI-argument-level decision in niri's own `main.rs` — needs
  confirming against niri's actual CLI surface before a plan assumes an env
  var exists (flagged, not resolved, here — worth a fast follow-up read of
  `niri/src/main.rs`'s arg parsing before task-writing time).
- **Keymap injection — real, direct analog exists in both.** niri's config
  (`niri-config/src/input.rs:131-144`, KDL `input { xkb { file "path" } }`)
  has `pub file: Option<String>` on its `Xkb` struct — the exact same
  "point at a compiled keymap file" shape as Hyprland's `kb_file` / Sway's
  `xkb_file`, feeding `XkbConfig` directly (`to_xkb_config()`,
  `input.rs:145-153`). cosmic-comp's config format wasn't audited to the
  same depth this session (out of budget) but almost certainly has an
  equivalent given it uses the same `smithay::input::keyboard::XkbConfig`
  type — worth a direct check when the adapter task actually runs.
- **Super/mod-key handling — niri already anticipates the nested-mode
  problem.** `niri-config/src/input.rs:24-25,53-55` defines **both**
  `mod_key: Option<ModKey>` **and** `mod_key_nested: Option<ModKey>` as
  distinct config fields — niri's own example config
  (`niri-config/src/lib.rs:737-738`) shows `mod-key "Mod5"` /
  `mod-key-nested "Super"`, i.e. niri already ships a first-class knob for
  "use a different modifier when running nested, because Super gets
  captured by the host." This is a materially better starting point than
  inventing a router-side-only fix: the project's existing `super-router`
  component (architecture.md) still has to route the physical Super
  keypress into the WSL session at all, but once it arrives, niri's own
  `mod-key-nested` config removes any need for niri-side patching of
  modifier handling.
- **Output sizing — config *and* IPC, both real.** Static:
  `niri-config/src/output.rs:51-77`, an `Output` struct with `scale`,
  `position`, `mode` (custom/auto), even a full CVT `Modeline` variant —
  richer than a single `output <name> mode WxH` line. Runtime/scripted:
  `niri-ipc/src/lib.rs:1018-1060+`, `enum OutputAction` with `Mode`,
  `CustomMode`, and `Modeline` variants, driven via `niri msg output <name>
  <action>` — the direct analog of `hyprctl keyword monitor`, confirming
  the launcher's `EnumDisplaySettings` host-mode probe
  (architecture.md step 5) has a clean runtime target to feed either way
  (static config file generation, or a live `niri msg` call post-start).
- **hyprctl-equivalent for rig/scripted checks:** `niri msg` (niri's own
  IPC client, backed by `niri-ipc`) for niri; cosmic-comp's IPC surface
  wasn't audited this session (out of budget — cosmic-comp's IPC/portal
  layer is more D-Bus-centric than niri's socket, per general knowledge of
  the project, not confirmed against source here — flag as a follow-up).

---

## 7. Xwayland — a real gap, and it's now split across *two* upstream
projects, not one

**niri no longer spawns Xwayland directly at all.** As of niri 25.08+
("xwayland-satellite 0.7+ integration for X11 apps"), niri delegates X11
support entirely to **xwayland-satellite**, a separate project (also
YaLTeR-affiliated) that speaks X11 on one side and is an ordinary Wayland
client (using niri's *own* server, not the host) on the other. Confirmed:
`niri/src/utils/xwayland/satellite.rs` spawns the `xwayland-satellite`
binary as a subprocess; **Smithay's own `xwayland` module
(`smithay::xwayland::XWayland`) is not used by niri at all** — no
`smithay::xwayland` import anywhere in niri's source.

- **xwayland-satellite's own Xwayland argv is fixed, no `-shm`, no hook:**
  `xwayland-satellite/src/lib.rs:68-84`: `Command::new("Xwayland")` with a
  hardcoded `["-rootless", "-force-xrandr-emulation", "-wm", <fd>,
  "-displayfd", <fd>]` — no CLI flags or env vars on
  xwayland-satellite's own side to inject an extra argument (`grep -n
  "clap\|Parser\|struct.*Args"` in its `src/` → no matches). A niri
  adapter's Xwayland `-shm` fix would have to be a patch **to
  xwayland-satellite**, a third upstream project this project doesn't
  otherwise touch.
- **cosmic-comp still uses Smithay's own `xwayland` module directly**
  (`cosmic-comp/src/xwayland.rs:55`, `use smithay::xwayland::{X11Surface,
  X11Wm, XWayland, ...}`). Smithay's `XWayland::spawn()`
  (`smithay/src/xwayland/xserver.rs:112-151`) builds an equally fixed argv
  — `:N -verbose -rootless -terminate -wm <fd> -displayfd <fd>` (plus
  `-listenfd` per socket) — and its public signature only exposes `envs`,
  `stdout`/`stderr`, and a `user_data` callback, **no argv-extension point**
  (confirmed by reading the full signature and doc comment). This is the
  **exact same shape as wlroots' gap** (`research-wlroots-adapter.md` §8,
  `wlr_xwayland_server_options` has no `-shm` field either) — but it's a
  Smithay-side patch for the cosmic-comp path, distinct from the
  xwayland-satellite-side patch niri's path would need.

**Net: "-shm controllability" is zero in both cases today, and unlike
wlroots (one upstream, one patch), a Smithay-family adapter that wants both
niri and COSMIC support would need to maintain **two separate one-line
patches against two separate upstream projects** (xwayland-satellite for
niri; Smithay's `xserver.rs` for cosmic-comp) — same total patch size per
compositor (1 line each) as wlroots' H3 analog, but doubled in *upstream
surface area* if both compositors are targeted together.

---

## 8. Rig compatibility, versions, packaging

**Fedora tracks niri exactly at HEAD; COSMIC one point release behind
what's on GitHub; Mesa comfortably ahead of the swrast-relevant cutoff.**
Confirmed via `dnf repoquery` on this machine:

| Package | Fedora (`updates`) | Upstream latest (this session) |
|---|---|---|
| `niri` | `26.04-1.fc42` | `v26.04` (exact match) |
| `cosmic-comp` / `cosmic-session` | `1.0.13-1.fc42` | `epoch-1.5.0` (2026-07-29; reconciled as the same public "1.0.13" release, §front matter) |
| `xwayland-satellite` | `0.8.1-1.fc42` | packaged, not independently version-checked against GitHub this session |
| `mesa-dri-drivers` / `mesa-libEGL` | `25.1.9-1.fc42` (`updates`) / `25.0.2-3.fc42` (`fedora` base) | N/A — relevant because Mesa 25.2.0 "removed pre-dmabuf `wl_drm` support" per Mesa's own 25.2.0 release notes; Fedora 42 is still below that line, so the legacy `wl_drm` hardware path remains available here in addition to `zwp_linux_dmabuf_v1` — doesn't change §0's swrast-path finding (that path never touched `wl_drm` or dmabuf either way), but worth knowing for version-pin discipline if this project ever needs to reproduce a specific Mesa behavior. |

None of `niri`/`cosmic-comp`/`xwayland-satellite` are installed on this
machine (`rpm -q` confirms not installed) — packaging currency is
documented, not exercised.

**Rig implication (parity-rig, not yet built for this family):** same
contract as the wlroots rig — a bare `wl_compositor`/`wl_shm`/`xdg_wm_base`
socket, no dmabuf. Given §1's finding that Smithay's own backend code has
zero shm-awareness, the rig doesn't need any Smithay-specific server-side
behavior beyond what already exists for the wlroots rig; the open question
is entirely client-side (does the Mesa fallback actually trigger cleanly
against this exact rig, and does it survive resize — §0's crash caveat).
This is a "run it and see" item, not something further reading resolves.

**Versions/packaging strategy implication:** because niri tracks Fedora at
HEAD (unlike sway's one-minor-behind wlroots pairing), a niri v1 (swrast)
adapter could plausibly track Fedora's stock package with less version-pin
overhead than the wlroots adapter needed — *if* §0's crash risk turns out
not to apply. COSMIC's git-tag-vs-release-number mismatch (`epoch-X.Y.Z` vs
public `1.0.13`) is a real packaging-communication wrinkle worth resolving
explicitly (which exact upstream ref Fedora's `1.0.13` build corresponds to
wasn't confirmed to git-commit precision this session) before pinning
anything for a COSMIC-specific patch series.

---

## 9. Other prior art swept this session (Reddit + GitHub, per instructions)

- **Reddit (`trudax/reddit-scraper-lite` via Apify, 2 queries × 25 max
  items, both returned well under cap):** `"niri WSL"` and `"COSMIC desktop
  WSL"` surfaced **no on-topic results** — every hit was either unrelated
  (an Arabic-language X11/color-management post, an unrelated Claude Code
  changelog repost, a niri-based *distro* announcement with no WSL content)
  or tangential (see next bullet). **Confirms the prior survey's read that
  Reddit has nothing further here beyond what GitHub already surfaced** —
  consistent with, not contradicting, `research-prior-art-survey.md`'s own
  finding that this class of query returns noise on Reddit's scraper index.
- **Tangential, not WSL, but worth a one-line note:** a 2026-07-22
  r/MacOS post from the developer of **Cocoa-Way**, an independent
  open-source Wayland compositor for macOS explicitly modeled on WSLg's
  shape ("Linux environments are managed in the background... something
  closer in spirit to WSLg"), which "can host nested compositors such as
  niri and Hyprland" inside Apple Container/Docker/OrbStack guests,
  reportedly sustaining 60 FPS for niri specifically. Different host OS,
  different transport, not WSL — but it's a second independent existence
  proof (after this project's own aquamarine work) that niri survives being
  nested inside a from-scratch, non-Linux-native compositor layer. No GPU
  passthrough in that setup either ("Apple Container does not currently
  expose a proper guest GPU path"), so it's software-rendered — indirectly
  consistent with §0's swrast-path-should-work hypothesis, from a
  completely unrelated codebase.
- **GitHub sweep beyond the survey's citations:** no new niri/COSMIC-on-WSL
  *projects* found (the mle98 gist, §3/§4, is the only genuinely new
  artifact, and it's a continuation of the same author/thread the survey
  already cited, not an independent one). No COSMIC-specific WSL artifact
  of any kind exists beyond the already-cited, disclaimered
  `hamid-shojaei/Advanced-WSL` sample.

---

## Proposed task-breakdown implications for a future Smithay adapter plan

Not a commitment, mirroring the wlroots research's closing section:

1. **Parity-rig niri smoke test**, unpatched Fedora package, `WAYLAND_DISPLAY`
   pointed at the existing no-dmabuf rig, `LIBGL_ALWAYS_SOFTWARE=1` set
   explicitly (don't rely on the automatic Mesa fallback for the first
   test — force it, per §0, to isolate whether the swrast path itself is
   viable before also trusting Mesa's hardware-attempt-then-fallback
   sequencing). **This is the task that resolves §0's central open
   question** — everything else in a plan should wait on its result.
2. **Resize/maximize stress pass specifically**, given §0's crash caveat —
   don't treat a clean cold-start as sufficient; #2415/#1832's failure mode
   is resize-triggered, not startup-triggered.
3. **v1 integration layer** (assuming step 1 passes): launcher env vars
   (`LIBGL_ALWAYS_SOFTWARE=1` for niri; `COSMIC_BACKEND=winit` +
   same Mesa env var for cosmic-comp), niri KDL config generation
   (`xkb.file`, `mod-key-nested`, `output` blocks per §6), no compositor
   patches yet.
4. **Decoration + cursor patch** (§3) — niri-side, one line
   (`with_decorations(false)`), small and self-contained; investigate
   whether an in-niri-config fullscreen keybind can substitute for the
   community's WSLg-Weston-side patch this project can't carry (§4 point 5).
5. **Xwayland `-shm`**, split per §7: one patch against xwayland-satellite
   (niri path), one against Smithay's `xserver.rs` (cosmic-comp path) —
   these are now two separate upstream patch series, not one.
6. **GPU path** — explicitly gate on a separate decision, not folded into
   the same task sizing as steps 1-5: per §0/§2, this is new-backend-module
   scope, not a small patch, and may be worth deferring past v1 entirely
   pending how step 1/2 land.
7. **E2E hardening + docs/packaging**, same shape as wlroots' closing
   tasks, once the above land.

Everything above targets **the winit backend only**, matching
`docs/roadmap.md`'s own scoping ("Smithay (niri, COSMIC) — winit backend");
niri's KMS/`niri-session` mode and cosmic-comp's KMS mode are correctly out
of scope (§4 point 3 confirms *why* — no DRM master is available to a WSL2
guest process regardless of Smithay's own code).
