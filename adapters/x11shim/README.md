# X11-shim adapter (rootful Xwayland as an X11 world inside our Hyprland session)

The sixth and last compositor family in `docs/roadmap.md`, and the odd one
out: it ships no compositor. What it ships is a whole X11 world — a
**rootful Xwayland** running as one more Wayland client *inside* the
already-shipped, already-patched Hyprland session from family 1, forced
onto Xwayland's own upstream `-shm` presentation path. The architecture is
settled in `docs/research/research-x11shim-adapter.md` §0 and this adapter
inherits it unchanged: **not** direct-on-WSLg's Weston, and **not**
glamor-accelerated.

v1 is complete against
`docs/superpowers/plans/2026-08-12-x11shim-adapter-v1.md` and rig-verified at
22 PASS + 1 XFAIL (`docs/verification.md` §11); the golden-device pass has not
happened. This file is the family overview;
[`docs/install-wsl-x11.md`](../../docs/install-wsl-x11.md) is the walkthrough.

## v1 — zero patches on both sides

This is the first adapter in the roadmap that **compiles nothing**. Unlike
`adapters/hyprland/` and `adapters/wlroots/`, this directory has no patches
subdirectory, no `sources.lock` and no fetch/build scripts, because there
is no source tree to build: the adapter runs the distro's stock Xwayland
binary inside the compositor family 1 already builds.

- **No Xwayland patch.** Every flag v1 needs is upstream and documented.
  Tested against this machine's stock **`xorg-x11-server-Xwayland`
  24.1.9-1.fc42** (Fedora 42) — read with `rpm -q`, not assumed. Note that
  `docs/research/research-x11shim-adapter.md` §7 reports 24.1.11 for
  Fedora 42; the box this was developed on has 24.1.9-1.fc42, and the
  recorded figure is the measured one. Recorded in
  `docs/upstream-versions.md`.
- **No compositor patch.** The host is family 1's Hyprland/aquamarine
  stack exactly as it already ships. This adapter adds nothing to
  `adapters/hyprland/patches/` — the sealed count stays at 21 (17
  aquamarine + 4 Hyprland).
- **`-shm`, for the same reason family 1 already needed it.** Xwayland's
  `glamor-gbm` backend negotiates a DRM device over `wl_drm` or
  `zwp_linux_dmabuf_v1`'s `main_device` and has no fallback when neither
  yields a rendering node (research §3). Against a vgem-backed main device
  it initializes without erroring and then dies on the first real
  `wl_surface.attach`. That is not inference here — it is the tested
  finding recorded in
  `adapters/hyprland/patches/hyprland/0003-feat-xwayland-spawn-Xwayland-with-shm-unconditionall.patch`,
  where the fix for Hyprland's *own* rootless Xwayland was to pass `-shm`
  unconditionally. The rootful server one layer down is expected to hit the
  same wall and take the same escape. Only the second half of that has been
  checked: the escape is measured to WORK for the rootful server, and the wall
  itself is **not reproducible on this rig at all** — this box has a real
  render node, so the control run without the flag lived rather than dying, and
  the extension from patch 0003's WSLg-tested rootless finding to our rootful
  one stays an inference on the golden-device list. The difference from that
  patch is that `-shm` is a stock flag rather than a patch:
  `Xwayland -help` on 24.1.9 lists
  `-shm  use shared memory for passing buffers` and, on the next line,
  that it is incompatible with `-glamor`.
- **Rootful is the absence of `-rootless`, not a `-rootful` flag.**
  `Xwayland -rootful` exits 1 with `Unrecognized option: -rootful` —
  measured on 24.1.9; transcript at
  `.superpowers/sdd/2026-08-12-x11shim-adapter-v1/task1-evidence/xwayland-rootful.txt`,
  which is gitignored by design and so is local to the machine the work was
  done on rather than part of the commit. The v1 argv, as shipped, is exactly
  `:<N> -displayfd 1 -shm -noreset -geometry WxH -auth <cookie file>`. Never
  `-ac`, never `-glamor`, and never `-fullscreen` — the plan's original argv
  offered fullscreen as an alternative to `-geometry` and Task 2 measured it
  unshippable (it pins the X screen at Xwayland's default 640x480 and stretches
  it with a `wp_viewport`, and comes up in Hyprland's `fullscreen: 2` state so a
  fullscreen rule toggles it back off). The explicit leading `:<N>` is the other
  amendment, and the bigger one — see the display-number note below.
- **Nested, so the Windows-side integration is inherited rather than
  rewritten.** Because the rootful toplevel is one more Hyprland client
  and not a second WSLg-presented window, there is still exactly one WSLg
  host window. The Super-key router (`integration/windows/super-router.ps1`
  and the FK13/FK14/FK24 contract in `integration/keymap/wsl-keymap.xkb`),
  `integration/windows/winmode`, host display-mode probing, the vgem
  setup and the `/tmp/.X11-unix` converger are all *expected* to keep
  working unchanged — research §5's own heading for the `winmode` half is
  "Likely transfers, not yet verified" — and none of them is reimplemented
  here. The second half is a fact about our code; the first is a prediction
  awaiting a golden-device pass. Direct-on-WSLg would have had to re-solve
  every one of them.
- **The launcher does not take over a display number**, and that is the one
  amendment this family made to its own plan. The obvious implementation — hand
  Xwayland `-displayfd` and let it pick — silently steals the display of the X
  server the session already runs, because a rootful Xwayland writes no lock
  file and Xtrans unlinks an existing pathname socket before binding its own.
  Only an abstract socket resists it, and a rootless Xwayland started with
  `-listenfd` may not have one (`docs/traps.md` #18). So the launcher scans
  `/proc/net/unix` for a genuinely free number, passes it explicitly, and keeps
  `-displayfd` purely as the readiness barrier.
- **What v1 actually consists of**, now that it is all in the tree:
  `integration/launcher/xwayland-wsl` (the session launcher) and its addition
  of `refuse_self_exec` to `integration/launcher/wsl-common.sh`;
  `integration/config/x11shim-wsl.conf` (the Hyprland snippet the user includes
  deliberately — one active line);
  `tests/launcher-x11shim-dryrun.sh` (93 checks; mutation-tested 8 ways during
  development — the mutation transcripts are workspace evidence, not part of
  the shipped suite);
  `tools/parity-rig/run-xwayland.sh` (the nested-stack rig runner);
  `tools/parity-rig/e2e-x11shim.sh` (the standing suite); and
  `docs/install-wsl-x11.md` (the walkthrough). No patches, no `sources.lock`,
  no build script — the list is complete.

### What "zero patches on both sides" means, precisely

It means **this adapter contributes no patch to anything**: none to
Xwayland, none to Hyprland, none to aquamarine. It does **not** mean the
stack underneath is unpatched. The host is family 1's patched
Hyprland/aquamarine build (21 patches), consumed as a dependency and left
alone. An X11-shim install is therefore a *layer on top of* a working
Hyprland-adapter install, not an alternative to one, and
`docs/install-wsl-x11.md` says so in its first paragraph.

The distinction matters for the packaging story too: there is no custom
Xwayland build to keep in step with upstream releases, so this family's
COPR/AUR footprint is the launcher, the config snippet and the docs — the
lightest of the six.

### What the rig can and cannot prove

**The thesis holds on the rig.** A rootful Xwayland 24.1.9 launched with the
argv above, as a client of our patched Hyprland on the parity rig, survives and
**presents**: 0 new `wl_surface.attach` over a 10s quiet window with no client,
and 3 → 55 the moment an X11 client maps, both read off *Xwayland's own*
`WAYLAND_DEBUG` stream in the same run, with damage local rather than
full-frame. The presentation path is proven shm-only and positively —
`wl_shm_pool.create_buffer` calls with zero `zwp_linux_buffer_params_v1` and
zero `wl_drm`, and Xwayland never even binding `wl_drm` or
`zwp_linux_dmabuf_v1` although the host advertised both. Full results:
`docs/verification.md` §11.

`tools/parity-rig/` reproduces WSLg's constraint set (no dmabuf, shm-only,
no KMS — `docs/parity-rig.md`), so it can prove that `-shm` **works**. It
cannot prove that `-shm` is **necessary**, and it did not: this development
machine exposes a real render node (`/dev/dri/renderD128`), so the Hyprland
under test advertises usable dmabuf to its own clients, and the control run
*without* the flag came up and lived here, taking the dmabuf path — unlike
WSLg, where the main device is vgem. The necessity claim rests on patch 0003's
WSLg-tested finding and stays a golden-device item in `docs/verification.md`
§12; the control is recorded informational/XFAIL, never as a pass that proves
the thesis.

The larger honesty caveat is not about `-shm` at all. This rig is headless and
advertises **no `wl_seat`**, so nothing input-related in this family has ever
been exercised — not the keymap arriving from the compositor, not the routed
Super/Alt+F13/Alt+F14 keys reaching a window manager, not a single keystroke.
For a family whose product is a keyboard-driven X11 world, that is the biggest
unmeasured surface, and `docs/verification.md` §12 itemizes it.

## v2 — glamor / GPU-accelerated X11 (scoped, not started)

v1 is patch-free *because* it declines GPU acceleration for the X server's
own presentation. Reversing that is the whole of v2, and it is a real patch
series against Xwayland itself.

`hw/xwayland/xwayland-glamor-gbm.c` has no equivalent of the escape hatches
Hyprland needed for the identical problem — there is no
`HYPRLAND_EGL_PREFER_GBM` and no `HYPRLAND_IMPLICIT_FINISH` on the Xwayland
side (research §3). Making glamor survive a vgem-backed main device means
teaching Xwayland the same lessons patches 0001 and 0002 taught Hyprland,
in Xwayland's own code. That is out of scope for a v1 that ships zero
patches, and it is deliberately out of scope: a discovery *during* v1 that
either side needs a patch is a blocked report, not a quiet commit.

Note that this is orthogonal to per-app GPU acceleration. X11 clients
inside the nested session inherit whatever the Hyprland launcher exported
(`GALLIUM_DRIVER=d3d12` on a real GPU box) for their own GL contexts, which
is a per-process Mesa override with nothing to do with how the X server
composites its root window. That path is exactly the partial acceleration
tdcosta100's gist reports as "helps but causes instability", and it is
governed by `docs/hardware-support.md`'s three guarantees like everything
else — including the known-broken Intel Arc Xe row and its documented
escape.

Also deferred, and listed in full in the plan: direct-on-WSLg as an
architecture, display managers and session managers, `-host-grab` (the rig
has no `wl_seat`, so it cannot be evaluated here at all), vendoring
`xwayland-run`, and hosting the same rootful server under sway instead of
Hyprland.

## What this adapter does not ship

No window manager, no desktop environment, no X11 rice, and nothing
resident. The launcher starts an X server and hands it to a session command
the *user* names; choosing and installing i3, openbox, XFCE or anything else
is the user's job, and `docs/install-wsl-x11.md` step 4 gives paste-ready
i3 and openbox lines for the two routed chords rather than shipping a config
(never run — that doc says so in place: there is no window manager on the
machine this was developed on). This is
`docs/discussions/convenience-vs-freedom.md` positions 3 and 4 applied
literally, the same way both existing config packs already conform.

The Hyprland config snippet for this family is a **separate** file the user
includes on purpose. It is never folded into
`integration/config/hyprland-wsl.conf`, because that would start an X
server for everyone who installed the Hyprland adapter.

## Credit and differentiation: tdcosta100's XWayland-as-Xorg gist

[tdcosta100's gist](https://gist.github.com/tdcosta100/e28636c216515ca88d1f2e7a2e188912)
("A tutorial to use GUI in WSL2/WSLg replacing original Xorg by Xwayland,
allowing WSL to work like native Linux, including login screen") is the
prior art for this entire family, and effectively the only one:
`docs/research/research-prior-art-survey.md` §6 and this family's own source
sweep (research §9) found no independent rootful-Xwayland-on-WSL project at
all. The archived frontmatter records it created 2024-07-28 and still being
edited 2026-08-11, with 30 comments — a live support channel rather than a
finished writeup. The author has been hardening it for two years, most visibly
in the move from manual symlinks to `dpkg-divert`. (Research §1's *revision
numbers* contradict each other and the archive carries none, so they are
flagged there rather than repeated here; the mechanism claims are in the
retrieved text and stand.) The
archived copy this project worked from is
`docs/research/archive/github/tdcosta100-giste28636c2.md`.

Its one confirmed derivative,
[kadenz-c's fork](https://gist.github.com/kadenz-c/f50f9f0de1c7431ddd14ae0cba74e91a)
(Jan 2026, archived as
`docs/research/archive/github/kadenz-c-gistf50f9f0d.md`), extends the
documentation — broader distro/DE coverage, a `journalctl` troubleshooting
section for Ubuntu and Debian — while preserving the identical underlying
mechanism. Crediting it as a fork of the docs rather than of the mechanism
is the accurate reading, and it is worth naming because a single-lineage
prior art with one community fork is exactly what
`docs/research/research-prior-art-survey.md` describes.

**We differ in kind, not in degree.** The gist's mechanism is *display
manager substitution*: make GDM/LightDM launch Xwayland where it expects
`/usr/bin/Xorg`, so a stock desktop environment boots into it. Everything
that lineage carries follows from that one decision, and this adapter
carries none of it, because it never replaces `Xorg` and never asks WSLg to
host the X server directly:

- **No `/usr/bin/Xorg` substitution, no `dpkg-divert`, no
  `update-alternatives`.** We install nothing over a distro-provided
  binary. Position 1 in `docs/discussions/convenience-vs-freedom.md`
  already forbids it: our packages touch nothing that was already on the
  machine.
- **No `wslg-fix.service`.** The gist has to unmount WSLg's read-only
  `/tmp/.X11-unix` bind mount and recreate `X0` as a writable symlink,
  because a display-manager-launched server needs to own that directory.
  Our server is a nested client that scans for a free display number, takes
  that one explicitly, and creates its own socket beside whatever is already
  there. "`X0`'s inode and mtime unchanged across every run" is a rig law that
  is asserted rather than hoped for — by the runner on each individual run and
  by the standing suite around the whole battery — and every run so far has
  recorded it unchanged. Nothing of ours is a systemd unit, resident or
  otherwise.
- **No `monitors.xml`, in either `~/.config/` or `/var/lib/gdm3/.config/`.**
  That file exists to stop GNOME's monitor-config subsystem refusing a
  connector it has never seen. Hyprland already owns the one real output
  and has already sized it against the host display; the nested server's
  XRandR view is decoupled from it by the viewport protocol, so there is no
  second monitor configuration to write.
- **No `gnome-session` patch.** The gist patches out `gnome-session`'s
  hardware-acceleration capability check, which otherwise refuses to start
  GNOME against Xwayland's degraded GL story. We ship no session manager
  and no DE, so there is nothing to patch — and if a user brings a DE that
  makes the same check, that is their tree, not ours.
- **No `systemctl set-default multi-user.target`, no masking
  `wslg-session.service`, no login screen.** Nested inside a session that
  is already running, there is no display manager in the picture at all.
- **Rig-checked rather than thread-reported.** The gist's GPU story is
  reported through two years of comments. Ours is the boring `-shm` path
  exercised on a rig that reproduces the failing constraint set, in a standing
  23-check suite, with a stated limit on what that rig can prove (above). That
  is now a difference in evidence and not only in method — but the limit is the
  point of naming it: where a claim can only be settled on real WSLg it goes on
  `docs/verification.md`'s golden-device list instead of into a pass, and for
  this family that list is long.

None of that is a knock on the gist. It solves a genuinely harder version
of the problem — booting a *stock, unmodified* desktop environment through
a display manager on WSLg, which is why it needs the substitution machinery
at all — and its GPU trouble is downstream of a real, unfixed gap in
Xwayland's glamor-gbm code (research §3) that no amount of wrapper-script
cleverness closes. We avoid that machinery by solving a smaller problem:
one X server, inside a session we already control, presenting through
`wl_shm`.
