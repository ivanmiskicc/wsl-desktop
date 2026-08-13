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
v1 launcher exports **no compositor environment variable at all** — no
`KWIN_*`, no `AQ_*`, no `HYPRLAND_*`, no `WLR_*`. That is an assertion rather
than a design note: `tests/launcher-kwin-dryrun.sh` checks all four namespaces
are empty, and the e2e suite reads the compositing path back out of KWin's own
D-Bus (`Compositing Type: QPainter`).

## Status: v1 shipped, rig-verified, not WSLg-verified

v1 was built against
[`docs/superpowers/plans/2026-08-13-kwin-adapter-v1.md`](../../docs/superpowers/plans/2026-08-13-kwin-adapter-v1.md)
and all six tasks are done. The family's own suite is **28 PASS + 0 XFAIL**
([`docs/verification.md`](../../docs/verification.md) §13), against
`kwin-6.6.4-2.fc42` installed on the development machine, with the three
sibling suites still green in the same battery.

Two limits carry the same weight as that number. The rig reproduces WSLg's
*protocol surface* — no dmabuf, `wl_shm`-only — and is not WSLg: **no part of
this family has run on a real Windows host**, and §14 is the itemized list of
what that leaves open, including every Windows-side claim. And the host this
family needs (KWin requires `wl_seat` at connect time) advertises that seat
with `capabilities(0)`, so **no keystroke has ever reached KWin here**: the
keymap KWin serves its clients is measured end to end, the keypress is not.
Anything below that reads as a prediction rather than a measurement is marked
as one in place.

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
  edited. That is what ships: `integration/config/kwin/` holds the `kwinrc`
  and the `kxkbrc`, the launcher prepends that directory (only when a readable
  `kwinrc` is in it), your file always wins, and uninstall is deleting one
  directory. Re-derived against a **running** `kwin_wayland` rather than left
  at the `kreadconfig6` proxy it started as, in four arms: read-back, an effect
  visible outside KWin's own self-report, the user winning with a third value
  that is neither ours nor the default, and the user winning on the effect in
  both directions. One qualification the first measurement did not have: the
  prepend also outranks `/etc/xdg`, so a **system-wide** setting of the same
  key is replaced for this session — true of `kxkbrc`'s layout, documented at
  the point where it matters, and recoverable with a file of the user's own.
  Transcripts:
  `.superpowers/sdd/2026-08-13-kwin-adapter-v1/task{1,4}-evidence/`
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
  act is a project law, so the launcher uses `dbus-run-session`, whose own man
  page promises the bus "will run for as long as the program does, after which
  it will terminate", and reuses an existing `$DBUS_SESSION_BUS_ADDRESS`
  rather than nesting a second bus. Two things were learned by running it that
  reading could not have given: a TERM to the `dbus-run-session` **wrapper**
  orphans both the daemon and the compositor to PID 1, still running, so the
  launcher signals the child and never the wrapper; and the private bus'
  address has to be handed to the session deliberately, because KWin's
  `/proc/<pid>/environ` is root-owned and it cannot be read back off the
  process — without that the compositor and the session sit on different
  buses, which is the *common* case on WSL, where a plain shell has no
  `DBUS_SESSION_BUS_ADDRESS` at all.
- **Two sockets, and the one that bites is the one you forget.**
  `kwin_wayland` has a `--wayland-display` (the host it connects to) and a
  `--socket` (the one its **own** embedded compositor serves). Its own help
  text says the second one "If not set `wayland-0` is used", so left alone it
  lands on a name a live desktop session may already hold. What it does when
  that name is taken — walk up, fail, or something else — is still **not**
  measured, and the rule does not depend on knowing: the launcher always
  passes an explicit per-run socket name and never lets KWin pick, so the
  collision question never arises. That name doubles as the cmdline
  discriminator for identity-resolved kills. Two things the rig did add here:
  KWin binds and **announces** that socket before it checks the host's
  globals, so a socket appearing is not a readiness signal; and it does not
  remove the socket or its `.lock` when it dies, so a crashed run leaves
  litter that the launcher sweeps by the one name it generated itself.

**What v1 consists of** — all of it shipped, and this list is complete:
`integration/launcher/kwin-wsl` (the session launcher),
`integration/config/kwin/kwinrc` + `kxkbrc` (the cascaded config directory),
`integration/keymap/wsl-symbols` + `wsl-rules` (the XKB layout component and
the rules mapping that make the Super key and the two routed chords work),
`tools/parity-rig/run-kwin.sh` (the rig runner),
`tools/parity-rig/e2e-kwin.sh` (the standing suite),
`tests/launcher-kwin-dryrun.sh` (the dry-run contract) and
`docs/install-wsl-kwin.md` (the walkthrough). No patches, no `sources.lock`,
no build script.

### What is already known about the 6.6.4 binary, and what is not

Research §0/§1/§3/§6 reads KWin **`v6.7.4`**; Fedora 42 ships **6.6.4**. v1
reads no source, so nothing breaks, but no file:line citation in that document
has been checked against the version this family actually runs, and the
deferred v2 patch shape must re-derive every one of them against the pinned
tag before anyone budgets it.

The CLI surface was first read out of the shipped 6.6.4 binary before the
package was installed — `dnf download` plus `rpm2cpio`, nothing installed —
and then confirmed against `kwin_wayland --help` once it was. The installed
binary is byte-identical to the one that was read, so both reads describe the
same file. The help output confirms the whole flag table with 0 rows wrong and
0 missing, including the `-s` short spelling the string extraction could not
show and the `--drm` flag it recorded as *unresolved* rather than absent — the
one false negative in that method, which is exactly why "absence in a strings
read is not evidence of absence" was written down rather than assumed.

Three things the help text says that the strings read could not, and all three
changed a decision: `--exit-with-session` takes a **value**, not a bare flag;
the computed defaults are width 1024 / height 768 / scale 1 / socket
`wayland-0`; and there are 31 long options in the registered set. The
session hand-off was then decided by running both routes rather than by
reading either: the positional `applications` argument cannot carry a command
with flags in it (`QCommandLineParser` claims them and the process dies at
parse), and `--exit-with-session` works but answers a value its splitter cannot
turn into a program — an ordinary `FOO=bar /path/to/session` — by **starting
nothing and saying nothing** while the compositor survives with an empty
screen. Supervising a child was chosen for that failure mode, not for a
feature.

## What the rig can and cannot prove

The whole battery has run, and the answer is in
[`docs/verification.md`](../../docs/verification.md) §13/§14. What follows is
the one genuine rig-compatibility gap this family had, and how it was closed —
kept because the shape of the ladder is the reason the result means anything.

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
compositor supplies the global that Weston withholds. That is what was built,
starting from the bare-weston death as the negative control, and it held: a
nested `sway` with `WLR_RENDERER=pixman` supplies the seat and withholds
dmabuf. Measured off the registry KWin itself receives — which is the only
list that matters — 86 globals with `wl_seat=1`, `zwp_linux_dmabuf_v1=0` and
`wl_drm=0`, and 0 of KWin's 321 `bind` calls naming dmabuf or drm. A
dmabuf-advertising host would have proven the opposite of the thesis rather
than confirming it, so the gate is checked first on every run of the standing
suite. The `--rdp` rung was measured too and is blocked on tooling rather than
skipped — including the part that matters for anyone tempted to retry it: a
half-open RDP peer **wedges the rig** for Wayland clients as well
([`docs/parity-rig.md`](../../docs/parity-rig.md)).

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
route to X11 apps for this family; `kscreen-doctor` live output management;
`SO_PEERCRED` as a stronger socket-ownership proof than the one this family can
use (the kernel answers the peer pid, so `cap_sys_nice` cannot hide it — but
bash cannot read it without `python3` or a helper binary, which conflicts with
these launchers' deliberate coreutils-and-`/proc` floor); and harmonizing the
four launchers, dry-run suites or e2e suites onto shared machinery. One item
that *was* on this list is **dropped rather than deferred**: a KWin patch
adding a raw keymap-file-path config key. Its condition was "only if the
user-level XKB path and the `Options` route both fail", and it is unnecessary
— the user-level path works for the Super key, and the two routed chords
arrive through an XKB option requested from the environment. The whole keymap
story ships patch-free.

## What this adapter does not ship

No panel, no `plasmashell`, no theme, no wallpaper, no keybind rice, no
terminal, and nothing resident. What you see is KWin's own stock default plus
our WSL wiring — and with no session command, an empty grey compositor, which
is correct rather than broken. Position #4 applied literally: the shipped
`kwinrc` sets **zero keys**, checked mechanically, and that is not an
approximation of the rule but the result of applying it. Every candidate key
was measured first, and none could be shown to have an observable effect with a
negative control — including the screen locker, the one class the plan expected
to land there, which turned out to need a command-line flag because a config
key can stop a timer but cannot unregister a D-Bus method. The file ships
anyway because its presence is what gates the cascade for the whole directory,
and `kxkbrc` beside it carries the keyboard wiring that is left. Choosing and
installing a session command is your job, and the launcher prints exactly what
to run and which `WAYLAND_DISPLAY` to run it with when you name none.

The same rule kept a flag out: `--no-global-shortcuts` exists, and the arm that
passed it produced a D-Bus object list and service-name list identical to
stock, so this family has no observable for what it changes — a flag nobody has
watched take effect does not ship, exactly as a key would not.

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
- **Rig coverage rather than a single working machine.** A standing 28-check
  suite anyone can re-run, against a host measured to have WSLg's constraint
  set — with the honest other half stated in the same breath: Plow runs on real
  hardware and this family has never run on a Windows box at all. Neither of
  those is the same kind of evidence as the other.

**The risk we are taking that Plow avoided, named rather than buried:** whether
WSLg's RAIL shell honours a direct xdg-shell fullscreen request. KWin can
*request* it (`WaylandOutput::init()` calls `setFullscreen()` from the
`--fullscreen` flag before the first commit, research §3), but whether WSLg
honours it the way a real kiosk shell forces it is a golden-device-only
question, and Plow's choice not to trust that path is evidence, not noise.
If the direct request turns out not to work, this family needs an answer to
the single-surface-collapse problem that Plow's second Weston solves, and it
will not be a second Weston. Both halves are on the golden-device list,
`docs/verification.md` §14 — and note what v1 actually shipped in the
meantime: it does **not** pass `--fullscreen` at all. The host window is driven
from the Windows side by `restore-window.ps1` and `winmode.ps1`, the same
mechanism all four families use, which moves the question rather than answering
it.

Plow's own limitations are worth recording accurately rather than as a
put-down: cursor ghosting (open), no minimize/maximize, no Start Menu entry
for the nested session, and a clipboard bridge that is real but one-way
(Linux→Windows, via `wl-paste | clip.exe`), undocumented in its own Known
Issues. Last commit 2026-03-31, solo maintainer, issues disabled. Graded **C**
in the prior-art survey and independently the same in research §9. It is
evidence the *approach* produces a working session on real hardware — which is
more than most of the survey can say — not a template for a maintained,
portable adapter.
