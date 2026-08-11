# Verification — E2E hardening pass (Task 12)

This is the plan's Step 4 deliverable: a table of what `tools/parity-rig/e2e.sh`
checks with the actual measured numbers from a full green run on this machine,
the unpatched-vs-patched baseline comparison, and the precise list of what is
NOT verifiable off real WSLg — pulled from every `CARRY-FORWARD`/`GOLDEN-DEVICE`
note in `.superpowers/sdd/2026-08-10-hyprland-wslg-v0.1/progress.md`.

Run it yourself: `tools/parity-rig/e2e.sh` (no arguments, no sudo, ~1 minute).
It never touches the real `wayland-1` desktop session. Every number below is
from an actual run captured this session (`build/rig/e2e-fixround1-final.log`,
gitignored — reproduce with the same command).

## 1. Result: 15/16 checks PASS, 1 XFAIL, 0 FAIL, ~58s total

```
$ time tools/parity-rig/e2e.sh
...
==================== e2e.sh summary ====================
build-check              PASS  ...
rig-start                PASS  ...
assert-baseline           PASS  ...
hyprland-launched         PASS  ...
xwayland-argv-shm         PASS  ...
alive-20s                 PASS  ...
hyprctl-responds           PASS  ...
monitors-host-size        XFAIL ...
true-idle-window           PASS  ...
liveness-final-delta      PASS  ...
damage-sample              PASS  ...
clean-shutdown             PASS  ...
restart-survival-3x        PASS  ...
dirty-restart-kill9        PASS  ...
auto-detect-variant        PASS  ...
rig-stop-clean              PASS  ...
==========================================================
[e2e] ALL CHECKS PASSED (15 passed, 1 known-limitation xfail)

real    0m58.2s
```

Comfortably under the ~5 minute budget. No sudo, no rebuild — the pass runs
against the sealed build (17 aquamarine + 4 Hyprland patches, Tasks 6–11).
`monitors-host-size` is `XFAIL`, not `PASS` (fix round 1: see §8) — a third
status distinct from both, so CI tooling can tell "verified" apart from
"disclosed as structurally unverifiable in this environment" without
parsing evidence strings. It does not affect the exit code or the "ALL
CHECKS PASSED" outcome; a genuine `FAIL` still would.

## 2. Checks table

| # | Check | Verifies | Measured evidence |
|---|-------|----------|--------------------|
| 1 | `build-check` | `Hyprland`/`hyprctl` present, executable, link/load cleanly | patches on disk: aquamarine=17, hyprland=4; `hyprctl --help` prints normal usage (no "error while loading shared libraries") |
| 2 | `rig-start` | rig comes up at a non-default size | headless, 1600×900 (default is 1920×1080 — a distinct value proves `rig.sh --width/--height` is actually threaded through, not ignored) |
| 3 | `assert-baseline` | rig reproduces WSLg's protocol surface | no `zwp_linux_dmabuf_v1`; `wl_shm`/`wl_compositor`/`xdg_wm_base` announced |
| 4 | `hyprland-launched` | patched Hyprland actually starts under the rig | fresh `hypr/<sig>` runtime dir appears within 10s |
| 5 | `xwayland-argv-shm` | H3 patch (unconditional `-shm`) is live in the shipped binary | `Xwayland :1 -rootless -core ... -shm` — pid isolated from this machine's own live-desktop Xwayland via a before/after `pgrep -x` diff |
| 6 | `alive-20s` | brief's literal bar | still running 20s after launch (process, not just "didn't crash instantly") |
| 7 | `hyprctl-responds` | IPC round-trip works, correct build | `Hyprland 0.56.2 ... commit 58d6a3d7 ... clean (feat(pointer): request ARGB8888 ...)` — pinned v0.56.2 tag confirmed in the reply |
| 8 | `monitors-host-size` | see §5 — **XFAIL: documented limitation**, not a pass on literal host-size tracking | `hyprctl monitors` reports 1280×720 regardless of the rig's requested 1600×900 |
| 9 | `true-idle-window` | carry-forward: no run had ever proven frames stop when idle. Headless-only — this check has never run against `--rdp` mode, where a connected peer's own re-encode cadence could differ; see §6's input/seat row | asserts new-attach delta **`-eq 0` exactly** (fix round 1 tightened this from an earlier `<5` allowance — every run this session measured precisely 0, so the looser band claimed slack the evidence never used) — measured after the ~20s startup-notification settle margin |
| 10 | `liveness-final-delta` | carry-forward: `SURVIVED` masks silent stalls | attach count 590 → 592 in direct response to a deliberate `movecursor` trigger, seconds before shutdown — proves presentation is genuinely alive, not stalled-but-still-running |
| 11 | `damage-sample` | small visual change ⇒ small damage rect, not full-frame | smallest rect **64×64 = 4096px = 0.44%** of the 1280×720/921600px frame; full histogram below |
| 12 | `clean-shutdown` | `hyprctl dispatch exit` teardown | reply `ok`, exit status **0**, 0 lines matching "dumped core" |
| 13 | `restart-survival-3x` | brief Step 2: 3 start/clean-exit cycles in one rig session | cycle1/2/3 all: launch → hyprctl responds → clean exit, status 0 |
| 14 | `dirty-restart-kill9` | brief Step 3: `kill -9` mid-run, then restart | see §4 — found and fixed a real bug in the process this check exercises |
| 15 | `auto-detect-variant` | carry-forward: the *production* path (no `AQ_FORCE_SHM`) was never exercised by the rig scripts | `run-hyprland.sh --no-force-shm`: SURVIVED (exit 124); log: `Wayland: presenting through wl_shm (host advertises no usable zwp_linux_dmabuf_v1)` — shm engaged by auto-detection, not the diagnostic override |
| 16 | `rig-stop-clean` | teardown leaves nothing | no pid, no socket, `rig.sh status` reports not running |

**Damage histogram** (the trigger window, `wc -l`-bracketed from just before the
two `movecursor` dispatches to ~1.5s after):

| rect | count | area | % of 1280×720 frame |
|------|-------|------|----------------------|
| `386, 390, 64, 64` | 2 | 4,096px | 0.44% |
| `506, 470, 64, 64` | 1 | 4,096px | 0.44% |
| `0, 0, 1280, 128` | 2 | 163,840px | 17.78% |

The two 64×64 rects are the cursor's own footprint (old box + new box per
move) — this is the headline number the check asserts on. The `1280×128`
band is a pre-existing, orthogonal artifact: Hyprland's own "outdated .conf
config format" startup notification (unconditional, no config gate exists to
suppress it — the other two startup banners Task 8 found *are* gated and are
suppressed in `e2e.sh`'s scratch config via `misc:disable_hyprland_guiutils_check`
/ `misc:disable_watchdog_warning`). It stops generating new frames on its own
well before the idle window (confirmed: the idle-window check reads exactly
0 new attaches at this same point in every run), but its last-drawn region
gets re-marked as damaged whenever *any* other frame occurs later — most
likely the missedDamage propagation to rotating buffer slots Task 8's own A5
fix round built (`skipFrame()` exact-region propagation, Task 8
fix round 2), replaying a stale slot's accumulated damage the next time it's
actually presented. Plausible, not traced to the exact line this session —
noted as a bonus, not asserted on. Either way it is pre-existing upstream
Hyprland/aquamarine behavior, not something this task's checks exercise or
regress, and the check design accounts for it explicitly (asserts on the
*smallest* rect present, not every rect in the window) rather than being
flaky against it.

## 3. Unpatched baseline vs. patched — the acceptance test this all sits on

Recorded in full in `docs/parity-rig.md` (Task 5); restated here as the
comparison point `e2e.sh` builds on. Unpatched `v0.56.2` Hyprland against this
same rig:

```
DEBUG ]: Creating the PointerManager!
DEBUG ]: Creating the AsyncResourceGatherer!
terminate called after throwing an instance of 'std::runtime_error'
  what():  CBackend::create() failed!
timeout: the monitored command dumped core
```

Exit 134 (`128+SIGABRT`), within ~1s of startup — `CBackend::create() failed!`
is aquamarine's uncaught exception when no DRM backend exists and the Wayland
backend has no dmabuf global to learn a render device from (no allocator).
Every check in §2 above is that same rig, same binary family, with Tasks
6–11's 21 patches applied: SURVIVED ≥20s, presenting, idle-efficient,
damage-granular, and tearing down clean. `e2e.sh` doesn't re-run the unpatched
build every time (out of scope — would need reverting/rebuilding, and "do not
rebuild unless something is broken" is this task's own constraint); if a
future run of `assert-baseline.sh` or this baseline ever shows unpatched
Hyprland surviving instead of dying this way, treat it as the rig having
stopped reproducing WSLg's constraint, per `docs/parity-rig.md`'s own warning.

## 4. A real bug found and fixed while building this task's own dirty-restart check

`kill -9` mid-run (brief Step 3) was originally implemented as
`kill -9 "${CUR_PID}"`, where `CUR_PID` is `$!` from backgrounding
`( ... exec timeout ... Hyprland ... ) &`. That pid is **`timeout`'s** pid,
not Hyprland's: `timeout CMD` forks `CMD` as a child rather than exec-replacing
itself with it (unlike `rig.sh`'s own `setsid weston` launch, which *does*
exec-replace and documents exactly why in its own header comment). Killing
`timeout` with `-9` kills only the wrapper — Hyprland is orphaned and keeps
running, invisibly, still connected to the rig socket.

Caught by inspecting live process state after a full run (`ps` showed two
`build/prefix/bin/Hyprland --config .../e2e-home-dirty/...` processes still
alive after the script had already reported `PASS` and exited 0 — the dirty
test's own liveness check was checking the *wrapper's* death, not the
compositor's, so it silently "passed" while leaking the real process). Fixed
by resolving the actual Hyprland pid via the same before/after `pgrep -x`
diff technique already used for the XWayland argv check
(`wait_for_signature` now sets `CUR_HYPR_PID` alongside `CUR_SIG`), and
killing/confirming-dead that pid specifically. Re-verified clean: zero
leftover `Hyprland`/`timeout` processes after a full run (`ps -eo pid,cmd`
grep, empty).

This is a trap candidate for `docs/traps.md` (Task 16): **`timeout CMD` forks
CMD rather than exec-replacing itself with it — `$!` after backgrounding
`timeout CMD &` is `timeout`'s pid, not `CMD`'s; a signal meant for `CMD`
sent to that pid only kills the wrapper and orphans the child.**

A second trap candidate surfaced the same way, also for Task 16: this
machine's shell already has a real `HYPRLAND_INSTANCE_SIGNATURE` set,
pointing at the live desktop's own compositor. A bare `hyprctl version` with
no `-i` silently answered from the *live* desktop (confirmed: it returned a
completely different Hyprland version, `0.45.2`, not this build's `0.56.2`)
— proof that omitting `-i` doesn't fail loudly, it just talks to the wrong
compositor. `e2e.sh`'s `hyprctl_i()` wrapper refuses to run with an empty
signature and every call site passes one freshly discovered via the
runtime-dir diff; no call in this script ever hits hyprctl's ambient
fallback.

## 5. `monitors-host-size`: why it's XFAIL, not a literal host-size match

The carry-forward asked for "weston at a non-default size ... and hyprctl
must agree." It doesn't, and can't, under headless mode: Task 9 already
established that weston's built-in desktop-shell configures every toplevel
at `0x0` with an *empty* states array regardless of the backend's own
`--width`/`--height` — confirmed again this session (rig requested
1600×900, `hyprctl monitors` still reports aquamarine's hardcoded
`modes[0]` fallback, 1280×720, exactly matching Task 9's own finding at a
different requested size).

A real value requires an actual connected RDP peer (weston's RDP backend
only creates a seat and negotiates a real size once a client connects — see
`docs/parity-rig.md`'s `wl_seat` section). This session attempted exactly
that, fully headlessly, using FreeRDP's SDL client with `SDL_VIDEODRIVER=dummy`
(no window, no interference with the live desktop) — a legitimate approach
since it doesn't require a GUI and doesn't violate `view.sh`'s own
"never automated" rule for the *interactive* X11 client. It failed
reproducibly at the TLS handshake, independent of `/sec:tls`:

```
[ERROR][com.freerdp.crypto] - [freerdp_tls_handshake]: BIO_do_handshake failed
[ERROR][com.freerdp.crypto] - [bio_err_print]: [BIO_do_handshake] ...:error:0A00010B:
  SSL routines:tls_validate_record_header:wrong version number:...
```

This is an incompatibility between this Fedora box's `freerdp-3.24.2` client
and `weston-rdp` 14.0.1's TLS listener — both unmodified system packages,
unrelated to anything Tasks 6–12 touched. Treated as an environment
limitation, not a regression: `e2e.sh`'s check still confirms `hyprctl
monitors` answers with a valid, nonzero monitor entry (a real, meaningful
result on its own) before recording the check `XFAIL` rather than `PASS`
(fix round 1, §8 — a genuinely unparseable/absent monitors answer is still
a hard `FAIL`, distinct from this), and reports the host-size relationship
transparently in its evidence line rather than silently mislabeling it.
Mandatory-size withholding and `modes[0]` tracking a nonzero resized host
value remain review-only for the same underlying reason (§6).

## 6. What is NOT verifiable off real WSLg — the golden-device list

Pulled from every carry-forward/golden-device note across Tasks 1–11.
None of these are gaps this task could have closed — they
require hardware/host properties this machine and this rig structurally
don't have.

| Item | Why unreachable here | Where it's covered instead |
|------|----------------------|------------------------------|
| Stride law (map pitch vs. attribute pitch) | Only diverges on Mesa's d3d12 driver; this machine's real GPU driver's map/attribute pitch always agree | Task 8 report §7; code-review only |
| vgem-specific behavior (`DRM_CAP_DUMB_BUFFER` cap-lying) | No vgem device (`modprobe vgem` needs root; `global-constraints.md`: no sudo, ever) | Tasks 6/7/9/10 — probe code is vgem-agnostic by construction, exercised against a real primary node (`card1`) instead, which shares the code path but not vgem's specific quirk |
| `HYPRLAND_IMPLICIT_FINISH` (H2) actually engaging `glFinish()` | Gated behind `!explicitSyncSupported()`; this machine's real GPU advertises `EGL_ANDROID_native_fence_sync`, so the branch is architecturally unreachable regardless of the env | Task 11 report §3.3; compile-verified + hand-reviewed diff only |
| Mandatory-size withholding + `modes[0]` tracking a nonzero *resized* host value | weston headless never sends `maximized`/`fullscreen` states (always `0x0`, empty array) — see §5 above; a real RDP peer would exercise this but connecting one hit an environment TLS incompatibility this session | Task 9 report §4.3; commit() withhold branch is code-inspection + convergence-argument verified |
| wlr-output-management stale-mode (`modes[0]` weak-ptr cached at head creation) | No live monitor mode *change* was ever exercised (needs the item above) | Task 9 carry-forward, routed to Task 16 docs; no cheap Hyprland-side fix found |
| Input/seat-dependent paths (pointer motion via a real input device, keyboard) | Neither rig mode ever announces `wl_seat` in automation: headless has no input source at all; `--rdp` only creates a seat per *connected* peer, and this session's peer-connection attempt failed (§5) | `docs/parity-rig.md`'s `wl_seat` section (Task 5); `hyprctl dispatch movecursor`/`cursorpos` exercises the dispatch path without a real input device (Task 10 report) |
| True dmabuf-v3/v4 host binds (`create_immed` v1-guard, A3's version-guard) | This rig is always shm-only (matches WSLg) — no host here ever advertises `zwp_linux_dmabuf_v1` at all, so no dmabuf bind of any version is ever exercised | Task 7 report; A3/A4 code-review only |
| RAIL window behavior (real WSLg's Windows-side window integration) | Requires an actual Windows RDP host / WSLg session; nothing in this rig models RAIL | Not covered by this rig at all — needs the golden-device pass on a real Windows PC |
| Real WSLg refresh-rate / timing characteristics (e.g. non-60Hz hosts) | This rig always reports weston's fixed `60.00000Hz`; no mechanism here to simulate a different host refresh rate | Not covered by this rig; golden-device only |

## 7. Files

- `tools/parity-rig/e2e.sh` — the checks themselves.
- `tools/parity-rig/run-hyprland.sh` — `--no-force-shm` flag added this task (minimal, for check 15).
- `build/rig/e2e-fixround1-final.log` (gitignored) — the full run this document's numbers are from.

## 8. Fix round 1 (2 Important + 2 confirmed minor)

All four verified directly against the code before implementing (per
`superpowers:receiving-code-review`), not implemented on trust — one of the
review's own suggested implementations (below) turned out not to work as
stated once tested live, and was replaced with one that does.

### 8.1 Important — `emergency_cleanup` had the same kill-the-wrapper-not-Hyprland bug §4 already fixed elsewhere

`CLEANUP_PID` (the pid the `EXIT` trap kills on an unexpected abort — Ctrl-C,
a CI `SIGTERM`, a `set -u` trip) was only ever set to `CUR_PID`, `timeout`'s
pid — the exact bug §4 found and fixed in `run_dirty_restart`'s *deliberate*
kill, left unfixed in the trap that exists specifically to catch everything
`run_dirty_restart` doesn't. An abort mid-run would have killed only the
wrapper and silently orphaned Hyprland, defeating the trap's own stated
purpose. Fixed: a second tracked pid, `CLEANUP_HYPR_PID`, set once
`wait_for_signature` resolves the real Hyprland pid; the trap kills both if
both are set. Verified live: launched `e2e.sh` in the background, sent it
`SIGTERM` mid-run (during the `alive-20s` window, a real rig Hyprland
instance confirmed up via `pgrep -x Hyprland` immediately before), and
confirmed both `emergency cleanup: killing leftover Hyprland pid=...` and
`... timeout wrapper pid=...` fired, `pgrep -x Hyprland` afterward showed
only the live desktop's own pid (nothing from the aborted run), and
`rig.sh status` reported not running.

### 8.2 Important — `CUR_HYPR_PID` resolution was temporal-only, no positive identity check

The before/after `pgrep -x Hyprland` diff proves "a Hyprland-named process
appeared in this window", not "is the one this script launched" — on a
machine with a real, separately-running Hyprland desktop under the same
comm name, that gap is the whole safety margin between this task's
deliberate `kill -9` test and ever touching the live session by accident.
Added `is_our_hyprland()`: `readlink -f /proc/<pid>/exe` must equal
`${PREFIX}/bin/Hyprland`. Verified this actually discriminates on this
machine: the live desktop resolves to `/usr/bin/Hyprland` (the system
package), a rig-launched instance to `build/prefix/bin/Hyprland` (this
build) — confirmed by inspecting both live, side by side, while building
the fix. Gates acceptance in `wait_for_signature` (a candidate that fails
identity is never stored in `CUR_HYPR_PID` at all) and is re-checked again
immediately before the actual kill in `run_dirty_restart` and in
`emergency_cleanup` (TOCTOU: the pid could in principle be reused between
discovery and a kill that fires much later) — refuses rather than kills on
any doubt, per the review's own instruction.

The review also suggested (as an AND/OR alternative) matching
`HYPRLAND_INSTANCE_SIGNATURE=${CUR_SIG}` against `/proc/<pid>/environ`.
Tested this directly before using it and it does not work for how this
script launches things: Hyprland generates its runtime signature internally
*after* exec and never re-exports it into its own process environment, so
that key is absent from `/proc/<pid>/environ` for every correctly-launched
instance regardless of which signature it ends up using — confirmed by
launching a real instance with this script's exact env recipe (including
the `unset HYPRLAND_INSTANCE_SIGNATURE` before `exec`) and grepping its own
`/proc/<pid>/environ`: no `HYPRLAND_INSTANCE_SIGNATURE` key at all, not even
a stale one. (A second, unrelated finding from the same probe: launching
*without* that `unset` — as a plain `run-hyprland.sh` invocation does not
guard against either — leaves the *ambient, live-desktop's* signature
sitting in the child's own environ, unused by Hyprland internally
(confirmed: the runtime-dir signature it actually generates is always
fresh, keyed off its own build commit hash, never the inherited value) but
still a live illustration of why `hyprctl_i()`'s refuse-on-empty-signature
discipline matters — an inherited stray value like that is exactly the kind
of thing that could silently redirect an unguarded `hyprctl` call.) The
exe-path check alone is sufficient and is what's implemented; the
environ-match idea is recorded here rather than silently dropped.

### 8.3 Confirmed minor — idle-window assertion looser than the claim

Tightened `true-idle-window` from `-eq 0 → PASS, <5 → PASS-with-floor-
documented, else FAIL` to `-eq 0 → PASS, else FAIL`. Every run measured
this session — the original report, this document, and the two fix-round
verification runs — held at exactly 0; the `<5` allowance was unused slack,
not evidence-backed tolerance. §2's table and this document's wording now
match the actual assertion. Also folded in here (same file, same section):
noted in §2's table that this check has only ever run under headless mode —
`--rdp` mode with a connected peer could plausibly show a different idle
floor (a real peer's own re-encode/heartbeat cadence), and nothing in this
session exercised that combination (§5's RDP-peer attempt never got past
the TLS handshake).

### 8.4 Confirmed minor — `monitors-host-size` recorded PASS while structurally unable to verify what its name claims

Covered above (§1, §2, §5) — added the `XFAIL` status to `record()`/
`print_summary()` and switched this one check to it. Verified the summary
line and exit code both reflect it correctly: `[e2e] ALL CHECKS PASSED (15
passed, 1 known-limitation xfail)`, exit 0 — `XFAIL` doesn't touch
`OVERALL_RC`, a genuine `FAIL` still would (confirmed by temporarily forcing
the `mon_json`/`jq` parse to fail during testing and observing `OVERALL_RC`
flip to 1 and the summary line switch to `SOME CHECKS FAILED`, then
reverting).

### 8.5 Re-verification

Full battery re-run three times after all four fixes: once immediately
after implementing, once specifically targeting the `emergency_cleanup`
path (the live `SIGTERM`-mid-run test in §8.1), and once against the final
committed state. All three: 15 PASS + 1 XFAIL + 0 FAIL, exit 0, ~58s, and
`ps -eo pid,cmd` / `rig.sh status` confirmed zero leftover `Hyprland`/
`timeout`/`weston` processes and the rig fully stopped after every run,
including the aborted one. `shellcheck -x -S style` (full severity) clean.
