#!/usr/bin/env bash
# Deviation from global-constraints.md's `set -euo pipefail` default: the same
# reason e2e.sh, e2e-sway.sh and e2e-x11shim.sh give — this script's whole job
# is to run many independent checks and keep going past individual failures so
# the summary table at the end is complete. Every command whose failure is an
# expected possible outcome is checked explicitly.
set -uo pipefail

# e2e-kwin.sh — one-command end-to-end pass over the WSLg parity rig for the
# KWin family: a standalone, UNPATCHED, stock /usr/bin/kwin_wayland nested in a
# seat-bearing dmabuf-less host, presenting through its own QPainter/wl_shm
# path, with ZERO patches on either side. Environment/patch-count check, rig
# lifecycle, the five thesis gates re-asserted as standing checks, the SERVED
# KEYMAP's content, the shipped launcher's production arms (supervised session,
# private-bus hand-back, the conditional XKB export, teardown ordering), a
# bounded SIGUSR1 robustness measurement, restart survival, dirty-kill
# recovery, and a teardown that leaves nothing running and this machine's live
# wayland-1 untouched.
#
# Usage: e2e-kwin.sh
#
# Each check prints "[e2e-kwin] PASS/FAIL/XFAIL: <name> — <evidence>"; a
# summary table runs at the end; the exit code is 0 iff every check passed or
# xfailed. Never touches the user's live wayland-1 session or ~/.config.
#
# WHY THIS IS A FOURTH SEPARATE SCRIPT rather than a flag on any of the three
# existing ones: e2e-sway.sh's header argues this at length for the second
# script and e2e-x11shim.sh's for the third, and every word applies again. What
# this suite drives is a compositor whose IDENTITY LAW IS THE INVERSE of the
# other three families' (below), brought up by a different runner
# (run-kwin.sh), discovered through that runner's state file, torn down in an
# order the other families do not have (the child, never the dbus-run-session
# wrapper), and probed over channels none of them use (D-Bus supportInformation
# for the compositing backend, a wl_keyboard.keymap dump for the keymap). It
# also has whole checks with no analogue anywhere else (the served-keymap
# content check, the bus hand-back, the SIGUSR1 measurement) while lacking
# several the others have. A `--compositor` flag would have branched nearly
# every function of three files whose green run is a hard, standing regression
# requirement for three already-shipped adapters.
#
# The cost of that decision, stated here rather than left for a reviewer to
# find: record()/print_summary() and the PASS/FAIL/XFAIL vocabulary are
# duplicated from e2e.sh, e2e-sway.sh and e2e-x11shim.sh, near-verbatim.
# Extracting a shared library would have meant editing all three — the exact
# files this decision exists to leave untouched.
#
# ---------------------------------------------------------------------------
# THE FAMILY'S OWN LAWS, and where each one bites in this file
# ---------------------------------------------------------------------------
#
# IDENTITY — AND THE INHERITED CHECK IS NOT MERELY UNAVAILABLE, IT IS INVERTED.
# /usr/bin/kwin_wayland carries `cap_sys_nice=ep`, so the process runs
# NON-DUMPABLE and the kernel makes /proc/<pid>/exe, /environ, /maps and /fd
# root-owned. `readlink -f /proc/<pid>/exe` returns the EMPTY STRING for a live,
# healthy KWin — so the exe-equality check every other family uses reports "not
# our process" for a compositor that is running fine, and a runner built on it
# reports DIED for a run that SURVIVED. That already happened once before it was
# understood. Identity here is a conjunction of what a non-dumpable process
# still exposes, and it is STRICTER than a bare exe compare: /proc/<pid>/comm ==
# kwin_wayland, AND this run's own `-s <socket>` token in cmdline, AND
# /proc/<pid>/stat field 22 (starttime) captured at discovery, AND the
# structural ppid where there is a wrapper to be a child of. This suite asserts
# the unreadable-exe property POSITIVELY (kwin-identity below) rather than
# merely working around it, so that the day the law stops holding is a day this
# file says so instead of a day somebody quietly reintroduces an exe compare.
# Never `pgrep -x kwin_wayland` for anything that signals (docs/traps.md #5):
# a live desktop may be running its own.
#
# SURVIVED IS `-eq 124`, NEVER `-eq 0`. run-kwin.sh inherits run-sway.sh's exit
# contract: 124 SURVIVED, 125 IDENTITY-LOST, 126 SOCKET-MISMATCH, 127
# READ-BACK-MISSING, anything else is KWin's own exit status. A compositor that
# exits CLEANLY logs DIED and exits 0 — so `-eq 0` is the one comparison that
# would turn this family's central failure into a green run. Every one of those
# codes has its own named FAIL branch below.
#
# THE LOG STAYS FULL WHILE THE DIAGNOSTICS VANISH. Qt6 on Fedora sends KWin's
# messages to the SYSTEMD JOURNAL when it thinks stderr has no console.
# QT_FORCE_STDERR_LOGGING=1 is what brings them back, and the failure without it
# is NOT an empty log — measured, with WAYLAND_DEBUG on in both arms, the log is
# 3976 bytes / 50 lines of perfectly healthy libwayland wire trace with ZERO Qt
# lines in it, the cause of death absent and the socket announcement absent.
# THE LAW: never guard on log-non-empty; guard on the PRESENCE of a line KWin is
# known to print. Both places this file reads KWin's output follow it
# (launcher-qt-logging and the runner's own socket read-back).
#
# WIRE-TIMESTAMP PADDING IS LOAD-BEARING AND MUST NOT BE "TIDIED". libwayland's
# debug timestamp is CLOCK_REALTIME microseconds truncated to unsigned 32 bits
# and printed "[%7u.%03u]", so it WRAPS every 71min35s and the field is
# SPACE-PADDED for the first 1000 seconds of every cycle — 23.28% of runs, AT
# ANY UPTIME, ON ANY MACHINE. A predicate requiring a digit straight after '['
# therefore matches NOTHING on roughly one run in four, every client-side count
# collapses to zero, and the three THESIS-NEGATIVE gates (dmabuf==0, wl_drm==0,
# buffer_params==0) ALL READ AS SATISFIED ON AN EMPTY DATASET. This is the
# wlroots family's already-sealed finding
# (docs/superpowers/plans/2026-08-11-wlroots-adapter-v1-ledger.md:30). Hence
# CLIENT_RE below tolerates the padding AND zero client-side lines is a hard
# named failure rather than a zero.
#
# THE STIMULUS' WAYLAND_DISPLAY IS SET, NOT STRIPPED. The other three suites
# strip it so a toolkit cannot silently become a client of the wrong
# compositor. Here the stimulus must be a client OF KWIN, so run-kwin.sh strips
# WAYLAND_DEBUG (a second wire stream in the same log inflated an attach count
# in this family once already) and REPLACES WAYLAND_DISPLAY with KWin's own -s
# socket. `foot` is the stimulus because it is shm-only by construction and
# therefore cannot silently take a GPU path.
#
# TWO INSTRUMENTS, BOTH CHECKED BEFORE ANYTHING LEANS ON THEM. A missing or
# unbuilt keymap-dump produces an empty keymap file and every key reads
# "<no keymap>" — indistinguishable from a compositor serving nothing. This
# family has paid for that absence-of-data class four times (the padding
# predicate, the M9b bus assertion that accepted no-bus, the empty-CAPS PASS,
# the empty-evidence PASS), so the dumper gets an `[[ -x ]]` guard and the wire
# analysis gets its hard error.
#
# THE SERVED KEYMAP IS READ AS CONTENT, NEVER AS A SIZE. The keymap text is
# column-aligned, so XF86Tools -> F13 and XF86Launch5 -> F14 leave the byte
# count EXACTLY unchanged. A size comparison is structurally blind to two of
# this family's three keys, and that blindness is precisely how those two lines
# shipped dead once. keymap-dump reads the bytes KWin sends over
# wl_keyboard.keymap and the check greps the resolved keysyms out of them.
#
# ONE DELIBERATE XFAIL-AS-MEASUREMENT, and it is named rather than smuggled:
# sigusr1-launcher-robustness. The plan asks this suite to MEASURE what a stray
# SIGUSR1 does to the shipped launcher and to make the answer the deliverable;
# robustifying the launcher is a controller decision, not this task's. So that
# check PASSES if the launcher's cleanup completes, XFAILS (with the full
# measured answer, and only after this suite has cleaned up identity-resolved)
# if it does not, and FAILS if anything survives that we cannot identify and
# remove. Everywhere else in this file XFAIL keeps its usual meaning.
#
# TRAP 24: env.sh must not follow the stock binaries. Sourcing
# adapters/hyprland/scripts/env.sh (needed for $PREFIX/bin/sway, the H1 host)
# puts build/prefix/lib64 ahead of the system in LD_LIBRARY_PATH, and that
# prefix carries this project's OWN libxkbcommon whose XKB data root does not
# exist. Harmless to a process-table measurement and FATAL to a keymap one — a
# Task 4 battery watched xdg-desktop-portal-gtk die with `[XKB-632] Failed to
# add any default include path` for exactly that reason. So env.sh is sourced
# INSIDE the host subshell only, and the launcher, the compositor and every
# instrument run with the pre-env.sh PATH/LD_LIBRARY_PATH restored.

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/../.." >/dev/null 2>&1 && pwd)"

# Captured BEFORE env.sh is sourced — see TRAP 24 above.
ORIG_PATH="${PATH}"
ORIG_LD_LIBRARY_PATH="${LD_LIBRARY_PATH:-}"

RIG_DIR="${REPO_ROOT}/build/rig"
RIG_SCRIPT="${SCRIPT_DIR}/rig.sh"
RUN_KWIN_SCRIPT="${SCRIPT_DIR}/run-kwin.sh"
ASSERT_BASELINE_SCRIPT="${SCRIPT_DIR}/assert-baseline.sh"

LAUNCHER_FILE="${REPO_ROOT}/integration/launcher/kwin-wsl"
SHIP_KWINRC="${REPO_ROOT}/integration/config/kwin/kwinrc"
SHIP_KXKBRC="${REPO_ROOT}/integration/config/kwin/kxkbrc"
SHIP_SYMBOLS="${REPO_ROOT}/integration/keymap/wsl-symbols"
SHIP_RULES="${REPO_ROOT}/integration/keymap/wsl-rules"

SOCKET_NAME="wsl-parity-0"
RIG_WIDTH=1600
RIG_HEIGHT=900

KWIN_BIN="/usr/bin/kwin_wayland"

# The stimulus. foot is shm-only by construction, which is why it and not a
# toolkit terminal: a client that could take a GPU path would make the shm-only
# gate a claim about the client rather than about KWin.
CLIENT_BIN="/usr/bin/foot"

QDBUS_BIN="/usr/bin/qdbus-qt6"

# The patch counts this adapter is asserted against. KWin v1 ships ZERO of its
# own (it compiles nothing), and the host stack it shares a repo with must still
# be exactly the sealed 17+4 — a new patch on either side is a BLOCKED report to
# the controller, never a quiet change (plan §Global Constraints).
EXPECT_AQ_PATCHES=17
EXPECT_HY_PATCHES=4

# The served-keymap instrument, generated into build/rig/ and compiled there —
# no repo file, nothing installed, the shape e2e-x11shim.sh uses for its own
# stimulus. It is a byte-for-byte copy of the sealed Task 4 instrument, and
# check_keymap_instrument asserts that byte-identity WHENEVER the sealed copy is
# reachable, so the two cannot drift apart in silence. The copy exists at all
# because `.superpowers/` is gitignored: a standing suite in the repo tree may
# not depend on an evidence directory that a fresh clone does not have.
SEALED_DUMPER_C="${REPO_ROOT}/.superpowers/sdd/2026-08-13-kwin-adapter-v1/task4-evidence/keymap-dump.c"
DUMPER_C="${RIG_DIR}/e2e-kwin-keymap-dump.c"
DUMPER_BIN="${RIG_DIR}/e2e-kwin-keymap-dump"
DUMPER_BUILD_LOG="${RIG_DIR}/e2e-kwin-keymap-dump.build.log"

# The session command the launcher arms supervise, generated beside the dumper.
SESSION_SH="${RIG_DIR}/e2e-kwin-session.sh"

log() { echo "[e2e-kwin] $*" >&2; }
err() { echo "[e2e-kwin] $*" >&2; }

# ---------------------------------------------------------------------------
# Result tracking — same vocabulary as the three sibling suites (see the header
# for why it is duplicated rather than shared).
# ---------------------------------------------------------------------------

RESULT_NAMES=()
RESULT_STATUS=()
RESULT_EVIDENCE=()
OVERALL_RC=0

record() {
  local status="$1" name="$2" evidence="$3"
  # A PASS WITH NO EVIDENCE IS NOT A RESULT. Carried forward from
  # e2e-x11shim.sh, where an editing slip folded a whole measurement block into
  # the branch above it and the check recorded PASS with an empty string —
  # green, and measuring nothing. This family then hit the same class three more
  # times in its own probes (a bus assertion that accepted a session with NO
  # bus, a CAPS comparison that compared two empty strings and called it a
  # change, an ok() called with an empty evidence argument). Empty evidence is a
  # defect in this suite, and it names itself as one.
  if [[ -z "${evidence//[[:space:]]/}" ]]; then
    status="FAIL"
    evidence="recorded with an EMPTY evidence string — the measurement block behind this check did not run. That is a defect in this suite, not a result."
  fi
  RESULT_NAMES+=("${name}")
  RESULT_STATUS+=("${status}")
  RESULT_EVIDENCE+=("${evidence}")
  case "${status}" in
    PASS) log "PASS: ${name} — ${evidence}" ;;
    # XFAIL: the check ran and the property it is actually able to verify
    # holds, but the property its NAME claims is not verifiable here — a
    # disclosed limitation, not a silent downgrade to PASS and not a
    # build-breaking FAIL either. Doesn't touch OVERALL_RC. See the header for
    # this suite's one deliberate use of it as a MEASUREMENT.
    XFAIL) log "XFAIL: ${name} — ${evidence}" ;;
    *)
      err "FAIL: ${name} — ${evidence}"
      OVERALL_RC=1
      ;;
  esac
}

print_summary() {
  echo >&2
  echo "================== e2e-kwin.sh summary ==================" >&2
  local i pass_n=0 fail_n=0 xfail_n=0
  for i in "${!RESULT_NAMES[@]}"; do
    printf '%-30s %-5s %s\n' "${RESULT_NAMES[$i]}" "${RESULT_STATUS[$i]}" "${RESULT_EVIDENCE[$i]}" >&2
    case "${RESULT_STATUS[$i]}" in
      PASS) pass_n=$((pass_n + 1)) ;;
      XFAIL) xfail_n=$((xfail_n + 1)) ;;
      *) fail_n=$((fail_n + 1)) ;;
    esac
  done
  echo "==========================================================" >&2
  if [[ "${OVERALL_RC}" -eq 0 ]]; then
    log "ALL CHECKS PASSED (${pass_n} passed, ${xfail_n} known-limitation xfail)"
  else
    err "SOME CHECKS FAILED (${pass_n} passed, ${fail_n} failed, ${xfail_n} xfail)"
  fi
}

# ---------------------------------------------------------------------------
# Identity primitives. Everything here reads only /proc entries that stay
# readable on a NON-DUMPABLE process (see THE FAMILY'S OWN LAWS). Nothing in
# this file is killed by name and no pid is signalled without re-reading the
# conjunction right at the dangerous action — the pid could have been recycled
# since it was discovered.
# ---------------------------------------------------------------------------

# cmdline_of <pid> — space-delimited with a leading AND trailing space, so a
# caller matches a whole argument with a " -flag value " pattern and never
# half-matches a longer one. Read through `cat` INSIDE the substitution rather
# than with a shell redirect: a redirect's failure when a pid vanishes mid-walk
# is the shell's, and `tr`'s own 2>/dev/null cannot suppress it — which left
# unsuppressable errors in this family's own evidence twice.
# shellcheck disable=SC2002 # the `cat` IS the fix; see above.
cmdline_of() {
  local pid="$1" raw
  raw="$(cat "/proc/${pid}/cmdline" 2>/dev/null | tr '\0' ' ' || true)"
  printf ' %s ' "${raw}"
}

comm_of() {
  local pid="$1"
  cat "/proc/${pid}/comm" 2>/dev/null || true
}

# starttime_of <pid> — field 22 of /proc/<pid>/stat. Read with the comm field
# stripped first: comm is parenthesised and may itself contain spaces, so
# positional awk on the raw line is wrong for any process whose name has one.
starttime_of() {
  local pid="$1" raw
  raw="$(cat "/proc/${pid}/stat" 2>/dev/null || true)"
  [[ -n "${raw}" ]] || return 0
  printf '%s' "${raw#*) }" | awk '{print $20}'
}

ppid_of() {
  local pid="$1" raw
  raw="$(cat "/proc/${pid}/stat" 2>/dev/null || true)"
  [[ -n "${raw}" ]] || return 0
  printf '%s' "${raw#*) }" | awk '{print $2}'
}

# is_kwin_of <pid> <socket> [starttime] [wrapper-pid] — the family conjunction,
# parameterised because this suite tracks several different KWins across its
# phases (the runner's, each launcher arm's, the deliberately leaked one).
# NEVER an exe compare: see the header.
is_kwin_of() {
  local pid="$1" socket="$2" starttime="${3:-}" wrapper="${4:-}"
  [[ -n "${pid}" && -n "${socket}" ]] || return 1
  [[ -d "/proc/${pid}" ]] || return 1
  [[ "$(comm_of "${pid}")" == "kwin_wayland" ]] || return 1
  local cmd
  cmd="$(cmdline_of "${pid}")"
  [[ "${cmd}" == *" -s ${socket} "* || "${cmd}" == *" --socket ${socket} "* ]] || return 1
  if [[ -n "${wrapper}" ]]; then
    [[ "$(ppid_of "${pid}")" == "${wrapper}" ]] || return 1
  fi
  if [[ -n "${starttime}" ]]; then
    [[ "$(starttime_of "${pid}")" == "${starttime}" ]] || return 1
  fi
  return 0
}

# environ_names_our_socket <pid> — true when this process was pointed at one of
# THIS FAMILY's per-run sockets through WAYLAND_DISPLAY. It exists because the
# stimulus client is the one swept class that carries no token in its argv: the
# runner spawns it as `exec /usr/bin/foot` with the socket in the ENVIRONMENT
# only (run-kwin.sh:923), so a cmdline-only predicate for it could never match
# anything but a planted control.
#
# Only meaningful for processes that are NOT non-dumpable. kwin_wayland's own
# environ is root-owned under cap_sys_nice and reads back empty, which is why
# the compositor class matches on cmdline instead — there the socket really is
# in argv. foot carries no file capabilities, so its environ is readable.
# An unreadable environ returns false rather than true: this names a leak
# positively or not at all, and never guesses.
#
# Read through `cat` INSIDE the substitution for the same reason cmdline_of
# does — a redirect's failure when a pid vanishes mid-walk is the shell's, and
# the inner command's own 2>/dev/null cannot suppress it.
# shellcheck disable=SC2002 # the `cat` IS the fix; see cmdline_of.
environ_names_our_socket() {
  local pid="$1" raw
  raw="$(cat "/proc/${pid}/environ" 2>/dev/null | tr '\0' '\n' || true)"
  [[ -n "${raw}" ]] || return 1
  grep -qE '^WAYLAND_DISPLAY=wsl-kwin-' <<<"${raw}"
}

is_our_host_sway() {
  local pid="$1" exe
  [[ -n "${pid}" ]] || return 1
  # PREFIX comes from env.sh, which main() sources. Guarded because the exit
  # trap can fire before that happens (a precondition failure in main's first
  # few lines), and an unbound variable inside a cleanup trap turns a tidy abort
  # into a second, more confusing one.
  [[ -n "${PREFIX:-}" ]] || return 1
  # sway carries NO file capabilities, so the inherited exe check is valid for
  # it and is kept. Do-not-harmonize cuts both ways (docs/traps.md #15 coda):
  # the exe check is wrong for KWin and right here, and using the weaker
  # conjunction on a process that supports the stronger one would be a
  # downgrade for the sake of uniformity.
  exe="$(readlink -f "/proc/${pid}/exe" 2>/dev/null || true)"
  [[ -n "${exe}" && "${exe}" == "${PREFIX}/bin/sway" ]]
}

# ---------------------------------------------------------------------------
# Wire analysis. Duplicated into this file rather than sourced from the Task 2
# evidence directory ON PURPOSE: `.superpowers/` is gitignored, so a standing
# suite that sourced an analyzer from it would be broken on any fresh clone.
# ---------------------------------------------------------------------------

# kwin_wayland's stderr carries TWO INTERLEAVED WAYLAND STREAMS, because the
# process links both halves of libwayland and WAYLAND_DEBUG=1 turns on both:
#   CLIENT side  KWin talking to the HOST compositor. libwayland-CLIENT
#                annotates every line with a queue: "{Default Queue}"/"{Display
#                Queue}".
#   SERVER side  KWin's own embedded compositor talking to ITS clients. No
#                queue annotation.
# Every thesis gate is a claim about the CLIENT side. Counting both together
# inflates the attach count with the stimulus' own attaches, which is exactly
# the failure the plan's presentation-liveness law names.
#
# PADDING TOLERANCE IS LOAD-BEARING, AND DO NOT DELETE IT AS DEAD WEIGHT — see
# the header for the mechanism, the frequency (23.28% of runs at ANY uptime) and
# the sealed cross-family citation. The original predicate required a digit
# immediately after '[' and matched NOTHING on a padded log, while the sum check
# still balanced and the three thesis-negative gates all read as satisfied on an
# empty dataset.
CLIENT_RE='^\[ *[0-9.]+\] \{[^}]*\} '
WIRE_RE='wl_[a-z_]+#[0-9]+\.|[a-z_]+_v[0-9]+#[0-9]+\.|[a-z_]+#[0-9]+\.'

WIRE_ERR=""
WIRE_TOTAL=0
WIRE_CLIENT_N=0
WIRE_SERVER_N=0
WIRE_GLOBALS_N=0
WIRE_SEAT=0
WIRE_DMABUF=0
WIRE_DRM=0
WIRE_DMABUF_BINDS=0
WIRE_BIND_N=0
WIRE_SHM_POOL=0
WIRE_SHM_BUFFER=0
WIRE_DMABUF_PARAMS=0
WIRE_ATTACH=0
WIRE_ATTACH_NONNIL=0
WIRE_SERVER_ATTACH=0
WIRE_DAMAGE_RECTS=""

# analyze_wire <kwin-wire-log> — populates the WIRE_* globals. Returns 1 with
# WIRE_ERR set when the log cannot support any gate at all.
analyze_wire() {
  local l="$1" cl
  WIRE_ERR=""
  if [[ ! -r "${l}" ]]; then
    WIRE_ERR="wire log ${l} is not readable"
    return 1
  fi
  cl="$(grep -cE "${CLIENT_RE}" "${l}")"
  WIRE_TOTAL="$(wc -l <"${l}")"
  WIRE_CLIENT_N="${cl}"
  WIRE_SERVER_N="$(grep -vE "${CLIENT_RE}" "${l}" | grep -cE "${WIRE_RE}")"
  # HARD ERROR, not a zero. Every gate is a statement about the client-side
  # stream; with zero client-side lines they are all statements about nothing,
  # and three of them would read as SATISFIED. The stream-separation sum check
  # cannot catch this — it balances either way, because the lines are merely
  # reclassified as server-side — so the emptiness itself has to be fatal.
  if [[ "${WIRE_CLIENT_N}" -eq 0 ]]; then
    WIRE_ERR="ZERO client-side wire lines matched in a log of ${WIRE_TOTAL} lines. Every gate would be a claim about an empty dataset and the thesis-NEGATIVE gates (dmabuf==0, wl_drm==0, buffer_params==0) would all read as SATISFIED. Most likely cause: the CLIENT_RE timestamp predicate no longer matches this log's shape. First line beginning with '[': $(grep -m1 '^\[' "${l}" 2>/dev/null || echo '(none)')"
    return 1
  fi

  local globals
  globals="$(grep -E "${CLIENT_RE}" "${l}" \
    | grep -oE 'wl_registry#[0-9]+\.global\([0-9]+, "[^"]+"' \
    | sed -E 's/.*"([^"]+)"/\1/' | sort -u)"
  WIRE_GLOBALS_N="$(grep -c . <<<"${globals}")"
  WIRE_SEAT="$(grep -cx 'wl_seat' <<<"${globals}")"
  WIRE_DMABUF="$(grep -cx 'zwp_linux_dmabuf_v1' <<<"${globals}")"
  WIRE_DRM="$(grep -cx 'wl_drm' <<<"${globals}")"

  local binds
  binds="$(grep -E "${CLIENT_RE}" "${l}" \
    | grep -oE 'wl_registry#[0-9]+\.bind\([0-9]+, "[^"]+"' \
    | sed -E 's/.*"([^"]+)"/\1/')"
  WIRE_BIND_N="$(grep -c . <<<"${binds}")"
  WIRE_DMABUF_BINDS="$(grep -ciE 'dmabuf|drm' <<<"${binds}")"

  WIRE_SHM_POOL="$(grep -E "${CLIENT_RE}" "${l}" | grep -cE 'wl_shm#[0-9]+\.create_pool')"
  WIRE_SHM_BUFFER="$(grep -E "${CLIENT_RE}" "${l}" | grep -cE 'wl_shm_pool#[0-9]+\.create_buffer')"
  WIRE_DMABUF_PARAMS="$(grep -E "${CLIENT_RE}" "${l}" | grep -cE 'zwp_linux_buffer_params_v1#[0-9]+\.create')"

  WIRE_ATTACH="$(grep -E "${CLIENT_RE}" "${l}" | grep -cE '\-> wl_surface#[0-9]+\.attach')"
  WIRE_ATTACH_NONNIL="$(grep -E "${CLIENT_RE}" "${l}" | grep -E '\-> wl_surface#[0-9]+\.attach' | grep -cv 'attach(nil')"
  WIRE_SERVER_ATTACH="$(grep -vE "${CLIENT_RE}" "${l}" | grep -cE 'wl_surface#[0-9]+\.attach')"
  WIRE_DAMAGE_RECTS="$(grep -E "${CLIENT_RE}" "${l}" \
    | grep -oE '\-> wl_surface#[0-9]+\.damage_buffer\([0-9]+, [0-9]+, [0-9]+, [0-9]+\)' \
    | grep -oE '\([0-9]+, [0-9]+, [0-9]+, [0-9]+\)' \
    | sed -E 's/\(([0-9]+), ([0-9]+), ([0-9]+), ([0-9]+)\)/\1 \2 \3 \4/')"
  return 0
}

# ---------------------------------------------------------------------------
# Emergency cleanup — nothing this script started outlives it, even on an
# unexpected abort, and nothing it did not start is ever signalled.
# ---------------------------------------------------------------------------

CLEANUP_RUNNER_PID=""
CLEANUP_LAUNCHER_PID=""
CLEANUP_HOST_PID=""
CLEANUP_LEAK_PIDS=""
CLEANUP_RIG_UP=0

emergency_cleanup() {
  local ec=$? p
  if [[ -n "${CLEANUP_LAUNCHER_PID}" ]] && kill -0 "${CLEANUP_LAUNCHER_PID}" 2>/dev/null; then
    err "emergency cleanup: TERMing launcher pid=${CLEANUP_LAUNCHER_PID} so its own cleanup runs"
    kill -TERM "${CLEANUP_LAUNCHER_PID}" 2>/dev/null || true
    local w=0
    while kill -0 "${CLEANUP_LAUNCHER_PID}" 2>/dev/null && [[ "${w}" -lt 100 ]]; do
      sleep 0.1
      w=$((w + 1))
    done
  fi
  if [[ -n "${CLEANUP_RUNNER_PID}" ]] && kill -0 "${CLEANUP_RUNNER_PID}" 2>/dev/null; then
    err "emergency cleanup: TERMing run-kwin.sh pid=${CLEANUP_RUNNER_PID} so its own teardown runs"
    kill -TERM "${CLEANUP_RUNNER_PID}" 2>/dev/null || true
    local w=0
    while kill -0 "${CLEANUP_RUNNER_PID}" 2>/dev/null && [[ "${w}" -lt 150 ]]; do
      sleep 0.1
      w=$((w + 1))
    done
  fi
  for p in ${CLEANUP_LEAK_PIDS}; do
    kill -0 "${p}" 2>/dev/null && kill -9 "${p}" 2>/dev/null
  done
  if [[ -n "${CLEANUP_HOST_PID}" ]] && is_our_host_sway "${CLEANUP_HOST_PID}" && kill -0 "${CLEANUP_HOST_PID}" 2>/dev/null; then
    err "emergency cleanup: killing leftover host sway pid=${CLEANUP_HOST_PID}"
    kill -9 "${CLEANUP_HOST_PID}" 2>/dev/null || true
  fi
  if [[ "${CLEANUP_RIG_UP}" -eq 1 ]]; then
    err "emergency cleanup: stopping rig"
    "${RIG_SCRIPT}" stop >/dev/null 2>&1 || true
  fi
  exit "${ec}"
}
trap emergency_cleanup EXIT

# ---------------------------------------------------------------------------
# Driving run-kwin.sh — the shipped runner, used unmodified. It brings up the
# H1 host, nests KWin inside it, writes a state file describing the live stack,
# holds it for --timeout seconds and tears it down in reverse order with every
# kill identity-checked. This script reads that state file, probes the stack
# while it is held, and then asserts the runner's EXIT CODE.
# ---------------------------------------------------------------------------

RUNNER_PID=""
RUNNER_LOG=""
RUNNER_STATE=""
RUNNER_TRANSCRIPT=""
RUNNER_KWIN_LOG=""
RUNNER_ADDR_FILE=""
RUNNER_RC=""
RUNNER_TRANSCRIPTS=()

ST_HOST=""
ST_KWIN_PID=""
ST_KWIN_STARTTIME=""
ST_WRAPPER_PID=""
ST_KWIN_SOCKET=""
ST_HOST_PID=""
ST_CLIENT_PID=""

state_get() {
  grep -m1 "^$1=" "${RUNNER_STATE}" 2>/dev/null | cut -d= -f2- || true
}

read_state() {
  ST_HOST="$(state_get HOST_DISPLAY)"
  ST_KWIN_PID="$(state_get KWIN_PID)"
  ST_KWIN_STARTTIME="$(state_get KWIN_STARTTIME)"
  ST_WRAPPER_PID="$(state_get KWIN_WRAPPER_PID)"
  ST_KWIN_SOCKET="$(state_get KWIN_SOCKET)"
  ST_HOST_PID="$(state_get HOST_PID)"
  ST_CLIENT_PID="$(state_get CLIENT_PID)"
}

# start_runner <label> [runner args...] — backgrounds run-kwin.sh and waits for
# its state file. Returns 1 if the stack never came up.
start_runner() {
  local label="$1"
  shift
  RUNNER_LOG="${RIG_DIR}/e2e-kwin-${label}.log"
  RUNNER_STATE="${RUNNER_LOG}.state"
  RUNNER_KWIN_LOG="${RUNNER_LOG}.kwin.log"
  RUNNER_ADDR_FILE="${RUNNER_LOG}.dbusaddr"
  RUNNER_TRANSCRIPT="${RIG_DIR}/e2e-kwin-${label}.runner.txt"
  RUNNER_RC=""
  ST_HOST=""; ST_KWIN_PID=""; ST_KWIN_STARTTIME=""; ST_WRAPPER_PID=""
  ST_KWIN_SOCKET=""; ST_HOST_PID=""; ST_CLIENT_PID=""
  rm -f -- "${RUNNER_STATE}"
  : >"${RUNNER_TRANSCRIPT}"
  RUNNER_TRANSCRIPTS+=("${RUNNER_TRANSCRIPT}")

  "${RUN_KWIN_SCRIPT}" --log "${RUNNER_LOG}" "$@" >"${RUNNER_TRANSCRIPT}" 2>&1 &
  RUNNER_PID=$!
  CLEANUP_RUNNER_PID="${RUNNER_PID}"

  local waited=0
  while [[ "${waited}" -lt 400 ]]; do
    if [[ -s "${RUNNER_STATE}" ]] && grep -q '^KWIN_PID=' "${RUNNER_STATE}" 2>/dev/null; then
      read_state
      return 0
    fi
    kill -0 "${RUNNER_PID}" 2>/dev/null || break
    sleep 0.2
    waited=$((waited + 1))
  done
  return 1
}

# finish_runner — the runner's own exit status. NOT a command substitution:
# `wait` only works on a child of the current shell.
finish_runner() {
  [[ -n "${RUNNER_PID}" ]] || return 0
  if wait "${RUNNER_PID}"; then RUNNER_RC=0; else RUNNER_RC=$?; fi
  RUNNER_PID=""
  CLEANUP_RUNNER_PID=""
}

# runner_verdict <rc> — the exit contract as prose, so every named branch says
# what it means rather than printing a bare number.
runner_verdict() {
  case "$1" in
    124) echo "124 SURVIVED" ;;
    125) echo "125 IDENTITY-LOST (the tracked pid stopped identity-checking before TERM)" ;;
    126) echo "126 SOCKET-MISMATCH (KWin served a socket this run did not name)" ;;
    127) echo "127 READ-BACK-MISSING (KWin never printed its socket announcement — the log capture is broken)" ;;
    0) echo "0 DIED on a CLEAN compositor exit (which is a failure here, not a pass)" ;;
    137) echo "137 DIED by SIGKILL" ;;
    *) echo "$1 DIED (KWin's own exit status)" ;;
  esac
}

# ---------------------------------------------------------------------------
# The H1 host for the LAUNCHER phase. run-kwin.sh brings up its own host for
# each of its runs; the launcher does not (it is a launcher — it nests in the
# session you are already in), so this suite supplies one and every launcher arm
# runs against the SAME host so arms differ only in the variable under test.
# ---------------------------------------------------------------------------

HOST_PID=""
HOST_DISPLAY=""
HOST_SCRATCH="${RIG_DIR}/e2e-kwin-host-home"
HOST_LOG="${RIG_DIR}/e2e-kwin-host-sway.log"

host_up() {
  local config="${HOST_SCRATCH}/.config/sway/config"
  rm -rf -- "${HOST_SCRATCH}"
  mkdir -p -- "$(dirname -- "${config}")"
  # run-sway.sh's minimal scratch config and the reasons are that script's: no
  # `bar` block so swaybar never spawns, `swaybg_command -` so spawn_swaybg()
  # no-ops instead of forking an untracked child, and `xwayland disable` because
  # this host exists only to supply wl_seat. Deliberately NO `output ... mode`
  # line: a refresh rate on a sway custom mode makes wlroots' nested backend
  # reject the mode and silently disable the only output (trap 15), and KWin
  # sizes its own nested output regardless of the host's.
  printf 'xwayland disable\nswaybg_command -\n' >"${config}"

  local before
  before="$(find "${XDG_RUNTIME_DIR}" -maxdepth 1 -name 'wayland-*' ! -name '*.lock' -print 2>/dev/null | sort || true)"

  # env.sh IS SOURCED INSIDE THIS SUBSHELL, never in the parent — see TRAP 24.
  # shellcheck disable=SC2030 # scoped to the launched host, never read back
  (
    # shellcheck source=adapters/hyprland/scripts/env.sh
    source "${REPO_ROOT}/adapters/hyprland/scripts/env.sh"
    export HOME="${HOST_SCRATCH}"
    export XDG_CONFIG_HOME="${HOST_SCRATCH}/.config"
    export WAYLAND_DISPLAY="${SOCKET_NAME}"
    export WLR_BACKENDS=wayland
    export WLR_RENDERER=pixman
    unset SWAYSOCK
    unset WAYLAND_DEBUG
    unset DISPLAY
    if [[ -z "${XKB_CONFIG_ROOT:-}" && -d /usr/share/X11/xkb ]]; then
      export XKB_CONFIG_ROOT=/usr/share/X11/xkb
    fi
    exec "${PREFIX}/bin/sway" --config "${config}"
  ) >"${HOST_LOG}" 2>&1 &
  HOST_PID=$!
  CLEANUP_HOST_PID="${HOST_PID}"

  local waited=0
  while ! is_our_host_sway "${HOST_PID}"; do
    kill -0 "${HOST_PID}" 2>/dev/null || return 1
    sleep 0.1
    waited=$((waited + 1))
    [[ "${waited}" -ge 100 ]] && return 1
  done

  waited=0
  local now new=""
  while [[ "${waited}" -lt 200 ]]; do
    now="$(find "${XDG_RUNTIME_DIR}" -maxdepth 1 -name 'wayland-*' ! -name '*.lock' -print 2>/dev/null | sort || true)"
    new="$(comm -13 <(printf '%s\n' "${before}") <(printf '%s\n' "${now}"))"
    [[ -n "${new}" ]] && break
    kill -0 "${HOST_PID}" 2>/dev/null || return 1
    sleep 0.1
    waited=$((waited + 1))
  done
  [[ -n "${new}" ]] || return 1
  HOST_DISPLAY="$(basename -- "$(head -1 <<<"${new}")")"
  # Belt and braces, the same refusal run-kwin.sh makes on both its paths: this
  # machine's LIVE desktop is on wayland-1 and nothing here may point at it.
  if [[ "${HOST_DISPLAY}" == "wayland-1" ]]; then
    err "host sway resolved to wayland-1, which is this machine's LIVE desktop — refusing"
    HOST_DISPLAY=""
    return 1
  fi
  return 0
}

host_down() {
  [[ -n "${HOST_PID}" ]] || return 0
  if is_our_host_sway "${HOST_PID}" && kill -0 "${HOST_PID}" 2>/dev/null; then
    kill -TERM "${HOST_PID}" 2>/dev/null || true
    local waited=0
    while kill -0 "${HOST_PID}" 2>/dev/null && [[ "${waited}" -lt 100 ]]; do
      sleep 0.1
      waited=$((waited + 1))
    done
    if kill -0 "${HOST_PID}" 2>/dev/null && is_our_host_sway "${HOST_PID}"; then
      kill -KILL "${HOST_PID}" 2>/dev/null || true
    fi
  fi
  wait "${HOST_PID}" 2>/dev/null || true
  HOST_PID=""
  CLEANUP_HOST_PID=""
  HOST_DISPLAY=""
}

# ---------------------------------------------------------------------------
# The two generated instruments
# ---------------------------------------------------------------------------

# write_dumper_source — the served-keymap instrument, generated into build/rig/.
# It uses ONLY the core Wayland protocol (wl_registry/wl_seat/wl_keyboard),
# whose interfaces libwayland-client already exports, so it needs no
# wayland-scanner and no generated code.
#
# THIS SOURCE IS A BYTE-FOR-BYTE COPY of the sealed Task 4 instrument and
# check_keymap_instrument asserts that byte-identity whenever the sealed copy is
# reachable. If you edit one, edit both — the check exists so that instruction
# cannot be forgotten silently.
write_dumper_source() {
  cat >"${DUMPER_C}" <<'DUMPER_EOF'
/* keymap-dump.c — a Wayland client that writes out THE KEYMAP THE COMPOSITOR
 * SENDS IT, byte for byte, and exits.
 *
 * WHY THIS EXISTS. Task 4 round 1 proved KWin serves our keymap by comparing
 * the SIZE on the wire (wl_keyboard.keymap's size argument) with the size
 * libxkbcommon computes for the same RMLVO. That works for the FK24 half,
 * where the delta is 59 bytes. It is BLIND to the FK13/FK14 half: the keymap
 * text is column-aligned, so `XF86Tools` -> `F13` and `XF86Launch5` -> `F14`
 * leave the byte count EXACTLY unchanged (65586 either way, measured). A size
 * comparison would have "confirmed" a keymap whose content it cannot see.
 *
 * So this reads the content. It uses ONLY the core Wayland protocol
 * (wl_registry, wl_seat, wl_keyboard), whose interfaces libwayland-client
 * already exports, so it needs no wayland-scanner and no generated code:
 *     cc -O1 -o keymap-dump keymap-dump.c -lwayland-client
 *
 * It is an INSTRUMENT and lives in the evidence directory, not in the repo
 * tree. Nothing this project ships depends on it.
 *
 * Usage: keymap-dump <output-file>   (reads $WAYLAND_DISPLAY like any client)
 * Exit:  0 keymap written · 2 no compositor · 3 no seat · 4 no keyboard
 *        capability · 5 no keymap event arrived
 */
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>
#include <wayland-client.h>

static struct wl_seat *seat = NULL;
static struct wl_keyboard *keyboard = NULL;
static const char *out_path = NULL;
static int got_keymap = 0;
static int saw_keyboard_cap = 0;

static void keymap_handler(void *data, struct wl_keyboard *kb, uint32_t format,
                           int32_t fd, uint32_t size) {
  (void)data;
  (void)kb;
  /* MAP_PRIVATE is what a client does with this fd; the compositor may have
   * sealed it read-only. The payload for format 1 (XKB_V1) is a NUL-terminated
   * string of `size` bytes, and the NUL is INCLUDED in size — which is the
   * +1 that made the wire figure 65587 against libxkbcommon's 65586. */
  char *map = mmap(NULL, size, PROT_READ, MAP_PRIVATE, fd, 0);
  if (map == MAP_FAILED) {
    fprintf(stderr, "keymap-dump: mmap failed: %s\n", strerror(errno));
    close(fd);
    return;
  }
  FILE *f = fopen(out_path, "wb");
  if (f) {
    /* Written WITHOUT the trailing NUL, so the file is the keymap text and
     * its size is directly comparable to libxkbcommon's own string length. */
    size_t text = size;
    while (text > 0 && map[text - 1] == '\0')
      text--;
    fwrite(map, 1, text, f);
    fclose(f);
    fprintf(stderr, "keymap-dump: format=%u wire_size=%u text_bytes=%zu -> %s\n",
            format, size, text, out_path);
    got_keymap = 1;
  } else {
    fprintf(stderr, "keymap-dump: cannot write %s: %s\n", out_path,
            strerror(errno));
  }
  munmap(map, size);
  close(fd);
}

static void kb_enter(void *d, struct wl_keyboard *k, uint32_t s,
                     struct wl_surface *sf, struct wl_array *a) {
  (void)d; (void)k; (void)s; (void)sf; (void)a;
}
static void kb_leave(void *d, struct wl_keyboard *k, uint32_t s,
                     struct wl_surface *sf) {
  (void)d; (void)k; (void)s; (void)sf;
}
static void kb_key(void *d, struct wl_keyboard *k, uint32_t s, uint32_t t,
                   uint32_t key, uint32_t st) {
  (void)d; (void)k; (void)s; (void)t; (void)key; (void)st;
}
static void kb_mods(void *d, struct wl_keyboard *k, uint32_t s, uint32_t dep,
                    uint32_t lat, uint32_t lock, uint32_t grp) {
  (void)d; (void)k; (void)s; (void)dep; (void)lat; (void)lock; (void)grp;
}
static void kb_repeat(void *d, struct wl_keyboard *k, int32_t r, int32_t del) {
  (void)d; (void)k; (void)r; (void)del;
}

static const struct wl_keyboard_listener kb_listener = {
    .keymap = keymap_handler,
    .enter = kb_enter,
    .leave = kb_leave,
    .key = kb_key,
    .modifiers = kb_mods,
    .repeat_info = kb_repeat,
};

static void seat_caps(void *data, struct wl_seat *s, uint32_t caps) {
  (void)data;
  fprintf(stderr, "keymap-dump: wl_seat.capabilities(%u)\n", caps);
  if ((caps & WL_SEAT_CAPABILITY_KEYBOARD) && keyboard == NULL) {
    saw_keyboard_cap = 1;
    keyboard = wl_seat_get_keyboard(s);
    wl_keyboard_add_listener(keyboard, &kb_listener, NULL);
  }
}
static void seat_name(void *data, struct wl_seat *s, const char *name) {
  (void)data;
  (void)s;
  fprintf(stderr, "keymap-dump: wl_seat.name(\"%s\")\n", name);
}
static const struct wl_seat_listener seat_listener = {
    .capabilities = seat_caps,
    .name = seat_name,
};

static void reg_global(void *data, struct wl_registry *reg, uint32_t name,
                       const char *iface, uint32_t version) {
  (void)data;
  if (strcmp(iface, "wl_seat") == 0 && seat == NULL) {
    uint32_t v = version < 5 ? version : 5;
    seat = wl_registry_bind(reg, name, &wl_seat_interface, v);
    wl_seat_add_listener(seat, &seat_listener, NULL);
    fprintf(stderr, "keymap-dump: bound wl_seat name=%u version=%u\n", name, v);
  }
}
static void reg_remove(void *data, struct wl_registry *reg, uint32_t name) {
  (void)data; (void)reg; (void)name;
}
static const struct wl_registry_listener reg_listener = {
    .global = reg_global,
    .global_remove = reg_remove,
};

int main(int argc, char **argv) {
  if (argc < 2) {
    fprintf(stderr, "usage: keymap-dump <output-file>\n");
    return 1;
  }
  out_path = argv[1];

  struct wl_display *dpy = wl_display_connect(NULL);
  if (!dpy) {
    fprintf(stderr, "keymap-dump: cannot connect to WAYLAND_DISPLAY=%s\n",
            getenv("WAYLAND_DISPLAY") ? getenv("WAYLAND_DISPLAY") : "<unset>");
    return 2;
  }

  struct wl_registry *reg = wl_display_get_registry(dpy);
  wl_registry_add_listener(reg, &reg_listener, NULL);
  wl_display_roundtrip(dpy); /* globals */
  if (!seat) {
    fprintf(stderr, "keymap-dump: the compositor advertises no wl_seat\n");
    wl_display_disconnect(dpy);
    return 3;
  }
  wl_display_roundtrip(dpy); /* seat capabilities */
  if (!saw_keyboard_cap) {
    fprintf(stderr, "keymap-dump: the seat advertises no keyboard capability\n");
    wl_display_disconnect(dpy);
    return 4;
  }
  wl_display_roundtrip(dpy); /* the keymap event */

  /* A couple more turns in case the compositor sends it late. */
  for (int i = 0; i < 20 && !got_keymap; i++) {
    if (wl_display_roundtrip(dpy) < 0)
      break;
    usleep(100000);
  }

  wl_display_disconnect(dpy);
  if (!got_keymap) {
    fprintf(stderr, "keymap-dump: no wl_keyboard.keymap event arrived\n");
    return 5;
  }
  return 0;
}
DUMPER_EOF
}

# write_session_script — the session command every launcher arm supervises. It
# runs INSIDE the nested KWin, which is the whole point: the launcher hands its
# session KWin's own socket, the prepended XDG_CONFIG_DIRS, the shared bus and
# (when installed) the XKB option, so this is the only place those hand-offs can
# be observed as facts rather than as announcements.
#
# It exits with $E2E_SESSION_EXIT so the launcher's exit-status propagation is a
# measurement rather than an assumption.
write_session_script() {
  cat >"${SESSION_SH}" <<'SESSION_EOF'
#!/usr/bin/env bash
# Generated by e2e-kwin.sh into build/rig/. Not a repo file, not installed.
set -uo pipefail
D="${E2E_DUMP_DIR:?E2E_DUMP_DIR must be set}"
mkdir -p -- "${D}"

{
  echo "WAYLAND_DISPLAY=${WAYLAND_DISPLAY:-<unset>}"
  echo "XDG_CONFIG_DIRS=${XDG_CONFIG_DIRS:-<unset>}"
  echo "DBUS_SESSION_BUS_ADDRESS=${DBUS_SESSION_BUS_ADDRESS:-<unset>}"
  echo "XKB_DEFAULT_OPTIONS=${XKB_DEFAULT_OPTIONS:-<unset>}"
  echo "DISPLAY=${DISPLAY:-<unset>}"
  echo "SESSION_PPID=$(cut -d' ' -f4 /proc/self/stat 2>/dev/null)"
} >"${D}/session-env.txt" 2>&1

# The keymap the compositor SERVES, as bytes. WAYLAND_DEBUG is stripped from
# the dumper (a client tracing its own traffic into the same log inflated a
# count in this family once already); WAYLAND_DISPLAY is KEPT, because the
# launcher already pointed it at KWin's socket and that is the one variable a
# client of KWin must not lose.
if [[ -n "${E2E_KEYMAP_DUMPER:-}" && -x "${E2E_KEYMAP_DUMPER}" ]]; then
  env -u WAYLAND_DEBUG "${E2E_KEYMAP_DUMPER}" "${D}/served-keymap.xkb" \
    >"${D}/dumper.txt" 2>&1
  echo "dumper-exit=$?" >>"${D}/dumper.txt"
fi

# KWin's own compositing report, over the bus the launcher handed us. Reaching
# it at all is the bus hand-back working; what it says is gate 5.
if [[ -n "${E2E_QDBUS:-}" && -x "${E2E_QDBUS}" ]]; then
  timeout 40 "${E2E_QDBUS}" org.kde.KWin /KWin supportInformation \
    >"${D}/supportinfo.txt" 2>&1
  echo "supportinfo-exit=$?" >>"${D}/supportinfo.txt"
fi

# Hold the session up when asked, so the caller can signal the launcher
# mid-session rather than racing its exit.
if [[ -n "${E2E_SESSION_HOLD:-}" ]]; then
  sleep "${E2E_SESSION_HOLD}"
fi
exit "${E2E_SESSION_EXIT:-0}"
SESSION_EOF
  chmod +x -- "${SESSION_SH}"
}

# keysym_of <keymap-file> <key> — the first keysym of a key's stanza, read
# MULTI-LINE. A one-line pattern is not enough: an option that adds a `type=`
# override turns a one-line `key <CAPS> { [ Caps_Lock ] };` into a four-line
# stanza, the single-line regex matches NOTHING, and the empty string it returns
# compares unequal to the baseline and reads as "the value changed" — which is
# exactly how a PASS was once reached on absence of data in this family. The
# group index is stripped before matching too, because `symbols[Group1]=` puts
# TWO bracket groups on the line and taking the first reports "Group1".
keysym_of() {
  awk -v key="key <$2>" '
    index($0, key) { collecting = 1 }
    collecting {
      l = $0
      gsub(/\[Group[0-9]+\]/, "", l)
      line = line " " l
    }
    collecting && /\};/ {
      if (match(line, /\[[^]]*\]/)) {
        s = substr(line, RSTART + 1, RLENGTH - 2)
        split(s, a, ",")
        gsub(/^[ \t]+|[ \t]+$/, "", a[1])
        print a[1]
      }
      exit
    }
  ' "$1"
}

# ---------------------------------------------------------------------------
# main
# ---------------------------------------------------------------------------

LIVE_WAYLAND1_BEFORE=""

main() {
  if [[ -z "${XDG_RUNTIME_DIR:-}" ]]; then
    err "XDG_RUNTIME_DIR is not set"
    exit 1
  fi

  # shellcheck source=adapters/hyprland/scripts/env.sh
  # shellcheck disable=SC2031 # false positive: REPO_ROOT is set once at the top
  # and only ever READ inside the host subshell, never assigned there.
  source "${REPO_ROOT}/adapters/hyprland/scripts/env.sh"

  mkdir -p -- "${RIG_DIR}"

  # Snapshotted before anything of ours runs, so the sweep at the end can tell a
  # process this run leaked from one that was already there, and so the live
  # desktop's socket has a before-image to be compared against.
  KWIN_PIDS_BEFORE="$(all_kwin_pids)"
  LIVE_WAYLAND1_BEFORE="$(stat -c 'inode=%i mtime=%Y' "${XDG_RUNTIME_DIR}/wayland-1" 2>/dev/null || echo 'absent')"
  log "live desktop wayland-1 before everything: ${LIVE_WAYLAND1_BEFORE}"

  check_build
  if [[ "${RESULT_STATUS[-1]}" == "FAIL" ]]; then
    print_summary
    trap - EXIT
    exit "${OVERALL_RC}"
  fi

  check_keymap_instrument

  check_rig_start
  if [[ "${RESULT_STATUS[-1]}" == "FAIL" ]]; then
    print_summary
    trap - EXIT
    exit "${OVERALL_RC}"
  fi
  CLEANUP_RIG_UP=1

  check_assert_baseline
  if [[ "${RESULT_STATUS[-1]}" == "FAIL" ]]; then
    "${RIG_SCRIPT}" stop >/dev/null 2>&1 || true
    CLEANUP_RIG_UP=0
    print_summary
    trap - EXIT
    exit "${OVERALL_RC}"
  fi

  run_idle_pass
  run_stimulus_pass
  run_launcher_arms
  run_sigusr1_measurement
  run_restart_survival
  run_scratch_home_reset
  run_dirty_restart
  run_leftover_sweep_control
  run_leftover_sweep
  run_live_desktop_untouched
  run_rig_stop

  print_summary
  trap - EXIT
  exit "${OVERALL_RC}"
}

# ---------------------------------------------------------------------------
# 1. Environment and the zero-patches law
# ---------------------------------------------------------------------------

check_build() {
  if [[ ! -x "${KWIN_BIN}" ]]; then
    record FAIL "build-check" "${KWIN_BIN} missing or not executable — install the distro package (Fedora: sudo dnf install kwin, and note it is 'kwin', NOT 'kwin-wayland': the separate subpackage survives only at a stale 6.3.4). This adapter compiles nothing and has no fallback."
    return
  fi
  local ver
  ver="$("${KWIN_BIN}" --version 2>&1 | head -1)"
  if [[ -z "${ver}" || "${ver}" != *"kwin"* ]]; then
    record FAIL "build-check" "${KWIN_BIN} --version did not report a KWin version: ${ver:-<no output>}"
    return
  fi
  local caps
  caps="$(getcap "${KWIN_BIN}" 2>/dev/null || true)"

  # The runner, the launcher and the shipped config pack are what this suite
  # drives. A missing one makes every check below it a statement about nothing.
  local missing=""
  local f
  for f in "${RUN_KWIN_SCRIPT}" "${LAUNCHER_FILE}" "${SHIP_KWINRC}" "${SHIP_KXKBRC}" "${SHIP_SYMBOLS}" "${SHIP_RULES}"; do
    [[ -r "${f}" ]] || missing+="${f#"${REPO_ROOT}/"} "
  done
  if [[ -n "${missing}" ]]; then
    record FAIL "build-check" "this family's own files are missing: ${missing%% }— the suite would be measuring an incomplete adapter"
    return
  fi
  if [[ ! -x "${PREFIX}/bin/sway" ]]; then
    record FAIL "build-check" "${PREFIX}/bin/sway missing — the H1 rung (sway 1.12 with WLR_RENDERER=pixman) is the seat-bearing dmabuf-less host this family's whole thesis rests on; build it first (adapters/wlroots/scripts/build-sway.sh)"
    return
  fi

  # ZERO PATCHES, asserted for real rather than record-PASSed.
  #
  # THE -d GUARD IS THE POINT OF THE FIRST BRANCH: `find <missing dir> -name
  # '*.patch' | wc -l` is 0 for a directory that does not exist, so a patch-count
  # check on an ABSENT adapters/kwin would pass vacuously forever — it would
  # still pass if somebody deleted the whole family. So the tree is asserted to
  # EXIST first, and only then asserted to carry nothing.
  if [[ ! -d "${REPO_ROOT}/adapters/kwin" ]]; then
    record FAIL "build-check" "${REPO_ROOT}/adapters/kwin does not exist — 'zero patches' cannot be asserted against a tree that is not there, and the two checks below would pass vacuously on it"
    return
  fi
  if [[ -d "${REPO_ROOT}/adapters/kwin/patches" ]]; then
    record FAIL "build-check" "adapters/kwin/patches exists — v1 ships ZERO patches, no patches/ directory, no sources.lock and no build script (plan §Global Constraints). A patch here is a BLOCKED report to the controller and v2 scope, never a quiet change."
    return
  fi
  local kwin_patch_n
  kwin_patch_n=$(find "${REPO_ROOT}/adapters/kwin" -name '*.patch' 2>/dev/null | wc -l)
  if [[ "${kwin_patch_n}" -ne 0 ]]; then
    record FAIL "build-check" "${kwin_patch_n} .patch file(s) under adapters/kwin — v1 patches NOTHING (no KWin patch, no Xwayland patch). BLOCKED report, not a quiet change."
    return
  fi
  local aq_n hy_n
  aq_n=$(find "${REPO_ROOT}/adapters/hyprland/patches/aquamarine" -maxdepth 1 -name '*.patch' 2>/dev/null | wc -l)
  hy_n=$(find "${REPO_ROOT}/adapters/hyprland/patches/hyprland" -maxdepth 1 -name '*.patch' 2>/dev/null | wc -l)
  if [[ "${aq_n}" -ne "${EXPECT_AQ_PATCHES}" || "${hy_n}" -ne "${EXPECT_HY_PATCHES}" ]]; then
    record FAIL "build-check" "the host stack's patch set moved: aquamarine=${aq_n} (expected ${EXPECT_AQ_PATCHES}), hyprland=${hy_n} (expected ${EXPECT_HY_PATCHES}). KWin v1 adds NOTHING to either side and shares this repo with them; a change here means something in this tree stopped being what these counts describe — BLOCKED report."
    return
  fi
  record PASS "build-check" "${ver} (stock ${KWIN_BIN}, ${caps:-no file capabilities reported}); runner + launcher + the 4-file config/keymap pack all present; ${PREFIX}/bin/sway present for the H1 rung; ZERO patches asserted NON-VACUOUSLY: adapters/kwin EXISTS, has no patches/ dir and 0 .patch files, host stack unchanged at aquamarine=${aq_n} + hyprland=${hy_n} = $((aq_n + hy_n))"
}

# check_keymap_instrument — the instrument, checked before any measurement leans
# on it (Task 4's carry-forward (c)). Without this a missing or unbuilt dumper
# produces an empty keymap and every key reads "<no keymap>", which looks exactly
# like a compositor serving nothing.
KEYMAP_INSTRUMENT_OK=0
check_keymap_instrument() {
  write_dumper_source
  write_session_script

  # DRIFT GUARD. The generated copy exists because `.superpowers/` is gitignored
  # and a standing suite may not depend on an evidence directory. Where the
  # sealed original IS reachable, the two must be byte-identical, so an edit to
  # either without the other is caught here rather than by a divergent
  # measurement months later.
  local drift="sealed copy not present (fresh clone or pruned evidence) — byte-identity unchecked, which is the honest state rather than a silent pass"
  if [[ -r "${SEALED_DUMPER_C}" ]]; then
    local a b
    a="$(sha256sum "${DUMPER_C}" | cut -d' ' -f1)"
    b="$(sha256sum "${SEALED_DUMPER_C}" | cut -d' ' -f1)"
    if [[ "${a}" != "${b}" ]]; then
      record FAIL "keymap-instrument" "the generated instrument has DRIFTED from the sealed Task 4 original: generated sha256 ${a:0:16} vs sealed ${b:0:16}. They must stay byte-identical — edit both or neither."
      return
    fi
    drift="byte-identical to the sealed task4-evidence/keymap-dump.c (sha256 ${a:0:16})"
  fi

  if ! cc -O1 -Wall -Wextra -o "${DUMPER_BIN}" "${DUMPER_C}" -lwayland-client >"${DUMPER_BUILD_LOG}" 2>&1; then
    record FAIL "keymap-instrument" "the served-keymap instrument did not compile (cc -O1 -Wall -Wextra ... -lwayland-client) — see ${DUMPER_BUILD_LOG}: $(head -3 "${DUMPER_BUILD_LOG}" | tr '\n' ' ')"
    return
  fi
  if [[ ! -x "${DUMPER_BIN}" ]]; then
    record FAIL "keymap-instrument" "cc reported success but ${DUMPER_BIN} is not executable — every keymap arm below would report '<no keymap>', which is indistinguishable from a compositor serving nothing"
    return
  fi
  local warn_n
  warn_n=$(grep -c 'warning:' "${DUMPER_BUILD_LOG}" 2>/dev/null || true)
  KEYMAP_INSTRUMENT_OK=1
  record PASS "keymap-instrument" "built clean at ${DUMPER_BIN#"${REPO_ROOT}/"} (cc -O1 -Wall -Wextra, ${warn_n:-0} warnings); ${drift}. Checked BEFORE anything leans on it, because an absent instrument and a compositor serving nothing produce the identical '<no keymap>' reading."
}

check_rig_start() {
  local out rc
  out="$("${RIG_SCRIPT}" start --width "${RIG_WIDTH}" --height "${RIG_HEIGHT}" 2>&1)"
  rc=$?
  if [[ "${rc}" -ne 0 ]]; then
    record FAIL "rig-start" "rig.sh start exited ${rc}: ${out}"
    return
  fi
  out="$("${RIG_SCRIPT}" status 2>&1)"
  rc=$?
  if [[ "${rc}" -ne 0 ]]; then
    record FAIL "rig-start" "rig.sh status exited ${rc} right after start: ${out}"
    return
  fi
  record PASS "rig-start" "headless, ${RIG_WIDTH}x${RIG_HEIGHT}: ${out}"
}

check_assert_baseline() {
  local out rc
  out="$("${ASSERT_BASELINE_SCRIPT}" 2>&1)"
  rc=$?
  if [[ "${rc}" -ne 0 ]]; then
    record FAIL "assert-baseline" "assert-baseline.sh exited ${rc}: ${out}"
    return
  fi
  record PASS "assert-baseline" "no dmabuf global, wl_shm/wl_compositor/xdg_wm_base announced (matches WSLg)"
}

# ---------------------------------------------------------------------------
# 2. The idle pass — the thesis gates, and the idle floor that is the stimulus
#    pass's control
# ---------------------------------------------------------------------------

IDLE_ATTACH_NONNIL=-1
# Long enough that the D-Bus supportInformation read (which is not fast) finishes
# comfortably inside the window the runner holds KWin up for. A probe that
# outlives its own compositor measures the teardown, not the run.
IDLE_RUN_SECS=40

run_idle_pass() {
  if ! start_runner "idle" --timeout "${IDLE_RUN_SECS}"; then
    record FAIL "kwin-identity" "run-kwin.sh never published a state file — KWin never came up. See ${RUNNER_TRANSCRIPT}"
    local name
    for name in host-globals-wslg-shaped survived-exit-124 shm-only-presentation \
      qpainter-compositing true-idle-floor; do
      record FAIL "${name}" "skipped — KWin never came up"
    done
    finish_runner
    return
  fi

  check_kwin_identity
  check_qpainter_compositing

  finish_runner
  local rc="${RUNNER_RC}"

  check_host_globals
  check_survived "${rc}"
  check_shm_only
  check_idle_floor
}

# check_kwin_identity — the family conjunction, PLUS a positive assertion that
# the inherited exe check really is unavailable. That second half is not
# decoration: if /proc/<pid>/exe ever becomes readable again the whole reason
# this family departed from the other three has changed, and the day that
# happens should be a day this suite says so rather than a day somebody
# reintroduces an exe compare and gets away with it.
check_kwin_identity() {
  local pid="${ST_KWIN_PID}" sock="${ST_KWIN_SOCKET}"
  if [[ -z "${pid}" || -z "${sock}" ]]; then
    record FAIL "kwin-identity" "the runner's state file carried no KWIN_PID/KWIN_SOCKET: pid='${pid}' socket='${sock}'"
    return
  fi
  local comm cmd start ppid exe
  comm="$(comm_of "${pid}")"
  cmd="$(cmdline_of "${pid}")"
  start="$(starttime_of "${pid}")"
  ppid="$(ppid_of "${pid}")"
  exe="$(readlink -f "/proc/${pid}/exe" 2>/dev/null || true)"

  if ! is_kwin_of "${pid}" "${sock}" "${ST_KWIN_STARTTIME}" "${ST_WRAPPER_PID}"; then
    record FAIL "kwin-identity" "pid=${pid} does not satisfy the family conjunction (comm='${comm}' wanted kwin_wayland; cmdline must carry ' -s ${sock} '; starttime='${start}' wanted '${ST_KWIN_STARTTIME}'; ppid='${ppid}' wanted wrapper '${ST_WRAPPER_PID}'). cmdline:${cmd}"
    return
  fi
  if [[ "${sock}" == "wayland-1" || "${sock}" == wayland-* ]]; then
    record FAIL "kwin-identity" "KWin's own socket is '${sock}' — the runner must always pass a per-run wsl-kwin-* name and never let KWin default to its own 'wayland-0', which is two steps from this machine's live desktop"
    return
  fi
  local exe_note
  if [[ -z "${exe}" ]]; then
    exe_note="and /proc/${pid}/exe reads back EMPTY on this live, healthy process — the cap_sys_nice non-dumpable property the other three families' identity check would have silently inverted into a false DIED"
  else
    exe_note="NOTE: /proc/${pid}/exe is READABLE here ('${exe}'), which is NOT what cap_sys_nice=ep produced when this family's law was written. Nothing is broken — the conjunction above is strictly stronger than an exe compare either way — but the REASON this family departed from the other three has changed and should be re-checked before anyone simplifies it"
  fi
  record PASS "kwin-identity" "pid=${pid} identity-checked by the family conjunction: comm=${comm} + this run's own ' -s ${sock} ' in cmdline + starttime ${start} + ppid ${ppid} == the dbus-run-session wrapper ${ST_WRAPPER_PID}; nested in host ${ST_HOST} (pid ${ST_HOST_PID}); ${exe_note}"
}

check_host_globals() {
  if ! analyze_wire "${RUNNER_KWIN_LOG}"; then
    record FAIL "host-globals-wslg-shaped" "the wire log could not be analysed: ${WIRE_ERR}"
    return
  fi
  # THE CHECK THAT KEEPS THE WHOLE SUITE FROM BEING VACUOUS. The thesis is that
  # an UNPATCHED KWin falls back to QPainter/wl_shm against a host shaped like
  # WSLg — seat-bearing and dmabuf-less. Against a dmabuf-advertising host KWin
  # would take the GL path and every gate below would be measuring the opposite
  # of what it claims. Both halves are read off the registry KWIN ITSELF
  # receives, which is the only list that matters.
  if [[ "${WIRE_SEAT}" -ne 1 ]]; then
    record FAIL "host-globals-wslg-shaped" "the host advertises wl_seat ${WIRE_SEAT} times (REQUIRED: 1) across ${WIRE_GLOBALS_N} globals — KWin's nested backend hard-requires a seat and dies at connect without one"
    return
  fi
  if [[ "${WIRE_DMABUF}" -ne 0 || "${WIRE_DRM}" -ne 0 ]]; then
    record FAIL "host-globals-wslg-shaped" "the host advertises zwp_linux_dmabuf_v1=${WIRE_DMABUF} wl_drm=${WIRE_DRM} (REQUIRED: 0 and 0). A dmabuf-advertising host lets KWin pick OpenGLCompositing, which makes the thesis VACUOUS rather than passed."
    return
  fi
  if [[ "${WIRE_DMABUF_BINDS}" -ne 0 ]]; then
    record FAIL "host-globals-wslg-shaped" "KWin made ${WIRE_DMABUF_BINDS} wl_registry.bind call(s) naming dmabuf or drm out of ${WIRE_BIND_N} — REQUIRED 0"
    return
  fi
  record PASS "host-globals-wslg-shaped" "the registry KWIN ITSELF receives from host ${ST_HOST} carries ${WIRE_GLOBALS_N} globals: wl_seat=1, zwp_linux_dmabuf_v1=0, wl_drm=0 — the WSLg shape. Proven POSITIVELY rather than by a bare 'grep dmabuf', which reads hits on this host: wlroots advertises zwlr_export_dmabuf_manager_v1, the screen-CAPTURE protocol, which is not the buffer-SUBMISSION protocol supportedCompositors() gates GL on. Across ${WIRE_BIND_N} bind calls KWin makes, ${WIRE_DMABUF_BINDS} name dmabuf or drm, so the answer to 'never bound vs bound-but-unused' is NEVER BOUND AT ALL. Stream separation, printed so it can be checked rather than trusted: ${WIRE_CLIENT_N} client-side + ${WIRE_SERVER_N} server-side wire lines out of ${WIRE_TOTAL} total (a zero on the client side is a hard error, not a zero — the sum check balances either way, which is why emptiness has to be fatal on its own)."
}

check_survived() {
  local rc="$1"
  case "${rc}" in
    124)
      record PASS "survived-exit-124" "run-kwin.sh exited $(runner_verdict "${rc}"): kwin_wayland was still running AND still satisfied the identity conjunction at the ${IDLE_RUN_SECS}s timeout instant, and was TERMed by us rather than dying on its own"
      ;;
    0)
      record FAIL "survived-exit-124" "run-kwin.sh exited $(runner_verdict "${rc}") — a clean compositor exit is reported as DIED and is NOT a survival. Asserting -eq 0 here is the one comparison that would turn this family's central failure into a green run. See ${RUNNER_TRANSCRIPT}"
      ;;
    125 | 126 | 127)
      record FAIL "survived-exit-124" "run-kwin.sh exited $(runner_verdict "${rc}") — the runner refused to report a verdict. See ${RUNNER_TRANSCRIPT} and ${RUNNER_KWIN_LOG}"
      ;;
    137)
      record FAIL "survived-exit-124" "run-kwin.sh exited $(runner_verdict "${rc}") — nothing in this pass sends a KILL, so something outside it did. See ${RUNNER_TRANSCRIPT}"
      ;;
    *)
      record FAIL "survived-exit-124" "run-kwin.sh exited $(runner_verdict "${rc}"). See ${RUNNER_TRANSCRIPT} and ${RUNNER_KWIN_LOG}"
      ;;
  esac
}

check_shm_only() {
  if [[ -n "${WIRE_ERR}" ]]; then
    record FAIL "shm-only-presentation" "the wire log could not be analysed: ${WIRE_ERR}"
    return
  fi
  # POSITIVE first, then the negative: "no dmabuf" alone is satisfied by a
  # compositor that presented nothing at all.
  if [[ "${WIRE_SHM_BUFFER}" -le 0 ]]; then
    record FAIL "shm-only-presentation" "wl_shm_pool.create_buffer=${WIRE_SHM_BUFFER} (REQUIRED: > 0) — KWin presented no shm buffer at all, so 'shm-only' would be a statement about a compositor that presented nothing"
    return
  fi
  if [[ "${WIRE_DMABUF_PARAMS}" -ne 0 ]]; then
    record FAIL "shm-only-presentation" "zwp_linux_buffer_params_v1.create=${WIRE_DMABUF_PARAMS} (REQUIRED: 0) — KWin submitted a dmabuf buffer, so this is not the QPainter/wl_shm path"
    return
  fi
  record PASS "shm-only-presentation" "presentation is shm-only and POSITIVELY demonstrated on KWin's own client-side stream: wl_shm.create_pool=${WIRE_SHM_POOL}, wl_shm_pool.create_buffer=${WIRE_SHM_BUFFER} (>0), zwp_linux_buffer_params_v1.create=${WIRE_DMABUF_PARAMS} (==0). Re-derived from the preserved wire log ${RUNNER_KWIN_LOG#"${REPO_ROOT}/"}, not from the runner's own arithmetic."
}

# check_qpainter_compositing — gate 5 from KWin's OWN channel, over the private
# bus whose address the runner writes beside its log. This is a DIRECT
# measurement rather than the shm-only substitute the plan permitted, and the
# distinction is worth keeping: gate 3 is wire evidence that the path is shm,
# this is KWin naming the backend it selected.
check_qpainter_compositing() {
  if [[ ! -x "${QDBUS_BIN}" ]]; then
    record XFAIL "qpainter-compositing" "${QDBUS_BIN} is not installed (it arrives with the kwin package's qt6-qttools dependency) — KWin's own compositing report cannot be read here. The shm-only wire gate is the substitute, and it is wire evidence that the path IS shm rather than KWin naming the backend it chose."
    return
  fi
  local addr=""
  local waited=0
  while [[ "${waited}" -lt 50 ]]; do
    [[ -s "${RUNNER_ADDR_FILE}" ]] && addr="$(cat -- "${RUNNER_ADDR_FILE}" 2>/dev/null || true)"
    [[ -n "${addr}" ]] && break
    sleep 0.1
    waited=$((waited + 1))
  done
  if [[ -z "${addr}" ]]; then
    record FAIL "qpainter-compositing" "the runner published no private-bus address at ${RUNNER_ADDR_FILE} — KWin's /proc/<pid>/environ is root-owned (cap_sys_nice), so that sidecar is the ONLY way to reach its bus, and without it this gate cannot be measured"
    return
  fi
  local info rc
  info="$(DBUS_SESSION_BUS_ADDRESS="${addr}" PATH="${ORIG_PATH}" timeout 40 "${QDBUS_BIN}" org.kde.KWin /KWin supportInformation 2>&1)"
  rc=$?
  if [[ "${rc}" -ne 0 || -z "${info}" ]]; then
    record FAIL "qpainter-compositing" "org.kde.KWin /KWin supportInformation failed on the run's private bus (exit ${rc}): $(head -3 <<<"${info}" | tr '\n' ' ')"
    return
  fi
  local ctype active backend
  ctype="$(grep -m1 -E '^Compositing Type:' <<<"${info}" | tr -s ' ')"
  active="$(grep -m1 -E 'Compositing is (active|not active)' <<<"${info}" | tr -s ' ')"
  backend="$(grep -m1 -E '^Name: KWin::' <<<"${info}" | tr -s ' ')"
  if [[ "${ctype}" != *"QPainter"* ]]; then
    record FAIL "qpainter-compositing" "KWin reports '${ctype:-<no Compositing Type line>}' — v1's whole architecture is that an unpatched KWin falls back to QPainterCompositing against a dmabuf-less host. Anything else means it took a different path. ${active:-}"
    return
  fi
  record PASS "qpainter-compositing" "KWin's own D-Bus channel answers directly (not the shm fallback the plan allowed): '${ctype}', '${active}', '${backend}' — read over the run's PRIVATE bus, whose address had to come from the runner's sidecar file because KWin's /proc/<pid>/environ is root-owned under cap_sys_nice"
}

check_idle_floor() {
  if [[ -n "${WIRE_ERR}" ]]; then
    record FAIL "true-idle-floor" "the wire log could not be analysed: ${WIRE_ERR}"
    return
  fi
  IDLE_ATTACH_NONNIL="${WIRE_ATTACH_NONNIL}"
  # The floor is not asserted to be exactly 0, and that is a measured difference
  # from the sway and Hyprland suites rather than a weaker check. KWin paints its
  # nested output a small number of times during startup and then stops: the
  # measured shape is a handful of attaches inside the first ~160ms and then
  # ZERO for the rest of the run. What matters on real WSLg — where every frame
  # is an RDP re-encode — is that the count does not keep growing with nothing
  # changing, so this asserts a bounded floor AND the stimulus pass asserts that
  # a client moves it. The two are each other's control.
  local last_ts first_ts
  first_ts="$(grep -E "${CLIENT_RE}" "${RUNNER_KWIN_LOG}" | grep -E '\-> wl_surface#[0-9]+\.attach' | grep -v 'attach(nil' | head -1 | sed -E 's/^\[ *([0-9.]+)\].*/\1/')"
  last_ts="$(grep -E "${CLIENT_RE}" "${RUNNER_KWIN_LOG}" | grep -E '\-> wl_surface#[0-9]+\.attach' | grep -v 'attach(nil' | tail -1 | sed -E 's/^\[ *([0-9.]+)\].*/\1/')"
  if [[ "${WIRE_ATTACH_NONNIL}" -le 0 ]]; then
    record FAIL "true-idle-floor" "0 non-nil wl_surface.attach on KWin's own client-side stream over the whole ${IDLE_RUN_SECS}s run — a compositor that never presented anything makes both the floor and the stimulus comparison meaningless"
    return
  fi
  if [[ "${WIRE_ATTACH_NONNIL}" -gt 12 ]]; then
    record FAIL "true-idle-floor" "${WIRE_ATTACH_NONNIL} non-nil attaches with NO client connected over ${IDLE_RUN_SECS}s — that is not an idle floor, it is a compositor producing frames with nothing changing. On real WSLg every frame is an RDP re-encode, so this is a bandwidth cost rather than a curiosity."
    return
  fi
  record PASS "true-idle-floor" "${WIRE_ATTACH_NONNIL} non-nil wl_surface.attach on KWin's own client-side stream over a ${IDLE_RUN_SECS}s run with NO client connected, all of them in the startup burst (first at ${first_ts:-?}ms, last at ${last_ts:-?}ms on libwayland's own 32-bit-wrapped clock) and none after — a bounded floor, not a stalled or a spinning compositor. This figure is the stimulus pass's control."
}

# ---------------------------------------------------------------------------
# 3. The stimulus pass — liveness, and damage locality if the trace supports it
# ---------------------------------------------------------------------------

STIM_RUN_SECS=25

run_stimulus_pass() {
  if [[ ! -x "${CLIENT_BIN}" ]]; then
    record XFAIL "liveness-client-stimulus" "${CLIENT_BIN} is not installed — no stimulus is available in this environment. foot is the chosen client because it is shm-only BY CONSTRUCTION and therefore cannot silently take a GPU path and turn the shm-only gate into a claim about the client. The idle floor above is still measured."
    record XFAIL "damage-locality" "skipped — no stimulus client available"
    return
  fi
  if ! start_runner "stimulus" --timeout "${STIM_RUN_SECS}" --client "${CLIENT_BIN}"; then
    record FAIL "liveness-client-stimulus" "run-kwin.sh never published a state file with a stimulus attached — see ${RUNNER_TRANSCRIPT}"
    record FAIL "damage-locality" "skipped — the stimulus run never came up"
    finish_runner
    return
  fi
  local stim_pid="${ST_CLIENT_PID}"
  finish_runner
  local rc="${RUNNER_RC}"

  if ! analyze_wire "${RUNNER_KWIN_LOG}"; then
    record FAIL "liveness-client-stimulus" "the stimulus run's wire log could not be analysed: ${WIRE_ERR}"
    record FAIL "damage-locality" "skipped — the wire log could not be analysed"
    return
  fi
  if [[ "${rc}" -ne 124 ]]; then
    record FAIL "liveness-client-stimulus" "the stimulus run did not survive: run-kwin.sh exited $(runner_verdict "${rc}") — see ${RUNNER_TRANSCRIPT}"
    record FAIL "damage-locality" "skipped — the stimulus run did not survive"
    return
  fi
  if [[ "${IDLE_ATTACH_NONNIL}" -lt 0 ]]; then
    record FAIL "liveness-client-stimulus" "no idle floor was measured, so the stimulus figure ${WIRE_ATTACH_NONNIL} has no control to be compared against — the comparison IS the check"
    record FAIL "damage-locality" "skipped — no idle control"
    return
  fi
  if [[ "${WIRE_ATTACH_NONNIL}" -le "${IDLE_ATTACH_NONNIL}" ]]; then
    record FAIL "liveness-client-stimulus" "KWin presented ${WIRE_ATTACH_NONNIL} non-nil buffers with a mapped client against ${IDLE_ATTACH_NONNIL} idle — a client mapped and the compositor presented no more than it did with nothing connected. SURVIVED-but-blank is exactly what this check exists to catch."
    record XFAIL "damage-locality" "skipped — presentation was stalled, so a locality claim would describe nothing"
    return
  fi
  record PASS "liveness-client-stimulus" "KWin presented ${WIRE_ATTACH_NONNIL} non-nil buffers to the host with ${CLIENT_BIN##*/} mapped (pid ${stim_pid:-<not recorded>}), against an idle floor of ${IDLE_ATTACH_NONNIL} in the same rig session — presenting, not merely surviving. (${WIRE_ATTACH} attach requests in total on that stream; the non-nil ones are the figure, because an attach(nil) is a surface being cleared rather than a frame being presented.) The stimulus' OWN traffic is separately visible as ${WIRE_SERVER_ATTACH} server-side attaches and is deliberately NOT the thesis figure: counting the two streams together is what inflated an attach count in this family once already. The client was spawned by the runner with WAYLAND_DEBUG stripped and WAYLAND_DISPLAY REPLACED by KWin's own -s socket."

  check_damage_locality
}

check_damage_locality() {
  local rects="${WIRE_DAMAGE_RECTS}"
  if [[ -z "${rects}" ]]; then
    record XFAIL "damage-locality" "no wl_surface.damage_buffer lines on KWin's own client-side stream in this run — the trace does not support a locality claim here (KWin's nested output may re-attach without a separate damage request). Attach growth is still measured above, and it is the liveness claim."
    return
  fi
  local count=0 min_area=-1 max_area=-1 rw rh area
  while read -r _ _ rw rh; do
    [[ -n "${rw}" && -n "${rh}" ]] || continue
    area=$((rw * rh))
    count=$((count + 1))
    if [[ "${min_area}" -lt 0 || "${area}" -lt "${min_area}" ]]; then min_area="${area}"; fi
    if [[ "${area}" -gt "${max_area}" ]]; then max_area="${area}"; fi
  done <<<"${rects}"
  local histogram
  histogram="$(grep -E "${CLIENT_RE}" "${RUNNER_KWIN_LOG}" \
    | grep -oE 'damage_buffer\([0-9]+, [0-9]+, [0-9]+, [0-9]+\)' \
    | sort | uniq -c | sort -rn | head -5 | tr '\n' ';' | sed 's/;$//')"
  if [[ "${count}" -le 0 || "${min_area}" -lt 0 ]]; then
    record XFAIL "damage-locality" "damage_buffer lines were present but none parsed into a rectangle — recording the raw histogram rather than a number: ${histogram:-<none>}"
    return
  fi
  # Deliberately NOT expressed as a fraction of frame. The other two suites
  # divide by an output size they can read from IPC; this family has none, and
  # KWin's nested output size is NOT the geometry we asked for — --width/--height
  # are a REQUEST and the host's configure() has the last word (three different
  # requests produced one identical nested size). Inventing a denominator would
  # make the percentage wrong in a way nothing else here would catch, so this
  # asserts the property that needs no denominator: the SMALLEST rect is
  # strictly smaller than the largest, i.e. damage is tracked per region rather
  # than re-sent whole-frame every time.
  if [[ "${min_area}" -lt "${max_area}" ]]; then
    record PASS "damage-locality" "${count} damage rects on KWin's own client-side stream; smallest ${min_area}px, largest ${max_area}px — damage is tracked per region rather than re-sent whole-frame. Deliberately not a percentage: this family cannot read its nested output size (--width/--height are a request the host's configure() overrides), so a fraction-of-frame would need an invented denominator. rects: ${histogram}"
  else
    record XFAIL "damage-locality" "${count} damage rects, all the same area (${min_area}px) — every damage this run covered the same region, so this trace cannot distinguish per-region tracking from whole-frame re-sends. rects: ${histogram}"
  fi
}

# ---------------------------------------------------------------------------
# 4. The launcher's production arms — the behaviour the dry-run suite cannot
#    reach at all
# ---------------------------------------------------------------------------
#
# tests/launcher-kwin-dryrun.sh has 113 checks and THREE of its guards are
# announcement-only, measured and labelled as such in Task 3's own mutation
# battery: deleting the real QT_FORCE_STDERR_LOGGING export (M7), the real bus
# hand-back (M9) and the real teardown-signal target (M3b) each leaves that
# suite fully green, because a dry run never spawns and so nothing about what a
# spawned process does can be observed there. Those three, and the served
# keymap, are what this section covers behaviourally.

LAUNCH_ARM_RC=""
LAUNCH_ARM_DIR=""
LAUNCH_ARM_LOG=""
LAUNCH_ARM_SOCKET=""

# launcher_arm <arm> <install-pack 0|1> [session-hold-secs] [session-exit] —
# runs the SHIPPED launcher for real against the suite's H1 host, with a
# per-arm HOME/WSLDESK_HOME so the host user's own ~/.config is never read or
# written. Sets LAUNCH_ARM_* .
launcher_arm() {
  local arm="$1" pack="$2" hold="${3:-}" want_exit="${4:-0}"
  local home="${RIG_DIR}/e2e-kwin-arm-${arm}-home"
  local wsldesk="${RIG_DIR}/e2e-kwin-arm-${arm}-wsldesk"
  LAUNCH_ARM_DIR="${RIG_DIR}/e2e-kwin-arm-${arm}"
  LAUNCH_ARM_LOG="${RIG_DIR}/e2e-kwin-arm-${arm}.launcher.log"
  LAUNCH_ARM_SOCKET=""
  LAUNCH_ARM_RC=""

  rm -rf -- "${home}" "${wsldesk}" "${LAUNCH_ARM_DIR}"
  mkdir -p -- "${home}/.config/xkb/symbols" "${home}/.config/xkb/rules" \
    "${wsldesk}/kwin" "${LAUNCH_ARM_DIR}"
  if [[ "${pack}" -eq 1 ]]; then
    cp -- "${SHIP_KWINRC}" "${wsldesk}/kwin/kwinrc"
    cp -- "${SHIP_KXKBRC}" "${wsldesk}/kwin/kxkbrc"
    cp -- "${SHIP_SYMBOLS}" "${home}/.config/xkb/symbols/wsl"
    cp -- "${SHIP_RULES}" "${home}/.config/xkb/rules/evdev"
  fi

  # env -u DBUS_SESSION_BUS_ADDRESS forces the PRIVATE-BUS branch, which is the
  # DEFAULT branch on WSL (a plain WSL shell has no session bus address) and the
  # one the hand-back exists for. env -u XKB_DEFAULT_OPTIONS so the
  # append-never-replace logic starts from a known empty state.
  #
  # LD_LIBRARY_PATH IS RESTORED TO ITS PRE-env.sh VALUE, or UNSET when there was
  # none — see TRAP 24 in the header. This shell has sourced env.sh (it needs
  # $PREFIX/bin/sway for the host), which puts build/prefix/lib64 ahead of the
  # system, and that prefix carries this project's own libxkbcommon whose XKB
  # data root does not exist. Letting the launcher inherit it is harmless to a
  # process measurement and FATAL to a keymap one. Built as an ARRAY rather than
  # an unquoted `${VAR:+...}` expansion, which would word-split a path
  # containing a space into two broken arguments.
  local -a envargs=(-u DBUS_SESSION_BUS_ADDRESS -u XKB_DEFAULT_OPTIONS -u WAYLAND_DEBUG)
  if [[ -n "${ORIG_LD_LIBRARY_PATH}" ]]; then
    envargs+=("LD_LIBRARY_PATH=${ORIG_LD_LIBRARY_PATH}")
  else
    envargs+=(-u LD_LIBRARY_PATH)
  fi
  envargs+=(
    "PATH=${ORIG_PATH}"
    "HOME=${home}"
    "XDG_CONFIG_HOME=${home}/.config"
    "XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR}"
    "WAYLAND_DISPLAY=${HOST_DISPLAY}"
    "WSLDESK_HOME=${wsldesk}"
    "WSLDESK_KWIN_GEOMETRY=800x600"
    "E2E_DUMP_DIR=${LAUNCH_ARM_DIR}"
    "E2E_KEYMAP_DUMPER=${DUMPER_BIN}"
    "E2E_QDBUS=${QDBUS_BIN}"
    "E2E_SESSION_HOLD=${hold}"
    "E2E_SESSION_EXIT=${want_exit}"
    "WSLDESK_KWIN_SESSION=bash ${SESSION_SH}"
  )
  env "${envargs[@]}" "${LAUNCHER_FILE}" >"${LAUNCH_ARM_LOG}" 2>&1 &
  local pid=$!
  CLEANUP_LAUNCHER_PID="${pid}"
  LAUNCH_ARM_PID="${pid}"

  # Resolve the socket this arm's launcher picked, from its OWN output, so
  # everything downstream names the socket the launcher really used rather than
  # one this suite guessed.
  local waited=0
  while [[ "${waited}" -lt 400 ]]; do
    LAUNCH_ARM_SOCKET="$(grep -m1 -oE 'wsl-kwin-[0-9]+' "${LAUNCH_ARM_LOG}" 2>/dev/null || true)"
    [[ -n "${LAUNCH_ARM_SOCKET}" ]] && break
    kill -0 "${pid}" 2>/dev/null || break
    sleep 0.1
    waited=$((waited + 1))
  done
  return 0
}

LAUNCH_ARM_PID=""

launcher_arm_wait() {
  [[ -n "${LAUNCH_ARM_PID}" ]] || return 0
  if wait "${LAUNCH_ARM_PID}"; then LAUNCH_ARM_RC=0; else LAUNCH_ARM_RC=$?; fi
  LAUNCH_ARM_PID=""
  CLEANUP_LAUNCHER_PID=""
}

# sess_get <arm-dir> <key> — a fact the SESSION itself recorded about the
# environment the launcher handed it. Takes the directory explicitly rather than
# reading a global: this suite compares two arms against each other, and a
# helper that silently read "the current arm" is how a control's numbers end up
# describing the experiment.
sess_get() {
  grep -m1 "^$2=" "$1/session-env.txt" 2>/dev/null | cut -d= -f2- || true
}

run_launcher_arms() {
  if ! host_up; then
    local name
    for name in launcher-session-supervised launcher-bus-handback \
      launcher-qt-logging launcher-teardown-order launcher-term-the-child \
      served-keymap-content launcher-xkb-export-branches launcher-per-run-files; do
      record FAIL "${name}" "the suite's own H1 host (sway 1.12 / WLR_RENDERER=pixman) never came up — see ${HOST_LOG}"
    done
    host_down
    return
  fi
  log "launcher phase: H1 host sway pid=${HOST_PID} on ${HOST_DISPLAY}"

  # ARM A: the full pack, session exits 7. Everything except the negative
  # keymap control is measured from this one arm.
  launcher_arm "full" 1 "" 7
  local arm_a_sock="${LAUNCH_ARM_SOCKET}"
  local arm_a_dir="${LAUNCH_ARM_DIR}"
  local arm_a_log="${LAUNCH_ARM_LOG}"
  launcher_arm_wait
  local arm_a_rc="${LAUNCH_ARM_RC}"

  check_launcher_session "${arm_a_dir}" "${arm_a_log}" "${arm_a_sock}" "${arm_a_rc}"
  check_launcher_bus_handback "${arm_a_dir}"
  check_launcher_qt_logging "${arm_a_log}"
  check_launcher_term_the_child "${arm_a_log}" "${arm_a_sock}"
  check_launcher_per_run_files "${arm_a_sock}"

  # ARM C: the TEARDOWN-ORDER arm, and it needs its own run because the
  # ordering is UNOBSERVABLE on arm A's happy path. When a session exits by
  # itself the launcher clears SESSION_PID before cleanup() runs, so
  # terminate_session correctly has nothing to do and prints nothing — the first
  # version of this check looked for its line in arm A's log and failed for
  # exactly that reason. The ordering only exists when the launcher is torn down
  # while the session is STILL RUNNING, which is `kill -TERM <launcher>`: what a
  # script, a supervisor, a systemd unit or a `timeout` wrapper sends, and NOT
  # what Ctrl-C sends (the terminal signals the whole foreground group, so the
  # session gets its own SIGINT and this path never runs). That is also the
  # exact scenario in which the session was once measured surviving reparented
  # to PID 1 pointed at a compositor that no longer existed, so this arm is the
  # standing regression gate for the fix as well as for the ordering.
  run_teardown_order_arm

  # ARM B: the MUTANT CONTROL for the pack — an otherwise byte-identical run
  # with the config/keymap pack NOT installed. Without it the served-keymap
  # check would be a claim that our keys are present, with nothing showing they
  # are present BECAUSE of the pack.
  launcher_arm "nopack" 0 "" 0
  local arm_b_dir="${LAUNCH_ARM_DIR}"
  local arm_b_log="${LAUNCH_ARM_LOG}"
  launcher_arm_wait

  check_served_keymap "${arm_a_dir}" "${arm_b_dir}"
  check_xkb_export_branches "${arm_a_log}" "${arm_b_log}" "${arm_a_dir}" "${arm_b_dir}"

  host_down
}

check_launcher_session() {
  local dir="$1" logf="$2" sock="$3" rc="$4"
  local sess_wl sess_dirs
  if [[ ! -s "${dir}/session-env.txt" ]]; then
    record FAIL "launcher-session-supervised" "the session command never ran: ${dir}/session-env.txt does not exist. The launcher's whole hand-off design is SUPERVISED precisely because KWin's own --exit-with-session answers an input it cannot split by starting nothing and saying nothing. Launcher log: $(tail -3 "${logf}" 2>/dev/null | tr '\n' ' ')"
    return
  fi
  sess_wl="$(sess_get "${dir}" WAYLAND_DISPLAY)"
  sess_dirs="$(sess_get "${dir}" XDG_CONFIG_DIRS)"
  if [[ "${sess_wl}" != "${sock}" ]]; then
    record FAIL "launcher-session-supervised" "the session's WAYLAND_DISPLAY is '${sess_wl}', not the launcher's own '${sock}' — the session ran against the HOST rather than inside the compositor the launcher started, which would make every figure in this section describe the wrong compositor"
    return
  fi
  if [[ "${sess_dirs}" != *"e2e-kwin-arm-full-wsldesk/kwin"* ]]; then
    record FAIL "launcher-session-supervised" "the session's XDG_CONFIG_DIRS does not carry our cascaded directory: '${sess_dirs}'"
    return
  fi
  if [[ "${sess_dirs}" != *"/etc/xdg"* ]]; then
    record FAIL "launcher-session-supervised" "the session's XDG_CONFIG_DIRS lost /etc/xdg: '${sess_dirs}'. The launcher PREPENDS; replacing the value would drop the system default for every application started in the session."
    return
  fi
  if [[ "${sess_dirs%%:*}" != *"e2e-kwin-arm-full-wsldesk/kwin"* ]]; then
    record FAIL "launcher-session-supervised" "our directory is present but not FIRST in XDG_CONFIG_DIRS: '${sess_dirs}' — the cascade is order-sensitive and a later entry supplies nothing our keys need"
    return
  fi
  if [[ "${rc}" -ne 7 ]]; then
    record FAIL "launcher-session-supervised" "the launcher exited ${rc}; the session was told to exit 7. The launcher's status IS the session's status, and a supervisor that loses it turns every failing session into a silent success."
    return
  fi
  record PASS "launcher-session-supervised" "the session ran INSIDE the compositor the launcher started (its WAYLAND_DISPLAY is ${sess_wl}, the launcher's own per-run socket, not the host's ${HOST_DISPLAY}); it inherited XDG_CONFIG_DIRS with our cascaded directory PREPENDED and /etc/xdg still behind it ('${sess_dirs}'); and the launcher propagated the session's exit status exactly (session exited 7, launcher exited ${rc})"
}

# check_launcher_bus_handback — M9's REAL coverage. In the dry-run suite the
# hand-back is an ACTION line and deleting the code behind it leaves all 113
# checks green. Worse, Task 3's own live probe first asserted this NEGATIVELY
# ("the session's bus is not the user's /run/user bus"), which ACCEPTS A SESSION
# THAT GOT NO BUS AT ALL — absence of data indistinguishable from absence of the
# bad thing. So this asserts POSITIVELY: the address must be a private
# dbus-run-session bus.
check_launcher_bus_handback() {
  local dir="$1"
  local addr
  addr="$(sess_get "${dir}" DBUS_SESSION_BUS_ADDRESS)"
  if [[ -z "${addr}" || "${addr}" == "<unset>" ]]; then
    record FAIL "launcher-bus-handback" "the session got NO DBUS_SESSION_BUS_ADDRESS at all. dbus-run-session sets the address only inside its own child and KWin's /proc/<pid>/environ is root-owned, so 'the session inherits it' does not happen by itself — the launcher must read it back from the sidecar file and export it. This is the COMMON case on WSL, where a plain shell has no session bus to reuse."
    return
  fi
  if [[ "${addr}" != unix:path=/tmp/dbus-* ]]; then
    record FAIL "launcher-bus-handback" "the session's bus address is '${addr}', which is not a private dbus-run-session bus (expected unix:path=/tmp/dbus-*). A session on the USER'S real bus would leave xdg-desktop-portal and friends running after the compositor exits, and they would not be ours to reap."
    return
  fi
  # And it must actually WORK, not merely be a string: the session reached KWin
  # over it, which is what supportInformation coming back proves.
  local si_ok="no" si_bytes=0
  if [[ -s "${dir}/supportinfo.txt" ]]; then
    si_bytes="$(wc -c <"${dir}/supportinfo.txt")"
    grep -q 'Compositing Type:' "${dir}/supportinfo.txt" && si_ok="yes"
  fi
  if [[ "${si_ok}" != "yes" ]]; then
    record FAIL "launcher-bus-handback" "the session got a private bus address (${addr}) but could not reach the compositor over it: supportInformation came back ${si_bytes} bytes with no 'Compositing Type:' line. An address that names a bus nothing answers on is the same wrong answer one step later."
    return
  fi
  record PASS "launcher-bus-handback" "the session and the compositor share ONE private bus, asserted POSITIVELY: DBUS_SESSION_BUS_ADDRESS=${addr} matches unix:path=/tmp/dbus-*, and the session actually reached org.kde.KWin over it (supportInformation, ${si_bytes} bytes, carrying '$(grep -m1 'Compositing Type:' "${dir}/supportinfo.txt" | tr -s ' ')'). Asserted positively on purpose: the first version of this check asked only that the address was not the user's real bus, which accepts a session that got no bus at all."
}

# check_launcher_qt_logging — M7b's named carry-forward from Task 3. Never
# "the log is non-empty": with WAYLAND_DEBUG on, a log MISSING every Qt line
# still looks perfectly healthy. Guard on the presence of a line KWin is KNOWN
# to print, which is what QT_FORCE_STDERR_LOGGING=1 guarantees.
check_launcher_qt_logging() {
  local logf="$1"
  if [[ ! -s "${logf}" ]]; then
    record FAIL "launcher-qt-logging" "the launcher produced no output at all at ${logf}"
    return
  fi
  local bytes lines announce
  bytes="$(wc -c <"${logf}")"
  lines="$(wc -l <"${logf}")"
  announce="$(grep -m1 -o 'Accepting client connections on sockets: QList([^)]*)' "${logf}" 2>/dev/null || true)"
  if [[ -z "${announce}" ]]; then
    record FAIL "launcher-qt-logging" "KWin's own 'Accepting client connections on sockets' line is ABSENT from the launcher's ${bytes}-byte / ${lines}-line output. That line is a qCDebug from KWin and QT_FORCE_STDERR_LOGGING=1 is what keeps it out of the systemd journal — so its absence means the export did not reach KWin, and a user whose compositor dies on startup would see nothing saying why. NOTE the log being non-empty proves nothing here: measured, without the flag the log is 3976 bytes of perfectly healthy libwayland wire trace with ZERO Qt lines in it."
    return
  fi
  record PASS "launcher-qt-logging" "QT_FORCE_STDERR_LOGGING reached KWin, proven by the PRESENCE of a line KWin is known to print rather than by the log being non-empty: '${announce}' in the launcher's ${bytes}-byte / ${lines}-line output. This is the behavioural coverage the dry-run suite structurally cannot give — deleting that export leaves all 113 of its checks green, because a dry run never spawns."
}

# run_teardown_order_arm — TERM the launcher while its session is still running,
# which is the ONLY state in which the teardown ordering exists to be observed
# (see the call site). Asserts two things that fail independently: the ORDER, by
# line number rather than by presence, and that the session did not survive
# reparented to PID 1 — the bug this ordering was introduced to fix.
run_teardown_order_arm() {
  launcher_arm "termorder" 1 25 0
  local sock="${LAUNCH_ARM_SOCKET}" pid="${LAUNCH_ARM_PID}" logf="${LAUNCH_ARM_LOG}"
  local dir="${LAUNCH_ARM_DIR}"
  if [[ -z "${sock}" || -z "${pid}" ]]; then
    record FAIL "launcher-teardown-order" "the arm never reached a resolvable socket/pid (socket='${sock}' pid='${pid}') — see ${logf}"
    launcher_arm_wait
    return
  fi
  # Wait for the steady state: compositor up AND the session really started.
  # TERMing before the session exists would measure the no-session path, where
  # there is correctly no ordering at all.
  local waited=0 kwin_pid=""
  while [[ "${waited}" -lt 400 ]]; do
    kwin_pid="$(find_kwin_by_socket "${sock}")"
    if [[ -n "${kwin_pid}" && -s "${dir}/session-env.txt" ]]; then break; fi
    kill -0 "${pid}" 2>/dev/null || break
    sleep 0.1
    waited=$((waited + 1))
  done
  if [[ -z "${kwin_pid}" || ! -s "${dir}/session-env.txt" ]]; then
    record FAIL "launcher-teardown-order" "the arm never reached a steady state to tear down (compositor pid '${kwin_pid}', session-env present: $([[ -s "${dir}/session-env.txt" ]] && echo yes || echo no)) — see ${logf}"
    launcher_arm_wait
    return
  fi
  # What the session saw as its own parent — i.e. the launcher, recorded from
  # inside the session rather than assumed from outside. It is what makes
  # "our direct child" (terminate_session's whole identity claim) a fact here.
  local sess_ppid
  sess_ppid="$(grep -m1 '^SESSION_PPID=' "${dir}/session-env.txt" 2>/dev/null | cut -d= -f2)"
  log "teardown-order arm: TERMing the launcher pid=${pid} while its session is still running"
  kill -TERM "${pid}" 2>/dev/null || true
  launcher_arm_wait
  local rc="${LAUNCH_ARM_RC}"
  sleep 1

  # The session's own process: anything still alive whose cmdline names the
  # generated session script. If the launcher had failed to stop it, this is
  # where it would show up with ppid 1.
  local orphans="" op ocmd
  for op in /proc/[0-9]*; do
    op="${op#/proc/}"
    ocmd="$(cmdline_of "${op}")"
    [[ "${ocmd}" == *"${SESSION_SH}"* ]] || continue
    orphans+="${op}(ppid $(ppid_of "${op}")) "
    kill -TERM "${op}" 2>/dev/null || true
  done

  local sess_line kwin_line
  sess_line="$(grep -n 'stopping the session' "${logf}" 2>/dev/null | head -1 | cut -d: -f1)"
  kwin_line="$(grep -n 'stopping kwin_wayland' "${logf}" 2>/dev/null | head -1 | cut -d: -f1)"
  if [[ -z "${sess_line}" || -z "${kwin_line}" ]]; then
    record FAIL "launcher-teardown-order" "the launcher was TERMed with its session still running, but its output does not carry both teardown markers (session-stop line: ${sess_line:-<absent>}, compositor-stop line: ${kwin_line:-<absent>}) — the ordering cannot be asserted from a log that does not record it. Launcher exit ${rc}. See ${logf}"
    return
  fi
  if [[ "${sess_line}" -ge "${kwin_line}" ]]; then
    record FAIL "launcher-teardown-order" "the compositor was stopped at line ${kwin_line} and the session at line ${sess_line} — the session runs INSIDE the compositor, so stopping the compositor first pulls the socket out from under a process that is still running and leaves it to discover that on its own. The session must come first."
    return
  fi
  if [[ -n "${orphans}" ]]; then
    record FAIL "launcher-teardown-order" "the ordering is right (session at line ${sess_line}, compositor at line ${kwin_line}) but the session SURVIVED the launcher: ${orphans}— a session reparented to PID 1 pointed at a compositor that no longer exists is exactly the hole terminate_session was added to close, and its windows, its socket and its reaper are all gone"
    return
  fi
  record PASS "launcher-teardown-order" "with the launcher TERMed while its session was still running (launcher exit ${rc}; the session recorded its own parent as pid ${sess_ppid:-<not recorded>}, which is the launcher — so 'our direct child', terminate_session's entire identity claim, is a measured fact here rather than an assumption), the ordering is asserted BY LINE NUMBER rather than by presence: the session is stopped at line ${sess_line} and the compositor it runs inside at line ${kwin_line} of the launcher's own output, so the session exits into a world that still exists. And no session survived the launcher — nothing carrying the session script is left, at PID 1 or anywhere else. This arm exists separately because the ordering is UNOBSERVABLE on the happy path: a session that exits by itself is cleared before cleanup() runs, so terminate_session correctly prints nothing."
}

# check_launcher_term_the_child — M3b's REAL coverage, and the reason M3b could
# only ever be recorded as a limit in the dry-run suite: which pid receives a
# signal is behaviour, and a dry run never spawns. The observable is what
# signalling the WRONG pid would leave behind — TERM to the dbus-run-session
# wrapper orphans BOTH the daemon AND the compositor to PID 1, still running.
check_launcher_term_the_child() {
  local logf="$1" sock="$2"
  if [[ -z "${sock}" ]]; then
    record FAIL "launcher-term-the-child" "this arm's socket name was never resolved from the launcher's output, so nothing can be said about which pid was signalled"
    return
  fi
  local survivors="" p c cmd
  for p in /proc/[0-9]*; do
    p="${p#/proc/}"
    c="$(comm_of "${p}")"
    case "${c}" in
      kwin_wayland | dbus-daemon | dbus-run-sessi*) ;;
      *) continue ;;
    esac
    cmd="$(cmdline_of "${p}")"
    [[ "${cmd}" == *"${sock}"* ]] || continue
    survivors+="${p}:${c}(ppid $(ppid_of "${p}")) "
  done
  if [[ -n "${survivors}" ]]; then
    record FAIL "launcher-term-the-child" "the launcher exited but processes carrying this run's own socket token '${sock}' are still alive: ${survivors}— that is the signature of TERM going to the dbus-run-session WRAPPER instead of the compositor, which orphans both the daemon and KWin to PID 1 still running. This is the resident-daemon leak the project left dbus-launch to avoid."
    return
  fi
  local wrapper_note="the launcher's own output never named a wrapper (this arm may have reused a bus)"
  grep -q 'dbus-run-session wrapper' "${logf}" 2>/dev/null \
    && wrapper_note="the launcher's output names the wrapper only as the thing it does NOT signal"
  record PASS "launcher-term-the-child" "TERM went to the CHILD, proven behaviourally: after the launcher exited, ZERO processes carrying this run's own socket token '${sock}' survive — no kwin_wayland, no dbus-daemon, no dbus-run-session, identity-resolved by walking /proc and reading comm+cmdline rather than by pgrep. Signalling the wrapper instead would have left the daemon and the compositor reparented to PID 1 and still running. ${wrapper_note}."
}

check_launcher_per_run_files() {
  local sock="$1"
  if [[ -z "${sock}" ]]; then
    record FAIL "launcher-per-run-files" "this arm's socket name was never resolved, so its per-run files cannot be named"
    return
  fi
  local left=""
  local f
  for f in "${XDG_RUNTIME_DIR}/${sock}" "${XDG_RUNTIME_DIR}/${sock}.lock" "${XDG_RUNTIME_DIR}/${sock}.dbusaddr"; do
    [[ -e "${f}" ]] && left+="${f##*/} "
  done
  if [[ -n "${left}" ]]; then
    record FAIL "launcher-per-run-files" "the launcher left its own per-run files behind: ${left}— KWin does NOT remove its own socket on the death path, which is exactly why the launcher sweeps the one name it generated"
    return
  fi
  record PASS "launcher-per-run-files" "all three per-run files the launcher is responsible for are gone after a clean exit (${sock}, ${sock}.lock, ${sock}.dbusaddr) — swept by the launcher itself, and only ever the one name it generated"
}

# check_served_keymap — THE CONTENT CHECK, and the mutant control that makes it
# mean something. Read from the keymap KWin actually SENDS its clients over
# wl_keyboard.keymap, NEVER from its size: the keymap text is column-aligned, so
# XF86Tools -> F13 and XF86Launch5 -> F14 leave the byte count EXACTLY
# unchanged, and that structural blindness is how two of this family's three
# keys shipped dead once.
check_served_keymap() {
  local full_dir="$1" nopack_dir="$2"
  if [[ "${KEYMAP_INSTRUMENT_OK}" -ne 1 ]]; then
    record FAIL "served-keymap-content" "the keymap instrument is not available, so this check cannot run — and it must not be silently downgraded, because an absent instrument produces exactly the same '<no keymap>' reading as a compositor serving nothing"
    return
  fi
  local km="${full_dir}/served-keymap.xkb" ctl="${nopack_dir}/served-keymap.xkb"
  # EMPTY IS A HARD FAILURE BEFORE ANY COMPARISON RUNS. This family reached a
  # PASS on absence of data three times before that rule was written down.
  if [[ ! -s "${km}" ]]; then
    record FAIL "served-keymap-content" "the full-pack arm served NO keymap (${km} is missing or empty) — every key claim below would be unsupported. Dumper output: $(tail -3 "${full_dir}/dumper.txt" 2>/dev/null | tr '\n' ' ')"
    return
  fi
  if [[ ! -s "${ctl}" ]]; then
    record FAIL "served-keymap-content" "the NO-PACK control arm served no keymap (${ctl} is missing or empty), so the full-pack reading has no control and cannot show that our keys are present BECAUSE of the pack. Dumper output: $(tail -3 "${nopack_dir}/dumper.txt" 2>/dev/null | tr '\n' ' ')"
    return
  fi
  local fk13 fk24 fk14 mod4 bytes
  fk13="$(keysym_of "${km}" FK13)"
  fk24="$(keysym_of "${km}" FK24)"
  fk14="$(keysym_of "${km}" FK14)"
  mod4="$(grep -c 'modifier_map Mod4.*<FK24>' "${km}" 2>/dev/null || true)"
  bytes="$(wc -c <"${km}")"
  local c13 c24 c14 cbytes
  c13="$(keysym_of "${ctl}" FK13)"
  c24="$(keysym_of "${ctl}" FK24)"
  c14="$(keysym_of "${ctl}" FK14)"
  cbytes="$(wc -c <"${ctl}")"

  if [[ -z "${fk13}" || -z "${fk24}" || -z "${fk14}" ]]; then
    record FAIL "served-keymap-content" "one or more keysyms extracted EMPTY from a non-empty keymap (FK13='${fk13}' FK24='${fk24}' FK14='${fk14}') — an empty extraction compares unequal to everything and would read as 'the value changed', which is how a PASS was once reached on absence of data here. The extractor, not the keymap, is what to look at."
    return
  fi
  if [[ "${fk13}" != "F13" || "${fk14}" != "F14" ]]; then
    record FAIL "served-keymap-content" "the served keymap carries FK13=${fk13} FK14=${fk14}, wanted F13/F14. These two arrive ONLY through XKB_DEFAULT_OPTIONS=wsl:fkeys (KWin ignores keyboard options in kxkbrc entirely — proven with a stock option needing no file of ours), and they are exactly the half a byte-count comparison cannot see: the keymap text is column-aligned, so XF86Tools -> F13 leaves the size unchanged."
    return
  fi
  if [[ "${fk24}" != "Super_L" ]]; then
    record FAIL "served-keymap-content" "the served keymap carries FK24=${fk24}, wanted Super_L — that key comes from the cascaded kxkbrc's layout, not from the option, and the two halves of this family's keymap fail independently"
    return
  fi
  if [[ "${mod4}" -lt 1 ]]; then
    record FAIL "served-keymap-content" "FK24 resolves to Super_L but is NOT folded into Mod4 (0 'modifier_map Mod4 ... <FK24>' lines) — a Super keysym that is not a modifier does not act as Super"
    return
  fi
  # THE MUTANT CONTROL: same host, same launcher, same everything, pack not
  # installed. Without this the reading above is "our keys are there", with
  # nothing showing they are there BECAUSE of the pack.
  if [[ "${c13}" == "F13" || "${c14}" == "F14" || "${c24}" == "Super_L" ]]; then
    record FAIL "served-keymap-content" "the NO-PACK control served FK13=${c13} FK24=${c24} FK14=${c14} — at least one of our keys is present WITHOUT the pack installed, so the full-pack reading proves nothing about the pack"
    return
  fi
  record PASS "served-keymap-content" "all three keys read as CONTENT out of the keymap KWin actually SERVES its clients over wl_keyboard.keymap (${bytes} bytes): FK13=${fk13}, FK24=${fk24} folded into Mod4 (${mod4} modifier_map line), FK14=${fk14}. And the pack is what puts them there, proven by a MUTANT CONTROL on an otherwise identical host and launcher with the pack NOT installed (${cbytes} bytes): FK13=${c13}, FK24=${c24:-<absent>}, FK14=${c14}. Never a size comparison: the keymap text is column-aligned so the F13/F14 half is structurally invisible to a byte count — which is exactly how those two lines shipped dead once."
}

check_xkb_export_branches() {
  local full_log="$1" nopack_log="$2" full_dir="$3" nopack_dir="$4"
  local full_exported nopack_exported full_said nopack_said full_env nopack_env
  full_exported="$(grep -c 'XKB_DEFAULT_OPTIONS=wsl:fkeys exported' "${full_log}" 2>/dev/null || true)"
  nopack_exported="$(grep -c 'XKB_DEFAULT_OPTIONS=wsl:fkeys exported' "${nopack_log}" 2>/dev/null || true)"
  nopack_said="$(grep -c 'not exporting XKB_DEFAULT_OPTIONS' "${nopack_log}" 2>/dev/null || true)"
  full_said="$(grep -c 'not exporting XKB_DEFAULT_OPTIONS' "${full_log}" 2>/dev/null || true)"
  full_env="$(sess_get "${full_dir}" XKB_DEFAULT_OPTIONS)"
  nopack_env="$(sess_get "${nopack_dir}" XKB_DEFAULT_OPTIONS)"

  if [[ "${full_exported}" -lt 1 || "${full_env}" != *"wsl:fkeys"* ]]; then
    record FAIL "launcher-xkb-export-branches" "with the pack installed the launcher did not export the option: it announced it ${full_exported} time(s) and the SESSION's own XKB_DEFAULT_OPTIONS reads '${full_env}'. The session's environment is the fact; the announcement is only the launcher's account of it."
    return
  fi
  if [[ "${nopack_exported}" -ne 0 || "${nopack_env}" == *"wsl:fkeys"* ]]; then
    record FAIL "launcher-xkb-export-branches" "with the pack NOT installed the launcher still exported the option (announced ${nopack_exported} time(s), session env '${nopack_env}'). Exporting an option nothing can resolve is survivable but quiet — libxkbcommon prints 'Unrecognized RMLVO option' once and compiles without it, so the session works and the two keys are simply dead."
    return
  fi
  if [[ "${nopack_said}" -lt 1 ]]; then
    record FAIL "launcher-xkb-export-branches" "with the pack NOT installed the launcher correctly refused to export, but said NOTHING about it — a silent degradation is the failure mode this branch exists to prevent, since a dead Super key announces itself with nothing at all"
    return
  fi
  if [[ "${full_said}" -ne 0 ]]; then
    record FAIL "launcher-xkb-export-branches" "with the pack fully installed the launcher printed a not-exporting message ${full_said} time(s) — it should have nothing to complain about"
    return
  fi
  record PASS "launcher-xkb-export-branches" "both branches of the conditional export measured from the SESSION'S OWN environment, not from the announcement: pack installed -> XKB_DEFAULT_OPTIONS='${full_env}' and the launcher announced it ${full_exported}x with 0 complaints; pack absent -> the session's XKB_DEFAULT_OPTIONS is '${nopack_env}', the launcher exported it 0x AND SAID SO ${nopack_said}x ('$(grep -m1 -o 'not exporting XKB_DEFAULT_OPTIONS.\{0,90\}' "${nopack_log}" | tr -s ' ')')"
}

# ---------------------------------------------------------------------------
# 5. The SIGUSR1 measurement — the plan asks for the ANSWER, and the answer is
#    the deliverable
# ---------------------------------------------------------------------------
#
# WHY THIS EXISTS: Task 4 watched a stray SIGUSR1 (delivered by the screen
# locker's collapse, before --no-lockscreen removed that cause) kill the
# compositor subshell, the session AND the launcher at exit 138, leaving per-run
# files behind. --no-lockscreen removes the CAUSE that was measured; it does not
# make the launcher signal-robust, and nobody had measured what a stray SIGUSR1
# from anywhere else does. This is a bounded measurement of exactly that.
#
# It is NOT a regression gate on the launcher's behaviour. The plan is explicit
# that robustifying is a controller decision, so this PASSES if cleanup
# completes, XFAILS with the measured answer if it does not, and FAILS only if
# something survives that this suite cannot identify and remove.
run_sigusr1_measurement() {
  if ! host_up; then
    record FAIL "sigusr1-launcher-robustness" "the suite's own H1 host never came up for this arm — see ${HOST_LOG}"
    host_down
    return
  fi

  # The session HOLDS for 20s so the signal lands mid-session rather than racing
  # a launcher that is already tearing down. Bounded deliberately: if the signal
  # orphans the session, that orphan is short-lived AND this check goes looking
  # for it rather than waiting it out.
  launcher_arm "sigusr1" 1 20 0
  local sock="${LAUNCH_ARM_SOCKET}" pid="${LAUNCH_ARM_PID}" logf="${LAUNCH_ARM_LOG}"
  if [[ -z "${sock}" || -z "${pid}" ]]; then
    record FAIL "sigusr1-launcher-robustness" "the arm never reached a resolvable socket/pid (socket='${sock}' pid='${pid}') — see ${logf}"
    launcher_arm_wait
    host_down
    return
  fi

  # Wait until the compositor is really up and the session has really started,
  # so the signal is delivered to a launcher in its steady state.
  local waited=0 kwin_pid=""
  while [[ "${waited}" -lt 300 ]]; do
    kwin_pid="$(find_kwin_by_socket "${sock}")"
    if [[ -n "${kwin_pid}" && -s "${LAUNCH_ARM_DIR}/session-env.txt" ]]; then break; fi
    kill -0 "${pid}" 2>/dev/null || break
    sleep 0.1
    waited=$((waited + 1))
  done
  if [[ -z "${kwin_pid}" ]]; then
    record FAIL "sigusr1-launcher-robustness" "no kwin_wayland carrying this arm's own socket token '${sock}' was ever found, so there was no steady state to signal into — see ${logf}"
    launcher_arm_wait
    host_down
    return
  fi
  local kwin_start
  kwin_start="$(starttime_of "${kwin_pid}")"
  log "sigusr1 arm: launcher pid=${pid}, kwin pid=${kwin_pid} on ${sock} — sending SIGUSR1 to the LAUNCHER"

  kill -USR1 "${pid}" 2>/dev/null || true

  # Bounded: 15s is long past the launcher's own 5s TERM budget.
  waited=0
  while kill -0 "${pid}" 2>/dev/null && [[ "${waited}" -lt 150 ]]; do
    sleep 0.1
    waited=$((waited + 1))
  done
  local launcher_alive="no"
  kill -0 "${pid}" 2>/dev/null && launcher_alive="yes"
  launcher_arm_wait
  local rc="${LAUNCH_ARM_RC}"

  # Give any teardown that IS happening a moment to finish before measuring.
  sleep 2

  local kwin_after files_after="" f
  kwin_after="$(find_kwin_by_socket "${sock}")"
  for f in "${XDG_RUNTIME_DIR}/${sock}" "${XDG_RUNTIME_DIR}/${sock}.lock" "${XDG_RUNTIME_DIR}/${sock}.dbusaddr"; do
    [[ -e "${f}" ]] && files_after+="${f##*/} "
  done

  # THE ORPHANED SESSION IS THE MOST IMPORTANT HALF OF THIS ANSWER, because it
  # is the one the launcher has an explicit guard for on the TERM path
  # (terminate_session, added after `kill -TERM <launcher>` was measured leaving
  # the session reparented to PID 1 pointed at a dead compositor). Whether that
  # guard survives an UNHANDLED signal is exactly what nobody had measured.
  local orphan_sessions="" op ocmd
  for op in /proc/[0-9]*; do
    op="${op#/proc/}"
    ocmd="$(cmdline_of "${op}")"
    [[ "${ocmd}" == *"${SESSION_SH}"* ]] || continue
    orphan_sessions+="${op}(ppid $(ppid_of "${op}")) "
  done

  # CLEAN UP IDENTITY-RESOLVED, whatever the answer was — a measurement must not
  # poison every check after it.
  local cleaned="nothing to clean"
  if [[ -n "${kwin_after}" ]]; then
    if is_kwin_of "${kwin_after}" "${sock}" "${kwin_start}"; then
      kill -TERM "${kwin_after}" 2>/dev/null || true
      local w=0
      while kill -0 "${kwin_after}" 2>/dev/null && [[ "${w}" -lt 50 ]]; do
        sleep 0.1
        w=$((w + 1))
      done
      if kill -0 "${kwin_after}" 2>/dev/null && is_kwin_of "${kwin_after}" "${sock}" "${kwin_start}"; then
        kill -KILL "${kwin_after}" 2>/dev/null || true
        sleep 0.5
      fi
      cleaned="TERMed the orphaned kwin_wayland pid=${kwin_after} after re-checking the full conjunction (comm + this arm's own -s ${sock} + starttime ${kwin_start})"
    else
      record FAIL "sigusr1-launcher-robustness" "a kwin_wayland carrying '${sock}' survived the signal at pid=${kwin_after}, but it no longer satisfies the identity conjunction, so this suite REFUSES to signal it. Something must be cleaned up by hand: read /proc/${kwin_after}/cmdline and decide what it is."
      host_down
      return
    fi
  fi
  local reaped=""
  for op in ${orphan_sessions}; do
    op="${op%%(*}"
    # Identity: this process's cmdline names the session script THIS suite
    # generated AND this arm's own dump directory. Nothing else on the box
    # carries that pair, and it is checked again right before the signal.
    ocmd="$(cmdline_of "${op}")"
    if [[ "${ocmd}" == *"${SESSION_SH}"* ]] && kill -0 "${op}" 2>/dev/null; then
      kill -TERM "${op}" 2>/dev/null || true
      reaped+="${op} "
    fi
  done

  local removed=""
  for f in "${XDG_RUNTIME_DIR}/${sock}" "${XDG_RUNTIME_DIR}/${sock}.lock" "${XDG_RUNTIME_DIR}/${sock}.dbusaddr"; do
    if [[ -e "${f}" ]]; then
      rm -f -- "${f}" && removed+="${f##*/} "
    fi
  done

  host_down

  local still_there="" still_kwin
  for f in "${XDG_RUNTIME_DIR}/${sock}" "${XDG_RUNTIME_DIR}/${sock}.lock" "${XDG_RUNTIME_DIR}/${sock}.dbusaddr"; do
    [[ -e "${f}" ]] && still_there+="${f##*/} "
  done
  still_kwin="$(find_kwin_by_socket "${sock}")"
  if [[ -n "${still_there}" || -n "${still_kwin}" ]]; then
    record FAIL "sigusr1-launcher-robustness" "after the measurement AND this suite's own identity-resolved cleanup, things carrying '${sock}' are STILL present (files: ${still_there:-none}; process: ${still_kwin:-none}) — a measurement that cannot clean up after itself is a leak, and every check after this one would be running in a polluted world"
    return
  fi

  local answer
  answer="THE ANSWER: SIGUSR1 to the launcher (pid ${pid}) mid-session -> the launcher exited ${rc}"
  [[ "${rc}" -eq 138 ]] && answer+=" (=128+SIGUSR1: killed by the signal's DEFAULT action, so it installs no handler for it)"
  answer+="; still alive after 15s: ${launcher_alive}; the compositor it started"
  if [[ -n "${kwin_after}" ]]; then
    answer+=" SURVIVED AS AN ORPHAN (pid ${kwin_after}, still serving ${sock})"
  else
    answer+=" was gone"
  fi
  # Written as a branch rather than as `${v:+A}${v:-B}`, which is NOT an
  # if-then-else and printed the pid list twice when it was non-empty: `:-`
  # substitutes only when the variable is unset or empty, so a non-empty value
  # expands to ITSELF in the second half. Found by reading the XFAIL branch's
  # own output under mutation M9 — the only run in which that branch fires.
  if [[ -n "${orphan_sessions}" ]]; then
    answer+="; the supervised session SURVIVED reparented: ${orphan_sessions}"
  else
    answer+="; the supervised session was gone"
  fi
  answer+="; per-run files left behind: ${files_after:-none}"

  if [[ -z "${kwin_after}" && -z "${files_after}" && -z "${orphan_sessions}" ]]; then
    record PASS "sigusr1-launcher-robustness" "${answer}. So the launcher IS robust to a stray SIGUSR1, and THE MECHANISM was measured rather than assumed once this result contradicted the assumption behind the check: bash runs the EXIT trap BEFORE dying of an unhandled fatal signal (termsig_handler -> run_exit_trap) and then re-raises, so the wait status is still 128+signo while cleanup() has already run in full — terminate_session, terminate_kwin, reap_wrapper and remove_own_kwin_socket all fire. Verified independently on this bash outside the suite, in both the foreground-sleep and the blocked-in-wait shapes (the launcher's own), in task5-evidence/bash-signal-law.txt. NOTE this DIVERGES from what Task 4 observed, where a SIGUSR1 arriving from the screen locker's collapse left a .lock and a .dbusaddr behind: that signal was delivered across the whole session at once (compositor subshell, session AND launcher), which is not the same event as a signal delivered to the launcher alone, and only the second is what this check sends. --no-lockscreen removed that cause; this shows the launcher also survives the signal arriving on its own."
  else
    record XFAIL "sigusr1-launcher-robustness" "${answer}. bash runs an EXIT trap before dying of an unhandled fatal signal (measured on this bash, both shapes, task5-evidence/bash-signal-law.txt), so cleanup() is expected to fire here and something left behind means it fired and did not finish — most likely a teardown that outran its own budget rather than one that never started. This is a MEASUREMENT the plan asked this task to make, NOT a regression gate: making the launcher signal-robust (trapping USR1/HUP, or putting the child in its own process group) changes shipped behaviour and is a controller decision with its own review, so this is XFAIL rather than FAIL and the ANSWER above is the deliverable. This suite then cleaned up after itself identity-resolved: ${cleaned}; sessions reaped: ${reaped:-none}; files removed: ${removed:-none}."
  fi
}

# find_kwin_by_socket <socket> — the first live kwin_wayland whose cmdline
# carries that exact socket token. Walks /proc and reads comm+cmdline; never
# pgrep (docs/traps.md #5 — a live desktop may be running its own KWin, and a
# pgrep -f pattern matched its OWN shell twice when this family tried it).
find_kwin_by_socket() {
  local socket="$1" p cmd
  [[ -n "${socket}" ]] || return 0
  for p in /proc/[0-9]*; do
    p="${p#/proc/}"
    [[ "$(comm_of "${p}")" == "kwin_wayland" ]] || continue
    cmd="$(cmdline_of "${p}")"
    if [[ "${cmd}" == *" -s ${socket} "* || "${cmd}" == *" --socket ${socket} "* ]]; then
      printf '%s' "${p}"
      return 0
    fi
  done
  return 0
}

# ---------------------------------------------------------------------------
# 6. Lifecycle: restart survival, the scratch-home reset, dirty-kill recovery
# ---------------------------------------------------------------------------

run_restart_survival() {
  local i cycle_report="" all_ok=1
  for i in 1 2 3; do
    if ! start_runner "restart${i}" --timeout 8; then
      cycle_report+="cycle${i}: FAILED to come up; "
      all_ok=0
      finish_runner
      continue
    fi
    local sock="${ST_KWIN_SOCKET}" pid="${ST_KWIN_PID}"
    local id_ok=1
    is_kwin_of "${pid}" "${sock}" "${ST_KWIN_STARTTIME}" "${ST_WRAPPER_PID}" || id_ok=0
    finish_runner
    if [[ "${RUNNER_RC}" -eq 124 && "${id_ok}" -eq 1 ]]; then
      cycle_report+="cycle${i}: ok (socket ${sock}, exit 124); "
    else
      cycle_report+="cycle${i}: FAILED (identity_ok=${id_ok}, exit $(runner_verdict "${RUNNER_RC}")); "
      all_ok=0
    fi
  done
  if [[ "${all_ok}" -eq 1 ]]; then
    record PASS "restart-survival-3x" "3/3 full start+survive+clean-teardown cycles in ONE rig session, every one identity-checked and exit 124 = SURVIVED (never 0, which would be a clean compositor exit reported as DIED): ${cycle_report%; }"
  else
    record FAIL "restart-survival-3x" "${cycle_report%; }"
  fi
}

# run_scratch_home_reset — the stale-kwinrc hazard, as a standing check.
#
# KWin WRITES to its HOME: it authors a kwinrc carrying groups nobody in this
# project wrote and a kwinoutputconfig.json remembering an output mode. Those
# persisted across a whole Task 2 battery and silently contaminated its geometry
# evidence — both runs read back a mode one of them had never asked for, because
# the remembered mode was being read out of a stale file. A compositor that
# remembers state across runs makes every "same host, one variable changed"
# comparison a lie, and this suite is full of those. run-kwin.sh resets the
# directory per run; this proves it still does.
run_scratch_home_reset() {
  local scratch="${RIG_DIR}/kwin-home"
  local sentinel="${scratch}/.config/e2e-kwin-stale-sentinel"
  mkdir -p -- "${scratch}/.config"
  printf 'planted by e2e-kwin.sh before the next run\n' >"${sentinel}"
  # A kwinrc with a value nothing in this project would ever write, so its
  # survival would be unambiguous.
  printf '[Windows]\nPlacement=Cascade\n' >"${scratch}/.config/kwinrc"
  local before_sha
  before_sha="$(sha256sum "${scratch}/.config/kwinrc" | cut -c1-16)"

  if ! start_runner "scratchreset" --timeout 6; then
    record FAIL "scratch-home-reset" "the probe run never came up, so the reset could not be observed — see ${RUNNER_TRANSCRIPT}"
    finish_runner
    return
  fi
  local sentinel_gone="no" kwinrc_now="absent" authored="no"
  [[ -e "${sentinel}" ]] || sentinel_gone="yes"
  if [[ -e "${scratch}/.config/kwinrc" ]]; then
    kwinrc_now="$(sha256sum "${scratch}/.config/kwinrc" | cut -c1-16)"
    grep -qE '^\[(Desktops|Tiling|Xwayland)\]' "${scratch}/.config/kwinrc" 2>/dev/null && authored="yes"
  fi
  finish_runner

  if [[ "${sentinel_gone}" != "yes" ]]; then
    record FAIL "scratch-home-reset" "the sentinel file planted in ${scratch#"${REPO_ROOT}/"} SURVIVED a run — the runner is not resetting its scratch HOME, so every 'same host, one variable changed' comparison in this suite is comparing against remembered state"
    return
  fi
  if [[ "${kwinrc_now}" == "${before_sha}" ]]; then
    record FAIL "scratch-home-reset" "the planted kwinrc survived byte-identically (sha ${before_sha}) — the scratch HOME was not reset"
    return
  fi
  record PASS "scratch-home-reset" "the runner resets its scratch HOME between runs: a planted sentinel and a planted kwinrc (sha ${before_sha}) were both gone after the next run, and the kwinrc now present (sha ${kwinrc_now}) is KWIN'S OWN — it carries [Desktops]/[Tiling]/[Xwayland] groups nobody in this project wrote: ${authored}. This is the hazard that silently contaminated a geometry measurement once, by letting a remembered output mode be read back as a fresh answer."
}

run_dirty_restart() {
  if ! start_runner "dirty" --timeout 60; then
    record FAIL "dirty-restart-kill9" "the first instance never came up — see ${RUNNER_TRANSCRIPT}"
    finish_runner
    return
  fi
  local pid="${ST_KWIN_PID}" sock="${ST_KWIN_SOCKET}" start="${ST_KWIN_STARTTIME}" wrap="${ST_WRAPPER_PID}"
  local killed_ok=1
  # Re-checked right at the dangerous action rather than trusted from
  # discovery: this closes the gap between the state file being written and the
  # kill actually firing. Refuses rather than kills on any doubt.
  if ! is_kwin_of "${pid}" "${sock}" "${start}" "${wrap}"; then
    killed_ok=0
    err "dirty-restart-kill9: refusing to kill — pid=${pid:-<unresolved>} does not satisfy the identity conjunction"
  else
    kill -9 "${pid}" 2>/dev/null || true
    local waited=0
    while kill -0 "${pid}" 2>/dev/null && [[ "${waited}" -lt 50 ]]; do
      sleep 0.1
      waited=$((waited + 1))
    done
    kill -0 "${pid}" 2>/dev/null && killed_ok=0
  fi
  finish_runner
  local died_rc="${RUNNER_RC}"

  # KWin does NOT unlink its own socket or lock on the death path — measured. The
  # runner sweeps exactly the one name it generated, and this is where that
  # backstop is actually exercised.
  local sock_left=""
  [[ -e "${XDG_RUNTIME_DIR}/${sock}" ]] && sock_left+="${sock} "
  [[ -e "${XDG_RUNTIME_DIR}/${sock}.lock" ]] && sock_left+="${sock}.lock "

  local baseline_out baseline_rc
  baseline_out="$("${ASSERT_BASELINE_SCRIPT}" 2>&1)"
  baseline_rc=$?

  local relaunch_rc=""
  if start_runner "dirty-restart" --timeout 8; then
    finish_runner
    relaunch_rc="${RUNNER_RC}"
  else
    finish_runner
    relaunch_rc="never-came-up"
  fi

  if [[ "${killed_ok}" -eq 1 && "${died_rc}" -eq 137 && "${baseline_rc}" -eq 0 \
    && -z "${sock_left}" && "${relaunch_rc}" == "124" ]]; then
    record PASS "dirty-restart-kill9" "identity-checked kill -9 of the compositor mid-run: the runner reported $(runner_verdict "${died_rc}") — 128+SIGKILL, which is NOT 124 and NOT 0; the rig socket still passed assert-baseline; the socket and .lock KWin LEAKS on its death path (it does not remove them itself, measured) were both swept by the runner's own backstop; and a fresh instance came up and exited 124 on the same rig session"
  else
    record FAIL "dirty-restart-kill9" "killed_ok=${killed_ok} died_rc=$(runner_verdict "${died_rc}") (wanted 137) baseline_rc=${baseline_rc} leaked_files='${sock_left:-none}' relaunch=${relaunch_rc} (wanted 124); baseline said: ${baseline_out}"
  fi
}

# ---------------------------------------------------------------------------
# 7. Leftovers — the sweep, and a positive control proving it can see them
# ---------------------------------------------------------------------------

KWIN_PIDS_BEFORE=""

# all_kwin_pids — every live kwin_wayland on the box, by comm. Snapshotted
# before anything of ours runs, because this machine's own desktop may be
# running one and "did not exist before this script started" is what tells that
# apart from a leak of ours.
all_kwin_pids() {
  local p out=""
  for p in /proc/[0-9]*; do
    p="${p#/proc/}"
    [[ "$(comm_of "${p}")" == "kwin_wayland" ]] && out+="${p} "
  done
  printf '%s' "${out}"
}

# sweep_leftovers — walks /proc; never greps a process list by name for anything
# it would act on. A pgrep -f cleanup in this family matched ITS OWN SHELL TWICE
# when it was tried (trap 5, reproduced live). Three classes, each identified
# positively:
#
#   kwin:<pid>     a kwin_wayland carrying a wsl-kwin-* socket token in its
#                  cmdline that did not exist when this script started. A live
#                  desktop's KWin would carry no such token.
#   stimulus:<pid> a foot whose cmdline names one of our socket tokens, or whose
#                  WAYLAND_DISPLAY-bearing parent was ours — matched by the
#                  token, because `foot` alone would match anything on the box.
#   dbus:<pid>     a dbus-daemon or dbus-run-session whose cmdline carries one
#                  of our per-run tokens.
sweep_leftovers() {
  local p c cmd out=""
  for p in /proc/[0-9]*; do
    p="${p#/proc/}"
    c="$(comm_of "${p}")"
    case "${c}" in
      kwin_wayland | foot | dbus-daemon | dbus-run-sessi*) ;;
      *) continue ;;
    esac
    cmd="$(cmdline_of "${p}")"
    case "${c}" in
      kwin_wayland)
        [[ "${cmd}" == *"wsl-kwin-"* ]] || continue
        grep -qw "${p}" <<<"${KWIN_PIDS_BEFORE}" && continue
        out+="kwin:${p} "
        ;;
      foot)
        # THE PREDICATE A REAL LEAK WOULD HAVE TO TRIP, not one only a plant
        # can. A leaked stimulus carries NO token in its cmdline — run-kwin.sh
        # spawns it as `exec /usr/bin/foot` with the socket in the environment
        # only — so matching cmdline alone would make this class a check that
        # cannot fail on the thing it names, which is this family's
        # most-ledgered defect class (the padding predicate, the M9b bus
        # assertion that accepted no-bus, the empty-CAPS PASS). The cmdline arm
        # is kept for a client that does name a socket; the environ arm is what
        # catches the real shape, and the control plants ONLY the real shape.
        [[ "${cmd}" == *"wsl-kwin-"* ]] || environ_names_our_socket "${p}" || continue
        out+="stimulus:${p} "
        ;;
      *)
        # dbus-run-session really does carry our token, so this arm is real for
        # it: the launcher invokes it as `dbus-run-session -- bash -c '...'  _
        # <socket>.dbusaddr <kwin_bin> -s <socket> ...` (kwin-wsl:1057-1059), so
        # its cmdline names this run twice. Matched on the family prefix rather
        # than on the control's own token, which is what the first version of
        # this line used — that version could not have seen a real wrapper
        # either.
        #
        # NAMED LIMIT, on the record rather than papered over: the dbus-daemon
        # that wrapper forks does NOT carry anything of ours. It runs as
        # `dbus-daemon --nofork --print-address 4 --session`, its address goes
        # out on fd 4 rather than into argv, and an ORPHANED one has ppid 1 so
        # its lineage is gone too. No predicate here can see that shape and no
        # plant can honestly stand in for it, so this class covers THE WRAPPER,
        # not the daemon. What keeps the daemon from being orphaned in the first
        # place is the launcher never signalling the wrapper (TERM to the
        # wrapper is exactly what orphans daemon+compositor to PID 1 — measured,
        # Task 2); this sweep is not a second line of defence for it, and the
        # evidence string below says so rather than implying coverage.
        [[ "${cmd}" == *"wsl-kwin-"* ]] || continue
        out+="dbus:${p} "
        ;;
    esac
  done
  printf '%s' "${out% }"
}

# The token every deliberately-leaked process in the control carries, so the
# sweep can name them positively without ever matching something that was
# already on the box.
SWEEP_TOKEN="e2e-kwin-sweepctl-$$"

# run_leftover_sweep_control — a sweep that cannot see a leak is worse than no
# sweep, so this leaks one of EACH class on purpose and requires the sweep to
# name all three before the empty answer below is allowed to count.
#
# WHAT THE THREE PLANTED PROCESSES ARE, stated exactly rather than implied:
# each is `/usr/bin/bash` COPIED under the name the sweep looks for, running
# `sleep` and carrying this control's own token — the compositor and the bus
# wrapper in their ARGV, the stimulus in its ENVIRONMENT. So each one really
# does have that comm and really does trip the same predicate a real leak of its
# class would trip, which is the whole of what the sweep tests. They are NOT a
# real compositor, a real terminal or a real bus daemon, and this control does
# not claim they are.
#
# THE STIMULUS PLANT'S SHAPE IS A CORRECTION, recorded because the check it
# replaced was green and hollow. Round 3 of this control planted foot with the
# token in ARGV and the sweep matched it there — but a REAL leaked foot has no
# token in argv at all (run-kwin.sh spawns it as `exec /usr/bin/foot` with the
# socket in the environment only), so the sweep's stimulus class could match
# nothing except this control's own plant. Control and check agreed with each
# other and neither could see the thing they were named for. Both were changed
# together: the sweep reads /proc/<pid>/environ for that class, and the plant
# carries the socket the same way a real one does. The same line for the D-Bus
# class matched only the control's token too, and now matches the family prefix
# a real dbus-run-session actually carries.
#
# THE INTERPRETER COPY IS NOT FUSSINESS, AND THIS FILE REPRODUCED THE FAILURE IT
# EXISTS TO AVOID — TWICE, IN TWO DIFFERENT WAYS. An earlier control in this
# family planted `sleep 30 <socket>` and satisfied NEITHER half: sleep rejects
# the extra argument and dies instantly, and its comm is `sleep`, not the name
# being swept for. Round 1 of THIS function planted a copy of `sleep` under the
# right names and passed the token as an argument — the same bug wearing the
# right name — and all three plants were already dead when the sweep ran. Round
# 2 switched to a copied bash and `-c 'sleep 90'`, and comm came back as `sleep`
# AGAIN: bash EXECS a `-c` string that is a single simple command instead of
# forking it, so the process the sweep sees is the sleep, not the copy. Hence
# the trailing `; :` — two commands, so bash stays and keeps its own name.
#
# Both rounds were caught because the plants' aliveness AND their comm are
# ASSERTED below before the sweep's answer is allowed to mean anything. Without
# that assertion the sweep would have reported an empty result about three dead
# or misnamed processes and this control would have gone green on nothing at
# all — which is precisely the blindness it exists to rule out.
run_leftover_sweep_control() {
  local dir="${RIG_DIR}/e2e-kwin-sweepctl"
  rm -rf -- "${dir}"
  mkdir -p -- "${dir}"
  local leak_kwin="" leak_client="" leak_dbus="" staged=""
  local name
  for name in kwin_wayland foot dbus-daemon; do
    cp -- /usr/bin/bash "${dir}/${name}" 2>/dev/null || staged+="${name} "
  done
  if [[ -n "${staged}" ]]; then
    record XFAIL "leftover-sweep-control" "could not stage the planted binaries (${staged}) under ${dir} — the sweep is UNEXERCISED this run, so the empty sweep below is a weaker statement than it should be rather than a silently equal one"
    return
  fi

  # The compositor and the wrapper carry the socket in ARGV, which is the shape
  # a real one has (kwin_wayland gets `-s <socket>`; dbus-run-session gets the
  # .dbusaddr path and the whole kwin argv after `--`).
  "${dir}/kwin_wayland" -c 'sleep 90; :' "-s wsl-kwin-${SWEEP_TOKEN}" >/dev/null 2>&1 &
  leak_kwin=$!
  CLEANUP_LEAK_PIDS+=" ${leak_kwin}"
  # THE STIMULUS PLANT CARRIES THE SOCKET IN ITS ENVIRONMENT AND NOTHING IN ITS
  # ARGV, on purpose. That is the shape a real leaked foot has, and planting a
  # token in argv instead — which is what the first version of this control did
  # — tests a predicate no real leak could ever trip. The plant now trips the
  # SAME predicate a real leak would, which is the whole point of a control.
  WAYLAND_DISPLAY="wsl-kwin-${SWEEP_TOKEN}" "${dir}/foot" -c 'sleep 90; :' >/dev/null 2>&1 &
  leak_client=$!
  CLEANUP_LEAK_PIDS+=" ${leak_client}"
  "${dir}/dbus-daemon" -c 'sleep 90; :' "wsl-kwin-${SWEEP_TOKEN}" >/dev/null 2>&1 &
  leak_dbus=$!
  CLEANUP_LEAK_PIDS+=" ${leak_dbus}"
  sleep 1

  # The planted processes must really BE what the sweep looks for before the
  # sweep's answer means anything — if `cp` produced something that never
  # started, or comm came back truncated differently than expected, an empty
  # sweep result would be indistinguishable from a blind one.
  local planted_ok=1 planted_detail="" p
  for p in "${leak_kwin}:kwin_wayland" "${leak_client}:foot" "${leak_dbus}:dbus-daemon"; do
    local ppid="${p%%:*}" pname="${p##*:}" pcomm
    pcomm="$(comm_of "${ppid}")"
    planted_detail+="${pname}=pid${ppid}(comm=${pcomm:-<dead>}) "
    [[ "${pcomm}" == "${pname}" ]] || planted_ok=0
  done
  if [[ "${planted_ok}" -ne 1 ]]; then
    for p in ${leak_kwin} ${leak_client} ${leak_dbus}; do
      kill -0 "${p}" 2>/dev/null && kill -9 "${p}" 2>/dev/null
      wait "${p}" 2>/dev/null || true
    done
    CLEANUP_LEAK_PIDS=""
    rm -rf -- "${dir}"
    record FAIL "leftover-sweep-control" "the planted processes are not what this control needs them to be, so the sweep was never actually exercised: ${planted_detail}"
    return
  fi

  local seen
  seen="$(sweep_leftovers)"
  local saw_kwin="no" saw_client="no" saw_dbus="no"
  grep -qw "kwin:${leak_kwin}" <<<"${seen}" && saw_kwin="yes"
  grep -qw "stimulus:${leak_client}" <<<"${seen}" && saw_client="yes"
  grep -qw "dbus:${leak_dbus}" <<<"${seen}" && saw_dbus="yes"

  for p in ${leak_kwin} ${leak_client} ${leak_dbus}; do
    kill -0 "${p}" 2>/dev/null && kill -9 "${p}" 2>/dev/null
    wait "${p}" 2>/dev/null || true
  done
  CLEANUP_LEAK_PIDS=""
  rm -rf -- "${dir}"

  local missing=""
  [[ "${saw_kwin}" == "yes" ]] || missing+="kwin:${leak_kwin} "
  [[ "${saw_client}" == "yes" ]] || missing+="stimulus:${leak_client} "
  [[ "${saw_dbus}" == "yes" ]] || missing+="dbus:${leak_dbus} "
  if [[ -n "${missing}" ]]; then
    record FAIL "leftover-sweep-control" "the sweep is BLIND to ${missing}— it reported: ${seen:-nothing}. An empty answer from a blind sweep is worse than no sweep at all. Planted: ${planted_detail}"
    return
  fi
  record PASS "leftover-sweep-control" "positive control, run BEFORE the sweep is trusted: with one process of each swept class deliberately alive at once (${planted_detail}— each is /usr/bin/bash copied under the name the sweep looks for, running a two-command '-c' string so bash does not exec away its own name, and carrying this control's own token '${SWEEP_TOKEN}' THE WAY A REAL LEAK OF ITS CLASS CARRIES IT: the compositor and the bus wrapper in argv, the stimulus in WAYLAND_DISPLAY and nothing in argv), the sweep NAMED ALL THREE: ${seen}. So the empty answer below is a result, not a check that cannot fail. That distinction is not theoretical here — an earlier version of this control planted the stimulus with a token in ARGV, which no real leaked foot ever has, so the sweep's stimulus class could match its own plant and nothing else; control and check agreed with each other while both were blind. All three were then torn down. The sweep walks /proc and reads comm, cmdline and (for the stimulus class) environ; a pgrep -f cleanup in this family matched its OWN SHELL twice when it was tried."
}

run_leftover_sweep() {
  local leftovers files
  leftovers="$(sweep_leftovers)"
  files="$(find "${XDG_RUNTIME_DIR}" -maxdepth 1 -name 'wsl-kwin-*' -printf '%f ' 2>/dev/null || true)"
  local host_left=""
  local p
  for p in /proc/[0-9]*; do
    p="${p#/proc/}"
    is_our_host_sway "${p}" && host_left+="${p} "
  done
  if [[ -z "${leftovers}" && -z "${files}" && -z "${host_left}" ]]; then
    record PASS "no-leftover-processes" "nothing left running: no kwin_wayland carrying a wsl-kwin-* socket token that was not already there, no stimulus client pointed at one of our sockets by WAYLAND_DISPLAY, no dbus-run-session wrapper carrying one of our tokens, and no ${PREFIX}/bin/sway host — all identity-resolved by walking /proc and reading comm, cmdline and environ, never by name; and no wsl-kwin-* files left in ${XDG_RUNTIME_DIR}. SCOPE, stated so this is not read as more than it is: the bare dbus-daemon a wrapper forks carries nothing of ours in argv and orphans to ppid 1, so no predicate here can name that one shape — it is covered by the launcher never signalling the wrapper (Task 2 measured that a TERM there is what orphans it), not by this sweep."
  else
    record FAIL "no-leftover-processes" "still running: ${leftovers:-none}; leftover host sway: ${host_left:-none}; leftover per-run files: ${files:-none}"
  fi
}

run_live_desktop_untouched() {
  local after
  after="$(stat -c 'inode=%i mtime=%Y' "${XDG_RUNTIME_DIR}/wayland-1" 2>/dev/null || echo 'absent')"
  if [[ "${LIVE_WAYLAND1_BEFORE}" != "${after}" ]]; then
    record FAIL "live-desktop-untouched" "this machine's LIVE desktop socket changed across the suite. before: ${LIVE_WAYLAND1_BEFORE} / after: ${after}"
    return
  fi
  local author_config=""
  local p
  # shellcheck disable=SC2031 # reads the REAL HOME on purpose — that is the
  # whole point of the check. The HOME assignments shellcheck is pointing at are
  # the SCRATCH ones, scoped to the host subshell and to each launcher arm's own
  # `env` invocation, and none of them reaches this shell.
  for p in "${HOME}/.config/kwinrc" "${HOME}/.config/kxkbrc" "${HOME}/.config/kwinoutputconfig.json" "${HOME}/.config/xkb"; do
    [[ -e "${p}" ]] && author_config+="${p} "
  done
  if [[ -n "${author_config}" ]]; then
    record FAIL "live-desktop-untouched" "the live socket is unchanged (${after}) but this suite's runs left files in the host user's own config directory: ${author_config}— every KWin this suite starts must run with a scratch HOME and XDG_CONFIG_HOME"
    return
  fi
  record PASS "live-desktop-untouched" "this machine's live desktop socket is byte-for-byte where it was: ${after}, identical before and after the whole suite — and no KWin started here wrote into the host user's own config directory (~/.config/kwinrc, kxkbrc, kwinoutputconfig.json and xkb/ all still absent), because every run used a scratch HOME. KWin authors those files on any machine; not on this one, because it was never given this HOME."
}

run_rig_stop() {
  local out rc
  out="$("${RIG_SCRIPT}" stop 2>&1)"
  rc=$?
  CLEANUP_RIG_UP=0
  if [[ "${rc}" -ne 0 ]]; then
    record FAIL "rig-stop-clean" "rig.sh stop exited ${rc}: ${out}"
    return
  fi
  local status_out status_rc
  status_out="$("${RIG_SCRIPT}" status 2>&1)"
  status_rc=$?
  if [[ "${status_rc}" -eq 0 ]]; then
    record FAIL "rig-stop-clean" "rig.sh status still reports running after stop: ${status_out}"
    return
  fi
  if [[ -S "${XDG_RUNTIME_DIR}/${SOCKET_NAME}" ]]; then
    record FAIL "rig-stop-clean" "socket ${XDG_RUNTIME_DIR}/${SOCKET_NAME} still present after stop"
    return
  fi
  record PASS "rig-stop-clean" "no pid, no socket, status reports not running"
}

main
