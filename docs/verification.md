# Verification — E2E hardening pass (Task 12)

This is the plan's Step 4 deliverable: a table of what `tools/parity-rig/e2e.sh`
checks with the actual measured numbers from a full green run on this machine,
the unpatched-vs-patched baseline comparison, and the precise list of what is
NOT verifiable off real WSLg — collected from every task in
`docs/superpowers/plans/2026-08-10-hyprland-wslg-v0.1.md` as it landed.

Run it yourself: `tools/parity-rig/e2e.sh` (no arguments, no sudo, ~1 minute).
It never touches the real `wayland-1` desktop session. Every number below is
from an actual run captured this session (`build/rig/e2e-fixround1-final.log`,
gitignored — reproduce with the same command).

**Scope note (added with the wlroots adapter).** §§1–8 are the
aquamarine/Hyprland family and are unchanged. §9 and §10 cover the second
family — unpatched sway on wlroots — which has its own suite
(`tools/parity-rig/e2e-sway.sh`) and its own golden-device list. Neither
family has had its real-WSLg pass yet; §6 and §10 are the two itemized
accountings of what that leaves open.

**Scope note (extended with the x11shim and KWin adapters).** §11/§12 are the
third family and §13/§14 the fourth, each with its own parallel suite and its
own golden-device list. Four families, four suites, four accountings: §6, §10,
§12 and §14. No family has had its real-WSLg pass.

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

All four verified directly against the code before implementing, not
implemented on trust — one of the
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

## 9. wlroots/sway v1 — the second family's e2e results

Different suite, different compositor, same rig and same vocabulary:
`tools/parity-rig/e2e-sway.sh` (parallel to `e2e.sh` rather than a flag on
it — sway shares almost none of `e2e.sh`'s machinery, and branching the
standing Hyprland gate to accommodate a second compositor would have meant
editing the very file that gate protects). Run it yourself the same way:
`tools/parity-rig/e2e-sway.sh`, no arguments, no sudo.

**Result: 16 PASS + 1 XFAIL + 0 FAIL, exit 0** — against the *unpatched*
pinned pair (sway `1.12`, wlroots `0.20.2`), zero compositor patches on
disk. The run these numbers come from was captured at commit `05df324`
with a clean working tree; its transcript is preserved at
`.superpowers/sdd/2026-08-11-wlroots-adapter-v1/task5-evidence/e2e-sway-run.txt`
(the `.superpowers/` workspace is gitignored, like `build/rig/` above —
the reproduce command is what travels, not the log). Summary block,
verbatim from lines 28–46 of that file, elided only in the long evidence
strings:

```
build-check          PASS  sway version 1.12-8886939 ...; patches on disk: wlroots=0 (unpatched by design)
rig-start            PASS  headless, 1600x900 ...
assert-baseline      PASS  no dmabuf global, wl_shm/wl_compositor/xdg_wm_base announced (matches WSLg)
sway-launched        PASS  pid=1865093 (identity-checked as .../build/prefix/bin/sway) ...
alive-20s            PASS  still running 20s after launch
swaymsg-responds     PASS  1.12-8886939 (Aug 11 2026, branch 'HEAD')
outputs-host-size    XFAIL output WL-1 is 1280x720; rig requested 1600x900 — differ BY DESIGN ...
true-idle-window     PASS  0 new wl_surface.attach over a 5s quiet window (attach count held at 2)
liveness-client-map  PASS  attach count 2 -> 5 when a client mapped (pid=1869486, identity-checked) ...
damage-sample        PASS  6 rects; smallest 0.01% of frame (82px of 921600px), largest 400472px < full frame ...
clean-shutdown       PASS  swaymsg exit -> exit_status=0 core_dump_lines=0
generated-mode-line  PASS  config carried 'output * mode 1600x900' ...: output came up exactly 1600x900 AND presented 2 buffer(s) ...
mode-line-refresh-trap PASS control holds: 'output * mode 1600x900@60Hz' presents 0 buffers while IPC still answers (alive-but-blank) ...
restart-survival-3x  PASS  3/3 start+clean-exit cycles in one rig session
dirty-restart-kill9  PASS  identity-checked kill -9 mid-run confirmed dead ... fresh instance launched+answered IPC+exited cleanly
no-leftover-processes PASS no sway and no weston-terminal still running (identity-resolved via /proc/<pid>/exe, never by name) ...
rig-stop-clean       PASS  no pid, no socket, status reports not running
[e2e-sway] ALL CHECKS PASSED (16 passed, 1 known-limitation xfail)
```

Five of these are worth reading twice:

- **`build-check`: `patches on disk: wlroots=0`.** The zero-patch thesis
  is not a claim about intent, it is a counted property of the shipped
  tree — and the compositor that produced every other line here is stock
  upstream.
- **`generated-mode-line` and `mode-line-refresh-trap` are the two checks
  no Hyprland-side suite has**, and they exist because of the worst
  failure this project has found: a mode line with a refresh rate makes
  wlroots' backend reject the mode, sway disable its only output, and the
  session run *alive-but-blank* — IPC answering, clients in the tree,
  zero buffers ever presented (`docs/traps.md` #15). Measured both ways in
  one run: `output * mode 1600x900` → exactly 1600×900, 2 buffers
  presented; `output * mode 1600x900@60Hz` → 0 buffers. The
  refresh-trap check is written to XFAIL rather than FAIL if a future
  wlroots ever gains refresh support.
- **`outputs-host-size` is XFAIL for a *different* reason than `e2e.sh`'s
  same-named check.** There, weston's headless shell never tells the
  compositor a size. Here, that is still true, but the interesting half is
  that it is not a structural limitation at all: with a mode directive the
  size is honored exactly, which the check above proves. Host-size
  *tracking* — the thing the Hyprland path can only XFAIL — actually works
  on this path; what remains unverified is the Windows query that feeds it.
- **The idle floor is exactly 0**, with no clients and with a static
  client. Task 3's earlier "~191 attaches/5s steady" was its scrolling
  test client, not a floor.
- **Liveness had to change stimulus.** `e2e.sh` nudges the cursor; the
  headless rig advertises no `wl_seat`, so sway's `seat0` has capabilities
  0 and cursor commands succeed while damaging nothing. A mapped client is
  the only stimulus that produces frames here, and it is spawned with
  `WAYLAND_DEBUG` stripped so its own protocol stream cannot inflate the
  attach count.

Same session, same tree, no regressions elsewhere: `e2e.sh` (Hyprland)
15 PASS + 1 XFAIL, exit 0 (`task5-evidence/e2e-hyprland-run.txt:43-44`);
`tests/launcher-dryrun.sh` — the refactor gate, file untouched — 47/47;
`tests/launcher-sway-dryrun.sh` 36/36
(`task5-evidence/dryrun-suites.txt:104,183`). Both dry-run suites were
re-run again after this task's one-line change to the sway launcher's
error message and still report 47/47 and 36/36
(`task6-evidence/dryrun-suites-after-repoint.txt`).

What §9 does **not** cover, and should not be read as covering: the stock
distro-package path. Every number above is the pinned pair built from
source. Fedora's `sway-1.10.1` was checked only to the extent that the
shipped config pack, a launcher-shaped generated file, and the whole
copy-the-default-config-and-`include` arrangement validate clean on it
(`task6-evidence/config-pack-on-stock-sway.txt`); no rig battery has been
run against a distro binary.

## 10. sway-specific golden-device list

§6 is the Hyprland family's list. These are the wlroots/sway items — all
of them blocked on the same missing thing, a real Windows host running a
real WSLg session.

| Item | Why unreachable here | What is known instead |
|------|----------------------|------------------------|
| Unpatched sway presenting through **real WSLg** (not the rig's weston) | The rig reproduces WSLg's *protocol surface* (no dmabuf, `wl_shm`, no `wl_seat`), not WSLg itself: no RAIL, no RDP transport, no msrdc client | §9's whole battery, against that surface — the zero-patch thesis holds there with 1536 attaches on sway's own stream in Task 3's long run |
| `WLR_RENDERER=pixman` over the RDP hop | The rig's weston re-encodes nothing and has no peer; WSLg's Weston re-encodes every frame for the RDP client, at whatever cadence msrdc negotiates | Rig-side only: damage is genuinely per-region (smallest rect 82px, 0.01% of frame), idle floor exactly 0. Whether that translates into acceptable interactive latency through the encode+decode hop is unmeasured |
| XWayland-disabled **UX** — what a user actually sees when an X11-only app is started on sway v1 | Requires a real session and a real X11 app; and the reason the directive is there at all (wlroots spawning Xwayland with no `-shm`) can only be reproduced against a genuinely dmabuf-less *host* | The directive itself is verified: sway refuses to change it on reload ("xwayland can only be enabled/disabled at launch"), so v1's config decision cannot be flipped out from under the user at runtime. The failure it prevents is inferred from H3's Hyprland-side evidence, not observed on wlroots |
| `restore-window.ps1` actually **finding** the `wlroots - WL-1` window | No Windows host; `powershell.exe` is not reachable from this machine at all | Verified as far as it can be: the title string comes from the real `set_title` request in Task 3's wire log, and the launcher is proven to pass it through `wsl-common.sh` to the `.ps1` as `-TitlePattern` (dry-run assertions + a live `pwsh` parameter-binding check). Parameter passing is verified; window finding is not |
| `winmode`'s **two-argument** path on real Windows (`winmode <mode> '<pattern>'` → `winmode.ps1 -TitlePattern`) | Same — the wrapper's job is to call `powershell.exe` | The wrapper's one-argument shape is byte-identical to before the parameter existed (so the Hyprland path provably cannot regress); the two-argument shape was exercised by a standalone probe in Task 5, not by any test suite — `task5-evidence/winmode-wrapper-args.txt` walks both shapes plus four malformed calls, each stopping exactly where it should (the interop guard for the well-formed ones, the usage message for the rest). A quoted argument survives sway's config `exec` parser, measured against sway 1.12 |
| The refresh-rate trap (`docs/traps.md` #15) on real WSLg | Never observed outside the rig | Believed environment-independent *by construction*: wlroots' `output_test()` rejects a nonzero-refresh custom mode before any host interaction happens, so no property of the host can change the answer. Still listed here — "the source says it cannot depend on the host" is an argument, not a measurement, and this one costs a single launch to confirm |
| Host-mode tracking end to end (Windows primary display → `get-display-mode.ps1` → generated `output * mode`) | The Windows half of the chain does not exist here | The Linux half is measured: a generated `output * mode 1600x900` yields exactly 1600×900 back from `swaymsg -t get_outputs`. What the query returns on a real multi-monitor / mixed-DPI Windows setup is untested, as is the `WSLDESK_MODE` escape hatch's ergonomics when it is wrong |

## 11. x11shim v1 — the third family's e2e results

Third suite, third vocabulary-sharing parallel file:
`tools/parity-rig/e2e-x11shim.sh`, again parallel to the other two rather than
a flag on either, for the reason `e2e-sway.sh`'s header already gives at
length. Run it yourself the same way: `tools/parity-rig/e2e-x11shim.sh`, no
arguments, no sudo.

What this suite brings up is not a compositor but a whole **nested stack**: the
patched Hyprland on the rig, then a rootful Xwayland as one more client of that
Hyprland, then an X11 client inside *that*. Its liveness vocabulary therefore
means something one layer down from §1's and §9's — every attach count below is
read off **Xwayland's own** `WAYLAND_DEBUG` stream, not the compositor's.

**Result: 22 PASS + 1 XFAIL + 0 FAIL, exit 0** — with **zero patches on both
sides**, asserted rather than asserted-about: no `patches/` directory under
`adapters/x11shim`, zero `.patch` files anywhere under it, and the host stack
still exactly `aquamarine=17 + hyprland=4 = 21`. The run these numbers come
from was captured at commit `e329cf8`; its transcript is preserved at
`.superpowers/sdd/2026-08-12-x11shim-adapter-v1/task5-evidence/10-e2e-x11shim.txt`
(the `.superpowers/` workspace is gitignored, like `build/rig/` above — the
reproduce command is what travels, not the log). Summary block, lines 27–51 of
that file, with the long evidence strings elided (`...`) and the label column
narrowed to fit this page; nothing else is changed:

```
build-check            PASS  The X.Org Foundation Xwayland Version 24.1.9 (12401009) (stock /usr/bin/Xwayland, -shm documented in its own -help); ZERO patches both sides asserted ... host stack unchanged at aquamarine=17 + hyprland=4 = 21
rig-start              PASS  headless, 1600x900 ...
assert-baseline        PASS  no dmabuf global, wl_shm/wl_compositor/xdg_wm_base announced (matches WSLg)
hyprland-host-up       PASS  pid=265422 (identity-checked ...) on socket wayland-2 (never wayland-1) ... Hyprland 0.56.2 ...
xwayland-launched      PASS  pid=265585 on :1, identity-checked by the family conjunction (exe realpath + this run's own -auth + no -rootless ...); argv carries -shm and none of -rootful/-ac/-glamor
true-idle-floor        PASS  0 new wl_surface.attach over a 10s quiet window with NO X11 client connected (count held at 3) ...
alive-30s              PASS  still running AND still identity-checking 30s after launch (the plan's thesis floor is 30s)
liveness-client-map    PASS  attach count 3 -> 55 (+52 over 5s, ~10/s) on XWAYLAND'S OWN wire stream with a mapped X11 client ... presenting, not merely surviving
damage-sample          PASS  52 rects on the X server's own stream; smallest 2.65% of the 598x318 X screen (5040px of 190164px), largest 76800px < full frame ...
display-confusion      PASS  the stimulus is a client of OUR rootful server (xprop -name found its WM_CLASS on :1) and is NOT a host toplevel ... Note xwayland: 0 on that toplevel is CORRECT: a rootful server is a native Wayland client.
xside-sanity           PASS  the nested server answers X11: xprop -root carries _XKB_RULES_NAMES ..., xrandr reports a 598x318 screen on 1 connected output(s). Deliberately NOT xlsclients ...
software-gl-floor      PASS  GL works inside the -shm rootful server: device='llvmpipe (LLVM 20.1.8, 256 bits) ...', direct rendering=Yes, Accelerated=no ...
shm-control-run        XFAIL INFORMATIONAL ... WITHOUT -shm the server also came up on this host (:2 ... wl_shm buffers=0, dmabuf buffers=3, dmabuf binds=1) ... The rig therefore proves -shm WORKS and can never prove it is NECESSARY ...
survived-exit-124      PASS  run-xwayland.sh exited 124 = SURVIVED ... TERMed by us rather than dying on its own
clean-shutdown         PASS  teardown left nothing: Xwayland pid 265585 gone, host Hyprland pid 265422 gone, our own socket /tmp/.X11-unix/X1 present while the server ran and gone after, cookie ... gone, state file gone
config-snippet-load    PASS  shipped snippet included with one 'source =' line: hyprctl configerrors EMPTY (0 'Config error' lines) — ... the same call on an otherwise identical host loading a mutant copy ... reports 4 'Config error' lines ...
config-snippet-effect  PASS  snippet loaded via one 'source =' line: the rootful toplevel is class org.freedesktop.Xwayland, size 640,360 = the monitor's logical size (1280x720 @ scale 2), fullscreen: 2; the X screen INSIDE it followed to 640x360 (-geometry resizes for real, no viewport) ...
restart-survival-3x    PASS  3/3 full nested-stack cycles in ONE rig session, every one exit 124 = SURVIVED (never 0, which would be a clean Xwayland exit reported as DIED) ...
dirty-restart-kill9    PASS  identity-checked kill -9 of the rootful server mid-run: runner reported DIED at exit 137 (=128+SIGKILL, NOT 124 and NOT 0) ... a fresh nested stack came up and exited 124 on the same rig session
leftover-sweep-control PASS  positive control: with one leaked Xwayland (pid 296416, our own -auth cookie) and one leaked stimulus client (pid 296471, our own script path) deliberately alive, the sweep named BOTH — so the empty sweep below is a result, not a check that cannot fail
no-leftover-processes  PASS  nothing left running ... all identity-resolved via /proc/<pid>/exe plus cmdline, never by name; and no cookie files left in /run/user/1000
x0-untouched           PASS  /tmp/.X11-unix/X0 byte-identical before and after the whole suite (inode=79 mtime=1786516057 ...) ... and all 7/7 runner runs enforced the same law for themselves
rig-stop-clean         PASS  no pid, no socket, status reports not running
==========================================================
[e2e-x11shim] ALL CHECKS PASSED (22 passed, 1 known-limitation xfail)
```

Six of these are worth reading twice:

- **`shm-control-run` is XFAIL on purpose, and it is the honesty constraint in
  one line.** Without `-shm` the server *also* came up on this host, took the
  dmabuf path (`wl_shm` buffers 0, dmabuf buffers 3) and lived. That is the
  opposite of what WSLg would do, and it is expected: this box exposes a real
  render node, so glamor has a device to use, where WSLg's main device is vgem
  and glamor dies on the first attach. **The rig proves `-shm` works and can
  never prove it is necessary.** Necessity rests entirely on patch 0003's
  WSLg-tested finding and stays a golden-device item in §12. No control run on
  this rig is ever recorded as a PASS that proves the thesis.
- **`true-idle-floor` and `liveness-client-map` are each other's control**, on
  the same log in the same run: 0 new attaches over a 10s quiet window with no
  X11 client, then 3 → 55 the moment one maps. On real WSLg every frame is an
  RDP re-encode, so the idle floor is a bandwidth number, not a cosmetic one.
- **`xside-sanity` deliberately does not use `xlsclients`.** With no window
  manager in the session nothing sets `WM_STATE`, so it answers empty while
  clients are perfectly happy — `docs/traps.md` #19. The check reads
  `xprop -root` and `xrandr` instead, and says so in its own evidence line.
- **`config-snippet-load` is only worth something because of its negative
  control.** An empty `hyprctl configerrors` proves nothing on its own, so the
  suite also loads a mutant copy of the snippet on an otherwise identical host
  and requires *that* to report 4 `Config error` lines. Validation is
  `configerrors` only: grepping the compositor log for config errors is
  vacuously green forever, because Hyprland has no such log channel
  (`docs/traps.md` #20).
- **`leftover-sweep-control` exists for the same reason**, one layer over. An
  empty leftover sweep is not a result unless the sweep can fail, so a leaked
  Xwayland and a leaked stimulus client are deliberately left alive first and
  the sweep must name both before its empty answer counts.
- **`survived-exit-124` asserts `-eq 124` and treats `-eq 0` as a named
  failure.** A clean Xwayland exit logs `DIED` but returns 0 through the
  inherited runner contract, so "exit 0" is the one result that would look like
  success and mean the opposite.

Same battery, same tree, no regressions elsewhere: `e2e.sh` (Hyprland) 15 PASS +
1 XFAIL and `e2e-sway.sh` 16 PASS + 1 XFAIL, both green back to back with the
new suite, and the three dry-run suites at 47/60/93
(`task5-evidence/11-e2e-hyprland.txt`, `12-e2e-sway.txt`, `13-`/`14-`/`15-`).
Every other shipped file was proven byte-identical to the previous commit by
`git diff` rather than by inspection.

What §11 does **not** cover, and must not be read as covering: anything
Windows-side, anything input-related, and `-shm` necessity. §12 is that list.

## 12. x11shim-specific golden-device list

§6 is the Hyprland family's list and §10 the sway family's. These are the
x11shim items. Two things make this list structurally longer than the other
two: the family's whole *point* is a keyboard-driven X11 world, and this rig
advertises **no `wl_seat` at all** — so every keystroke in the design is
unmeasured by construction, not by omission.

| Item | Why unreachable here | What is known instead |
|------|----------------------|------------------------|
| **`-shm` necessity on real WSLg** | This box exposes a real render node (`/dev/dri/renderD128`), so the host can advertise usable dmabuf and glamor has a device. The flagless control server came up and lived here — the opposite of the WSLg answer | `-shm` is proven to WORK: 8 `wl_shm_pool.create_buffer`, zero `zwp_linux_buffer_params_v1` and zero `wl_drm` buffers, with Xwayland never even binding `wl_drm` or `zwp_linux_dmabuf_v1` although the host advertised both. Necessity rests on patch 0003's WSLg-tested vgem finding, one layer up |
| **Keymap propagation** (`wl_keyboard.keymap` actually arriving) | The rig's host announces `wl_seat` with `capabilities(0)` → no `wl_keyboard` → no keymap event is ever sent. Measured, not assumed: `wl_seat#17.name("Hyprland")` then `capabilities(0)`, and Xwayland fell back to its own default (`setxkbmap -query`: evdev/pc105/us) | Only the *fallback* branch has ever executed live, and it works end to end: `xkbcomp -w0` validates the file (61687 compiled bytes), the live nested server has 0 `<FK24> → Super_L` lines before the load and 1 read back out of the running server after. The "it already arrived" branch has never run. The manual `rig.sh start --rdp` + `view.sh` procedure that *could* settle it is written out in the x11shim task-2 report §7 |
| **The routed keys reaching a window manager inside the nested session** (Super→F24→`Super_L`, Alt+Tab→`Alt+F13`, Alt+F4→`Alt+F14`) | No `wl_seat`, no keystroke, and no window manager: this machine has no `i3`, `openbox` or `twm` installed and no way to install one | The keymap file demonstrably produces those keysyms (`xkbcomp -w0 -xkb` expansion), and the router's Windows half is syntax- and compile-verified as everywhere else. The bind examples in `docs/install-wsl-x11.md` step 4 are written from upstream documentation and have **never been run** — the doc says so in place |
| **Hyprland's own binds still firing while the X window is focused** | Same: no seat, no focus, no keystroke | Expected by construction — a compositor bind is matched before the key is forwarded to any client — and stated as an expectation rather than a result in both the snippet and the install doc. This is the one that decides whether Super+Shift+F11 can get you out of fullscreen with an X session inside |
| **`winmode` fullscreen/windowed/minimize with an X session inside** | Requires a real WSLg host window and a real keystroke; neither exists here | The nesting argument is sound and partly checked: the rootful server is a Hyprland client, not a second WSLg-presented window, so there is still exactly one host window for `winmode` to drive. That the *call* is made correctly is inherited from the Hyprland family's own verification; that the right window is found is golden-device on all three families |
| **`/tmp/.X11-unix` under Ubuntu 26.04's read-only layout, with a SECOND X server in play** | This machine has an ordinary writable `/tmp/.X11-unix`; the read-only-mount layout only exists on that distro under WSL | The Hyprland launcher's converger handles four layouts including that one, and has already run by the time this launcher starts — this one converges nothing. It *reads* the directory (the free-number scan), its server binds one socket in it, and the only write the launcher itself ever makes there is unlinking its own leftover socket on exit, guarded on nothing being bound at that path and on our owning the file (`integration/launcher/xwayland-wsl`, `remove_own_x_socket`). What is untested is the combination: a converged read-only layout with our server binding a second socket beside WSLg's `X0`, and that unlink on the same mount |
| **Multi-monitor** | The rig has exactly one output, `1280x720 @ scale 2`, in every run ever made | The `-geometry` path is proven to track the toplevel 1:1 (an 800x600 start became exactly the compositor's 640x360 logical output). Nothing is known about what a second output does to a rootful X screen |
| **Per-app `d3d12` stability inside the nested session** | No `/dev/dxg` here, so the `d3d12` gallium module resolves but cannot create a screen. The pin fails at screen creation rather than loading | The composition mechanism *is* measured (`docs/traps.md` #21), and so is the fact that the nested world can be accelerated at all — `GALLIUM_DRIVER=zink` gave a real hardware context inside the `-shm` server. On WSLg the d3d12 pin will LOAD, so the documented failure message will not appear; expect a silently accelerated context, which on Intel Arc/Xe is the black-at-full-FPS one |
| **The launcher's `assert_socket_is_ours` CONTESTED and not-ours branches** | Both require another process to bind our display number in the window between the scan and the assertion. Nothing on this box does that, and forcing it would be simulating the check rather than testing it | The classifier was reviewed against a real `/proc/net/unix` including the detail that makes CONTESTED a true positive (accepted server-side sockets inherit the listener's path, so a foreign inode at our path is not a reading artefact). The *ours-alone* branch runs on every single launch and is heavily exercised; the two failure branches have never fired live, and both are deliberately non-fatal — by the time they run the session is already starting, and a wrong answer is something to shout about rather than tear a working session down over |
| **The launcher winning the display race in production** | It scans, then binds, and nothing reserves the number in between | An inference from the mechanism, not a measurement. The post-start assertion reports a loss rather than preventing one, and the gap is named here rather than papered over. In practice the launcher starts long after the session's own servers, which is when the scan is at its most reliable |

## 13. KWin v1 — the fourth family's e2e results

Fourth suite, fourth vocabulary-sharing parallel file:
`tools/parity-rig/e2e-kwin.sh`, again parallel to the other three rather than a
flag on any of them, for the reason `e2e-sway.sh`'s header gives at length. Run
it yourself the same way: `tools/parity-rig/e2e-kwin.sh`, no arguments, no
sudo.

What this suite brings up is a **nested pair**: the rig's headless Weston, then
sway with `WLR_RENDERER=pixman` as its client, then a stock unpatched
`kwin_wayland` inside *that*, then a client inside KWin. The intermediate sway
is not decoration and not a second compositor this family ships — it is there
because **KWin hard-fails at connect time on a host with no `wl_seat`**, which
the rig's bare headless Weston deliberately has none of. What sway supplies is
the seat; what it withholds, like WSLg, is dmabuf. Every presentation figure
below is read off **KWin's own** `WAYLAND_DEBUG` client-side stream.

**Result: 28 PASS + 0 XFAIL + 0 FAIL, exit 0** — with **zero patches on both
sides**, asserted rather than asserted-about: `adapters/kwin` exists (so the
count is not vacuous), it has no `patches/` directory and zero `.patch` files
anywhere under it, and the host stack is still exactly
`aquamarine=17 + hyprland=4 = 21`. The run these numbers come from was captured
at commit `9cc07af`; its transcript is preserved at
`.superpowers/sdd/2026-08-13-kwin-adapter-v1/task5-evidence/battery-e2e-kwin.txt`
(the `.superpowers/` workspace is gitignored, like `build/rig/` above — the
reproduce command is what travels, not the log). Summary block from that file —
**condensed, not verbatim**: the check labels, the PASS column and every figure
are that file's own, and the evidence prose is shortened (elisions marked
`...`, clauses tightened, the label column narrowed to fit this page). Every
number below re-derives from the preserved transcript; the sentences around the
numbers are this page's:

```
build-check                 PASS  kwin 6.6.4 (stock /usr/bin/kwin_wayland, cap_sys_nice=ep); runner + launcher + the 4-file config/keymap pack all present ... ZERO patches asserted NON-VACUOUSLY: adapters/kwin EXISTS, has no patches/ dir and 0 .patch files, host stack unchanged at aquamarine=17 + hyprland=4 = 21
keymap-instrument           PASS  built clean at build/rig/e2e-kwin-keymap-dump (cc -O1 -Wall -Wextra, 0 warnings) ... Checked BEFORE anything leans on it, because an absent instrument and a compositor serving nothing produce the identical '<no keymap>' reading.
rig-start                   PASS  headless, 1600x900 ...
assert-baseline             PASS  no dmabuf global, wl_shm/wl_compositor/xdg_wm_base announced (matches WSLg)
kwin-identity               PASS  pid=421277 identity-checked by the family conjunction: comm=kwin_wayland + this run's own ' -s wsl-kwin-421179 ' in cmdline + starttime + ppid == the dbus-run-session wrapper; and /proc/421277/exe reads back EMPTY on this live, healthy process — the cap_sys_nice non-dumpable property the other three families' identity check would have silently inverted into a false DIED
qpainter-compositing        PASS  KWin's own D-Bus channel answers directly (not the shm fallback the plan allowed): 'Compositing Type: QPainter', 'Compositing is active', 'Name: KWin::Wayland::WaylandBackend' ...
host-globals-wslg-shaped    PASS  the registry KWIN ITSELF receives carries 86 globals: wl_seat=1, zwp_linux_dmabuf_v1=0, wl_drm=0 — the WSLg shape ... Across 321 bind calls KWin makes, 0 name dmabuf or drm ... 2220 client-side + 876 server-side wire lines out of 3321 total
survived-exit-124           PASS  run-kwin.sh exited 124 SURVIVED: still running AND still satisfying the identity conjunction at the 40s timeout instant, TERMed by us rather than dying on its own
shm-only-presentation       PASS  wl_shm.create_pool=15, wl_shm_pool.create_buffer=3 (>0), zwp_linux_buffer_params_v1.create=0 (==0). Re-derived from the preserved wire log, not from the runner's own arithmetic.
true-idle-floor             PASS  4 non-nil wl_surface.attach over a 40s run with NO client connected, all of them in the startup burst and none after — a bounded floor, not a stalled or a spinning compositor.
liveness-client-stimulus    PASS  KWin presented 6 non-nil buffers to the host with foot mapped, against an idle floor of 4 in the same rig session ... The stimulus' OWN traffic is separately visible as 2 server-side attaches and is deliberately NOT the thesis figure
damage-locality             PASS  4 damage rects on KWin's own client-side stream; smallest 216128px, largest 881716px — per region rather than whole-frame. Deliberately not a percentage: this family cannot read its nested output size ...
launcher-session-supervised PASS  the session ran INSIDE the compositor the launcher started ...; it inherited XDG_CONFIG_DIRS with our cascaded directory PREPENDED and /etc/xdg still behind it; and the launcher propagated the session's exit status exactly (session exited 7, launcher exited 7)
launcher-bus-handback       PASS  the session and the compositor share ONE private bus, asserted POSITIVELY: ... and the session actually reached org.kde.KWin over it (supportInformation, 4177 bytes, carrying 'Compositing Type: QPainter')
launcher-qt-logging         PASS  QT_FORCE_STDERR_LOGGING reached KWin, proven by the PRESENCE of a line KWin is known to print rather than by the log being non-empty ... This is the behavioural coverage the dry-run suite structurally cannot give
launcher-term-the-child     PASS  TERM went to the CHILD, proven behaviourally: after the launcher exited, ZERO processes carrying this run's own socket token survive ... Signalling the wrapper instead would have left the daemon and the compositor reparented to PID 1 and still running.
launcher-per-run-files      PASS  all three per-run files are gone after a clean exit (socket, .lock, .dbusaddr) — swept by the launcher itself, and only ever the one name it generated
launcher-teardown-order     PASS  with the launcher TERMed while its session was still running ... the session is stopped at line 43 and the compositor it runs inside at line 44 of the launcher's own output ... And no session survived the launcher
served-keymap-content       PASS  all three keys read as CONTENT out of the keymap KWin actually SERVES (65586 bytes): FK13=F13, FK24=Super_L folded into Mod4, FK14=F14 — with a MUTANT CONTROL on an otherwise identical host and launcher with the pack NOT installed (65527 bytes): FK13=XF86Tools, FK24=<absent>, FK14=XF86Launch5
launcher-xkb-export-branches PASS both branches measured from the SESSION'S OWN environment, not from the announcement: pack installed -> XKB_DEFAULT_OPTIONS='wsl:fkeys'; pack absent -> '<unset>', exported 0x AND SAID SO 1x
sigusr1-launcher-robustness PASS  SIGUSR1 to the launcher mid-session -> exited 138; compositor gone, supervised session gone, per-run files left behind: none ... bash runs the EXIT trap BEFORE dying of an unhandled fatal signal and then re-raises
restart-survival-3x         PASS  3/3 full start+survive+clean-teardown cycles in ONE rig session, every one identity-checked and exit 124 = SURVIVED (never 0, which would be a clean compositor exit reported as DIED)
scratch-home-reset          PASS  the runner resets its scratch HOME between runs ... and the kwinrc now present is KWIN'S OWN — it carries [Desktops]/[Tiling]/[Xwayland] groups nobody in this project wrote
dirty-restart-kill9         PASS  identity-checked kill -9 mid-run: the runner reported 137 DIED by SIGKILL — NOT 124 and NOT 0; the socket and .lock KWin LEAKS on its death path were both swept by the runner's backstop; a fresh instance came up and exited 124 on the same rig session
leftover-sweep-control      PASS  positive control, run BEFORE the sweep is trusted: with one process of each swept class deliberately alive, the sweep NAMED ALL THREE ... an earlier version of this control planted the stimulus with a token in ARGV, which no real leaked foot ever has, so the sweep's stimulus class could match its own plant and nothing else
no-leftover-processes       PASS  nothing left running ... all identity-resolved by walking /proc and reading comm, cmdline and environ, never by name
live-desktop-untouched      PASS  inode=68 mtime=1786516056, identical before and after the whole suite — and no KWin started here wrote into the host user's own config directory (~/.config/kwinrc, kxkbrc, kwinoutputconfig.json and xkb/ all still absent), because every run used a scratch HOME
rig-stop-clean              PASS  no pid, no socket, status reports not running
==========================================================
[e2e-kwin] ALL CHECKS PASSED (28 passed, 0 known-limitation xfail)
```

Seven of these are worth reading twice.

- **`host-globals-wslg-shaped` is the check that keeps every other line from
  being vacuous**, and it is proven positively rather than by a bare
  `grep dmabuf` — which reads *hits* on this host, because wlroots advertises
  `zwlr_export_dmabuf_manager_v1`, the screen-**capture** protocol, and that is
  not the buffer-**submission** protocol `supportedCompositors()` gates GL on.
  The suite counts KWin's own `wl_registry.bind` calls instead: 0 of 321 name
  dmabuf or drm, so "never bound" and "bound but unused" are distinguished.
- **`qpainter-compositing` is a direct measurement, not the shm fallback the
  plan permitted.** KWin's own D-Bus `supportInformation` says
  `Compositing Type: QPainter` in as many words. Getting to that bus needed a
  trick, and the trick is the same finding as the check below it: KWin's
  `/proc/<pid>/environ` is root-owned, so the run's private-bus address has to
  come from a sidecar file the runner wrote rather than from the process.
- **`kwin-identity` asserts a *negative* property on purpose.**
  `/usr/bin/kwin_wayland` carries `cap_sys_nice=ep`, so the kernel makes
  `/proc/<pid>/exe` unreadable — and the suite asserts it reads back empty, so
  that the day a distro ships KWin without file capabilities is a day the suite
  says so rather than a day an inherited check silently starts "working". The
  identity conjunction that replaces it (`comm` + this run's own `-s` socket
  token + starttime + ppid) is stricter than the exe compare it replaces
  (`docs/traps.md` #27).
- **`true-idle-floor` and `liveness-client-stimulus` are each other's control**,
  in the same rig session: 4 non-nil attaches over a 40s run with no client,
  all in the startup burst, against 6 with `foot` mapped. The counts are small,
  so the claim rests on the idle-vs-stimulus difference rather than on volume —
  and on the causal interleaving Task 2 measured to the microsecond (each KWin
  presentation follows a client presentation by a few milliseconds).
- **`served-keymap-content` reads keysyms, never a byte count.** The keymap
  text is column-aligned, so `XF86Tools` → `F13` leaves the size *exactly*
  unchanged — which is precisely how two dead lines shipped in this family
  once. The check compiles a ~60-line core-Wayland client, receives
  `wl_keyboard.keymap` and reads the resolved symbols, with a mutant control on
  an otherwise identical host and launcher.
- **`launcher-qt-logging` and `launcher-term-the-child` are behavioural
  coverage the 113-check dry-run suite structurally cannot give.** Deleting the
  real `QT_FORCE_STDERR_LOGGING` export, the real bus hand-back or the real
  `terminate_session` call leaves that suite **fully green**, because a dry run
  never spawns anything. That was re-measured at the current check count rather
  than inherited as a claim.
- **`leftover-sweep-control` fixed a real blindness rather than confirming
  one.** Its earlier version planted a stimulus client carrying the run's token
  in `argv`, which no genuinely leaked client ever has (the runner passes the
  socket through the *environment*), so the control and the check agreed with
  each other while both were blind to the thing they were named for. The
  shipped control plants the real shape.

**No check in this suite is XFAIL, and that is not a claim of superiority.**
The other three suites each carry one structurally-unverifiable check that
still records a result (host-size tracking, `-shm` necessity). This family's
structurally-unverifiable items are not shaped like checks at all — they are
Windows-side and keystroke-side, so they are itemized in §14 instead of being
recorded here as a pass with an asterisk.

**The host ladder, including the rungs that failed**, because the negative
control is what makes the working rung mean anything:

| Rung | Host | Result |
|---|---|---|
| **H0** | bare headless Weston on `wsl-parity-0` | **DIED, expected** — exit 1 with KWin's own `kwin_wayland_backend: wl_seat isn't supported by the host compositor`. Preserved as the negative control. It also showed KWin binding and announcing its own socket *before* checking the host's globals, so a socket appearing is not evidence of a working compositor |
| **H1** | `sway` 1.12 with `WLR_RENDERER=pixman`, nested on the rig | **The load-bearing rung.** Supplies `wl_seat`, withholds dmabuf — the WSLg constraint set — and everything in §13 runs here |
| **H2** | `weston --rdp` with an attached peer | **Blocked on tooling, not passed.** Measured rather than assumed: with no peer the RDP backend advertises 18 globals and `wl_seat` is not among them, so KWin dies for the same reason as H0. `sdl-freerdp` *does* run headless, but the RDP/TLS handshake never completes between freerdp 3.24.2 and the freerdp weston 14.0.1 links, and a half-open peer **wedges the rig** — a plain probe afterwards timed out having seen zero globals. That is a stronger reason to leave the rung alone than "no headless client exists", which is what an earlier report inferred and never tested. H2 does not matter to the thesis: H1 already supplies the host it needed |

Same battery, same tree, no regressions elsewhere: `e2e.sh` 15 PASS + 1 XFAIL,
`e2e-sway.sh` 16 PASS + 1 XFAIL and `e2e-x11shim.sh` 22 PASS + 1 XFAIL, all
green back to back with the new suite in one uninterrupted run with nothing
else touching the rig, and the four dry-run suites at 47/60/93/113
(`task5-evidence/battery-e2e.txt`, `battery-e2e-sway.txt`,
`battery-e2e-x11shim.txt`, `battery-launcher-*.txt`). "One battery" means
back-to-back in one invocation: `rig.sh start` refuses an already-running rig,
so each suite necessarily owns its own start and stop, and each one's own
`rig-start` / `rig-stop-clean` checks are what prove the handoffs. Every other
shipped file was proven byte-identical to the previous commit by `git diff`
rather than by inspection.

**What §13 does not cover, and must not be read as covering.** H1 is
sway-on-the-rig, **not WSLg**: it supplies the same *constraint set* (seat
present, dmabuf absent), which is what the thesis needs, and it is not the same
thing as the real host. Both channels behind `qpainter-compositing` are KWin
reporting on itself; the independent corroboration is the wire evidence in
`shm-only-presentation`, and it agrees. The damage figures are min-vs-max
rather than a percentage of frame, because this family cannot read its own
nested output size. One leak shape is uncovered **by construction** and named
rather than papered over: the bare `dbus-daemon` a `dbus-run-session` wrapper
forks carries nothing of ours and orphans to PID 1, so no predicate can name it
and no plant can honestly stand in for it — what covers it is the launcher
never signalling the wrapper. And anything Windows-side or keystroke-side is
§14, not here.

**Two open questions this family raised and deliberately did not settle**,
recorded so they are not mistaken for oversights. Both are answered in the
sense that the behaviour is measured; neither is actioned, because both would
change shipped code beyond this family. First, `kwin-wsl` is robust to a stray
`SIGUSR1` (it exits 138 having run its cleanup in full — bash runs the EXIT
trap before dying of an unhandled fatal signal, verified independently on this
bash), so no hardening was done. Second, with **no** session command the
launcher logs the compositor's exit status and returns 0 rather than mirroring
it — the same answer `xwayland-wsl` gives in the same situation. Changing it in
one launcher alone would make two launchers in this project answer identically
shaped situations differently, so it is a family-wide question rather than a
fix round.

## 14. KWin-specific golden-device list

§6 is the Hyprland family's list, §10 the sway family's and §12 the x11shim
family's. These are the KWin items. Like §12 it is longer than it looks it
should be, and for a related reason: this family's whole keyboard story goes
through an XKB mechanism that the rig can prove *arrives* but can never prove
*fires*, because no host on this box advertises a keyboard capability.

| Item | Why unreachable here | What is known instead |
|------|----------------------|------------------------|
| **Whether WSLg's RAIL shell honours a nested compositor's xdg-shell fullscreen request** | Requires real WSLg; no rig models RAIL. This is the bet this family takes that the prior art (Plow) deliberately did not — it interposes a second Weston running `kiosk-shell.so` rather than trusting the request | Nothing. KWin *can* make the request, and this family instead drives the host window from the Windows side (`restore-window.ps1` + `winmode.ps1`), which is the same mechanism the other three families use and is itself golden-device. If the direct route turns out not to work, the answer for this family will not be a second Weston |
| **The single-surface collapse Plow's second Weston solves** | Same: it is a property of how the RAIL shell presents one nested toplevel, and there is no RAIL here | One hop instead of two is the whole architectural difference, and it is untested against the failure it might expose. Named as a risk rather than buried — `adapters/kwin/README.md` credits Plow's choice as evidence |
| **KWin's WSLg host window title** — whether `restore-window.ps1` and `winmode.ps1` can find it with `KDE Wayland Compositor*` | No Windows host; `powershell.exe` is not reachable from this machine at all | The pattern is not a guess: it is the stable prefix of KWin's own `set_title` request, captured off the wire on the rig (`KDE Wayland Compositor WL-0 — Press right control key to grab pointer`), and KWin was measured **rewriting it at runtime** in the same run, which is why the pattern stops where it does. What no one has done is ask a real Windows host to find that window. Same status family 6's `wlroots - WL*` pattern had, and the launcher is proven to pass this one through `wsl-common.sh` to the `.ps1` as `-TitlePattern` |
| **Any keystroke at all** — Super via FK24, and the `Alt+F13`/`Alt+F14` chords | The nested host's seat advertises `capabilities(0)`: no `wl_keyboard`, so no key event can reach KWin here by any route | The **keymap** is proven end to end, which is more than the plan expected: KWin compiles its keymap from its own config and *serves it downward*, so the seat blocks only the event half. The keymap KWin sends its clients carries `FK13=F13`, `FK24=Super_L` folded into Mod4 and `FK14=F14`, read as content out of the served artifact with a mutant control. Whether pressing the key produces that keysym in an application is unmeasured |
| **The two `kglobalshortcutsrc` lines in `docs/install-wsl-kwin.md` §11** | Same — and there is a second reason: nothing here can press Alt+F13 to see whether KWin's *Walk Through Windows* fires on it | The entry names and the three-field format are copied out of a `kglobalshortcutsrc` a real nested KWin 6.6.4 wrote for itself on this rig, not from documentation. The doc says in place that the lines have never been pressed |
| **`winmode` and window restore with a KWin session inside** | Requires a real WSLg host window; neither exists here | Inherited from the Hyprland family's own verification that the *call* is made correctly with the right arguments. Two things are specific to this family and both are documented rather than tested: the title pattern is mandatory (the `.ps1` default is the Hyprland adapter's window), and nothing in this family *binds* the three window-mode keys, so they are commands the user runs |
| **Real-WSLg QPainter behaviour and the RDP hop** | The rig's Weston re-encodes nothing and has no peer; WSLg's Weston re-encodes every frame for msrdc at whatever cadence it negotiates | Rig-side only: shm-only presentation proven positively, an idle floor of 4 attaches that stops entirely after the startup burst, and per-region damage. Whether QPainter's frames through the encode/decode hop feel interactive is unmeasured, exactly as it is for sway's pixman path (§10) |
| **Multi-monitor** | The rig has exactly one output in every run ever made | Nothing. `--width`/`--height` were measured to be a *request* that the host's `configure()` overrides (three different asks, one identical nested size), so even the single-output geometry story is the host's answer rather than ours |
| **`kwin_wayland` against a host that advertises dmabuf** — i.e. that the QPainter fallback is *necessary* rather than merely *sufficient* | Every rung of this family's ladder is deliberately dmabuf-less, because that is the WSLg shape. A host with dmabuf would prove the opposite of the thesis | The same structural honesty limit §12 states for `-shm`: the rig proves the software path **works**, and cannot prove it is the only one WSLg would allow. Here it is weaker still in one respect and stronger in another — nothing is being forced, so there is no flag whose necessity is in question; KWin's own `supportedCompositors()` makes the choice from the host's globals |
| **Layering family 6's rootful `-shm` Xwayland on a KWin host** — the patch-free route to X11 apps this family points at | Nobody has run the combination | An inference from mechanism only: the rootful server needs `wl_shm` + `xdg_wm_base` from its host, and family 6's own Task 2 incidentally measured it surviving on the rig's bare Weston. One rig run would settle it. `docs/install-wsl-kwin.md` §8 says in place that this is not a tested configuration |
| **`plasma-workspace`'s non-systemd fallback** — the one experiment that would settle the full-Plasma scope call | `plasma-workspace` is not installed here and the rig has no systemd user session | Research reads the systemd unit graph as the currently-primary path and finds the legacy `plasma-dbus-run-session-if-needed` wrapper still present. "Needs systemd" is therefore a reading of the primary path, not a measured impossibility — `adapters/kwin/README.md` states the experiment |
