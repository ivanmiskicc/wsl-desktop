# X11-shim adapter (rootful Xwayland as an X11 world inside our Hyprland session)

The sixth and last compositor family in `docs/roadmap.md`, and the odd one
out: it ships no compositor. What it ships is a whole X11 world — a
**rootful Xwayland** running as one more Wayland client *inside* the
already-shipped, already-patched Hyprland session from family 1, forced
onto Xwayland's own upstream `-shm` presentation path. The architecture is
settled in `docs/research/research-x11shim-adapter.md` §0 and this adapter
inherits it unchanged: **not** direct-on-WSLg's Weston, and **not**
glamor-accelerated.

v1 is in progress against
`docs/superpowers/plans/2026-08-12-x11shim-adapter-v1.md`. This file is the
family overview; the plan is the work.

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
  same wall and take the same escape — the extension from that tested
  rootless finding to our untested rootful one is the inference Task 2 goes
  and checks — with the difference that `-shm` is a stock flag rather than
  a patch: `Xwayland -help` on 24.1.9 lists
  `-shm  use shared memory for passing buffers` and, on the next line,
  that it is incompatible with `-glamor`.
- **Rootful is the absence of `-rootless`, not a `-rootful` flag.**
  `Xwayland -rootful` exits 1 with `Unrecognized option: -rootful` —
  measured on 24.1.9; transcript at
  `.superpowers/sdd/2026-08-12-x11shim-adapter-v1/task1-evidence/xwayland-rootful.txt`,
  which is gitignored by design and so is local to the machine the work was
  done on rather than part of the commit. The v1 argv
  is exactly `-displayfd <fd> -shm -noreset -fullscreen` (or
  `-geometry WxH`) `-auth <cookie file>`. Never `-ac`, never `-glamor`.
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
- **What v1 actually consists of**, once the plan's tasks land: a session
  launcher, a Hyprland config snippet the user includes deliberately, a
  parity-rig runner, an end-to-end suite and an install walkthrough. None
  of those files is in the tree yet — the plan names them, and this README
  will name them once they exist.

### What "zero patches on both sides" means, precisely

It means **this adapter contributes no patch to anything**: none to
Xwayland, none to Hyprland, none to aquamarine. It does **not** mean the
stack underneath is unpatched. The host is family 1's patched
Hyprland/aquamarine build (21 patches), consumed as a dependency and left
alone. An X11-shim install is therefore a *layer on top of* a working
Hyprland-adapter install, not an alternative to one, and the install
walkthrough will say so in its first paragraph.

The distinction matters for the packaging story too: there is no custom
Xwayland build to keep in step with upstream releases, so this family's
COPR/AUR footprint is the launcher, the config snippet and the docs — the
lightest of the six.

### What the rig can and cannot prove

**Nothing here has been measured yet.** As of this file, the only thing
this family has run is the flag inventory of the stock binary; the thesis
test — does a rootful Xwayland actually survive and present as a client of
our patched Hyprland — is the plan's Task 2, and until it reports, the
architecture above is a settled *design*, not a verified result. If that
test finds Xwayland dying, the answer is a blocked report to the
controller, not a patch: a patch would end the zero-patch claim, which is
the whole point of v1.

`tools/parity-rig/` reproduces WSLg's constraint set (no dmabuf, shm-only,
no KMS — `docs/parity-rig.md`), so it can prove that `-shm` **works**: that
a rootful Xwayland comes up as a Hyprland client and presents frames. It
cannot prove that `-shm` is **necessary**. This development machine exposes
a real render node (`/dev/dri/renderD128`), so the Hyprland under test may
advertise usable dmabuf to its own clients and glamor may well succeed
here — unlike WSLg, where the main device is vgem. The necessity claim
rests on patch 0003's WSLg-tested finding and stays a golden-device item in
`docs/verification.md`; any necessity control run on the rig is recorded
informational, never as a pass that proves the thesis.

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
is the user's job, and the install doc will give paste-ready mod-key
examples rather than shipping a config. This is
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
all. Research §1 counts 12 revisions; the archived frontmatter records it
created 2024-07-28 and still being edited 2026-08-11, with 30 comments —
a live support channel rather than a finished writeup. The author has been
hardening it for two years, most visibly in the revision-6 move from manual
symlinks to `dpkg-divert`. The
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
  Our server is a nested client that lets `-displayfd` pick a free display
  number and creates its own socket beside whatever is already there, and
  the plan makes "`X0`'s inode and mtime unchanged across every run" a rig
  law rather than a hope. Nothing of ours is a systemd unit, resident or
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
- **Rig-checkable rather than thread-reported** — but not yet checked. The
  gist's GPU story is reported through two years of comments. Ours will be
  the boring `-shm` path exercised on a rig that reproduces the failing
  constraint set, with a stated limit on what that rig can prove (above).
  That is a difference in *method*, not yet a difference in evidence: as of
  this file the run has not happened. Where a claim can only be settled on
  real WSLg it goes on `docs/verification.md`'s golden-device list instead
  of into a pass.

None of that is a knock on the gist. It solves a genuinely harder version
of the problem — booting a *stock, unmodified* desktop environment through
a display manager on WSLg, which is why it needs the substitution machinery
at all — and its GPU trouble is downstream of a real, unfixed gap in
Xwayland's glamor-gbm code (research §3) that no amount of wrapper-script
cleverness closes. We avoid that machinery by solving a smaller problem:
one X server, inside a session we already control, presenting through
`wl_shm`.
