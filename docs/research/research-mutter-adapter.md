# Research: the Mutter/GNOME adapter

Groundwork for the third adapter in `docs/roadmap.md`. Read-only research —
no repo files touched. Source read from clean clones:

- **mutter** `50.4` (current stable, tagged 2026-08-04; `git clone
  --depth 1 https://gitlab.gnome.org/GNOME/mutter.git`, then `git fetch
  --tags --depth 1` and `git checkout 50.4`) — trunk (`meson.build`) is
  already `51.beta`, so `50.4` is the actual current-stable snapshot read
  for §1-§7 below.
- **mutter** `48.7` — re-checked out specifically because it's what Fedora
  42 (this machine) actually ships, to test whether the roadmap's "nested"
  assumption held at the version we'd really be packaging against (§8/§10).
- Clones live at
  `/tmp/claude-1000/.../scratchpad/mutter-research/mutter-main` (scratch,
  not part of this repo).

All file:line references below are against these two checkouts of the same
tree (noted per-section which tag). Web sources carry URL + access date
(2026-08-11 throughout, "today" per the session's current date).

---

## 0. Headline answer: what "nested Mutter" actually is today, and why the whole question reframes

**The roadmap's model for this adapter — "nested, like wlroots" — does not
hold. Mutter has never had a wlroots-style Wayland-client nested backend,
and the closest thing it ever had (X11-nested, `--nested`) is being
deliberately removed as GNOME finishes dropping X11 entirely.** Confirmed
by reading two backend trees, not by inference:

- At `50.4` (current stable), `src/backends/` contains exactly one
  subdirectory: `native`. No `x11`, no `wayland`. `--nested` doesn't exist
  in the option table at all; `--devkit` does, and it compiles straight to
  `create_headless_backend()` / `META_BACKEND_NATIVE_MODE_HEADLESS`
  (`src/core/meta-context-main.c:236-278`) — the **native (DRM/KMS)
  backend run in headless mode**, not a backend that connects as a Wayland
  client to a host compositor.
- At `48.7` (what Fedora 42 actually has installed today — `rpm -q
  mutter` → `mutter-48.7-1.fc42.x86_64`), `--nested` still exists in the
  option table (`src/core/meta-context-main.c:664-666`) and still maps to
  a real backend — but it's `META_TYPE_BACKEND_X11_NESTED`
  (`meta-context-main.c:459-462,513-514`), built from
  `src/backends/x11/nested/meta-backend-x11-nested.c` — an **X11 (XCB)
  client of a host X server**, the Xephyr-style nested mode from GNOME's
  pre-Wayland-only era. Even at 48.7 there is no `src/backends/wayland/`
  directory — the Clutter Wayland-client backend that older `gnome-shell
  --nested --wayland` writeups describe (and that the roadmap's phrasing
  implicitly assumes, by analogy to wlroots) was already gone by this
  point. `docs/roadmap.md`'s own framing — "Mutter/GNOME — nested" as the
  third item in a list where wlroots and KWin get the same word — reads as
  though it inherited wlroots' shape without being checked against
  Mutter's actual backend history.

So there is no version of Mutter, old or current, where the adapter could
work the way the aquamarine and wlroots adapters do (teach a Wayland-client
backend to present via `wl_shm` against WSLg's dmabuf-less Weston). The
question the brief poses — "does it work against a host WITHOUT
`zwp_linux_dmabuf_v1`?" — has a different, better answer than "we'd need to
patch it": **it doesn't apply, because in every version worth building on,
Mutter is never a Wayland client of anything. It's a Wayland *server*.**

**The actual viable path is headless-native-backend + `gnome-remote-desktop`
+ RDP, bypassing WSLg's Weston pipeline entirely** — not nesting inside it.
Windows' RDP client (`mstsc`, or a FreeRDP-based one) connects straight to
a `gnome-remote-desktop-headless` RDP listener Mutter's own session exposes,
independent of WSLg's own RDP relay to Weston. This is not a novel idea
this research invented: a working, documented, if experimental, third-party
project already does exactly this —
**[techneut92/wsl-gnome-rdp-installer](https://github.com/techneut92/wsl-gnome-rdp-installer)**
(accessed 2026-08-11) — see §4 and §9.

**GPU answer, since it's the differentiator question (§2 in the brief):**
because Mutter is a server, not a client, the entire "GPU-rendered,
shm-presented" problem class that drove aquamarine's A5 and the wlroots
adapter's §2 patch **does not exist for this adapter**. Mutter's headless
native backend already renders through the exact same GBM/EGL/DRM-render-node
stack this project's own d3d12 story is built on
(`architecture.md`'s "vgem allocator + d3d12 renderer split"), and
third-party evidence (§4) confirms it works today, unpatched, getting real
GL 4.6 against the host GPU via `GALLIUM_DRIVER=d3d12`. **Patch-scope
estimate for the whole adapter: zero Mutter/GNOME Shell/gnome-remote-desktop
patches.** This is a pure integration-and-packaging adapter, architecturally
cleaner than both aquamarine (21 patches) and the wlroots GPU path
(3-5 patches) — but its *shape* (an RDP-server launcher, not a
Wayland-socket launcher) is different enough from every other adapter that
almost none of the existing launcher/rig code transfers directly. The
remaining real limitation — RDP video *encode* running CPU-only under WSL2
— is shared with WSLg's own stock Weston/RDP relay (WSLg has never had a
real hardware video-encode DRM node either), not something specific to this
adapter to fix.

---

## 1. Nested mode today — reframed per §0

Covered above. To restate precisely against the brief's four sub-questions:

- **How is it launched, per current stable:** `--devkit --wayland` on
  gnome-shell/mutter ≥ 49 (`--nested` is gone from the CLI at this point;
  confirmed by web search — see §6 — and by source at `50.4` where the
  `nested` option and `META_TYPE_BACKEND_X11_NESTED` code path are both
  absent from `meta-context-main.c`). `--devkit` requires
  `HAVE_DEVKIT` (`src/core/meta-context-main.c:42,74,198,235-236,390-393,449`)
  — a meson build option, not universally compiled in.
- **What backend:** `META_BACKEND_NATIVE_MODE_HEADLESS`
  (`meta-context-main.c:248-278`) — the real DRM/KMS-capable native
  backend, just told `needs_outputs = FALSE`
  (`src/backends/native/meta-backend-native.c:253`) so it doesn't require
  a real display connector.
- **Does it work against a host without `zwp_linux_dmabuf_v1`:** not a
  meaningful question for this backend — it never connects to any host
  Wayland compositor at all. The relevant question is instead "can it get a
  DRM render node under WSL," answered in §2.
- **What renderer paths exist — cogl on GLES2? software?:** Cogl/Clutter
  in this backend has exactly two render-device implementations:
  - `MetaRenderDeviceGbm` (`src/backends/native/meta-render-device-gbm.c`)
    — real GBM-backed EGL/GLES3, used whenever a DRM render node is found
    (`meta-renderer-native.c:2144-2166`, `create_renderer_gpu_data`, not
    shown in full above but the caller of the surfaceless fallback).
  - `MetaRenderDeviceSurfaceless`
    (`src/backends/native/meta-render-device-surfaceless.c:35-48`) — EGL
    via `EGL_MESA_platform_surfaceless`, the **software fallback**, reached
    from `create_renderer_gpu_data_surfaceless()`
    (`meta-renderer-native.c:2085-2106`) only `if (!gpu_kms)`
    (`meta-renderer-native.c:2156-2157`) — i.e. exactly and only when zero
    usable DRM devices were found at startup. There is **no pixman-style
    pure-CPU-rasterizer path** the way wlroots has one — Cogl always wants
    a GL(ES) context; "software" here means llvmpipe/softpipe/swrast
    *behind* EGL, not a shm-only renderer. Mutter's own code explicitly
    detects this case: `meta-render-device.c` (`init_egl`, ~line 113-118)
    checks `GL_RENDERER` for an `llvmpipe`/`softpipe`/`swrast` prefix to
    set `is_hardware_rendering`, i.e. Mutter already knows how to tell the
    two cases apart and presumably feature-gates on it internally.
  - Device discovery for headless mode specifically asks for
    **render nodes** (`META_UDEV_DEVICE_TYPE_RENDER_NODE`,
    `meta-backend-native.c:682-685`), not primary/card nodes — matches
    `/dev/dri/renderD*`, not `/dev/dri/card*`. And critically, headless
    mode is exempted from the "no GPUs found" hard failure that every other
    mode hits (`meta-backend-native.c:737-743`): `if (!meta_backend_is_headless(...)
    && ... == 0) { error }` — headless with zero GPUs silently proceeds
    into the surfaceless/software path instead of failing to start.

---

## 2. GPU: can it render on GPU and present via shm — reframed, and already answered "yes, no patch"

There is no "present via shm" step in this architecture at all — nothing
plays the role aquamarine's A5 or the wlroots adapter's §2 patch play,
because Mutter never has to hand a buffer to a foreign compositor's
`wl_shm`/`zwp_linux_dmabuf_v1` implementation. Its own compositor *is* the
thing that would receive such a buffer (from its own Xwayland or native
Wayland clients), and Mutter's native backend supports dmabuf natively —
it's the GBM/DRM-render-node path just described in §1, the same
allocator/renderer split this project already runs
(vgem device, d3d12 gallium driver).

**Independent confirmation this actually works under WSL2, not just
architecturally plausible:**
[techneut92/wsl-gnome-rdp-installer](https://github.com/techneut92/wsl-gnome-rdp-installer)
(accessed 2026-08-11, via WebFetch) documents, with specifics:

- `GALLIUM_DRIVER=d3d12` routes Mutter's own EGL context through DXG to the
  host GPU, verified against real hardware at **GL 4.6** — i.e.
  hardware-accelerated *compositing* inside the headless Mutter session
  works today, unpatched, on the exact driver stack `architecture.md`
  already documents for this project.
- A documented Intel-Meteor-Lake fallback path (`GALLIUM_DRIVER=llvmpipe`)
  exists for GPUs where d3d12 causes black-screen RDP issues — a
  driver-quality caveat, not an architectural one.
- The one real gap: **RDP video encode is CPU-only.** The installer's own
  words: `"gnome-remote-desktop requires a non-NULL DRM render-node string
  from EGL, but /dev/dri doesn't exist on WSL2 distros"` by default (this
  project's launcher already solves the "doesn't exist" half via the vgem
  modprobe step, `architecture.md` line 16/23) — but even with a vgem
  render node present, encode stays software: `"Not GPU acceleration. VGEM
  is a virtual driver — apps using it still render via llvmpipe (CPU)."`
  This is encode-specific (RemoteFX/AVC bitstream generation), separate
  from the compositing step that *is* GPU-accelerated, and it's a
  limitation WSLg's own stock Weston/RDP relay shares — WSL2 has never
  exposed a real hardware video-encode DRM node to any guest process,
  ours or Microsoft's own.

**Patch-scope estimate: zero.** No Mutter, GNOME Shell, or
gnome-remote-desktop source changes are needed for GPU-accelerated
compositing to work — this is confirmed both by reading the source (§1)
and by third-party runtime evidence (this section). The adapter's entire
GPU story is launcher/env-var integration (`GALLIUM_DRIVER=d3d12`,
`WLR_RENDER_DRM_DEVICE`-equivalent pointing at the vgem node), not a patch
series.

---

## 3. Protocol strictness (the brief's A6 checklist) — structurally doesn't exist here

Attach-before-configure, 0x0 configures, mandatory-size handling, and
resize tracking are all properties of an `xdg_surface`/`xdg_toplevel`
**client-side configure handshake** — something a Wayland *client*
negotiates with its compositor. Mutter, in the headless architecture that's
actually viable (§0), is never a Wayland client of WSLg's Weston. Its
"monitors" are virtual monitors it creates for itself
(`meta_virtual_monitor_info_new_simple(width, height, ...)`,
`src/backends/meta-virtual-monitor.c:114-127`), sized by whatever the
launcher/session-setup script tells it to via
`org.gnome.Mutter.DisplayConfig`'s `ApplyMonitorsConfig` method
(`data/dbus-interfaces/org.gnome.Mutter.DisplayConfig.xml:526`) — a
D-Bus call this project's own code would make, with numbers it already
sources from `EnumDisplaySettings` (`architecture.md`'s launcher step 5),
not a handshake Mutter has to survive against a possibly-hostile host
compositor. **Resize tracking during a live session** is instead whatever
the RDP client negotiates over the RDP protocol itself (`mstsc /multimon`,
dynamic resolution/display-update PDUs) — a mature, protocol-native
mechanism neither WSLg's Weston nor this project has to hand-build, unlike
the whole class of problem aquamarine's A6 exists to solve.

**Net: no A6-shaped patch, and no A6-shaped *problem*, for this adapter at
all.** This is the cleanest answer of any adapter surveyed so far
(compare: wlroots needed no patch here because upstream had already solved
it generically for a Wayland-client backend; Mutter needs no patch here
because the whole protocol class isn't in its integration surface).

---

## 4. Full-session viability

**`--devkit` is a developer tool, not a session, and the brief's framing
("gnome-shell nested historically = dev tool, fixed size, no fullscreen")
undersells how far that's gone — it's now actively regressed, not just
limited:**

- GNOME's own docs describe `--devkit` as displayed through "a dedicated
  GTK Devkit application," reached via
  [github.com/GNOME/mutter/blob/main/doc/building-and-running.md](https://github.com/GNOME/mutter/blob/main/doc/building-and-running.md)
  (accessed 2026-08-11) — confirmed by source: `meta-mdk.c`'s
  `maybe_launch_devkit()` (`src/core/meta-mdk.c:103-162`) spawns a
  separate `mutter-devkit` binary
  (`MUTTER_LIBEXECDIR "/mutter-devkit"`, `meta-mdk.c:36-37`) as a
  **RemoteDesktop/ScreenCast client** — it only launches once both
  `remote_desktop` and `screen_cast` report `"enabled"`
  (`meta-mdk.c:115-117,245-253`), i.e. it's a PipeWire-screencast viewer
  over D-Bus, structurally identical in kind to a third-party RDP/VNC
  client, just packaged as the reference implementation.
- **[Mutter GitLab #4159 "--devkit does not open any window"](https://gitlab.gnome.org/GNOME/mutter/-/work_items/4159)**
  (accessed 2026-08-11 via WebFetch) — open, unresolved: a contributor
  reports the devkit viewer simply fails to display anything, referencing
  an even earlier dropped `--sdk` flag the currently-documented workflow
  replaced. The reference dev workflow for the thing the roadmap wanted to
  use is itself currently broken upstream.
- **[GNOME 49 developer release notes](https://release.gnome.org/49/developers/)**
  and multiple corroborating sources (gjs.guide's extension-porting guide,
  a Reddit-adjacent GitHub gist comment cited in the prior-art survey)
  confirm `--nested` is gone as of GNOME 49, and a WebSearch snippet
  (`"GNOME 49 removed --nested so configuration overrides starting
  gnome-shell with an invalid parameter don't work on Ubuntu-26.04"`)
  shows this is already breaking downstream distro tooling that hadn't
  caught up.

**The real full-session path — headless + `gnome-remote-desktop` — is not
a workaround, it's GNOME's own documented production feature**, covered in
depth by a three-part SUSE blog series ("Headless remote sessions in GNOME,"
suse.com/c/, accessed 2026-08-11) and Red Hat's own RHEL 10 admin docs. Key
facts, cross-checked against source:

- **systemd is a hard requirement.** `gnome-remote-desktop-headless.service`
  is a `systemctl --user enable --now` unit (confirmed by GNOME Discourse
  threads and by techneut92's installer, which gates on `/etc/wsl.conf`
  having `systemd=true` for Fedora 40+/Ubuntu 24.04+/Debian 13+ WSL2
  distros). This is a **new** hard dependency this project's Hyprland
  adapter does not have — `architecture.md`'s launcher makes no mention of
  systemd anywhere, and Hyprland itself has no systemd requirement.
  WSL2's native `systemd=true` support (shipped ~2022) makes this
  achievable without the `genie`-namespace hack Will Thompson needed in
  2021 (`blogs.gnome.org/wjjt/2021/11/16/`, accessed 2026-08-11) — but it
  is still a `/etc/wsl.conf` edit the user has to make, matching this
  project's existing pattern of documented-not-scripted host changes
  (the vgem modprobe precedent, `architecture.md` line 23).
- **No fixed-size/no-fullscreen limitation applies to the RDP path at
  all** — virtual monitors are sized arbitrarily
  (`meta_virtual_monitor_info_new_simple`, §3), and RDP's own protocol
  handles fullscreen/resize/multi-monitor natively on the client side
  (`mstsc /multimon`, `/f`). This is a strictly better full-session story
  than any nested-Wayland-compositor pattern, on this one axis.
  Confirmed working end-to-end (headless GNOME session, real GPU
  compositing, RDP client connecting from the Windows host) by
  techneut92's installer, albeit self-described as `"⚠️ Experimental...
  stitches together gnome-shell-headless, gnome-remote-desktop, mutter's
  Xwayland, WSLg's quirks, and several systemd workarounds for upstream
  bugs,"` 0 stars/forks, 71 commits, no clipboard or Super-key handling
  documented at all.
- **One WSLg-specific blocker from the historical nested-X11 attempts is
  already solved by this project's existing launcher, for free:** Will
  Thompson's 2021 writeup names `/tmp/.X11-unix` being a WSLg symlink
  rather than a real directory (required to have the sticky bit set for
  Xwayland to initialize) as a concrete blocker he hit. `architecture.md`'s
  launcher step 3 — "Ensures `/tmp/.X11-unix` is a real directory and
  bind-mounts it" — already exists for the Hyprland adapter and would
  carry over unchanged. Worth noting as one of vanishingly few pieces of
  actual carry-over between this adapter and the existing one, given how
  different the rest of the integration shape is.

---

## 5. Integration deltas — the launcher's shape changes, not just its config

This is the section where the "family groundwork" pattern from the wlroots
doc (launcher env-var swap, config-format swap, same skeleton) breaks down
most: this adapter's launcher is closer to "start an RDP server and point a
client at it" than "start a Wayland-socket-serving compositor," so most of
`architecture.md`'s 9 launcher steps don't have a clean 1:1 analog.

- **Launcher shape:** no `WAYLAND_DISPLAY` refuse-to-start check (Mutter
  isn't consuming WSLg's socket at all in this architecture); no vgem
  concern *for presentation* (only for the compositing GPU path, §2); no
  `/tmp/.X11-unix` bind-mount concern for *WSLg's* Xwayland (irrelevant —
  Mutter spawns and owns its own Xwayland, §6) but the historical blocker
  it *would* have hit without that step is already handled (§4, last
  bullet). New steps with no existing analog: enable/verify
  `systemd=true`, `grdctl --headless rdp set-tls-cert/set-tls-key` and
  `set-credentials` (TLS cert + system-level RDP credential setup, per
  GNOME Discourse and the SUSE blog series), `systemctl --user enable --now
  gnome-remote-desktop-headless.service` (+ a `gnome-shell-headless.service`
  or equivalent `dbus-run-session gnome-shell --headless` invocation), then
  hand off to a Windows-side RDP client instead of exec'ing the compositor
  directly the way step 9 (`start-hyprland`) does today.
- **Keymap:** the direct injection point is
  `org.gnome.Mutter.RemoteDesktop`'s `SetKeymap` D-Bus method
  (`data/dbus-interfaces/org.gnome.Mutter.RemoteDesktop.xml:394-434`,
  `KeymapCapabilities` property at line 391) — it accepts a compiled XKB
  keymap directly over the same D-Bus session used for input injection,
  a cleaner and more precisely-scoped hook than wlroots' `input * xkb_file
  <path>` config line or Hyprland's `kb_file` (config-file-based, applies
  compositor-wide at start). Confirmed as a real, documented method in the
  interface XML, not inferred — but whether it's *actually* the right hook
  versus letting FreeRDP's own client-side keyboard-layout negotiation
  drive it is untested here and would need a real RDP-client round-trip to
  settle, not just reading the D-Bus schema.
- **Super-key handling:** reframed entirely. The existing `super-router`
  Windows companion component (`architecture.md`'s "Windows companion"
  section) routes the physical Windows key into the WSL Wayland session
  instead of opening the Start menu — a job that only makes sense when
  Windows' *own* input pipeline is what's intercepting the key before a
  WSLg-hosted Wayland client ever sees it. In the RDP architecture, Win-key
  delivery is instead a property of **whichever RDP client is used**:
  `mstsc` is well-documented to eat the Windows key by design (unrelated
  to WSLg or this project); FreeRDP-based clients can be configured to
  forward it. This makes `super-router`'s relevance to this adapter an
  open question, not a known-good carry-over — worth its own investigation
  task rather than assuming the existing component just works here.
- **Monitor sizing:** `org.gnome.Mutter.DisplayConfig`'s
  `ApplyMonitorsConfig` method
  (`data/dbus-interfaces/org.gnome.Mutter.DisplayConfig.xml:526`, alongside
  `GetCurrentState` at line 474) is the direct analog of a generated
  `monitor=`/`output ... mode ...` config line — same
  `EnumDisplaySettings`-sourced numbers (`architecture.md` launcher step 5),
  fed through a D-Bus call instead of a config file, or via virtual-monitor
  creation through the RemoteDesktop/ScreenCast API before a client ever
  connects.
- **Clipboard — a real opportunity, not yet a confirmed one.**
  `org.gnome.Mutter.RemoteDesktop` ships `EnableClipboard`,
  `DisableClipboard`, `SetSelection`, `SelectionRead`, `SelectionWrite`,
  `SelectionWriteDone` (`RemoteDesktop.xml:235-308`) — i.e.
  gnome-remote-desktop has a real, RDP-native (cliprdr-channel) clipboard
  bridge built in, at least at the API-surface level. This is a
  meaningfully different, and potentially much simpler, foundation than
  this project's hand-built clipboard bridge (`architecture.md`'s
  consent-laws section: directional echo-suppression by time, `flock`,
  per-watcher process groups, `wait -n` reaping). **But every piece of
  third-party prior art that actually tried this (techneut92's installer,
  Will Thompson's 2021 attempt, the broader survey's GNOME entries) reports
  clipboard as unsolved, absent, or undocumented** — API existence in the
  D-Bus schema is not the same as a working bridge, and this needs a real
  golden-device test before it changes any design decision, especially
  against this project's own consent laws (a different trust boundary:
  RDP-client-negotiated clipboard redirection vs. this project's own
  directional/time-based bridge design) — flagged, not resolved, here.

---

## 6. Xwayland spawn args controllability — a real gap, but the reason H3 exists doesn't apply

Confirmed by source at `50.4`, `src/wayland/meta-xwayland.c:875-895`: a
fixed argv, no options-struct field for anything like `-shm`:

```c
args[i++] = XWAYLAND_PATH;
args[i++] = manager->public_connection.name;
args[i++] = "-rootless";
args[i++] = "-noreset";
args[i++] = "-accessx";
args[i++] = "-core";
args[i++] = "-auth";
args[i++] = manager->auth_file;
args[i++] = XWAYLAND_LISTENFD; args[i++] = "4";
args[i++] = XWAYLAND_LISTENFD; args[i++] = "5";
args[i++] = "-displayfd"; args[i++] = "6";
/* -initfd or a third -listenfd, plus optional -terminate/-enable-ei-portal
   and per-extension -extension/+extension flags */
```

Same class of gap as wlroots' §8 finding (H3's own approach: unconditional
`-shm`) — no public knob to add one. **But the reason H3/A-series patches
exist for aquamarine and wlroots doesn't hold here.** This Xwayland is
handed `WAYLAND_SOCKET=3` over an fd
(`g_subprocess_launcher_setenv(launcher, "WAYLAND_SOCKET", "3", TRUE)`,
`meta-xwayland.c:870`, with the actual socket fd passed via
`g_subprocess_launcher_take_fd(..., 3)` at line 859-860) — it connects to
**Mutter's own internal Wayland compositor**, the same process tree, not
across the host boundary that lacks `zwp_linux_dmabuf_v1`. Mutter's own
Wayland compositor implements dmabuf natively (it's the GBM/DRM-backed
native backend from §1-§2) — so Xwayland's default GLAMOR/DRI3
dmabuf-import path has a real dmabuf-capable server on the other end and
should work unpatched. **No H3-equivalent patch is needed** — flagged as a
real difference from every prior adapter surveyed, not just asserted by
analogy.

---

## 7. Rig compatibility — the existing rig doesn't test this adapter's actual surface; it needs to be inverted

The parity rig's contract (`tools/parity-rig/rig.sh`, per the wlroots
adapter doc's own description) is: **serve** a Wayland socket honoring
`WAYLAND_DISPLAY`, advertising `wl_compositor`/`wl_shm`/`xdg_wm_base`, never
`zwp_linux_dmabuf_v1`, and wait for a client to connect. This adapter's
integration point never connects to any Wayland socket the rig would serve
— per §0, Mutter here is a Wayland/RDP **server**, not a client of
anything external. A `run-mutter.sh` in the existing rig shape would test
nothing real about this adapter.

What a real test harness would need instead: launch
`gnome-shell --headless` (or the full `gnome-shell-headless.service` +
`gnome-remote-desktop-headless.service` pair) under `dbus-run-session`,
then **connect to it as an RDP client** and assert on the resulting
session — inverted roles from every other adapter's rig. This project's
own machine-constraints memory notes the parity rig was recently upgraded
specifically with real `weston` and `freerdp`/`xfreerdp` installed via
`sudo dnf` (`weston 14 + freerdp`, added so the rig can run
`weston-RDP+xfreerdp` matching "the brief's exact transport") — `xfreerdp`
is exactly the client-side tool a Mutter-adapter test would need, though
it would be driving it in the opposite direction (as a test client against
our own RDP server, not verifying WSLg's Weston-RDP path). No existing rig
script needs to change to make this possible in principle — the
ingredients (`xfreerdp`) are already on this machine — but the actual test
script would be new, shaped more like "start a server, drive it with a
client, assert over `grdctl`/D-Bus" than like `run-hyprland.sh`/
`run-sway.sh`'s "serve a socket, watch a client attach."

---

## 8. Versions/packaging

- **Upstream stable:** mutter/gnome-shell `50.4` (GNOME 50 "Tokyo",
  released **2026-03-18** per
  [Phoronix](https://www.phoronix.com/news/GNOME-50-Released) and
  [9to5Linux](https://9to5linux.com/gnome-50-desktop-environment-enters-public-beta-testing-with-more-new-features)
  — both accessed 2026-08-11); this is the release that **dropped X11
  session support entirely**
  ([Tux Machines, "GNOME 50 Ends the X11 Era After Decades"](https://news.tuxmachines.org/n/2025/11/07/GNOME_50_Ends_the_X11_Era_After_Decades.shtml),
  accessed 2026-08-11). Trunk is already `51.beta`/`51.alpha` per the git
  tags read directly (`meson.build:2` on trunk: `version: '51.beta'`).
- **`--nested`/`--devkit` transition:** GNOME 49 (released ~September
  2025 per GNOME's usual cadence, one cycle before 50) is where `--nested`
  was removed from gnome-shell's own CLI and `--devkit` introduced as its
  replacement, per
  [GNOME 49 developer release notes](https://release.gnome.org/49/developers/)
  and corroborating community sources (accessed 2026-08-11).
- **Fedora packaging (this machine, `dnf repoquery` + `rpm -q`):**
  `mutter-48.7-1.fc42.x86_64` / `gnome-shell-48.7-3.fc42.x86_64` installed,
  `48.8-1.fc42` available in updates. **Two full stable series behind
  upstream** (48 vs 50) — a materially bigger gap than the "one minor
  behind" this project already navigates for wlroots/sway (`0.19.2` vs
  `0.20.2`). This is not a version-pin inconvenience so much as a genuine
  fork in the adapter's design: **Fedora 42's actual installed mutter
  (48.7) still has `--nested`/`META_TYPE_BACKEND_X11_NESTED` compiled in**
  (confirmed by source read, §0/§1) — a real, if legacy and
  soon-to-be-fully-removed, X11-nested mode that connects as an XCB client
  to a host X server (WSLg's own Xwayland, reachable via `DISPLAY`, would
  be that host). This was **not evaluated end-to-end** in this pass (out
  of scope for the time available — flagged as a genuine open question,
  not dismissed): it is the one thing in this whole research pass that
  *could* resemble the roadmap's original "nested" mental model, but (a)
  it's X11, not Wayland — a different protocol boundary than every other
  adapter in this project, with its own X11-vs-WSLg's-Xwayland questions
  this research didn't chase, (b) it's already deprecated upstream and
  gone by GNOME 49, so building on it commits to a shrinking target, and
  (c) every piece of prior art that tried nested-X11-under-WSLg (Will
  Thompson's 2021 attempt, §4) reports it as unstable ("would display just
  a few frames and then hang"). **Recommendation: do not build the
  adapter around `--nested`/X11-nested even though it's technically present
  on Fedora 42 today** — the headless+RDP path (§0, §4) is both the
  forward-looking one and the one with working (if experimental)
  third-party prior art; X11-nested is a dead end this research
  deliberately didn't spend more budget chasing once the tag/removal
  timeline was clear.
- **Packaging strategy implication:** because the whole GPU/protocol story
  (§2, §3) needs **zero patches to Mutter, GNOME Shell, or
  gnome-remote-desktop**, this adapter — unlike aquamarine (patched) and
  the wlroots GPU path (patched) — could ship as **pure integration
  against Fedora's stock packages**, once Fedora catches up to a GNOME
  release that has `gnome-remote-desktop-headless.service` in a working
  state (this needs a version check this research didn't run — Fedora
  42's `gnome-remote-desktop` package version and whether the headless
  service unit is present is an open item for whoever picks up the actual
  adapter task). No COPR build of a patched compositor is anticipated for
  this adapter, a first among the three families researched so far.

---

## 9. Source sweep — GNOME GitLab, GitHub, Reddit

**GNOME GitLab (`gitlab.gnome.org/GNOME/mutter`):** direct searches
(`site:gitlab.gnome.org mutter issue WSL OR WSLg`, accessed 2026-08-11)
surface **no mutter-specific WSL/WSLg engineering issue** — the only
WSLg-adjacent GitLab hit anywhere in GNOME's tracker remains the
prior-art survey's already-noted `GNOME/gimp` #7477 (a GIMP bug citing
WSLg as a possible confound, not a Mutter issue). This matches and
reconfirms the prior-art survey's §3 finding: **zero upstream Mutter
engagement with WSL/WSLg, positive or negative.** One tangentially
relevant, actually-open item found this pass:
**[Mutter GitLab #2087, "Roadmap"](https://gitlab.gnome.org/GNOME/mutter/-/issues/2087)**
(accessed 2026-08-11) lists an unfinished ("hybrid headless/headfull")
roadmap item — a session transitioning between headless and a real
display — linked to a gnome-remote-desktop GitHub issue; relevant context
for how actively this exact backend mode is still being developed
upstream, but not WSL-specific and not close to done.

**GitHub:** beyond the prior-art survey's already-catalogued tdcosta100,
wjt, and b23prodtm gists/repos, this pass found one genuinely new,
directly on-topic artifact:
**[techneut92/wsl-gnome-rdp-installer](https://github.com/techneut92/wsl-gnome-rdp-installer)**
(accessed 2026-08-11) — covered in depth in §0/§2/§4/§5. A second
WebSearch pass for newer 2026 activity surfaced nothing beyond this and
the already-known gists — no additional prior art found.

**Reddit, per the brief's Apify instructions:** ran
`trudax/reddit-scraper-lite` with `searches: ["GNOME WSL2", "mutter
WSLg"]`, `searchPosts: true`, `maxItems: 25` (run ID `18PVOFnJiTHTMTz4j`,
succeeded, 10 items returned, 2026-08-11). **Unlike the prior-art survey's
experience, this tool reached Reddit fine** (no access-blocked failures) —
but **none of the 10 results were on-topic**: the two search terms
matched broadly on generic WSL2/GNOME-adjacent posts (distro-switching
threads, hardware bring-up logs, an Azure tooling post, a terminal-BiDi
tool announcement) rather than anything about running a full GNOME session
under WSLg. Titles/subreddits for the record: `r/linuxsucks101` (Wayland
fragmentation meme post), `r/cachyos` (a Windows-to-Linux switch story
mentioning WSL2 only as prior context), `r/linuxquestions` ×2 (MongoDB
install issue on Fedora GNOME; Fedora-vs-Kubuntu switching advice, both
only mentioning WSL2 as the poster's background), `r/thinkpad` ×2
(hardware-purchase and hardware-pairing posts), `r/ClaudeCode` (a terminal
BiDi-rendering tool for Claude Code that happens to patch around a WSLg
quirk unrelated to compositors), `r/snapdragon` (ARM Linux bring-up using
WSL2 only as a kernel-compile host), `r/AZURE` (a dev-environment
installer script), `r/Thermalright` (LCD-cooler control software). **Net:
Reddit coverage for this specific topic (full GNOME session under WSLg)
remains effectively empty** — not because the tool couldn't reach Reddit
(it could, this time), but because the actual discussion doesn't appear
to exist there under these search terms. This is a different, weaker
conclusion than the prior-art survey's "tool-blocked" finding for
Hyprland/wlroots — here it's "searched successfully, found nothing
on-topic," which is still not proof of true absence (different search
terms or a longer crawl might surface something), but it's a real,
receipted null result rather than an unreachable one.

---

## Proposed task breakdown for a Mutter/GNOME adapter plan

Ordering mirrors dependency shape; task numbers are suggestions, not
commitments. Unlike the wlroots doc's breakdown, this one front-loads a
research/decision task because the launcher shape itself is still an open
design question, not just a config-format swap.

1. **Golden-device spike: headless Mutter + GRD, minimal.** Before any
   integration-layer code: on the actual Windows/WSL2 golden device
   (per this project's own established practice for vgem/d3d12 checks),
   enable `systemd=true`, install `gnome-remote-desktop`, run
   `gnome-shell --headless` under `dbus-run-session`, configure
   `grdctl --headless rdp set-tls-cert/set-tls-key/set-credentials`,
   start the headless RDP service, and connect with `mstsc` or `xfreerdp`
   from Windows. This is the single highest-value, cheapest task — it
   either confirms §0's whole thesis on real hardware or falsifies it
   before any further design work, and techneut92's installer (§4) is a
   directly reusable reference/starting point, not something to build from
   scratch.
2. **Fedora package version audit.** Check Fedora 42's actual
   `gnome-remote-desktop` version and whether `gnome-remote-desktop-headless.service`
   exists and works as documented (§8's flagged open item) — this gates
   whether task 1 can even be attempted against stock packages or needs a
   COPR/manual build of a newer `gnome-remote-desktop`.
3. **Launcher variant — RDP-server shape.** A structurally new launcher
   (§5), not a config-format variant of the existing one: systemd/GRD
   service orchestration, TLS cert generation, `EnumDisplaySettings` →
   `ApplyMonitorsConfig` D-Bus wiring, keymap → `SetKeymap` D-Bus wiring,
   and a decision on which RDP client the Windows companion launches
   (`mstsc` vs. a FreeRDP-based one, driven partly by task 4's findings).
4. **Super-key investigation.** Determine whether `super-router` is
   relevant at all to this adapter, or whether Win-key delivery has to be
   solved at the RDP-client-choice level instead (§5) — a genuinely open
   question, not a known carry-over, worth resolving before committing to
   a specific RDP client.
5. **Clipboard feasibility spike.** Test `EnableClipboard`/`SetSelection`/
   `SelectionRead`/`SelectionWrite` (§5) end-to-end against a real RDP
   client's cliprdr support, specifically checking it against this
   project's existing consent-laws memory (layered opt-in, nothing
   resident without an explicit act) before treating it as a drop-in
   replacement for the hand-built bridge — every piece of prior art found
   report this area as unsolved, so budget for it not working cleanly.
6. **Xwayland/X11-app verification.** Confirm §6's "no H3-equivalent
   patch needed" claim against a real X11 app running inside the headless
   session (GLAMOR/DRI3 through Mutter's own dmabuf-capable compositor) —
   source-level confidence is high but this wasn't runtime-verified in
   this pass.
7. **Rig — inverted harness.** A new test script (§7) that starts a
   headless Mutter+GRD session and drives it with `xfreerdp` (already
   installed on this machine per the memory note), rather than adapting
   the existing socket-serving rig scripts.
8. **Docs + packaging decision.** Record the "zero compositor patches,
   pure integration, but launcher shape is fundamentally different from
   every prior adapter" finding, and formally close the X11-nested
   (`--nested` on Fedora's 48.7) dead end from §8 so a future contributor
   doesn't rediscover and re-evaluate it from scratch.

Everything above assumes the headless+RDP architecture from §0.
**If task 1's golden-device spike falsifies it** (e.g. GRD's headless mode
turns out to be as broken under WSL2 specifically as `--devkit`'s viewer
is broken in general, per GitLab #4159), the fallback would be
Fedora 42's still-present X11-nested backend (§8) as a legacy, X11-only,
likely-fragile stopgap — not recommended as a starting point, but the one
other technically-real option this research surfaced.
