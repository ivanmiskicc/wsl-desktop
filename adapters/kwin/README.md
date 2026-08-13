# KWin adapter (standalone nested `kwin_wayland`, CPU/QPainter)

The fourth compositor family in [`docs/roadmap.md`](../../docs/roadmap.md).
Like `adapters/x11shim/`, and unlike `adapters/hyprland/` and
`adapters/wlroots/`, it **compiles nothing**: no `patches/` directory, no
`sources.lock`, no fetch or build script. What it ships is the integration
layer around your distro's stock `kwin` package — a launcher, a cascaded
KConfig file, a rig runner, an e2e suite and a walkthrough.

The architecture is settled in
[`docs/research/research-kwin-adapter.md`](../../docs/research/research-kwin-adapter.md)
§0/§1 and this adapter inherits it unchanged: KWin's nested Wayland backend
offers `OpenGLCompositing` **only** when the host advertises
`zwp_linux_dmabuf_v1`, and against a host without it falls through to
`QPainterCompositing` — a complete, already-shipping software path that
allocates through `ShmGraphicsBufferAllocator` and presents via `wl_shm`.
That is the same property family 2 relies on for wlroots' pixman renderer,
arrived at independently, and it is why v1 needs no compositor patch.

Unlike sway, **nothing needs selecting**. wlroots defaults to GLES and needs
`WLR_RENDERER=pixman`; KWin auto-selects per `supportedCompositors()`, so the
v1 launcher is specified to export **no compositor environment variable at
all** — no `KWIN_*`, no `AQ_*`, no `HYPRLAND_*`, no `WLR_*`. That launcher
does not exist yet (plan Task 3), and its dry-run suite is where the
four-empty-namespaces claim becomes an assertion instead of a design note.

## Status: v1 in progress — nothing here has been verified yet

v1 is being built against
[`docs/superpowers/plans/2026-08-13-kwin-adapter-v1.md`](../../docs/superpowers/plans/2026-08-13-kwin-adapter-v1.md),
and **Task 1 of 6 is the only one done**. At the time of writing, `kwin` is
not installed on the development machine, `kwin_wayland` has never been run
here, and there is no rig result for this family — the other three families'
numbers in [`docs/verification.md`](../../docs/verification.md) §1/§9/§11 have
no counterpart yet. Every "will" and "expected to" below is a prediction from
source reading, not a measurement, and is written that way deliberately.
The claims that must be measured before they can be believed are the whole
content of plan Tasks 2, 4 and 5.

## Scope call: standalone `kwin_wayland`; the full Plasma shell is deferred, not descoped

**v1 is standalone `kwin_wayland`** — a window manager plus whatever session
command the user names, which is the KWin equivalent of bare sway. It is not
`startplasma-wayland`, and it does not start `plasmashell`, a panel, KRunner,
System Settings or any other part of the Plasma desktop.

If you came here expecting the Plasma desktop, that is a reasonable thing to
expect from a family the roadmap calls "KWin/Plasma", so here is the reason
in full rather than a silence:

1. **Full Plasma's current startup path is a systemd user unit graph.**
   `plasma-core.target` → `plasma-workspace@wayland.target`, with
   `plasma-workspace-wayland.target` carrying
   `BindsTo=plasma-kwin_wayland.service` (research §4, independently
   cross-confirmed by Plow's drop-in targeting exactly that unit). A systemd
   **user** instance inside WSL requires `[boot] systemd=true` in
   `/etc/wsl.conf` and a VM restart — a distro-wide change to PID 1 that
   affects everything else you run in that distro. Position #1 in
   [`docs/discussions/convenience-vs-freedom.md`](../../docs/discussions/convenience-vs-freedom.md)
   forbids that as a default: someone who already has a working WSL setup
   must be able to install ours and have their setup behave exactly as
   before. No prior adapter needed anything of the kind.
2. **A session-manager unit graph is resident machinery**, which positions #3
   and #4 keep out of the default. The x11shim plan already deferred the same
   class by name, and that plan is sealed; deciding the opposite here would
   contradict a shipped decision.
3. **Standalone needs no systemd at all.** A D-Bus *session* bus is the only
   addition over what `$WAYLAND_DISPLAY` already provides, and
   `dbus-run-session` supplies one per launch with nothing left behind.
4. **It could not have been tested here regardless**: `plasma-workspace` is
   not installed, the parity rig has no systemd user session, and the whole
   thing would be unverified by construction.

**The one experiment that would settle it**, written down so that whoever
picks it up does not have to re-derive the question: install
`plasma-workspace` and find out whether `startplasma-wayland` 6.6.4 still
takes the `plasma-dbus-run-session-if-needed` non-systemd fallback, or
whether it now hard-requires a systemd user instance. Research §4 reads the
systemd graph as the "currently-primary" path and finds the legacy wrapper
still present — but nobody has run it. Until someone does, "needs systemd" is
a reading of the primary path, not a measured impossibility. Everything about
full Plasma is a separate plan.

One consent-relevant detail that falls out of the packaging, since it would
otherwise look like a contradiction: installing `kwin` **does** put
`/usr/lib/systemd/user/plasma-kwin_wayland.service` on disk (it ships in the
`kwin` package itself, not in `plasma-workspace`). That unit has **no
`[Install]` section**, so there is nothing for `systemctl --user enable` to
hook and nothing that starts it on its own — it runs only if something
`Requires`/`BindsTo` it, and the target that does
(`plasma-workspace-wayland.target`) ships in a package this family never
installs. We neither enable nor start it, and its `ExecStart` line
(`/usr/bin/kwin_wayland_wrapper --xwayland`) is not the command this family
runs.

## v1 — zero patches, and what that costs

**ZERO compositor patches, and zero Xwayland patches.** A discovery during v1
that one *is* needed is a blocked report, not a quiet commit — by definition
that is v2 scope. This family adds nothing to `adapters/hyprland/patches/`;
the sealed host-stack count stays at 21.

- **Version: whatever Fedora 42 ships.** `kwin-6.6.4-2.fc42` from the
  `updates` repo, one minor behind upstream stable (`v6.7.4`) — the same
  "Fedora trails upstream by one minor" pattern the wlroots research found
  independently. Recorded in
  [`docs/upstream-versions.md`](../../docs/upstream-versions.md). The install
  is **one** command, `sudo dnf install kwin`, and nothing else in this family
  needs root: a 24-package transaction, **14 MiB to download and 47 MiB of
  disk once installed** (dnf reports both, and they are not the same number),
  pulling `kwin-common`,
  `kwin-libs`, `kglobalacceld`, `kscreenlocker`, `libkscreen`
  (→ `kscreen-doctor`), `kwayland`, `libplasma` and `qt6-qttools` (→ `qdbus`)
  — and **not** `plasma-workspace`, which is the standalone scope showing up
  in the dependency graph.
- **Install `kwin`, never `kwin-wayland`.** `/usr/bin/kwin_wayland` ships in
  the **main `kwin` package** at 6.6.4; the separate `kwin-wayland`
  subpackage survives only at the stale `6.3.4` in the base `fedora` repo.
  Typing `dnf install kwin-wayland` happens to resolve correctly anyway,
  because `kwin` 6.6.4 carries `Obsoletes: kwin-wayland < 6.3.90` and both
  spellings produce a byte-identical 24-package transaction — but the docs
  say `kwin` and explain why, because a reader who pins `kwin-wayland` on a
  distro without that obsoletes line gets 6.3.4. Research §8 reports that
  `dnf install kwin-wayland` "found no matching package under this repo
  configuration"; that is not reproducible here and is corrected in place in
  the research doc.
- **The launcher is `kwin-wsl`, breaking this project's own naming pattern
  on purpose.** Families 1 and 2 name their launchers `hyprland-wsl` and
  `sway-wsl` after the binary they start. Here the binary's own package
  installs `/usr/bin/kwin` — a **symlink to `kwin_wayland`** in 6.6.4, but a
  real distro-owned path either way — so a `~/.local/bin/kwin` would shadow
  a distro binary for anyone whose `PATH` puts `~/.local/bin` first. Position
  #1 forbids that, so the repo name and the install name are both `kwin-wsl`.
- **Xwayland is OFF in v1**, and that is a decision with precedent rather
  than an omission. `kwin_wayland` spawns Xwayland only when `--xwayland` is
  passed, and v1 never passes it. KWin's `XwaylandLauncher::start()` builds a
  hardcoded argv with no `-shm` flag and no setter to request one (research
  §6), so an Xwayland spawned by KWin would reproduce the same glamor-death
  class family 1's patch 0003 exists to close. This is precisely the call
  family 2 made — `xwayland disable` is line 132 of
  `integration/config/sway-wsl.conf`, shipped and sealed. Research §8 argues
  the opposite, on the premise that "this project's other adapters already
  treat Xwayland-shm as mandatory scope"; two sealed branches say otherwise,
  and that conclusion is corrected in place.
- **Config is a cascaded KConfig file, not a snippet you `source`.** KWin has
  no `source`/`include` directive, so the pattern the other three families
  use cannot work here. The mechanism is KConfig's XDG cascade, and it was
  measured before the plan was written and re-measured in Task 1
  (kf6-kconfig 6.23.0, the same `libKF6ConfigCore` `kwin_wayland` links): a
  `kwinrc` in a directory named by `XDG_CONFIG_DIRS` supplies keys, the
  user's own `$XDG_CONFIG_HOME/kwinrc` **overrides** it, and dropping the
  directory from `XDG_CONFIG_DIRS` makes our keys vanish with no file ever
  edited. The design that follows from it, none of which is built yet: we
  **will** ship a `kwinrc` in our own directory, the launcher **will** prepend
  that directory to `XDG_CONFIG_DIRS`, your file always wins, and uninstall
  **will be** deleting one directory. That is the position-#1 promise made
  mechanical — as a specification for plan Task 4, not as something you can
  install today. The cascade behaviour itself is measured; what is unbuilt is
  the file and the launcher that use it. It is also still a `kreadconfig6`
  measurement rather than proof of what KWin itself reads; Task 4 re-derives
  it against a running `kwin_wayland`.
  Transcript:
  `.superpowers/sdd/2026-08-13-kwin-adapter-v1/task1-evidence/kconfig-cascade-probe.txt`
  (that directory is gitignored by design, so it is local to the machine the
  work was done on rather than part of the commit).
- **KWin's config-error channel: there is none, and that is the finding.**
  The same probe shows a bogus group or a bogus key returning **empty output
  at exit 0**. KConfig silently accepts anything — no parse error, no
  warning, no exit code. That is trap 3's hazard one layer worse (hyprlang at
  least has `hyprctl configerrors`), and the direct analog of the x11shim
  lesson that a log grep for config errors is vacuously green forever. The
  law this family works under: never assert "no config error"; assert the
  setting's read-back **and** its observable effect, with a negative control
  on the same host that measurably differs.
- **`dbus-run-session`, never `dbus-launch`.** Research §4 quotes the KDE
  wiki's `export $(dbus-launch)`, which leaves a daemon nothing reaps —
  `dbus-launch(1)` says so itself ("dbus-launch will exit, and dbus-daemon
  will not be terminated automatically on logout", and, for a text-mode
  session, "do not use dbus-launch"). Nothing resident without an explicit
  act is a project law, so the launcher **will** use `dbus-run-session`, whose
  own man page promises the bus "will run for as long as the program does,
  after which it will terminate", and **will** reuse an existing
  `$DBUS_SESSION_BUS_ADDRESS` rather than nesting a second bus. Both halves
  are plan Task 3's to build; the man-page properties behind them are quoted
  from the installed pages.
- **Two sockets, and the one that bites is the one you forget.**
  `kwin_wayland` has a `--wayland-display` (the host it connects to) and a
  `--socket` (the one its **own** embedded compositor serves). Its own help
  text says the second one "If not set `wayland-0` is used", so left alone it
  lands on a name a live desktop session may already hold. What it does when
  that name is taken — walk up, fail, or something else — has **not** been
  measured here, and the rule does not depend on knowing: the launcher will
  always pass an explicit per-run socket name and never let KWin pick, so the
  collision question never arises. That name is also specified to double as
  the cmdline discriminator for identity-resolved kills.

**What v1 will consist of, once the remaining tasks land** — none of these
files exist yet, and this list is a forward reference on purpose:
`integration/launcher/kwin-wsl` (the session launcher),
`integration/config/kwin/kwinrc` (the cascaded config directory),
`tools/parity-rig/run-kwin.sh` (the rig runner),
`tools/parity-rig/e2e-kwin.sh` (the standing suite),
`tests/launcher-kwin-dryrun.sh` (the dry-run contract) and
`docs/install-wsl-kwin.md` (the walkthrough). No patches, no `sources.lock`,
no build script — the list is complete.

### What is already known about the 6.6.4 binary, and what is not

Research §0/§1/§3/§6 reads KWin **`v6.7.4`**; Fedora 42 ships **6.6.4**. v1
reads no source, so nothing breaks, but no file:line citation in that document
has been checked against the version this family actually runs, and the
deferred v2 patch shape must re-derive every one of them against the pinned
tag before anyone budgets it.

The CLI surface has been read out of the shipped 6.6.4 binary — `dnf download`
plus `rpm2cpio`, with nothing installed — as a partial stand-in for the
`kwin_wayland --help` transcript the plan calls for, which is blocked until
the author installs the package. That read confirms `wayland-display`,
`socket` (described as "Name of the Wayland socket to listen on. If not set
`wayland-0` is used"), a positional `applications` argument ("Applications to
start once Wayland and Xwayland server are started") and an
`exit-with-session` option ("Exit after the session application, which is
started by KWin, closed") are all compiled into 6.6.4. It cannot show
short-option spellings, so whether `--socket` also answers to `-s` is
unresolved, and **absence in that read is not evidence of absence** — string
extraction proves a literal is present, never that a flag is missing.

## What the rig can and cannot prove

Nothing yet: no run has happened. What is already known about the *shape* of
the coming test is worth stating, because it is this family's one genuine
rig-compatibility gap.

`WaylandDisplay::initialize()` hard-fails at connect time if the host does
not advertise `wl_seat` (research §1, §7) — a materially stricter fatal
protocol list than wlroots, which never required a seat at all. The parity
rig's default headless Weston advertises none, by documented design
([`docs/parity-rig.md`](../../docs/parity-rig.md)), so bare headless is a
guaranteed, expected failure for this compositor and is run as a negative
control rather than skipped.

Research §7 concludes from this that a KWin rig runner "would need to default
to `--rdp` mode". That is one option and the worst one for automation: this
box's FreeRDP 3.24.2 ships only `xfreerdp`, `wlfreerdp` and `sdl-freerdp`, all
of which need a display, and `tools/parity-rig/view.sh` is explicitly
manual-only and blocks on a GUI window. A **nested seat-bearing host** was not
considered — family 6 measured a Hyprland host on the same headless rig
advertising `wl_seat` with `capabilities(0)`
([`docs/verification.md`](../../docs/verification.md) §12), so an intermediate
compositor supplies the global that Weston withholds. Plan Task 2 tests that
ladder, starting from the bare-weston death as its negative control, and the
whole thesis test is gated on the host being measured WSLg-shaped first:
`wl_seat` present, `zwp_linux_dmabuf_v1` and `wl_drm` both absent, read off
the registry KWin itself receives. A dmabuf-advertising host would prove the
opposite of the thesis rather than confirming it.

## v2 — GPU acceleration and Xwayland (scoped, not started)

Both need a patched, COPR-built `kwin`. Neither is v1 scope, and v1 needs no
COPR at all.

- **GPU-rendered, shm-presented — research §0's 3-commit series.** A
  render-device override in `WaylandBackend::initialize()` so a vgem node can
  be opened on a host with no dmabuf (directly analogous to aquamarine's
  `AQ_DRM_DEVICES` and wlroots' `WLR_RENDER_DRM_DEVICE`); the
  `supportedCompositors()` gate relaxed to offer `OpenGLCompositing` once
  that device exists; and the one real patch, shm staging in `importBuffer()`,
  reusing `importShmBuffer()` nine lines above it as its template. This series
  is *smaller* than wlroots' equivalent for one source-verified reason: the
  CPU-mapping primitive wlroots had to propose adding from scratch already
  exists in KWin's core (`GbmGraphicsBuffer::map()`), unconditionally, on
  every buffer type. Cursor needs no separate patch — `WaylandEglCursorLayer::doEndFrame()`
  calls the same `importBuffer()`. The env var that override would introduce,
  `KWIN_WAYLAND_RENDER_DEVICE`, belongs to KWin's own namespace and must never
  appear on the v1 path.
- **Xwayland `-shm` — research §6's 1-commit addition** to
  `XwaylandLauncher::start()`'s hardcoded argv, directly modeled on family 1's
  patch 0003.

Also deferred, with reasons, in the plan: the full Plasma shell (above);
layering family 6's rootful `-shm` Xwayland on a KWin host as a **patch-free**
route to X11 apps for this family; `kscreen-doctor` live output management; a
KWin patch adding a raw keymap-file-path config key, only if the user-level
XKB path and the `Options` route both fail; and harmonizing the four
launchers, dry-run suites or e2e suites onto shared machinery.

## What this adapter does not ship

No panel, no `plasmashell`, no theme, no wallpaper, no keybind rice, no
terminal, and nothing resident. What you will see is KWin's own stock default
plus our WSL wiring. The `kwinrc` this family ships **will** set only
load-bearing wiring, every key in it **will have to** be defensible as
machinery rather than taste, and the file **will** carry the justification per
key — position #4 applied literally, the same way the three existing config
packs already conform. That file does not exist yet; plan Task 4 writes it
under exactly those constraints and checks the zero-appearance-keys rule
mechanically. Choosing and installing a session command will be your job, and
the launcher is specified to print exactly what to run and which
`WAYLAND_DISPLAY` to run it with when you name none.

## Credit and differentiation: Plow (`phil-gg/configure-wsl2`)

[Plow](https://github.com/phil-gg/configure-wsl2) is the prior art for this
family and the most engineered single-DE WSL attempt in
[`docs/research/research-prior-art-survey.md`](../../docs/research/research-prior-art-survey.md).
Its architecture is `{WSLg's Weston} → {a second Weston running
kiosk-shell.so} → {kwin_wayland, via a systemd drop-in on
plasma-kwin_wayland.service}`, with genuine `d3d12` GPU wiring.

**Credit where it is due, on a specific technical point:** its drop-in targets
the objectively correct unit. This project's own independent reading of
`plasma-workspace-wayland.target` — `BindsTo=plasma-kwin_wayland.service` —
confirms that is exactly the right integration point for redirecting a nested
Plasma session's `WAYLAND_DISPLAY`, even though Plow's own repo never explains
why (its README carries an open `TO-DO: Document here what the script does`).
That is sound engineering, not guesswork.

**We differ in kind, not in degree**, and every difference below is a
consequence of one decision — one compositor hop instead of two:

- **No second Weston, no `kiosk-shell.so`.** KWin talks to WSLg's Weston
  directly. Plow's extra hop costs a whole compositor process and an extra
  composite/copy per frame, and is the strongest structural candidate for the
  cursor ghosting its own README lists as open (two independent compositors
  each drawing a cursor sprite).
- **No system-wide `/etc/environment.d` GPU pinning.** Plow writes
  `GALLIUM_DRIVER=d3d12` and `MESA_D3D12_DEFAULT_ADAPTER_NAME` into files that
  change the environment of *every* process in the distro. Position #1 forbids
  changing an existing WSL setup; anything of ours is per-launch and governed
  by [`docs/hardware-support.md`](../../docs/hardware-support.md)'s three
  guarantees, including the known-broken Intel Arc/Xe row and its documented
  escape.
- **No systemd drop-in, no systemd at all.** Standalone scope means no user
  unit graph, so nothing needs `[boot] systemd=true` and nothing survives the
  launcher exiting.
- **No hardware pin.** Plow is explicitly targeted at one device (Surface
  Laptop Studio 2, RTX 4050) with "fork and edit to target other hardware" as
  the maintainer's own framing.
- **Rig coverage rather than a single working machine.** That is the intent;
  it is not yet a claim — see the status note at the top of this file.

**The risk we are taking that Plow avoided, named rather than buried:** whether
WSLg's RAIL shell honours a direct xdg-shell fullscreen request. KWin can
*request* it (`WaylandOutput::init()` calls `setFullscreen()` from the
`--fullscreen` flag before the first commit, research §3), but whether WSLg
honours it the way a real kiosk shell forces it is a golden-device-only
question, and Plow's choice not to trust that path is evidence, not noise.
If the direct request turns out not to work, this family needs an answer to
the single-surface-collapse problem that Plow's second Weston solves, and it
will not be a second Weston. It goes on the golden-device list in
`docs/verification.md` when plan Task 6 writes that section.

Plow's own limitations are worth recording accurately rather than as a
put-down: cursor ghosting (open), no minimize/maximize, no Start Menu entry
for the nested session, and a clipboard bridge that is real but one-way
(Linux→Windows, via `wl-paste | clip.exe`), undocumented in its own Known
Issues. Last commit 2026-03-31, solo maintainer, issues disabled. Graded **C**
in the prior-art survey and independently the same in research §9. It is
evidence the *approach* produces a working session on real hardware — which is
more than most of the survey can say — not a template for a maintained,
portable adapter.
