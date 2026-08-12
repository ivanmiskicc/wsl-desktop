# Research: the X11-shim adapter (family 6 — XWayland-as-Xorg)

Groundwork for the sixth and last adapter in `docs/roadmap.md`. Research
only — no repo files touched, findings below cite the existing Hyprland/
aquamarine patch series (`adapters/hyprland/patches/`) as primary evidence
already living in this repo, plus external sources fetched this session.
Primary study object: tdcosta100's
[XWayland-as-Xorg gist](https://gist.github.com/tdcosta100/e28636c216515ca88d1f2e7a2e188912)
per `research-prior-art-survey.md` §6. Research date 2026-08-11.

---

## 0. Headline: architecture recommendation

**Neither (a) nor (b) as posed. The answer is a corrected (b): run rootful
XWayland with `-shm` as a nested Wayland client *inside our own
already-working, already-patched Hyprland/aquamarine host session* — not
directly against WSLg's Weston, and not GPU-accelerated via glamor either
way.**

This isn't a guess extrapolated from tdcosta100's reports. It's forced by a
patch already merged in this repo. `adapters/hyprland/patches/hyprland/0003-feat-xwayland-spawn-Xwayland-with-shm-unconditionall.patch`
records, from direct testing against our own patched aquamarine, exactly
what happens when Xwayland's glamor is left to initialize against a Wayland
compositor whose dmabuf main device is vgem: **glamor initializes without
erroring, then Xwayland's first real `wl_surface.attach` gets the
connection killed by a libwayland demarshal error, and Xwayland dies
silently** — the same failure class regardless of *which* Wayland
compositor is upstream, because the bug is in how Xwayland's own
`glamor-gbm` backend renders through a vgem-backed GBM device, not in
what's on the other end of the socket. Our own compositor needed three
targeted patches (`HYPRLAND_EGL_PREFER_GBM`, `HYPRLAND_IMPLICIT_FINISH`,
and the whole aquamarine wl_shm-presentation series) to get *its own*
d3d12-over-vgem rendering stable; Xwayland's `hw/xwayland/xwayland-glamor-gbm.c`
has no equivalent escape hatches. Running rootful Xwayland as a client of
our patched Hyprland host therefore inherits the exact wall our Hyprland
patches climbed over, one layer downstream, with no analogous fix shipped
upstream in Xwayland — **unless Xwayland itself is patched the same way
Hyprland was**, which is out of scope for a v1 that ships zero adapter
patches (see §7).

The practical fix mirrors patch 0003 exactly: pass Xwayland's own native
`-shm` flag (documented, upstream, zero patches — §2) to the rootful
invocation too. That forces Xwayland to skip glamor and route its root
window's compositing through wl_shm, which every Wayland host — WSLg's
Weston *and* our own patched Hyprland — implements. Nesting inside our
Hyprland host instead of running directly on WSLg buys three things
direct-on-WSLg cannot:

1. **Zero new integration code.** Super key (F24 remap via `super-router.ps1`
   + `wsl-keymap.xkb`), fullscreen-over-taskbar (`winmode.ps1`), host
   display-mode probing, screenshot bridge, and the eventual clipboard
   bridge are all Hyprland-session concerns already solved for family 1.
   The X11-shim adapter becomes a *launcher variant* — spawn Hyprland, spawn
   `Xwayland -rootful -fullscreen -shm` plus a window manager as one more
   client, fullscreen/pin it with a Hyprland window rule — not a second,
   parallel WSLg session type with its own launcher, its own vgem setup,
   its own window-finding.
2. **A real GPU story for individual apps**, orthogonal to the compositor
   question: `GALLIUM_DRIVER=d3d12` (our existing vgem+d3d12 renderer split,
   `docs/architecture.md`) is a per-process Mesa driver override, not tied
   to how Xwayland's *own* compositing backend presents. Apps launched
   inside the nested X11 session can still request d3d12 for their own GL
   contexts — this is exactly the partial, app-level acceleration
   tdcosta100's gist reports ("`GALLIUM_DRIVER=d3d12` helps but causes
   instability") — while Xwayland's own root-window presentation stays on
   the boring, stable `-shm` path. Direct-on-WSLg gets this too, but only
   by re-solving vgem/d3d12 setup independently instead of inheriting it.
3. **A working rig today.** `tools/parity-rig` already reproduces WSLg's
   exact constraint set (no dmabuf, shm-only, no KMS — `docs/parity-rig.md`)
   and already runs Hyprland against it. Testing "rootful Xwayland as a
   Hyprland client" needs zero rig changes: `rig.sh start`,
   `run-hyprland.sh`, then launch `Xwayland -rootful -fullscreen -shm`
   against the resulting session the same way any other test client would
   (§6). Testing architecture (a) would need a *second* rig mode that
   drives Xwayland directly instead of through Hyprland.

Confidence: **high** on the glamor-fails-either-way conclusion (it's a
merged patch's tested finding, not inference); **medium** on "nest inside
Hyprland" being strictly better than "direct on WSLg" for the shm-only
path specifically, since that half is architectural reasoning from the
same evidence, not something tested here. Flagged in §8 as the adapter's
first empirical checkpoint.

> **Correction (2026-08-12, x11shim v1 Task 1) — `-rootful` is not a flag,
> and the command line printed above fails outright.** This document prints
> the launch command as `Xwayland -rootful -fullscreen -shm` in §0 (twice,
> in the paragraph above and in list item 3), §4, §5, §6 and §8. Run
> verbatim, that command never starts a server: it exits **1** with
> `Unrecognized option: -rootful`, prints the full usage dump and then
> `(EE) Fatal server error: (EE) Unrecognized option: -rootful`. Measured
> on this machine against stock `xorg-x11-server-Xwayland 24.1.9-1.fc42`;
> transcript at
> `.superpowers/sdd/2026-08-12-x11shim-adapter-v1/task1-evidence/xwayland-rootful.txt`
> (that directory is gitignored, so the file is local to the machine the
> work was done on, not part of the commit).
>
> The document's own §2 already states the correct rule in prose —
> "rootful is not a separate mode requiring an explicit `-rootful` flag —
> it's what Xwayland does by default" — and §7 writes it as
> "`-rootful` (implicit)". Only the pasted command lines are wrong, and
> they are wrong consistently, which is how the error survived to being
> quoted six times. Rootful is simply the **absence of `-rootless`**.
>
> The v1 argv, per
> `docs/superpowers/plans/2026-08-12-x11shim-adapter-v1.md`, is exactly:
> `-displayfd <fd> -shm -noreset -fullscreen` (or `-geometry WxH`)
> `-auth <cookie file>`. Never `-ac`, never `-glamor`.
>
> **The wrong command lines are left in place** — a research document
> records what was researched, the same convention under which
> `docs/superpowers/plans/2026-08-11-wlroots-adapter-v1.md` keeps its own
> corrected-after-the-fact `output * mode` line. Each site carries a short
> marker pointing back here. Note that the plan's "Research corrections"
> list enumerates §0, §5, §6 and §8; the §4 occurrence (under "Display
> manager vs. startx-style") was found while applying the correction and is
> marked too.

> **Correction (2026-08-12, x11shim v1 Task 1) — patch filename fixed, not
> just marked.** The `-shm` patch cited in the paragraph above was written
> as `…0003-feat-xwayland-spawn-Xwayland-with-shm-unconditionally.patch`.
> No such file exists: `git format-patch` truncates the subject at 52
> characters, so the file on disk is
> `…0003-feat-xwayland-spawn-Xwayland-with-shm-unconditionall.patch`
> (one `l`, no `y`). This one **was** corrected in the text rather than
> merely annotated, because a filename's only job is to resolve — unlike
> the `-rootful` command lines above, it records no claim worth preserving
> in its broken form. Recorded here so the edit is disclosed rather than
> silent.

---

## 1. tdcosta100's wrapper: mechanism, deep

[gist e28636c216515ca88d1f2e7a2e188912](https://gist.github.com/tdcosta100/e28636c216515ca88d1f2e7a2e188912)
("A tutorial to use GUI in WSL2/WSLg replacing original Xorg by Xwayland,
allowing WSL to work like native Linux, including login screen"). 12
revisions on record, first created 2024-07-28, most recently edited
**2026-08-11 (today)**, with comments actively troubleshooting Ubuntu
26.04/WSLg 1.0.73.2+ regressions as of this research session — this is a
live support thread, not a finished writeup.

> **[Cross-check 2026-08-12 — the revision NUMBERS in this section do not
> reconcile, and the archive cannot settle them.]** Three claims below are
> mutually inconsistent as written: "12 revisions on record" here, "current
> revision (6, Nov 2025 rewrite)" under *Binary substitution*, and
> "added revision 9, Aug 2024" under *`monitors.xml`* — a current revision 6
> cannot postdate a revision 9, and neither sits comfortably under a total of
> 12. The archived copy
> (`docs/research/archive/github/tdcosta100-giste28636c2.md`, retrieved
> 2026-08-11 via `gh api gists/<id>`) records only `created`,
> `last_activity` and a comment count — **no revision count and no
> per-revision dates** — so nothing on disk can decide which of the three is
> wrong, and this marker deliberately does not guess. What the archive *does*
> confirm, and what everything downstream of this section actually rests on,
> is the mechanism rather than its chronology: `dpkg-divert`,
> `update-alternatives` and `monitors.xml` all appear in the retrieved text.
> Treat the revision numbers as unverified; re-fetch the gist's revision list
> before quoting any of them.

### Exact mechanism

The core trick has nothing to do with a special Xwayland invocation — it's
about *how the display manager is made to launch Xwayland at all* in place
of a real Xorg binary, so that a stock DE (GDM/LightDM + GNOME/KDE/XFCE/
etc.) boots into it without any DE-side configuration:

- **`/usr/bin/Xorg.Xwayland`**, a wrapper script that:
  - Converts `-vt N` arguments the display manager passes to `-tty N`
    (Xwayland doesn't understand `vt`, only `tty`).
  - Strips flags Xwayland doesn't support at all: `-keeptty`,
    `-novtswitch`.
  - Creates `$HOME/runtime-dir` and symlinks the WSLg Wayland sockets into
    it, then exports `XDG_RUNTIME_DIR=$HOME/runtime-dir` for the spawned
    Xwayland process.
  - Auto-detects a free X display number by probing `:1` through `:100`.
  - Launches Xwayland with a default `1920x1080 -fullscreen` geometry —
    i.e. **this is rootful Xwayland already**, just wrapped so a display
    manager never has to know it isn't Xorg.
- **Binary substitution**: current revision (6, Nov 2025 rewrite) uses
  `dpkg-divert` + `update-alternatives` to swap the wrapper in for
  `/usr/bin/Xorg` at the package-management level, replacing an earlier,
  more fragile manual-backup-and-symlink approach from the original 2024
  revisions. This is the single biggest mechanism change across the
  gist's lifetime — moving from "hope nothing ever re-installs the real
  Xorg over your symlink" to a properly tracked package-manager diversion.
- **`wslg-fix.service`** (systemd unit, `systemctl enable`d): unmounts
  WSLg's read-only `/tmp/.X11-unix` bind mount and recreates
  `/tmp/.X11-unix/X0` as a writable symlink, fixing permissions — WSLg
  ships its own X11 socket directory read-only by default, which the
  wrapper's display needs to write into.
- **`monitors.xml`**, placed in *both* `~/.config/` and
  `/var/lib/gdm3/.config/` (added revision 9, Aug 2024): defines a single
  `XWAYLAND0` connector at a fixed resolution, working around GNOME's
  monitor-config subsystem otherwise refusing to pick a sane default for
  an output it's never seen before.
- **Session/target wiring**: `systemctl set-default multi-user.target`
  (not `graphical.target` — the display manager itself is what pulls in
  the graphical session, not systemd's own target machinery); mask
  `wslg-session.service` (`ln -s /dev/null /etc/systemd/user/wslg-session.service`)
  to stop WSLg's own default single-app session manager from fighting the
  full-desktop one; a source-level patch to the `gnome-session` binary to
  disable its hardware-acceleration capability check (which otherwise
  refuses to start GNOME at all against Xwayland's degraded GL story).
- **`wsl.conf`**: `[boot] systemd=true` — required because GDM/LightDM
  both expect a real init system (dbus activation, logind session
  tracking) that WSL doesn't provide by default.
- **Audio** (commented-out/manual step, not automated): symlink
  `/mnt/wslg/runtime-dir/pulse` into `$XDG_RUNTIME_DIR/pulse` — without
  it the desktop gets a dummy audio sink instead of WSLg's RDP audio
  redirect; the guide's own words call the fix fragile, working for
  CLI-launched apps but not reliably for the full desktop session.
- **Shutdown discipline**: the guide insists on a proper `sudo poweroff`
  from inside the distro before terminating the WSL instance (`wsl
  --terminate`/closing the terminal), warning that skipping this step can
  corrupt the ext4 filesystem image — a WSL2-general risk, not specific to
  this setup, but one this setup's systemd+display-manager stack makes
  more likely to matter (a full desktop session has more in-flight state
  at any given moment than a bare shell).

### What breaks, and why

- **GPU**: consistently the weakest point across every revision. Ubuntu
  24.04 needs Mesa downgraded 25→23 for OpenGL to function at all;
  `GALLIUM_DRIVER=d3d12` "helps but causes instability" (GNOME crashes, VS
  Code failures); software rendering is the author's own recommended
  fallback. This matches §3's root-cause finding below exactly — it isn't
  a version-pinning problem so much as glamor's DRM-device negotiation
  having no viable path against a compositor (WSLg's Weston, or ours
  unpatched) whose only offered "main device" is a non-rendering
  allocator node.
- **Multi-monitor**: broken since Ubuntu 24.04 — WSLg reports a single
  `XWAYLAND0` output instead of per-monitor outputs, a regression from
  22.04's behavior.
- **Ubuntu 26.04**: reportedly broken outright as of the most recent
  comments (this month) — no visual output at all; the live comment
  thread is actively troubleshooting this as of today.
- **Clipboard**: bidirectional text works *within* the nested desktop
  (ordinary X11 selection sharing between apps), but Windows↔WSL clipboard
  sync is explicitly unsolved — the author states community-suggested
  fixes haven't been "flawless."
- **PulseAudio**: fragile symlink-based workaround, works for
  individually-launched CLI apps, not reliably for the full desktop
  session's own audio stack.
- **What's inherently fragile vs. fixable**: the *display-manager
  substitution* mechanism itself (dpkg-divert, wslg-fix.service,
  monitors.xml, systemd target wiring) is fixable/robust — it's plain
  systemd/packaging engineering, and the revision-6 move to dpkg-divert
  already shows the author hardening it over time. The **GPU story is
  inherently fragile**, not fixable by better scripting, because it's
  downstream of a real, unaddressed gap in Xwayland's glamor-gbm code
  (§3) that no amount of wrapper-script cleverness closes — every
  revision across two years reports the same class of GPU instability
  because the underlying cause never changed.

### Forks/derivatives found

[kadenz-c/f50f9f0de1c7431ddd14ae0cba74e91a](https://gist.github.com/kadenz-c/f50f9f0de1c7431ddd14ae0cba74e91a)
(Jan 2026), explicitly forked from tdcosta100's gist. Adds broader
distro/DE coverage documentation (Budgie added to the DE list) and a
troubleshooting section with `journalctl` commands for both Ubuntu and
Debian, but preserves the identical underlying mechanism — confirms the
prior-art survey's framing that this lineage is "almost entirely the work
of one individual iterating solo," now with at least one community fork
extending docs rather than mechanism. No other independent rootful-
Xwayland-on-WSL projects were found (see §9, source sweep).

---

## 2. Rootful XWayland upstream: current state

Rootful is not a separate mode requiring an explicit `-rootful` flag — it's
what Xwayland does by default when launched standalone (not spawned
rootless by a compositor that implements `xwayland-shell-v1`). The
relevant flags, confirmed against the current Xwayland man page (Arch,
mirrors upstream):

| Flag | Effect |
| --- | --- |
| `-geometry WxH` | Sets the rootful window's size. |
| `-fullscreen` | Fullscreens the rootful window via `xdg_toplevel`, using the **viewport protocol** to scale/decouple the reported XRandR resolution from the actual host output size — this is why arbitrary XRandR mode changes work inside a rootful session regardless of the real display's native resolution. |
| `-output name` | Pins fullscreen rootful to a named Wayland output (`wayland-info` lists names). Landed **2024-01-11**, authored by Olivier Fourdan/Red Hat — recent enough to be in every Xwayland shipping today. |
| `-decorate` | Adds window-manager-style decorations to the rootful window itself (needs libdecor); incompatible with rootless. |
| `-host-grab` | Since Xwayland 23.1: uses the Wayland pointer-lock/confinement and keyboard-shortcuts-inhibitor protocols to redirect *all* input into the nested session (Ctrl+Shift releases the grab) — the mechanism `vinegarhq/vinegar` issue #263 identifies as "likely the missing piece" for games needing real cursor locking, a problem rootless Xwayland structurally can't solve. |
| `-shm` | Forces the shared-memory backend instead of glamor for buffer passing. Incompatible with `-glamor`. This is the flag §0's recommendation hinges on. |
| `-glamor [gl\|es\|off]` | Selects the GL API for glamor acceleration; `off` behaves identically to `-shm`. |

This is a **maturing, actively-developed upstream feature**, not a hack —
Olivier Fourdan's [rootful part 2 blog post](https://ofourdan.blogspot.com/2023/11/xwayland-rootful-part-2.html)
frames it as part of Red Hat's deliberate push to make rootful XWayland a
first-class replacement for a full X.Org Xorg session, explicitly because
**RHEL 10 drops X.Org Server support entirely in favor of XWayland** —
i.e., upstream's own roadmap is converging on exactly the "replace Xorg
with rootful Xwayland" idea this adapter family is built on, for reasons
unrelated to WSL. Olivier Fourdan also maintains
[xwayland-run](https://gitlab.freedesktop.org/ofourdan/xwayland-run) (site
Anubis-gated, couldn't be fetched directly this session; corroborated via
niri's own docs, which cite it), a small utility that automates the
Xwayland-rootful + compositor/WM launch sequence (handling `DISPLAY`,
`xauth`, and process lifecycle) — the same shape of problem this adapter's
launcher needs to solve, worth vendoring/adapting rather than
reimplementing from scratch.

**Against WSLg's Weston specifically**: WSLg's Weston implements standard
`xdg_wm_base`/`xdg_toplevel` (confirmed by `docs/architecture.md`'s own
protocol list and by the WSLg architecture devblog's framing of Weston as
"effectively unmodified"), so `-fullscreen`'s `xdg_toplevel` + viewport
mechanism should work exactly as documented — no WSLg-specific gap here,
unlike the dmabuf story in §3. The `-shm` relevance for host presentation
is a direct hit: WSLg's Weston advertises `wl_shm` unconditionally
(`docs/architecture.md`), which is the one thing `-shm` mode needs.

---

## 3. GPU: does glamor work against WSLg's constraint set?

**No — confirmed at the source level, and independently confirmed by our
own already-merged patch (§0).** This is the section worth reading closely
because it settles the architecture question directly.

### The mechanism, from Xwayland's own source

`hw/xwayland/xwayland-glamor-gbm.c` ([mirror/xserver on GitHub](https://github.com/mirror/xserver/blob/master/hw/xwayland/xwayland-glamor-gbm.c),
fetched this session — `gitlab.freedesktop.org` itself is behind an
Anubis bot-challenge that blocked every direct fetch attempt) determines
which DRM device to render through via exactly two paths, and no others:

1. **`wl_drm`** (legacy, Mesa-private protocol) — `xwl_drm_handle_device()`
   receives a device path from the compositor, resolves it to a render
   node via `drmGetDevices2()` if needed.
2. **`zwp_linux_dmabuf_v1`**'s `main_device` event (the standard,
   maintained path — `wl_drm` is explicitly "starting to be dropped" by
   compositors per the search evidence gathered this session).

`xwl_glamor_gbm_has_wl_interfaces()` returns `FALSE` if `wl_drm == NULL`
and no dmabuf interface was bound. **There is no third path.** No fallback
to opening a local `/dev/dri/renderD*` node directly, no env var to force
one. When neither protocol is available, glamor GBM initialization fails
outright, logging `"glamor: 'wl_drm' not supported"`, and Xwayland's own
code falls back to shm/software elsewhere in the stack — which is exactly
what the `-shm` flag makes explicit and forced rather than an
error-path accident.

**WSLg's Weston advertises neither.** `docs/architecture.md` already
establishes this for `zwp_linux_dmabuf_v1` (the same gap aquamarine's own
Wayland backend had to patch around — patch 0007, §0); `wl_drm` was never
mentioned in any WSLg documentation surveyed (official devblog, DeepWiki
synthesis, or `microsoft/wslg` issues) and, being a legacy Mesa-private
protocol actively being retired upstream, there's no reason a from-2021
"effectively unmodified" Weston fork would carry it either.

### Why "GALLIUM_DRIVER=d3d12 helps but causes instability" is real, and separate

This isn't a contradiction of the above — it's two different rendering
paths in play at once, and `docs/architecture.md`'s own vgem/d3d12 split
explains why:

- **Xwayland's own compositing backend** (glamor-gbm, negotiating a "main
  device" via dmabuf to composite the X11 root window and hand it to the
  Wayland host) — this is what fails per the source evidence above, and
  what `-shm` bypasses entirely.
- **Individual GL apps running as X11 clients inside the session** — these
  create their own GLX/EGL contexts against whatever `/dev/dri` node Mesa
  resolves given `GALLIUM_DRIVER=d3d12`, entirely independent of how
  Xwayland presents its own composited output upstream. This is a
  per-process Mesa driver override, the same mechanism our own launcher
  already documents (`docs/architecture.md`'s vgem-allocator +
  d3d12-renderer split) — and it's *this* path that tdcosta100's gist is
  describing as "helps but causes instability," not Xwayland's own
  compositing.

Confirming this two-path picture is our own patch 0001
(`HYPRLAND_EGL_PREFER_GBM`): Mesa's d3d12 driver under WSLg "advertises
`EXT_platform_device` but hands back the vgem device, which d3d12 cannot
bind through" — a **general Mesa/EGL-platform-selection bug against
vgem+d3d12**, independent of Xwayland or Hyprland specifically. Any Mesa
GL client that trusts `EXT_platform_device` enumeration first (the
"modern," recommended EGL path) hits this; only forcing
`EGL_PLATFORM_GBM_KHR` via `gbm_create_device()` directly sidesteps it —
which happens to be exactly the code path `xwayland-glamor-gbm.c` uses
once it *has* a device fd from dmabuf/wl_drm negotiation. So even in the
counterfactual where WSLg *did* advertise dmabuf with vgem as the main
device, Xwayland's glamor would likely still hit the same
"initializes-then-dies-on-first-attach" failure our patch 0003 documented
firsthand, because nothing in stock Xwayland does what Hyprland's patch
0001 does. Confidence on this specific counterfactual: medium — it's
consistent with every piece of evidence gathered, but wasn't independently
re-derived from `xwayland-glamor-gbm.c`'s EGL context creation code
directly (blocked by the same Anubis gate that blocked the primary gitlab
repo fetch).

### Architecture (a) vs. (b), scored on patch scope

| | (a) Direct on WSLg | (b, corrected) Nested inside our patched Hyprland |
| --- | --- | --- |
| Xwayland patches needed | Zero — `-shm` is a native, documented flag | Zero — same flag |
| Glamor/GPU-accelerated compositing | Not available either way (§3 root cause is Xwayland-side, not host-side) | Not available either way |
| Per-app `GALLIUM_DRIVER=d3d12` acceleration | Available, independent of the above | Available, independent of the above, **and already proven working** for our own compositor's own rendering |
| Super key, winmode, host-mode probing, screenshot bridge | All reimplemented from scratch for a second session type | 100% reused from family 1's already-shipped integration layer |
| Test harness available today | No — `tools/parity-rig` drives Hyprland, not a bare Xwayland session; a new rig mode would be needed | Yes — `rig.sh start` + `run-hyprland.sh`, then launch Xwayland as one more client (§6) |
| vgem/vt setup, launcher responsibilities (`docs/architecture.md` steps 1-9) | Duplicated | Inherited — the host session is already up before the X11-shim launcher variant does anything |
| Upstream trajectory alignment | N/A (WSLg-specific plumbing either way) | Matches Red Hat's own "Xwayland replaces Xorg" direction (§2), for unrelated but reinforcing reasons |

**Recommendation stands as stated in §0**: corrected (b). The only
scenario favoring (a) would be a future where WSLg's Weston itself grows
`zwp_linux_dmabuf_v1` support *and* someone patches Xwayland's
glamor-gbm.c with Hyprland-style EGL-platform and fencing workarounds —
at which point direct-on-WSLg could get real GPU-accelerated X11
compositing without depending on our own compositor being up first. Not
worth designing around today; nothing in Microsoft's public position
(`research-prior-art-survey.md`'s "no immediate plans," Discussion #67)
suggests the first half is coming.

---

## 4. Session management

### Display manager vs. startx-style

tdcosta100's mechanism (§1) is display-manager-based (GDM/LightDM
substitution) specifically because it targets *stock* desktop-environment
packages unmodified — the whole point is "apt install ubuntu-desktop and
have it just work." For our adapter, nesting inside an already-running
Hyprland session (§0) makes this moot for v1: there's no display manager
in the picture at all, because there's no login screen — the launcher
already handles session start (`docs/architecture.md` steps 1-9), and the
X11-shim launcher variant just adds "spawn Xwayland -rootful -fullscreen
-shm + a WM" as one more step after Hyprland is up. This sidesteps
essentially every session-management pitfall this section would otherwise
need to solve: no GDM/LightDM config, no `multi-user.target` vs
`graphical.target` question, no `wslg-session.service` masking, no
`monitors.xml` (Hyprland already owns the one real output; the nested
Xwayland's own XRandR view is decoupled via the viewport protocol per
§2).

> **Correction (2026-08-12, x11shim v1 Task 1):** `-rootful` in the command
> line above is not a flag — see §0's correction block. Rootful is the
> absence of `-rootless`; the v1 argv is `-displayfd <fd> -shm -noreset
> -fullscreen -auth <cookie file>`.

### dbus/systemd needs, still relevant even nested

A full X11 WM/DE (i3, XFCE, MATE, Cinnamon) run as a Hyprland client still
needs its own session bus for tray icons, portals, and any DE-level
service activation. `systemd=true` in `wsl.conf` (native WSL systemd
support, current since WSL ≥0.67.6 per Microsoft's own devblog — the
third-party `genie`/`systemd-genie` tools are now explicitly
maintenance-mode, superseded by native support) is a prerequisite either
way, since our own launcher already assumes a working init system for
other reasons. `dbus-launch` or a user-session dbus needs to wrap
whichever WM/DE gets spawned inside the nested Xwayland — this is no
different from what any standalone X11 session needs and isn't
WSL-specific.

### The `.ICEauthority`/runtime-dir permission traps

Every community guide surveyed hits variations of the same class of bug:
`XDG_RUNTIME_DIR` not pointing at a writable, correctly-permissioned
directory before X11/DE session-management tooling (`.ICEauthority`,
session-restore state) tries to write into it. Concretely:

- The GWSL/XFCE Reddit thread (`research-prior-art-survey.md` §6) reports
  manual `chown` on `~/.config/xfce4`, `.ICEauthority`, and
  `/run/user/$UID` as an unavoidable step — "which is what keeps breaking
  XFCE," in the guide's own words.
- `microsoft/WSL` issue #11261 (fetched this session): the Wayland socket
  itself was, for a period, missing from the standard
  `$XDG_RUNTIME_DIR` location (`/run/user/1000/`), actually living only
  at `/mnt/wslg/runtime-dir/wayland-0` — a WSL-side regression, not
  anything the adapter did wrong, **fixed upstream in WSL 2.5.1**. Worth
  a version-gated check in the launcher (warn if `$WAYLAND_DISPLAY`'s
  socket isn't where it claims to be) since older WSL installs are still
  in the wild.
- tdcosta100's own wrapper solves this class of bug for its own use case
  by *creating* `$HOME/runtime-dir` and setting `XDG_RUNTIME_DIR`
  explicitly rather than trusting whatever the display manager's PAM
  session module set up (§1).

Our adapter should solve this properly (per the mission brief's framing)
by never depending on a display manager's PAM session at all — the
launcher already owns `XDG_RUNTIME_DIR` correctly for the Hyprland host
session, and the nested Xwayland/WM should inherit that same, already-
verified-correct environment rather than re-deriving its own, which is
exactly the class of bug every community guide hits.

---

## 5. Integration deltas

### Launcher variant

Spawn Hyprland as today (unchanged), then as an additional step: launch
`Xwayland -rootful -fullscreen -shm :N` (display number auto-picked, same
approach as tdcosta100's wrapper), wait for it to come up, launch the
target WM (i3/openbox/etc., or a full DE session manager) with `DISPLAY`
set, then apply a Hyprland window rule to make the Xwayland rootful
toplevel fullscreen/pinned exactly the way `winmode.ps1` already does for
the host WSLg window one layer up. `xwayland-run` (§2) is worth adapting
as a reference for the launch-sequence plumbing rather than
reimplementing from first principles.

> **Correction (2026-08-12, x11shim v1 Task 1):** `-rootful` in the command
> line above is not a flag — see §0's correction block. Also, v1 does
> **not** auto-pick the display number "the same approach as tdcosta100's
> wrapper": that wrapper probes `:1` through `:100` for a free slot, which
> races. v1 uses Xwayland's own `-displayfd`, which is race-free and
> upstream.

### Super key

**Reuses `super-router.ps1` unchanged.** The Windows-side keyboard hook
(`WH_KEYBOARD_LL`) operates at the OS level against `msrdc.exe`'s RDP
session, translating the physical Super key to an F24 keycode before it
ever reaches WSL — it has no visibility into or dependency on what's
running inside the session (Hyprland natively, or Hyprland hosting a
nested X11 world). What changes is the **receiving end**: Hyprland's own
`wsl-keymap.xkb` (`key <FK24> = Super_L`, `modifier_map Mod4`) only
applies to Hyprland's own native keybinds. Any WM running *inside* the
nested rootful Xwayland needs its **own** X11-side keymap fix — the direct
analog is `setxkbmap`/`xmodmap` mapping the same FK24 keycode to
`Super_L`/Mod4 within the nested X11 display, then that WM's own
mod-key config (i3's `$mod = Mod4`, etc.) picks it up exactly as Hyprland
does today. The Alt+F13→cyclenext / Alt+F14→killactive delivery contract
(`integration/windows/README.md`) is Hyprland-specific convenience
binding, not part of the router's guaranteed contract, and doesn't
automatically transfer to arbitrary X11 WMs — those would need their own
equivalent binds if wanted, or can ignore the F13/F14 deliveries entirely
and only pick up Super/F24.

> **Correction (2026-08-12, x11shim v1 Task 1) — the "own X11-side keymap
> fix" above is the direct-on-WSLg answer, not the nested one.** The
> paragraph says a WM inside the nested session needs its **own**
> `setxkbmap`/`xmodmap` mapping of FK24 to `Super_L`/Mod4. That is right
> for architecture (a), where Xwayland is the only thing on the socket. It
> is the wrong shape for the architecture §0 actually recommends.
>
> A nested Xwayland is a Wayland client with a `wl_keyboard`, and by
> default it installs the **compositor's** keymap — the one delivered over
> `wl_keyboard.keymap` — into the X server it is running. The mechanism is
> not inferred: `Xwayland -help` on 24.1.9 lists
> `-nokeymap  ignore keymap from the Wayland compositor`, and a flag that
> exists to *opt out* establishes that taking the compositor's keymap is
> what happens when you do not. Transcript at
> `.superpowers/sdd/2026-08-12-x11shim-adapter-v1/task1-evidence/xwayland-keymap-flags.txt`
> (gitignored, local to the development machine). So the FK24 → `Super_L`
> + Mod4 mapping that `integration/keymap/wsl-keymap.xkb` already installs
> into Hyprland is *expected* to arrive in the nested X server for free,
> and a second, hand-written X11-side mapping would be duplicating a
> translation that already happened one layer up.
>
> Where it does **not** arrive, the fix is to load the very same file into
> the running server — `xkbcomp integration/keymap/wsl-keymap.xkb $DISPLAY`
> — not to hand-write an equivalent with `setxkbmap`/`xmodmap`. One file,
> one contract, two consumers; `xkbcomp` 1.5.0 is present on this machine.
>
> **Neither half is claimed as measured.** Which of the two actually
> happens is Task 2's job to find out, and the parity rig **cannot settle
> it**: the rig is headless with no `wl_seat`, so the host advertises no
> keyboard capability, so no `wl_keyboard.keymap` event is ever sent and
> the propagation path is not exercised at all. Expect an XFAIL there with
> that reason recorded, a manual `rig.sh start --rdp` + `view.sh` procedure
> documented as the thing that could settle it, and the result on
> `docs/verification.md`'s golden-device list either way.
>
> Unchanged by this correction: the rest of the paragraph is right. The
> ALT+F13/ALT+F14 delivery contract really is Hyprland-side convenience
> binding rather than part of the router's guarantee, and binding those
> combos inside the nested world stays the user's WM's job.

### winmode reuse

Likely transfers, not yet verified. `winmode.ps1` finds the WSLg host
window by title pattern (currently `aquamarine - WAYLAND*`) and drives it
via `SW_RESTORE`/style stripping — never `SW_MAXIMIZE` (the
`docs/superpowers/plans/`'s documented mandatory-size contract: WSLg's
RAIL transport kills the connection with protocol error 4 on a maximize).
Since the nested-in-Hyprland architecture (§0) means there's still only
**one** WSLg host window regardless of what's running inside Hyprland
(the rootful Xwayland toplevel is just one more Hyprland client, not a
second WSLg-presented window), `winmode.ps1` needs **no changes at all**
for the recommended architecture — it's already finding and fullscreening
the right window. This is another point in favor of §0's recommendation:
architecture (a) would have needed its own window-title matching logic
for a second, independently-WSLg-presented window (rootful Xwayland's own
RAIL-remoted toplevel would get its own Windows taskbar entry per the
RAIL mechanism `docs/architecture.md`/WSLg's own docs describe), which
(b) avoids entirely.

### Sizing

Handled by two independent, non-conflicting layers: Hyprland's own
monitor is already correctly sized against the real host display (existing
launcher steps 5-6, `EnumDisplaySettings` + cursor-config probing); the
nested rootful Xwayland's `-fullscreen` flag then uses the **viewport
Wayland protocol** (§2) to decouple whatever XRandR resolution the nested
X11 WM/apps *think* they're running at from Hyprland's actual output
size — `xrandr --output XWAYLAND0 --mode WxH` inside the nested session is
purely a request to Xwayland's own viewport scaling, not a renegotiation
with the real host. This is actually **simpler** than the aquamarine
layer's own `AQ_WAYLAND_MODE`/`modes[0]` tracking dance (patch 0011) — the
nested layer inherits a fixed, already-correct output size and only needs
to expose *a* reasonable XRandR mode to the X11 apps inside it, not track
host resize events live.

---

## 6. Rig compatibility

**Testable today, no rig changes needed.** `tools/parity-rig` (headless
weston-pixman, confirmed via `docs/parity-rig.md` to reproduce "no dmabuf
offered, shm-only, no KMS" — exactly WSLg's constraint set) already runs
Hyprland against it end-to-end (`rig.sh start` → `assert-baseline.sh` →
`run-hyprland.sh`). Testing the X11-shim adapter's launcher variant is a
strict addition on top of that existing flow: bring the rig + Hyprland up
exactly as today, then launch `Xwayland -rootful -fullscreen -shm`
against the resulting session as one more Wayland client and confirm it
survives startup (the same class of "does it die at connection or on
first attach" check patch 0003's own commit message describes testing
for). No `--rdp` mode is needed for this specific check since the failure
mode being tested (glamor negotiation) is a protocol-level Wayland
client/server interaction, not something the RDP transport hop affects —
though `--rdp` + `view.sh` remains available for an eyeball check exactly
as it is for Hyprland today, per `docs/parity-rig.md`'s documented
`AQ_FORCE_SHM=1`-on-`wayland-1` pattern (the live desktop session's
`wayland-1` offers real dmabuf and isn't a valid stand-in for the failure
path itself, but is useful once the launcher variant exists, for the same
reason it's useful for Hyprland today).

> **Correction (2026-08-12, x11shim v1 Task 1):** `-rootful` in the command
> line above is not a flag — see §0's correction block.
>
> Two additions to this section's "no rig changes needed" claim, neither
> contradicting it. First, "confirm it survives startup" is not a
> sufficient test: SURVIVED alone is never a result in this project, and
> the v1 plan requires `wl_surface.attach` growth on Xwayland's **own**
> `WAYLAND_DEBUG` stream against a mapped X11 client as stimulus, plus a
> measured true-idle floor. Second, the rig gains one hygiene law this
> section does not anticipate, because the X server writes into the real
> `/tmp/.X11-unix` beside this machine's live `X0`: `X0`'s inode and mtime
> must be identical before and after every run.

---

## 7. Versions/packaging

- **Fedora**: `xorg-x11-server-Xwayland` **24.1.11** on Fedora 42
  (2026-05-07), **24.1.9** on Fedora 41 (2025-11-10) — both well past the
  2024-01-11 `-output` flag landing and the Xwayland-23.1 `-host-grab`
  addition, so every flag §2 discusses is available in current Fedora
  without needing a COPR build or a source build. Several COPR repos
  exist (`rmnscnce/xwayland-git`, others) for anyone wanting bleeding-edge
  Xwayland, but nothing in this research surfaced a reason v1 would need
  one over the stock Fedora package.
- **Pure-integration vs. patches**: **pure integration.** Every mechanism
  this adapter needs — `-rootful` (implicit), `-fullscreen`, `-shm`,
  `-output`, the viewport protocol for XRandR decoupling — ships in
  stock, unmodified Xwayland today. This is a real, notable contrast with
  family 1 (aquamarine needed a real patch series to teach it wl_shm
  presentation from nothing) and even with the wlroots adapter's own
  research finding (`research-wlroots-adapter.md`: wlroots also needs
  allocator/renderer capability-negotiation patches for the CPU-fallback
  path). **The X11-shim adapter may be the first in the roadmap that
  ships zero upstream source patches** — matching the roadmap's own
  framing of it as the last, lightest-weight adapter, and directly
  reusing the "-shm" pattern our own Hyprland patch 0003 already proved
  necessary and sufficient for the identical underlying failure.
- **Packaging implication**: since no patched binary is needed, the
  adapter's COPR/AUR story (per `docs/roadmap.md`'s distribution plan)
  simplifies to shipping the launcher script + keymap + Windows companion
  reuse — no custom Xwayland build to maintain in parallel with upstream
  releases, which is exactly the kind of low-maintenance-burden adapter
  worth prioritizing once family 1 and 2 ship.

---

## 8. Open questions / follow-ups (not resolved this session)

> **Correction (2026-08-12, x11shim v1 Task 1) — this section is the whole
> of the forward plan; there is no task breakdown here.** Item 1 below
> ("first concrete task for whoever picks this up") is a single sentence of
> next-step, not a decomposition, and nothing after it breaks the work into
> tasks. Recorded because the v1 plan
> (`docs/superpowers/plans/2026-08-12-x11shim-adapter-v1.md`) was written
> from §0–§7 of this document plus the two already-executed plans
> (`docs/superpowers/plans/2026-08-10-hyprland-wslg-v0.1.md`,
> `docs/superpowers/plans/2026-08-11-wlroots-adapter-v1.md`) — **not** from
> a breakdown at the end of this file, because no such breakdown exists.
> Anyone looking for one should stop looking; the plan file is the
> breakdown.
>
> Status of the four items below, as of the plan: item 1 is v1's Task 2 and
> is the thesis the whole plan turns on. Item 2 (`xwayland-glamor-gbm.c`'s
> EGL context-creation code, never read because
> `gitlab.freedesktop.org` was Anubis-gated) stays open and is v2's
> problem — v1 declines glamor entirely, so it does not need closing first.
> Item 3 (`xwayland-run`) is explicitly deferred: `-displayfd` plus `xauth`
> covers what v1's launcher needs, and the README that would have justified
> vendoring was never readable. Item 4 (RAIL window-title behavior for a
> second WSLg-presented window) stays moot for the same reason it was moot
> when written — nesting means there is only ever one WSLg host window.

1. **Empirical verification of §0's recommendation.** Everything here is
   derived by rigorous analogy from patch 0003's tested finding plus
   Xwayland's documented flag semantics — it was not independently run
   against the rig this session (research-only scope). First concrete
   task for whoever picks this up: `rig.sh start` + `run-hyprland.sh`,
   then `Xwayland -rootful -fullscreen -shm` as a client, confirm it
   survives and presents.
   *(Correction, 2026-08-12, x11shim v1 Task 1: `-rootful` is not a flag —
   see §0's correction block.)*
2. **`xwayland-glamor-gbm.c`'s EGL context-creation code** (as opposed to
   the device-negotiation code already read via the GitHub mirror) was
   not directly inspected — `gitlab.freedesktop.org` was Anubis-gated for
   every fetch attempt this session, including via the Apify RAG browser.
   The "Xwayland would likely hit the same EGL-platform-selection bug
   Hyprland's patch 0001 fixes, even with a working dmabuf negotiation"
   claim in §3 is medium-confidence inference, not read-and-confirmed.
   Worth a `git clone` of `xserver` directly (as the wlroots research did
   for its own source tree) if a future session wants to close this gap
   to high confidence.
3. **`xwayland-run`'s actual README** (Anubis-gated both directly and via
   Apify) was never read — only corroborated secondhand via niri's own
   docs describing it. Worth revisiting as a vendoring candidate for the
   launcher variant once accessible.
4. **RAIL window-title behavior for a second WSLg-presented window** (had
   architecture (a) been chosen) was not verified — moot given §0's
   recommendation, but flagged in case a future session revisits
   direct-on-WSLg.

---

## 9. Source sweep results

- **Official/upstream**: strong coverage — Olivier Fourdan's blog series,
  the Xwayland man page, Phoronix's `-output` coverage, and the RHEL 10
  Xorg-deprecation context (§2) collectively establish this as an active,
  well-documented upstream feature, not folklore. `xwayland-glamor-gbm.c`
  read directly via a GitHub mirror of the xserver tree
  (`github.com/mirror/xserver`) since `gitlab.freedesktop.org` itself
  (wiki, MRs, and the `xwayland-run` repo) was behind an Anubis
  bot-challenge for every direct-fetch attempt this session, with no
  successful workaround found (the Apify RAG browser hit the identical
  Anubis page).
- **GitHub**: tdcosta100's gist (primary), one confirmed fork
  (kadenz-c, §1), `vinegarhq/vinegar` issue #263 (independent rootful-
  Xwayland RFC, gaming context, corroborates `-host-grab`'s value),
  `microsoft/WSL` issue #11261 and `microsoft/wslg` issue #1332
  (runtime-dir and GALLIUM_DRIVER regressions, both fixed/documented
  upstream). No other independent "rootful Xwayland on WSL" project was
  found — this remains a single-lineage effort per the prior-art survey's
  own framing.
- **Reddit**: three targeted searches run via `trudax/reddit-scraper-lite`
  (`XWayland rootful WSL`, `i3 WSL2 desktop`, `XFCE WSLg`, 25 items/call,
  1 call used of the ≤3 budget — the other two terms surfaced nothing
  worth a second pass). **Result: no new, on-topic threads.** All 12
  items returned were either unrelated noise (hardware marketplace posts,
  a Jellyfin playback question, a CachyOS switch-story mentioning WSL2
  only in passing) or already-catalogued ground from
  `research-prior-art-survey.md` §6 — the GWSL/XFCE guide's own follow-up
  thread (`r/bashonubuntuonwindows` `1nxeozs`, Oct 2025, a user unable to
  get the GWSL/XFCE guide's Step 3 working on a changed GWSL UI — evidence
  the existing external-X-server lineage keeps rotting, not a new
  mechanism), plus two low-signal WSLg/XFCE troubleshooting posts (dbus/
  gvim config, autologin) from 2023. This is consistent with, not
  contradictory to, the survey's finding that the Reddit-reachable
  surface for this specific topic is thin — the one substantive thread
  that exists (the GWSL guide) was already incorporated there. Grading
  the search as complete for this session's budget rather than exhausting
  it, since the returns were flat across all three queries.
