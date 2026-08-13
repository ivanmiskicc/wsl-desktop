#!/usr/bin/env bash
# Deviation from global-constraints.md's `set -euo pipefail` default: same
# reason e2e.sh and e2e-sway.sh give — this script's whole job is to run many
# independent checks and keep going past individual failures so the summary
# table at the end is complete. Every command whose failure is an expected
# possible outcome is checked explicitly.
set -uo pipefail

# e2e-x11shim.sh — one-command end-to-end pass over the WSLg parity rig for
# the x11shim family: a ROOTFUL Xwayland running as one more client of our
# patched Hyprland, on Xwayland's own upstream `-shm` path, with ZERO patches
# on either side. Environment/patch-count check, rig lifecycle, the nested
# stack's WSLg-shaped behavior (process liveness, presentation liveness on
# Xwayland's OWN wire stream, true idle, damage locality, the X11 side, the
# software-GL floor, the DISPLAY-confusion failure mode), the shipped config
# snippet loaded the way the docs say to load it, restart survival, dirty-kill
# recovery, and a teardown that leaves nothing running and /tmp/.X11-unix/X0
# untouched.
#
# Usage: e2e-x11shim.sh
#
# Each check prints "[e2e-x11shim] PASS/FAIL/XFAIL: <name> — <evidence>"; a
# summary table runs at the end; the exit code is 0 iff every check passed or
# xfailed. Never touches the user's live wayland-1 session, its Hyprland, its
# Xwayland, or its X0 socket.
#
# WHY THIS IS A THIRD SEPARATE SCRIPT rather than a flag on either existing
# one: e2e-sway.sh's header already argues this at length for the second
# script, and every word of it applies again here, harder. What this suite
# drives is not a compositor but a THREE-LAYER stack — weston (the rig), our
# patched Hyprland inside it, and a rootful Xwayland inside that — brought up
# by a different runner (run-xwayland.sh), discovered through a different
# mechanism (that runner's state file, not a runtime-dir diff or a pid-derived
# socket path), probed over a different protocol (X11: xprop/xrandr/glxinfo on
# a nested DISPLAY, alongside hyprctl on the host), and torn down with a
# different identity law (below). It also has checks with no analogue in
# either existing suite (the display-confusion check, the X0-hygiene law, the
# `-shm` control) while lacking several they have. A `--compositor` flag would
# have branched nearly every function of two files whose green run is a hard,
# standing regression requirement for two already-shipped adapters.
#
# The cost of that decision, stated here rather than left for a reviewer to
# find: record()/print_summary() and the PASS/FAIL/XFAIL vocabulary are
# duplicated from e2e.sh and e2e-sway.sh, near-verbatim. Extracting a shared
# library would have meant editing both of those files — the exact files this
# decision exists to leave untouched.
#
# ---------------------------------------------------------------------------
# THE FAMILY'S OWN LAWS, and where each one bites in this file
# ---------------------------------------------------------------------------
#
# IDENTITY, with the twist unique to this family: `/proc/<pid>/exe` is NOT a
# sufficient discriminator. Our patched Hyprland spawns its OWN rootless
# /usr/bin/Xwayland (patch 0003) and this machine's live desktop is running a
# third one — three processes, one exe path. Identity here is the conjunction
# of exe realpath AND this run's own `-auth <path>` in /proc/<pid>/cmdline AND
# the absence of `-rootless`. The auth path is the necessary addition, not a
# nicety: `-displayfd` appears in the host Xwayland's cmdline too, so it
# discriminates nothing on its own. Never `pgrep -x Xwayland` for anything
# that kills (docs/traps.md #5).
#
# SURVIVED IS `-eq 124`, NEVER `-eq 0`. run-xwayland.sh inherits run-sway.sh's
# exit contract: 124 SURVIVED, 125 IDENTITY-LOST, 126 X0-HYGIENE-VIOLATION,
# anything else is Xwayland's own exit status. A server that exits CLEANLY
# logs DIED and exits 0 — so `-eq 0` is the one comparison that would turn the
# central failure of this family into a green run.
#
# CONFIG ERRORS COME FROM `hyprctl configerrors` AND NOWHERE ELSE. Grepping
# Hyprland's log for config errors is vacuously green: a host loading a
# provably broken snippet writes zero error text to its log while
# configerrors names every error, and "Creating the Error Overlay!" is printed
# unconditionally by every host, broken or not (measured with a negative
# control, task4-evidence/28-, 29-). The config check below therefore reads
# configerrors, and carries its own negative control so an empty answer is a
# result rather than a check that cannot fail.
#
# X-SIDE CONNECTIVITY IS `xprop`/`xrandr`, NEVER `xlsclients`. xlsclients only
# lists windows carrying WM_STATE, which a window manager sets; this family
# ships no window manager, so it returns EMPTY while a client is demonstrably
# connected (measured in every Task 2 run). A check built on it would be
# vacuous in the one direction that matters.
#
# THE STIMULUS IS SPAWNED WITH `WAYLAND_DEBUG` AND `WAYLAND_DISPLAY` STRIPPED.
# The first because a child inheriting it interleaves a second wire stream
# into the log whose attach count is the whole liveness claim (the sway
# family's Task 3/5 lesson); the second because a toolkit that prefers Wayland
# quietly becomes a client of HYPRLAND instead of the X server under test —
# this family's silent-wrong-answer failure mode, closed at the source and
# then checked for anyway (display-confusion, below).
#
# `-shm` IS PROVEN TO WORK HERE, NOT PROVEN NECESSARY. This box exposes a real
# render node to the Hyprland under test, so the host advertises usable dmabuf
# and glamor may well succeed — unlike WSLg, where the main device is vgem.
# The control run below is therefore recorded XFAIL/informational whichever
# way it comes out. Necessity rests on patch 0003's WSLg-tested finding and
# stays a golden-device item (docs/verification.md).
#
# THE TWO CONTROL SERVERS THIS SCRIPT STARTS ITSELF (the `-shm` control and
# the leftover-sweep control) pick their display number the way the rig runner
# does — by bind attempt, with `-displayfd` reporting whichever number Xwayland
# found free — and NOT the way the shipped launcher does (scan /proc/net/unix,
# pass `:<N>` explicitly, assert afterwards). That is deliberate: the
# launcher's law exists to protect a user's live session, while these two are
# throwaway controls on a rig whose one untouchable thing, this machine's live
# `:0`, is protected by the X0 hygiene law rather than by how a number is
# chosen. What "free by bind" cannot tell them is whether the socket they
# ended up on is really theirs — a pathname socket can be taken over silently
# (docs/traps.md #18) — so both call control_display_is_ours() once the number
# is known: the launcher's post-start assertion (xwayland-wsl:472) in the shape
# this file needs, comparing the inodes bound at /tmp/.X11-unix/X<N> in
# /proc/net/unix against the fds of the pid we forked ourselves. The verdict
# goes into the check's own evidence either way, and the sweep control refuses
# to point a client at a display that fails it.
#
# THE STIMULUS CLIENT is python3 + tkinter, generated into build/rig/ by this
# script (no repo file, nothing installed): this machine has no xterm, xeyes
# or xclock, and tkinter has no Wayland backend at all, so it CANNOT silently
# become a Hyprland client. Absent python3/tkinter, the checks that need it
# XFAIL with the reason recorded — the CLIENT_BIN pattern e2e-sway.sh uses.
#
# LD_LIBRARY_PATH: sourcing env.sh puts build/prefix/lib64 ahead of the
# system, and that prefix carries our own libxkbcommon among others. Every
# STOCK binary this script runs (Xwayland, xprop, xrandr, glxinfo, python3)
# goes through xrun()/the restored pre-env.sh environment, so none of them
# silently loads one of our libraries instead of the distro's.

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/../.." >/dev/null 2>&1 && pwd)"

# Captured BEFORE env.sh is sourced — see the LD_LIBRARY_PATH note above.
ORIG_PATH="${PATH}"
ORIG_LD_LIBRARY_PATH="${LD_LIBRARY_PATH:-}"

RIG_DIR="${REPO_ROOT}/build/rig"
RIG_SCRIPT="${SCRIPT_DIR}/rig.sh"
RUN_XWAYLAND_SCRIPT="${SCRIPT_DIR}/run-xwayland.sh"
ASSERT_BASELINE_SCRIPT="${SCRIPT_DIR}/assert-baseline.sh"
SNIPPET_FILE="${REPO_ROOT}/integration/config/x11shim-wsl.conf"
LAUNCHER_FILE="${REPO_ROOT}/integration/launcher/xwayland-wsl"
SOCKET_NAME="wsl-parity-0"
RIG_WIDTH=1600
RIG_HEIGHT=900

XWAYLAND_BIN="/usr/bin/Xwayland"
XWAYLAND_REAL=""
X11_SOCKET_DIR="/tmp/.X11-unix"

# The patch counts this adapter is asserted against. x11shim ships ZERO of its
# own (it compiles nothing), and the Hyprland side it layers on top must still
# be exactly the sealed 17+4 — a new patch on either side is a BLOCKED report
# to the controller, never a quiet change (plan §Global Constraints).
EXPECT_AQ_PATCHES=17
EXPECT_HY_PATCHES=4

# The stimulus, generated below. Its title is what xprop looks up, and its
# absolute path is half of the identity check that lets the leftover sweep
# tell it apart from every other python3 on the box.
STIMULUS_PY="${RIG_DIR}/e2e-x11shim-stimulus.py"
STIMULUS_TITLE="wsl-desktop-e2e-x11shim-stimulus"
PYTHON_BIN="/usr/bin/python3"
PYTHON_REAL=""

# Every cookie this family writes — the runner's, the launcher's and this
# script's own control servers' — starts with this prefix under
# XDG_RUNTIME_DIR. It is what makes an Xwayland OURS in the leftover sweep,
# and it matches nothing the live desktop or the host compositor started
# (neither passes -auth at all).
AUTH_PREFIX="${XDG_RUNTIME_DIR:-/nonexistent}/wsl-desktop-x11shim-"

log() { echo "[e2e-x11shim] $*" >&2; }
err() { echo "[e2e-x11shim] $*" >&2; }

# ---------------------------------------------------------------------------
# Result tracking — same vocabulary as e2e.sh and e2e-sway.sh (see the header
# for why it is duplicated rather than shared).
# ---------------------------------------------------------------------------

RESULT_NAMES=()
RESULT_STATUS=()
RESULT_EVIDENCE=()
OVERALL_RC=0

record() {
  local status="$1" name="$2" evidence="$3"
  # A PASS WITH NO EVIDENCE IS NOT A RESULT, and this is not a hypothetical
  # guard: during development an editing slip dropped an `else`, which folded a
  # whole measurement block into the branch above it. The check then recorded
  # PASS with an empty string — green, and measuring nothing. Caught by reading
  # the machine's own output block rather than the summary's colour (the Task 4
  # false-PASS lesson, ledgered), and closed here so the same slip anywhere in
  # this file turns into a FAIL that names itself.
  if [[ -z "${evidence//[[:space:]]/}" ]]; then
    status="FAIL"
    evidence="recorded with an EMPTY evidence string — the measurement block behind this check did not run. That is a defect in this suite, not a result."
  fi
  RESULT_NAMES+=("${name}")
  RESULT_STATUS+=("${status}")
  RESULT_EVIDENCE+=("${evidence}")
  case "${status}" in
    PASS) log "PASS: ${name} — ${evidence}" ;;
    # XFAIL: the check ran and the property it's actually able to verify
    # holds, but the property its NAME claims is structurally unverifiable in
    # this environment — a disclosed limitation, not a silent downgrade to
    # PASS and not a build-breaking FAIL either. Doesn't touch OVERALL_RC.
    XFAIL) log "XFAIL: ${name} — ${evidence}" ;;
    *)
      err "FAIL: ${name} — ${evidence}"
      OVERALL_RC=1
      ;;
  esac
}

print_summary() {
  echo >&2
  echo "================ e2e-x11shim.sh summary ================" >&2
  local i pass_n=0 fail_n=0 xfail_n=0
  for i in "${!RESULT_NAMES[@]}"; do
    printf '%-24s %-5s %s\n' "${RESULT_NAMES[$i]}" "${RESULT_STATUS[$i]}" "${RESULT_EVIDENCE[$i]}" >&2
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
# Identity. Nothing here is ever killed by name, and every pid is re-checked
# right at the dangerous action rather than trusted from discovery time.
# ---------------------------------------------------------------------------

# cmdline_of <pid> — /proc/<pid>/cmdline as a space-delimited string with a
# leading AND trailing space, so a caller can match a whole argument with a
# " -flag " pattern and never half-match a longer one.
cmdline_of() {
  local pid="$1" raw
  raw="$(tr '\0' ' ' <"/proc/${pid}/cmdline" 2>/dev/null || true)"
  printf ' %s ' "${raw}"
}

exe_of() {
  readlink -f "/proc/$1/exe" 2>/dev/null || true
}

is_our_hyprland() {
  local pid="$1" exe
  [[ -n "${pid}" ]] || return 1
  exe="$(exe_of "${pid}")"
  [[ -n "${exe}" && "${exe}" == "${PREFIX}/bin/Hyprland" ]]
}

# is_xwayland_with_auth <pid> <auth file> — the family's identity conjunction,
# parameterised by which cookie it must be carrying. Used for the runner's
# server (cookie read from its state file) and for the two control servers
# this script starts itself.
is_xwayland_with_auth() {
  local pid="$1" auth="$2" exe cmd
  [[ -n "${pid}" && -n "${auth}" && -n "${XWAYLAND_REAL}" ]] || return 1
  exe="$(exe_of "${pid}")"
  [[ -n "${exe}" && "${exe}" == "${XWAYLAND_REAL}" ]] || return 1
  cmd="$(cmdline_of "${pid}")"
  [[ "${cmd}" == *" -auth ${auth} "* ]] || return 1
  [[ "${cmd}" != *" -rootless "* ]] || return 1
  return 0
}

# is_our_stimulus <pid> — a python3 running OUR generated stimulus file.
# python3 alone would match anything on the box; the script path is what makes
# this safe to act on.
is_our_stimulus() {
  local pid="$1" exe cmd
  [[ -n "${pid}" && -n "${PYTHON_REAL}" ]] || return 1
  exe="$(exe_of "${pid}")"
  [[ -n "${exe}" && "${exe}" == "${PYTHON_REAL}" ]] || return 1
  cmd="$(cmdline_of "${pid}")"
  [[ "${cmd}" == *" ${STIMULUS_PY} "* ]]
}

# is_our_runner <pid> — run-xwayland.sh itself, identified by the script path
# in its own cmdline (it is bash, so exe alone says nothing).
is_our_runner() {
  local pid="$1" cmd
  [[ -n "${pid}" ]] || return 1
  cmd="$(cmdline_of "${pid}")"
  [[ "${cmd}" == *"${RUN_XWAYLAND_SCRIPT}"* ]]
}

# ---------------------------------------------------------------------------
# Running stock binaries: pre-env.sh loader path, no Wayland env, an explicit
# DISPLAY/XAUTHORITY pair. Every X11 probe and the stimulus go through here.
# ---------------------------------------------------------------------------

xrun() {
  local disp="$1" auth="$2"
  shift 2
  if [[ -n "${ORIG_LD_LIBRARY_PATH}" ]]; then
    env -u WAYLAND_DEBUG -u WAYLAND_DISPLAY -u HYPRLAND_INSTANCE_SIGNATURE \
      PATH="${ORIG_PATH}" LD_LIBRARY_PATH="${ORIG_LD_LIBRARY_PATH}" \
      DISPLAY="${disp}" XAUTHORITY="${auth}" "$@"
  else
    env -u WAYLAND_DEBUG -u WAYLAND_DISPLAY -u HYPRLAND_INSTANCE_SIGNATURE \
      -u LD_LIBRARY_PATH \
      PATH="${ORIG_PATH}" DISPLAY="${disp}" XAUTHORITY="${auth}" "$@"
  fi
}

# hyprctl_i — the ONLY way this script talks to a Hyprland instance. Requires
# an explicit signature and refuses an empty one rather than letting hyprctl
# fall back to the ambient HYPRLAND_INSTANCE_SIGNATURE, which on this machine
# is the LIVE desktop (docs/traps.md #13).
hyprctl_i() {
  local sig="$1"
  shift
  if [[ -z "${sig}" ]]; then
    err "hyprctl_i called with an empty signature — refusing (would silently answer from any ambient HYPRLAND_INSTANCE_SIGNATURE)"
    return 1
  fi
  "${PREFIX}/bin/hyprctl" -i "${sig}" "$@"
}

# ---------------------------------------------------------------------------
# /tmp/.X11-unix hygiene — the real directory, shared with this machine's LIVE
# X0 and gdm's X1024/X1025. Nothing in here is removed by name or by guess.
# ---------------------------------------------------------------------------

x0_fingerprint() {
  stat -c 'inode=%i mtime=%Y size=%s mode=%f uid=%u' "${X11_SOCKET_DIR}/X0" 2>&1 || true
}

x_socket_listing() {
  find "${X11_SOCKET_DIR}" -mindepth 1 -maxdepth 1 -printf '%f\n' 2>/dev/null | sort || true
}

X0_BEFORE=""

# ---------------------------------------------------------------------------
# The stimulus client, generated rather than shipped or installed.
# ---------------------------------------------------------------------------

CLIENT_AVAILABLE=0
CLIENT_UNAVAILABLE_REASON=""

write_stimulus() {
  mkdir -p -- "${RIG_DIR}"
  cat >"${STIMULUS_PY}" <<EOF
#!/usr/bin/env python3
"""Generated by tools/parity-rig/e2e-x11shim.sh — the presentation stimulus:
a mapped X11 client that keeps repainting a small moving rectangle, so the
rootful Xwayland under test has a reason to attach buffers, and so the damage
it reports is a small rect rather than a whole frame.

python3 + tkinter (i.e. libX11 and nothing else) is deliberate: this machine
has no xterm/xeyes/xclock, and the GTK alternatives can silently prefer
Wayland and become a client of the HOST COMPOSITOR instead of the X server
being measured. tkinter has no Wayland backend at all, so that mistake is
impossible by construction.
"""
import sys
import tkinter

TITLE = "${STIMULUS_TITLE}"

root = tkinter.Tk(className=TITLE)
root.title(TITLE)
root.geometry("320x240+8+8")
canvas = tkinter.Canvas(root, width=320, height=240, bg="black",
                        highlightthickness=0)
canvas.pack()
box = canvas.create_rectangle(0, 0, 64, 64, fill="white", outline="")
state = {"x": 0}


def tick():
    state["x"] = (state["x"] + 8) % 192
    x = state["x"]
    canvas.coords(box, x, x * 3 // 4, x + 64, x * 3 // 4 + 64)
    root.after(100, tick)


print("stimulus up on DISPLAY=%s" % (root.winfo_screen(),), flush=True)
sys.stdout.flush()
root.after(100, tick)
root.mainloop()
EOF
}

check_client_available() {
  if [[ ! -x "${PYTHON_BIN}" ]]; then
    CLIENT_UNAVAILABLE_REASON="${PYTHON_BIN} not present"
    return 1
  fi
  PYTHON_REAL="$(readlink -f "${PYTHON_BIN}" 2>/dev/null || true)"
  # Through xrun (i.e. the pre-env.sh loader path) and with no display named:
  # importing tkinter does not connect to an X server, and pointing this probe
  # at any real display would be a connection this check has no business
  # making.
  if ! xrun "" "" "${PYTHON_BIN}" -c 'import tkinter' >/dev/null 2>&1; then
    CLIENT_UNAVAILABLE_REASON="python3 is present but has no tkinter (python3-tkinter is not installed) — no X11 client with a guaranteed-X11 toolkit is available"
    return 1
  fi
  write_stimulus
  CLIENT_AVAILABLE=1
  return 0
}

# spawn_stimulus <display> <auth> <log> — sets STIM_PID, or returns 1.
#
# The subshell EXECS rather than going through xrun(), and that is not style:
# `$!` on a backgrounded FUNCTION CALL is the wrapper subshell's pid, not the
# program's — docs/traps.md #12 wearing a different hat. Measured here, first
# run of this suite: the first version of this function tracked a bash wrapper,
# so the identity-checked kill correctly REFUSED to signal it and the real
# python survived until the X server it was drawing on went away. The leftover
# sweep's positive control is what caught it (it reported the python pid while
# this function was holding the wrapper's), which is the whole reason that
# control exists.
STIM_PID=""
spawn_stimulus() {
  local disp="$1" auth="$2" logfile="$3"
  : >"${logfile}"
  # WAYLAND_DEBUG stripped so it cannot interleave a second wire stream into
  # the log whose attach count is the liveness claim; WAYLAND_DISPLAY stripped
  # so no toolkit can quietly become a client of the HOST COMPOSITOR instead
  # of the X server under test. PATH/LD_LIBRARY_PATH are the pre-env.sh ones.
  # shellcheck disable=SC2030,SC2031 # intentional: scoped to the exec'd client.
  (
    export PATH="${ORIG_PATH}"
    if [[ -n "${ORIG_LD_LIBRARY_PATH}" ]]; then
      export LD_LIBRARY_PATH="${ORIG_LD_LIBRARY_PATH}"
    else
      unset LD_LIBRARY_PATH
    fi
    unset WAYLAND_DEBUG
    unset WAYLAND_DISPLAY
    unset HYPRLAND_INSTANCE_SIGNATURE
    export DISPLAY="${disp}"
    export XAUTHORITY="${auth}"
    exec "${PYTHON_BIN}" "${STIMULUS_PY}"
  ) >"${logfile}" 2>&1 &
  STIM_PID=$!
  CLEANUP_STIM_PID="${STIM_PID}"

  # The subshell is bash for a moment before it execs, so poll for the
  # identity rather than trusting that $! is already python.
  local waited=0
  while ! is_our_stimulus "${STIM_PID}"; do
    kill -0 "${STIM_PID}" 2>/dev/null || return 1
    sleep 0.1
    waited=$((waited + 1))
    [[ "${waited}" -ge 50 ]] && return 1
  done

  # Then wait for the X SERVER to actually have the window, not merely for the
  # process to be running: xprop is the probe that works with no window
  # manager in the session (xlsclients needs WM_STATE and would answer EMPTY
  # forever, which is why nothing here uses it).
  waited=0
  while [[ "${waited}" -lt 100 ]]; do
    if xrun "${disp}" "${auth}" xprop -name "${STIMULUS_TITLE}" WM_CLASS >/dev/null 2>&1; then
      return 0
    fi
    kill -0 "${STIM_PID}" 2>/dev/null || break
    sleep 0.1
    waited=$((waited + 1))
  done
  return 1
}

# kill_stimulus — TERM the identity-checked stimulus, KILL only if it ignores
# TERM and still identity-checks.
kill_stimulus() {
  [[ -n "${STIM_PID}" ]] || return 0
  if ! is_our_stimulus "${STIM_PID}"; then
    [[ -e "/proc/${STIM_PID}" ]] && err "not signalling stimulus pid=${STIM_PID}: it no longer identity-checks as ${PYTHON_REAL} running ${STIMULUS_PY}"
    STIM_PID=""
    CLEANUP_STIM_PID=""
    return 0
  fi
  kill -TERM "${STIM_PID}" 2>/dev/null || true
  local waited=0
  while kill -0 "${STIM_PID}" 2>/dev/null && [[ "${waited}" -lt 30 ]]; do
    sleep 0.1
    waited=$((waited + 1))
  done
  if kill -0 "${STIM_PID}" 2>/dev/null && is_our_stimulus "${STIM_PID}"; then
    kill -9 "${STIM_PID}" 2>/dev/null || true
  fi
  wait "${STIM_PID}" 2>/dev/null || true
  STIM_PID=""
  CLEANUP_STIM_PID=""
}

# ---------------------------------------------------------------------------
# Emergency cleanup — nothing this script started outlives it, even on an
# unexpected abort, and nothing it did not start is ever signalled. No-op on
# the happy path.
# ---------------------------------------------------------------------------

CLEANUP_STIM_PID=""
CLEANUP_RUNNER_PID=""
CLEANUP_HOST_PID=""
CLEANUP_CTL_PID=""
CLEANUP_CTL_AUTH=""
CLEANUP_RIG_UP=0

emergency_cleanup() {
  local ec=$?
  if [[ -n "${CLEANUP_STIM_PID}" ]] && is_our_stimulus "${CLEANUP_STIM_PID}" && kill -0 "${CLEANUP_STIM_PID}" 2>/dev/null; then
    err "emergency cleanup: killing leftover stimulus pid=${CLEANUP_STIM_PID}"
    kill -9 "${CLEANUP_STIM_PID}" 2>/dev/null || true
  fi
  if [[ -n "${CLEANUP_CTL_PID}" ]] && is_xwayland_with_auth "${CLEANUP_CTL_PID}" "${CLEANUP_CTL_AUTH}" && kill -0 "${CLEANUP_CTL_PID}" 2>/dev/null; then
    err "emergency cleanup: killing leftover control X server pid=${CLEANUP_CTL_PID}"
    kill -9 "${CLEANUP_CTL_PID}" 2>/dev/null || true
  fi
  # The runner has its own EXIT trap that tears down the whole nested stack;
  # TERM lets it run rather than orphaning a Hyprland and an Xwayland.
  if [[ -n "${CLEANUP_RUNNER_PID}" ]] && is_our_runner "${CLEANUP_RUNNER_PID}" && kill -0 "${CLEANUP_RUNNER_PID}" 2>/dev/null; then
    err "emergency cleanup: TERMing run-xwayland.sh pid=${CLEANUP_RUNNER_PID} so its own teardown runs"
    kill -TERM "${CLEANUP_RUNNER_PID}" 2>/dev/null || true
    local waited=0
    while kill -0 "${CLEANUP_RUNNER_PID}" 2>/dev/null && [[ "${waited}" -lt 100 ]]; do
      sleep 0.1
      waited=$((waited + 1))
    done
  fi
  if [[ -n "${CLEANUP_HOST_PID}" ]] && is_our_hyprland "${CLEANUP_HOST_PID}" && kill -0 "${CLEANUP_HOST_PID}" 2>/dev/null; then
    err "emergency cleanup: killing leftover host Hyprland pid=${CLEANUP_HOST_PID}"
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
# Driving run-xwayland.sh — the shipped runner, used unmodified. It brings up
# the whole nested stack, writes a state file describing it, holds it for
# --timeout seconds and tears it down in reverse order with every kill
# identity-checked. This script reads that state file, probes the live stack
# while it is held, and then asserts the runner's EXIT CODE.
# ---------------------------------------------------------------------------

RUNNER_PID=""
RUNNER_LOG=""
RUNNER_STATE=""
RUNNER_TRANSCRIPT=""
RUNNER_START_TS=0
RUNNER_RC=""
RUNNER_TRANSCRIPTS=()

ST_HOST=""
ST_HYPR_PID=""
ST_SIG=""
ST_XW_PID=""
ST_XW_LOG=""
ST_DISPLAY=""
ST_AUTH=""
ST_CLIENT_PID=""

state_get() {
  grep -m1 "^$1=" "${RUNNER_STATE}" 2>/dev/null | cut -d= -f2- || true
}

read_state() {
  ST_HOST="$(state_get WAYLAND_HOST)"
  ST_HYPR_PID="$(state_get HYPRLAND_PID)"
  ST_SIG="$(state_get HYPRLAND_INSTANCE_SIGNATURE)"
  ST_XW_PID="$(state_get XWAYLAND_PID)"
  ST_XW_LOG="$(state_get XWAYLAND_LOG)"
  ST_DISPLAY="$(state_get DISPLAY)"
  ST_AUTH="$(state_get XAUTHORITY)"
  ST_CLIENT_PID="$(state_get CLIENT_PID)"
}

# start_runner <label> [runner args...] — backgrounds run-xwayland.sh and
# waits for its state file. Returns 1 if the stack never came up.
start_runner() {
  local label="$1"
  shift
  RUNNER_LOG="${RIG_DIR}/e2e-x11shim-${label}.log"
  RUNNER_STATE="${RUNNER_LOG}.state"
  RUNNER_TRANSCRIPT="${RIG_DIR}/e2e-x11shim-${label}.runner.txt"
  RUNNER_RC=""
  ST_HOST=""; ST_HYPR_PID=""; ST_SIG=""; ST_XW_PID=""
  ST_XW_LOG=""; ST_DISPLAY=""; ST_AUTH=""; ST_CLIENT_PID=""
  rm -f -- "${RUNNER_STATE}"
  : >"${RUNNER_TRANSCRIPT}"
  RUNNER_TRANSCRIPTS+=("${RUNNER_TRANSCRIPT}")

  "${RUN_XWAYLAND_SCRIPT}" --log "${RUNNER_LOG}" "$@" >"${RUNNER_TRANSCRIPT}" 2>&1 &
  RUNNER_PID=$!
  RUNNER_START_TS=$(date +%s)
  CLEANUP_RUNNER_PID="${RUNNER_PID}"

  local waited=0
  while [[ "${waited}" -lt 400 ]]; do
    if [[ -s "${RUNNER_STATE}" ]] && grep -q '^DISPLAY=' "${RUNNER_STATE}" 2>/dev/null; then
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

# count_attaches <log> — wl_surface.attach requests on XWAYLAND's own wire
# stream. Only its stream is ever in this log: the runner sets WAYLAND_DEBUG
# for the X server alone, and every client is spawned with it stripped.
count_attaches() {
  grep -c -- ' -> wl_surface#[0-9]\+\.attach(' "$1" 2>/dev/null || true
}

# x_screen_size <display> <auth> — "W H" from xrandr's own Screen line, so the
# damage denominator is measured on the instant rather than assumed from the
# -geometry we asked for (the X screen tracks the toplevel and has usually
# been resized by the compositor by then).
x_screen_size() {
  xrun "$1" "$2" xrandr 2>/dev/null \
    | sed -nE 's/^Screen 0:.*current ([0-9]+) x ([0-9]+).*/\1 \2/p' | head -1
}

# ---------------------------------------------------------------------------
# main
# ---------------------------------------------------------------------------

main() {
  if [[ -z "${XDG_RUNTIME_DIR:-}" ]]; then
    err "XDG_RUNTIME_DIR is not set"
    exit 1
  fi
  if ! command -v jq >/dev/null 2>&1; then
    err "jq not found on PATH — needed to parse 'hyprctl -j monitors'"
    exit 1
  fi

  # shellcheck source=adapters/hyprland/scripts/env.sh
  source "${REPO_ROOT}/adapters/hyprland/scripts/env.sh"

  X0_BEFORE="$(x0_fingerprint)"
  X_SOCKETS_BEFORE="$(x_socket_listing)"
  log "X0 before everything: ${X0_BEFORE}"

  # Snapshotted before anything of ours runs, so the sweep at the end can tell
  # a process this run leaked from one that was already there.
  HYPR_PIDS_BEFORE="$(prefix_hyprland_pids)"

  check_client_available || log "note: no stimulus client available — ${CLIENT_UNAVAILABLE_REASON}"

  check_build
  if [[ "${RESULT_STATUS[-1]}" == "FAIL" ]]; then
    print_summary
    trap - EXIT
    exit "${OVERALL_RC}"
  fi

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

  run_main_pass
  run_config_snippet
  run_restart_survival
  run_dirty_restart
  run_leftover_sweep_control
  run_leftover_sweep
  run_x0_hygiene
  run_rig_stop

  print_summary
  trap - EXIT
  exit "${OVERALL_RC}"
}

# ---------------------------------------------------------------------------
# 1. Environment and the zero-patches-both-sides law
# ---------------------------------------------------------------------------

check_build() {
  if [[ ! -x "${XWAYLAND_BIN}" ]]; then
    record FAIL "build-check" "${XWAYLAND_BIN} missing or not executable — install the distro package (Fedora: xorg-x11-server-Xwayland, Debian/Ubuntu: xwayland). This adapter compiles nothing and has no fallback."
    return
  fi
  XWAYLAND_REAL="$(readlink -f "${XWAYLAND_BIN}")"
  local xw_ver
  xw_ver="$("${XWAYLAND_BIN}" -version 2>&1 | head -1)"
  if [[ "${xw_ver}" != *"Xwayland"* ]]; then
    record FAIL "build-check" "${XWAYLAND_BIN} -version did not report an Xwayland version: ${xw_ver}"
    return
  fi
  # -shm is the whole thesis; a build without it could not run this adapter at
  # all, and the failure would otherwise surface as a confusing argv error.
  if ! "${XWAYLAND_BIN}" -help 2>&1 | grep -q -- '-shm'; then
    record FAIL "build-check" "${xw_ver} does not document -shm in its own -help — the v1 argv law cannot be satisfied by this binary"
    return
  fi
  if [[ ! -x "${PREFIX}/bin/Hyprland" ]]; then
    record FAIL "build-check" "${PREFIX}/bin/Hyprland missing — this family is a LAYER ON TOP of the Hyprland adapter; build it first (adapters/hyprland/scripts/build-stack.sh)"
    return
  fi
  if [[ ! -x "${PREFIX}/bin/hyprctl" ]]; then
    record FAIL "build-check" "${PREFIX}/bin/hyprctl missing or not executable"
    return
  fi

  # THE ZERO-PATCHES LAW, as a real assertion with a real FAIL branch. e2e.sh
  # only REPORTS its patch counts into an unconditional PASS (e2e.sh's
  # check_build), so nothing anywhere asserted them until this line existed.
  local x11shim_n aq_n hy_n
  # The tree has to BE there first. `find` on a missing directory prints
  # nothing and `wc -l` answers 0, so without this guard both assertions below
  # would go green on an adapter that had been deleted or renamed — the
  # zero-patches law satisfied by the absence of everything.
  if [[ ! -d "${REPO_ROOT}/adapters/x11shim" ]]; then
    record FAIL "build-check" "${REPO_ROOT}/adapters/x11shim does not exist — 'zero patches' cannot be asserted against a tree that is not there, and the checks below would pass vacuously on it"
    return
  fi
  x11shim_n=$(find "${REPO_ROOT}/adapters/x11shim" -name '*.patch' 2>/dev/null | wc -l)
  if [[ -d "${REPO_ROOT}/adapters/x11shim/patches" ]]; then
    record FAIL "build-check" "adapters/x11shim/patches exists — v1 ships ZERO patches on both sides by definition (plan §Global Constraints). A patch here is a BLOCKED report to the controller and v2 scope, never a quiet change."
    return
  fi
  if [[ "${x11shim_n}" -ne 0 ]]; then
    record FAIL "build-check" "${x11shim_n} .patch file(s) under adapters/x11shim — v1 patches NOTHING (no compositor patch, no Xwayland patch). BLOCKED report, not a quiet change."
    return
  fi
  aq_n=$(find "${REPO_ROOT}/adapters/hyprland/patches/aquamarine" -maxdepth 1 -name '*.patch' 2>/dev/null | wc -l)
  hy_n=$(find "${REPO_ROOT}/adapters/hyprland/patches/hyprland" -maxdepth 1 -name '*.patch' 2>/dev/null | wc -l)
  if [[ "${aq_n}" -ne "${EXPECT_AQ_PATCHES}" || "${hy_n}" -ne "${EXPECT_HY_PATCHES}" ]]; then
    record FAIL "build-check" "the host stack's patch set moved: aquamarine=${aq_n} (expected ${EXPECT_AQ_PATCHES}), hyprland=${hy_n} (expected ${EXPECT_HY_PATCHES}). x11shim v1 adds NOTHING to either side; a change here means this family stopped being patch-free — BLOCKED report."
    return
  fi
  record PASS "build-check" "${xw_ver} (stock ${XWAYLAND_REAL}, -shm documented in its own -help); ZERO patches both sides asserted: adapters/x11shim has no patches/ dir and 0 .patch files, host stack unchanged at aquamarine=${aq_n} + hyprland=${hy_n} = $((aq_n + hy_n))"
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
# 2. The main pass: the whole nested stack, probed from both sides while the
#    runner holds it up.
# ---------------------------------------------------------------------------

MAIN_RUN_SECS=80

run_main_pass() {
  local downstream=(xwayland-launched true-idle-floor alive-30s
    liveness-client-map damage-sample xside-sanity software-gl-floor
    display-confusion shm-control-run survived-exit-124 clean-shutdown)

  # --host-xwayland stays at its default `enabled`: that is what a real
  # install runs (patch 0003 spawns the host's own rootless Xwayland), and
  # running without it would make the identity and display-confusion checks
  # vacuous — there would be only one Xwayland on the box to confuse.
  if ! start_runner "main" --geometry 800x600 --timeout "${MAIN_RUN_SECS}"; then
    record FAIL "hyprland-host-up" "run-xwayland.sh never reported a live stack — see ${RUNNER_TRANSCRIPT}"
    local name
    for name in "${downstream[@]}"; do
      record FAIL "${name}" "skipped — the nested stack never came up"
    done
    finish_runner
    return
  fi

  # --- host ---------------------------------------------------------------
  local host_ok=1 host_ev=""
  if [[ "${ST_HOST}" == "wayland-1" ]]; then
    host_ok=0
    host_ev="resolved host socket is wayland-1 — THE LIVE DESKTOP. The runner is supposed to refuse this; that it did not is a hard failure."
  elif ! is_our_hyprland "${ST_HYPR_PID}"; then
    host_ok=0
    host_ev="HYPRLAND_PID=${ST_HYPR_PID} does not identity-check as ${PREFIX}/bin/Hyprland"
  else
    # The pinned tag appears on hyprctl version's `Tag:` line, not its first
    # line (which names the branch and commit), so this greps the whole answer
    # — the same shape e2e.sh's hyprctl-responds check uses.
    local ver_out ver
    ver_out="$(hyprctl_i "${ST_SIG}" version 2>&1)"
    ver="$(head -1 <<<"${ver_out}")"
    if ! grep -q 'v0\.56\.2' <<<"${ver_out}"; then
      host_ok=0
      host_ev="hyprctl -i ${ST_SIG} version did not report the pinned v0.56.2 anywhere in its answer: ${ver_out}"
    else
      host_ev="pid=${ST_HYPR_PID} (identity-checked as ${PREFIX}/bin/Hyprland) on socket ${ST_HOST} (never wayland-1), signature=${ST_SIG}, ${ver}"
    fi
  fi
  if [[ "${host_ok}" -eq 1 ]]; then
    record PASS "hyprland-host-up" "${host_ev}"
  else
    record FAIL "hyprland-host-up" "${host_ev}"
  fi

  # --- the rootful server, and the argv law -------------------------------
  local cmd
  cmd="$(cmdline_of "${ST_XW_PID}")"
  local argv_bad=""
  [[ "${cmd}" == *" -shm "* ]] || argv_bad+="-shm MISSING; "
  [[ "${cmd}" != *" -rootful "* ]] || argv_bad+="-rootful PRESENT (not a flag, Xwayland exits 1 on it); "
  [[ "${cmd}" != *" -ac "* ]] || argv_bad+="-ac PRESENT (access control disabled — a security regression, never a fix); "
  [[ "${cmd}" != *" -glamor "* ]] || argv_bad+="-glamor PRESENT (v2, and incompatible with -shm); "
  if ! is_xwayland_with_auth "${ST_XW_PID}" "${ST_AUTH}"; then
    record FAIL "xwayland-launched" "pid=${ST_XW_PID} does not identity-check as OUR rootful Xwayland (exe realpath ${XWAYLAND_REAL} AND ' -auth ${ST_AUTH} ' in cmdline AND no -rootless). cmdline:${cmd}"
  elif [[ -n "${argv_bad}" ]]; then
    record FAIL "xwayland-launched" "argv law violated: ${argv_bad%; } — cmdline:${cmd}"
  else
    record PASS "xwayland-launched" "pid=${ST_XW_PID} on ${ST_DISPLAY}, identity-checked by the family conjunction (exe realpath + this run's own -auth + no -rootless — exe alone is not a discriminator here, the host's rootless Xwayland shares it); argv carries -shm and none of -rootful/-ac/-glamor:${cmd}"
  fi

  # Sampled WHILE the server is up, so the "socket gone" half of the
  # clean-shutdown check below is a present-THEN-absent observation rather
  # than a claim about a file that might never have existed.
  local sock_during="absent"
  [[ -S "${X11_SOCKET_DIR}/X${ST_DISPLAY#:}" ]] && sock_during="present"

  # --- true idle ----------------------------------------------------------
  # Measured AFTER the compositor has finished resizing the toplevel (the X
  # screen tracks it, and each resize is a real frame), so this is a floor for
  # a settled server with no client, not a race against startup.
  local xw_log="${ST_XW_LOG}"
  wait_elapsed 15
  local idle0 idle1 idle_delta
  idle0=$(count_attaches "${xw_log}")
  sleep 10
  idle1=$(count_attaches "${xw_log}")
  idle_delta=$((idle1 - idle0))
  if [[ "${idle_delta}" -eq 0 ]]; then
    record PASS "true-idle-floor" "0 new wl_surface.attach over a 10s quiet window with NO X11 client connected (count held at ${idle0}) — on real WSLg every frame is an RDP re-encode, so a nonzero floor is a bandwidth cost"
  else
    record FAIL "true-idle-floor" "${idle_delta} new attach(es) over a quiet 10s window (expected exactly 0) — the rootful server is producing frames with nothing changing"
  fi

  # --- alive at the thesis floor ------------------------------------------
  wait_elapsed 30
  if is_xwayland_with_auth "${ST_XW_PID}" "${ST_AUTH}"; then
    record PASS "alive-30s" "still running AND still identity-checking $(($(date +%s) - RUNNER_START_TS))s after launch (the plan's thesis floor is 30s)"
  else
    record FAIL "alive-30s" "the rootful server did not survive 30s, or stopped identity-checking — see ${RUNNER_TRANSCRIPT} and ${xw_log}"
  fi

  # --- presentation liveness, damage, the X side, GL, confusion -----------
  if [[ "${CLIENT_AVAILABLE}" -ne 1 ]]; then
    record XFAIL "liveness-client-map" "no stimulus client available: ${CLIENT_UNAVAILABLE_REASON}. A mapped X11 client is the only thing that produces frames on a headless rig with no wl_seat; the idle floor above is still measured."
    record XFAIL "damage-sample" "skipped — no stimulus client available"
    record XFAIL "display-confusion" "skipped — no stimulus client available"
  else
    local marker l0 l1 delta
    marker=$(wc -l <"${xw_log}")
    l0=$(count_attaches "${xw_log}")
    local stim_log="${RIG_DIR}/e2e-x11shim-stimulus.log"
    if ! spawn_stimulus "${ST_DISPLAY}" "${ST_AUTH}" "${stim_log}"; then
      record FAIL "liveness-client-map" "the stimulus never became visible to xprop on ${ST_DISPLAY} within 10s — see ${stim_log}"
      record FAIL "damage-sample" "skipped — stimulus never mapped"
      record FAIL "display-confusion" "skipped — stimulus never mapped"
    else
      sleep 5
      l1=$(count_attaches "${xw_log}")
      delta=$((l1 - l0))
      if [[ "${delta}" -gt 0 ]]; then
        record PASS "liveness-client-map" "attach count ${l0} -> ${l1} (+${delta} over 5s, ~$((delta / 5))/s) on XWAYLAND'S OWN wire stream with a mapped X11 client (pid=${STIM_PID}, identity-checked, spawned with WAYLAND_DEBUG and WAYLAND_DISPLAY stripped) — presenting, not merely surviving"
      else
        record FAIL "liveness-client-map" "attach count unchanged (${l0}) 5s after an X11 client mapped — presentation is stalled. SURVIVED-but-blank is exactly what this check exists to catch."
      fi
      check_damage_sample "${xw_log}" "${marker}"
      check_display_confusion
    fi
  fi

  check_xside_sanity
  check_software_gl
  check_shm_control

  kill_stimulus

  # --- the exit code ------------------------------------------------------
  finish_runner
  # 124 and ONLY 124. A CLEAN Xwayland exit logs DIED and exits 0 through the
  # inherited run-sway.sh contract, so `-eq 0` here would turn this family's
  # central failure into a green run. 126 is the X0-hygiene override, 125 an
  # identity loss right before TERM.
  case "${RUNNER_RC}" in
    124)
      record PASS "survived-exit-124" "run-xwayland.sh exited 124 = SURVIVED: the rootful Xwayland was still running and still identity-checked at the ${MAIN_RUN_SECS}s timeout instant, and was TERMed by us rather than dying on its own"
      ;;
    0)
      record FAIL "survived-exit-124" "run-xwayland.sh exited 0 — that is a CLEAN XWAYLAND EXIT reported as DIED, not a survival. See ${RUNNER_TRANSCRIPT}"
      ;;
    125)
      record FAIL "survived-exit-124" "run-xwayland.sh exited 125 = IDENTITY-LOST: the tracked pid stopped identity-checking before TERM. See ${RUNNER_TRANSCRIPT}"
      ;;
    126)
      record FAIL "survived-exit-124" "run-xwayland.sh exited 126 = X0-HYGIENE-VIOLATION: /tmp/.X11-unix/X0 changed across the run. See ${RUNNER_TRANSCRIPT}"
      ;;
    *)
      record FAIL "survived-exit-124" "run-xwayland.sh exited ${RUNNER_RC} = DIED (Xwayland's own status). See ${RUNNER_TRANSCRIPT} and ${xw_log}"
      ;;
  esac

  # --- what the teardown left behind --------------------------------------
  local leftovers=""
  kill -0 "${ST_XW_PID}" 2>/dev/null && is_xwayland_with_auth "${ST_XW_PID}" "${ST_AUTH}" \
    && leftovers+="rootful Xwayland pid=${ST_XW_PID} still alive; "
  kill -0 "${ST_HYPR_PID}" 2>/dev/null && is_our_hyprland "${ST_HYPR_PID}" \
    && leftovers+="host Hyprland pid=${ST_HYPR_PID} still alive; "
  local sock="${X11_SOCKET_DIR}/X${ST_DISPLAY#:}"
  [[ -e "${sock}" ]] && leftovers+="${sock} still present; "
  [[ "${sock_during}" == "present" ]] || leftovers+="${sock} was already absent WHILE the server was serving ${ST_DISPLAY}, so 'gone afterwards' would prove nothing; "
  [[ -e "${ST_AUTH}" ]] && leftovers+="auth cookie ${ST_AUTH} still present; "
  [[ -e "${RUNNER_STATE}" ]] && leftovers+="state file ${RUNNER_STATE} still present; "
  if [[ -z "${leftovers}" ]]; then
    record PASS "clean-shutdown" "teardown left nothing: Xwayland pid ${ST_XW_PID} gone, host Hyprland pid ${ST_HYPR_PID} gone, our own socket ${sock} present while the server ran and gone after, cookie ${ST_AUTH} gone, state file gone"
  else
    record FAIL "clean-shutdown" "${leftovers%; }"
  fi
}

# wait_elapsed <secs> — block until <secs> have passed since the runner
# launched, or return 1 if the runner died first.
wait_elapsed() {
  local target="$1"
  while [[ $(($(date +%s) - RUNNER_START_TS)) -lt "${target}" ]]; do
    if [[ -n "${RUNNER_PID}" ]] && ! kill -0 "${RUNNER_PID}" 2>/dev/null; then
      return 1
    fi
    sleep 0.2
  done
  return 0
}

# check_damage_sample <wire log> <line marker> — damage locality on the
# server's own stream. The stimulus repaints a 64x64 box inside a 320x240
# window, so a server tracking damage per region reports a small rect; one
# that does not reports the frame.
check_damage_sample() {
  local xw_log="$1" marker="$2"
  local screen full_w full_h rects count=0 min_area=-1 max_area=-1
  screen="$(x_screen_size "${ST_DISPLAY}" "${ST_AUTH}")"
  read -r full_w full_h <<<"${screen}"
  if [[ ! "${full_w:-}" =~ ^[0-9]+$ || ! "${full_h:-}" =~ ^[0-9]+$ ]]; then
    record XFAIL "damage-sample" "could not read the X screen size from xrandr on ${ST_DISPLAY} (got '${screen}') — no denominator, so locality cannot be expressed as a fraction of frame"
    return
  fi
  rects="$(tail -n +"${marker}" "${xw_log}" \
    | grep -oE ' -> wl_surface#[0-9]+\.damage_buffer\([0-9]+, [0-9]+, [0-9]+, [0-9]+\)' \
    | grep -oE '\([0-9]+, [0-9]+, [0-9]+, [0-9]+\)' \
    | sed -E 's/\(([0-9]+), ([0-9]+), ([0-9]+), ([0-9]+)\)/\1 \2 \3 \4/')"
  local full_area=$((full_w * full_h))
  if [[ -n "${rects}" ]]; then
    local rw rh area
    while read -r _ _ rw rh; do
      [[ -n "${rw}" && -n "${rh}" ]] || continue
      area=$((rw * rh))
      count=$((count + 1))
      if [[ "${min_area}" -lt 0 || "${area}" -lt "${min_area}" ]]; then min_area="${area}"; fi
      if [[ "${area}" -gt "${max_area}" ]]; then max_area="${area}"; fi
    done <<<"${rects}"
  fi
  if [[ "${count}" -le 0 || "${min_area}" -lt 0 ]]; then
    # Not a failure of the family: it means this Xwayland reported no
    # damage_buffer at all in the window, so the trace does not support the
    # claim. The plan asks for this check "if the trace supports it".
    record XFAIL "damage-sample" "no wl_surface.damage_buffer lines on the server's own stream after the stimulus mapped — the trace does not support a locality claim in this run (attach growth is still measured above)"
    return
  fi
  local histogram min_pct
  histogram="$(tail -n +"${marker}" "${xw_log}" \
    | grep -oE 'damage_buffer\([0-9]+, [0-9]+, [0-9]+, [0-9]+\)' \
    | sort | uniq -c | sort -rn | head -4 | tr '\n' ';' | sed 's/;$//')"
  min_pct="$(awk -v a="${min_area}" -v f="${full_area}" 'BEGIN{printf "%.2f", (a/f)*100}')"
  if awk -v a="${min_area}" -v f="${full_area}" 'BEGIN{exit !(a/f < 0.10)}' && [[ "${max_area}" -lt "${full_area}" ]]; then
    record PASS "damage-sample" "${count} rects on the X server's own stream; smallest ${min_pct}% of the ${full_w}x${full_h} X screen (${min_area}px of ${full_area}px), largest ${max_area}px < full frame; rects: ${histogram}"
  else
    record FAIL "damage-sample" "${count} rects; smallest was ${min_pct}% of frame or damage was full-frame — the -shm path is re-sending whole frames; rects: ${histogram}"
  fi
}

# check_xside_sanity — the X11 side answers, from a client's point of view.
# xprop and xrandr, NEVER xlsclients: with no window manager in the session
# nothing sets WM_STATE, so xlsclients answers EMPTY while clients are
# demonstrably connected (measured in every Task 2 run). A check built on it
# would pass vacuously in exactly the case it is meant to catch.
check_xside_sanity() {
  local root_props screen rc=0
  root_props="$(xrun "${ST_DISPLAY}" "${ST_AUTH}" xprop -root 2>&1)" || rc=$?
  if [[ "${rc}" -ne 0 || -z "${root_props}" ]]; then
    record FAIL "xside-sanity" "xprop -root on ${ST_DISPLAY} failed (exit ${rc}): ${root_props}"
    return
  fi
  if ! grep -q '_XKB_RULES_NAMES' <<<"${root_props}"; then
    record FAIL "xside-sanity" "xprop -root answered on ${ST_DISPLAY} but the root window carries no _XKB_RULES_NAMES — that property is set during normal X server init: ${root_props}"
    return
  fi
  screen="$(x_screen_size "${ST_DISPLAY}" "${ST_AUTH}")"
  if [[ ! "${screen}" =~ ^[0-9]+\ [0-9]+$ ]]; then
    record FAIL "xside-sanity" "xrandr on ${ST_DISPLAY} did not report a parseable screen size (got '${screen}')"
    return
  fi
  local outputs
  outputs="$(xrun "${ST_DISPLAY}" "${ST_AUTH}" xrandr 2>/dev/null | grep -c ' connected ')"
  record PASS "xside-sanity" "the nested server answers X11: xprop -root carries _XKB_RULES_NAMES ($(grep -m1 '_XKB_RULES_NAMES' <<<"${root_props}")), xrandr reports a ${screen// /x} screen on ${outputs} connected output(s). Deliberately NOT xlsclients: with no WM in the session nothing sets WM_STATE, so it answers EMPTY while clients are connected."
}

# check_software_gl — the -shm path's GLX story, measured rather than assumed.
# llvmpipe is what this box gives inside the nested server; the renderer string
# is RECORDED rather than pattern-matched, because the check is "GL works in
# here at all", not "it is llvmpipe".
check_software_gl() {
  if ! command -v glxinfo >/dev/null 2>&1; then
    record XFAIL "software-gl-floor" "glxinfo not installed (Fedora: glx-utils) — the nested server's GL floor cannot be measured here"
    return
  fi
  local out rc=0
  out="$(xrun "${ST_DISPLAY}" "${ST_AUTH}" glxinfo -B 2>&1)" || rc=$?
  local renderer direct accel
  renderer="$(sed -nE 's/.*Device: (.*)$/\1/p' <<<"${out}" | head -1)"
  [[ -z "${renderer}" ]] && renderer="$(sed -nE 's/^OpenGL renderer string: (.*)$/\1/p' <<<"${out}" | head -1)"
  direct="$(sed -nE 's/^direct rendering: (.*)$/\1/p' <<<"${out}" | head -1)"
  accel="$(sed -nE 's/^ *Accelerated: (.*)$/\1/p' <<<"${out}" | head -1)"
  if [[ "${rc}" -ne 0 || -z "${renderer}" || "${direct}" != "Yes" ]]; then
    record FAIL "software-gl-floor" "glxinfo -B on ${ST_DISPLAY} did not report a working renderer (exit ${rc}, direct rendering='${direct:-<none>}', device='${renderer:-<none>}'): $(head -5 <<<"${out}" | tr '\n' ' ')"
    return
  fi
  record PASS "software-gl-floor" "GL works inside the -shm rootful server: device='${renderer}', direct rendering=${direct}, Accelerated=${accel:-<not reported>} (llvmpipe is what this box gives; the string is recorded, not asserted — -shm constrains how the SERVER'S OWN window reaches the compositor, not what apps inside render with)"
}

# check_display_confusion — the family's silent-wrong-answer failure mode: a
# "stimulus" that is really a client of the HOST compositor (or of the host's
# own rootless Xwayland) would make every liveness number above meaningless.
# Two directions, both required: the client IS on our X server, and it is NOT
# a toplevel of the host compositor.
check_display_confusion() {
  local props rc=0
  props="$(xrun "${ST_DISPLAY}" "${ST_AUTH}" xprop -name "${STIMULUS_TITLE}" WM_CLASS 2>&1)" || rc=$?
  if [[ "${rc}" -ne 0 || "${props}" != *"WM_CLASS"* ]]; then
    record FAIL "display-confusion" "the stimulus is NOT a client of our rootful server on ${ST_DISPLAY} (xprop -name exit ${rc}: ${props}) — every presentation figure above would be about something else"
    return
  fi
  local clients toplevel_n stim_toplevel
  clients="$(hyprctl_i "${ST_SIG}" clients 2>&1)"
  toplevel_n="$(grep -c 'class: org\.freedesktop\.Xwayland' <<<"${clients}")"
  stim_toplevel="$(grep -c -i -F -- "${STIMULUS_TITLE}" <<<"${clients}")"
  if [[ "${stim_toplevel}" -ne 0 ]]; then
    record FAIL "display-confusion" "the stimulus ALSO appears as a host-compositor toplevel (${stim_toplevel} matching line(s) in hyprctl clients) — it is not exclusively a client of our rootful server"
    return
  fi
  if [[ "${toplevel_n}" -ne 1 ]]; then
    record FAIL "display-confusion" "expected exactly ONE org.freedesktop.Xwayland toplevel on the host (our rootful server); hyprctl clients reports ${toplevel_n}"
    return
  fi
  record PASS "display-confusion" "the stimulus is a client of OUR rootful server (xprop -name found its WM_CLASS on ${ST_DISPLAY}) and is NOT a host toplevel (0 lines in hyprctl clients name it), while the host shows exactly 1 org.freedesktop.Xwayland toplevel — ours. Note xwayland: 0 on that toplevel is CORRECT: a rootful server is a native Wayland client."
}

# control_display_is_ours <n> <pid> — the launcher's assert_socket_is_ours
# (integration/launcher/xwayland-wsl:472) in the shape this file needs it.
# Prints a one-line verdict on stdout and returns 0 only when the socket at
# :<n> is held by <pid> and by nobody else. Reading a process's own fds is
# only ever done for a server this script forked itself, which is why reading
# another user's /proc never comes up. Non-fatal by construction, like the
# launcher's: the caller decides what a bad verdict costs.
control_display_is_ours() {
  local n="$1" pid="$2"
  local sock="${X11_SOCKET_DIR}/X${n}"
  local ours="" theirs="" inode fd target
  local -a our_inodes=()

  for fd in "/proc/${pid}/fd/"*; do
    target="$(readlink -- "${fd}" 2>/dev/null || true)"
    [[ "${target}" =~ ^socket:\[([0-9]+)\]$ ]] || continue
    our_inodes+=("${BASH_REMATCH[1]}")
  done

  while read -r inode; do
    [[ -n "${inode}" ]] || continue
    if [[ "${#our_inodes[@]}" -gt 0 ]] \
      && printf '%s\n' "${our_inodes[@]}" | grep -qxF "${inode}"; then
      ours="${inode}"
    else
      theirs+="${inode} "
    fi
  done < <(awk -v want="${sock}" 'NR > 1 && $8 == want { print $7 }' /proc/net/unix 2>/dev/null || true)

  if [[ -z "${ours}" ]]; then
    if [[ -z "${theirs}" ]]; then
      printf 'NOT OURS: nothing at all is bound at %s, although pid %s reported that display' \
        "${sock}" "${pid}"
    else
      printf 'NOT OURS: %s is bound by inode(s) %s, none of which pid %s holds' \
        "${sock}" "${theirs% }" "${pid}"
    fi
    return 1
  fi
  # Why a foreign inode here is a true positive rather than an artefact of
  # reading /proc/net/unix: an ACCEPTED server-side connection inherits the
  # listener's path in that file, so a healthy server with clients attached
  # shows several rows at one path — but every one of those inodes is held by
  # the listener itself and therefore appears in the fd scan above.
  if [[ -n "${theirs}" ]]; then
    printf 'CONTESTED: %s is held by pid %s (inode %s) AND by inode(s) %s that are not its' \
      "${sock}" "${pid}" "${ours}" "${theirs% }"
    return 1
  fi
  printf 'display ownership asserted: %s (inode %s) is held by pid %s and nobody else' \
    "${sock}" "${ours}" "${pid}"
}

# check_shm_control — INFORMATIONAL/XFAIL by law, whichever way it comes out.
# The rig proves -shm WORKS; it cannot prove -shm is NECESSARY, because this
# box hands the Hyprland under test a real render node, so the host advertises
# usable dmabuf and glamor may well succeed here. On WSLg the main device is
# vgem and it does not. This control measures what a server WITHOUT -shm does
# on this box, so the difference between the two environments is on the record
# as a measurement rather than an assumption.
check_shm_control() {
  local auth="${AUTH_PREFIX}e2e-$$-shmctl.auth"
  local disp_file="${RIG_DIR}/e2e-x11shim-shmctl.displayfd"
  local ctl_log="${RIG_DIR}/e2e-x11shim-shmctl.xwayland.log"
  local cookie n=""

  cookie="$(od -An -tx1 -N16 /dev/urandom | tr -d ' \n')"
  rm -f -- "${auth}" "${disp_file}" "${ctl_log}"
  (
    umask 077
    : >"${auth}"
  )
  chmod 600 -- "${auth}"
  # Same two-entry cookie shape run-xwayland.sh documents: the server ignores
  # the display field of the entries it loads, libXau does not.
  XAUTHORITY="${auth}" xauth -q -f "${auth}" add ":9999" MIT-MAGIC-COOKIE-1 "${cookie}" 2>/dev/null
  : >"${disp_file}"
  : >"${ctl_log}"

  # Argv is the runner's, minus -shm. Nothing else differs, so whatever this
  # server does differently is that flag's doing.
  # shellcheck disable=SC2030,SC2031 # intentional: this backgrounded
  # subshell's env is scoped to the process it execs and never read back here.
  (
    export PATH="${ORIG_PATH}"
    if [[ -n "${ORIG_LD_LIBRARY_PATH}" ]]; then
      export LD_LIBRARY_PATH="${ORIG_LD_LIBRARY_PATH}"
    else
      unset LD_LIBRARY_PATH
    fi
    export WAYLAND_DISPLAY="${ST_HOST}"
    export WAYLAND_DEBUG=1
    export XAUTHORITY="${auth}"
    unset DISPLAY
    unset HYPRLAND_INSTANCE_SIGNATURE
    exec "${XWAYLAND_BIN}" -displayfd 1 -noreset -geometry 320x240 -auth "${auth}"
  ) >"${disp_file}" 2>"${ctl_log}" &
  local ctl_pid=$!
  CLEANUP_CTL_PID="${ctl_pid}"
  CLEANUP_CTL_AUTH="${auth}"

  local waited=0
  while [[ "${waited}" -lt 100 ]]; do
    n="$(grep -m1 -E '^[0-9]+$' "${disp_file}" 2>/dev/null || true)"
    [[ -n "${n}" ]] && break
    kill -0 "${ctl_pid}" 2>/dev/null || break
    sleep 0.1
    waited=$((waited + 1))
  done

  if [[ -z "${n}" ]]; then
    local why
    why="$(grep -iE 'error|fatal|glamor|failed' "${ctl_log}" 2>/dev/null | head -2 | tr '\n' ' ')"
    record XFAIL "shm-control-run" "INFORMATIONAL: without -shm the server never reported a display on this host (${why:-no error text in its log}) — consistent with -shm being load-bearing, but NOT proof: the rig cannot prove necessity, only WSLg can (golden-device item, docs/verification.md). The -shm run above is what is actually claimed."
    terminate_control_server "${ctl_pid}" "${auth}" "${n}"
    return
  fi

  # The number came back from a bind attempt, so it is only evidence that
  # SOMETHING was listening there — see the control-server note in the header.
  local ours=""
  ours="$(control_display_is_ours "${n}" "${ctl_pid}")"

  sleep 6
  local alive="no" attaches shm_bufs dmabuf_bufs dmabuf_bind
  kill -0 "${ctl_pid}" 2>/dev/null && alive="yes"
  attaches=$(count_attaches "${ctl_log}")
  shm_bufs=$(grep -c 'wl_shm_pool#[0-9]*\.create_buffer' "${ctl_log}" 2>/dev/null || true)
  dmabuf_bufs=$(grep -c 'zwp_linux_buffer_params_v1#[0-9]*\.create' "${ctl_log}" 2>/dev/null || true)
  dmabuf_bind=$(grep -c 'wl_registry#[0-9]*\.bind(.*zwp_linux_dmabuf_v1' "${ctl_log}" 2>/dev/null || true)
  record XFAIL "shm-control-run" "INFORMATIONAL, and the honesty constraint in one line: WITHOUT -shm the server also came up on this host (:${n}, alive after 6s: ${alive}, ${attaches} attach(es), wl_shm buffers=${shm_bufs}, dmabuf buffers=${dmabuf_bufs}, dmabuf binds=${dmabuf_bind}). This box exposes a real render node to the host, so glamor has a device to use — WSLg's is vgem, where it dies on first attach. The rig therefore proves -shm WORKS and can never prove it is NECESSARY; necessity rests on patch 0003's WSLg-tested finding and stays a golden-device item. ${ours}."
  terminate_control_server "${ctl_pid}" "${auth}" "${n}"
}

# terminate_control_server <pid> <auth> <display number> — identity-checked
# teardown for a server this script started itself, plus the socket backstop.
terminate_control_server() {
  local pid="$1" auth="$2" n="$3"
  if kill -0 "${pid}" 2>/dev/null; then
    if is_xwayland_with_auth "${pid}" "${auth}"; then
      kill -TERM "${pid}" 2>/dev/null || true
      local waited=0
      while kill -0 "${pid}" 2>/dev/null && [[ "${waited}" -lt 50 ]]; do
        sleep 0.1
        waited=$((waited + 1))
      done
      if kill -0 "${pid}" 2>/dev/null && is_xwayland_with_auth "${pid}" "${auth}"; then
        kill -9 "${pid}" 2>/dev/null || true
      fi
    else
      err "not signalling control server pid=${pid}: it does not identity-check against ${auth}"
    fi
  fi
  wait "${pid}" 2>/dev/null || true
  CLEANUP_CTL_PID=""
  CLEANUP_CTL_AUTH=""
  rm -f -- "${auth}"
  # Socket backstop, with the same two conditions the launcher uses: only if
  # nothing is bound there any more and only if we own the file.
  [[ -n "${n}" ]] || return 0
  local sock="${X11_SOCKET_DIR}/X${n}"
  [[ -e "${sock}" ]] || return 0
  if [[ -n "$(awk -v want="${sock}" 'NR > 1 && $8 == want { print $7 }' /proc/net/unix 2>/dev/null)" ]]; then
    err "leaving ${sock} alone: something is still bound to it"
    return 0
  fi
  local owner
  owner="$(stat -c '%u' -- "${sock}" 2>/dev/null || echo -1)"
  if [[ "${owner}" == "$(id -u)" ]]; then
    rm -f -- "${sock}"
  else
    err "leaving ${sock} alone: owned by uid ${owner}, not us"
  fi
}

# ---------------------------------------------------------------------------
# 3. The shipped config snippet, loaded the way the docs say to load it
# ---------------------------------------------------------------------------

HOST_PID=""
HOST_SIG=""
HOST_DISPLAY=""
HOST_LOG=""
HYPR_RUNTIME_DIR="${XDG_RUNTIME_DIR:-}/hypr"
HYPR_BEFORE=""
HYPR_SNAPSHOT_TAKEN=0

# make_scratch_home <home> <mode: none|snippet|mutant> — the config a user
# would actually have. With the snippet, the SHIPPED file is COPIED into
# ~/.config/hypr/ and pulled in with the single `source =` line its own header
# tells the user to add — not inlined, so what is under test is the shipped
# file's own bytes. Multi-line blocks only (docs/traps.md #3).
make_scratch_home() {
  local home="$1" mode="$2" conf="$1/.config/hypr/hyprland.conf"
  rm -rf -- "${home}"
  mkdir -p -- "${home}/.config/hypr"
  cat >"${conf}" <<'EOF'
debug {
    disable_logs = false
    enable_stdout_logs = true
}

misc {
    disable_hyprland_logo = true
    disable_hyprland_guiutils_check = true
    disable_watchdog_warning = true
}

xwayland {
    enabled = true
}
EOF
  if [[ "${mode}" != "none" ]]; then
    cp -- "${SNIPPET_FILE}" "${home}/.config/hypr/x11shim-wsl.conf"
    if [[ "${mode}" == "mutant" ]]; then
      # The NEGATIVE CONTROL, build/ only, never the shipped file: the two
      # forms this family has measured as wrong. Without it, "configerrors was
      # empty" is a check that cannot fail.
      {
        printf '\n# --- e2e negative control, NOT part of the shipped file ---\n'
        printf 'windowrulev2 = match:class ^(org\\.freedesktop\\.Xwayland)$, fullscreen 1\n'
        printf 'windowrule = fullscreen, class:^(org\\.freedesktop\\.Xwayland)$\n'
      } >>"${home}/.config/hypr/x11shim-wsl.conf"
    fi
    printf '\nsource = ~/.config/hypr/x11shim-wsl.conf\n' >>"${conf}"
  fi
  printf '%s' "${conf}"
}

# launch_host <label> <home> <conf> — our own Hyprland, because a config
# snippet has to be loaded FROM A CONFIG FILE to be tested at all, and
# run-xwayland.sh writes its own scratch config (and is not modified by this
# task). The runner is attached to this host with its own --host flag.
launch_host() {
  local label="$1" home="$2" conf="$3"
  HOST_LOG="${RIG_DIR}/e2e-x11shim-${label}.hyprland.log"
  HOST_PID=""
  HOST_SIG=""
  HOST_DISPLAY=""
  mkdir -p -- "${RIG_DIR}"

  HYPR_BEFORE="$(find "${HYPR_RUNTIME_DIR}" -mindepth 1 -maxdepth 1 -print 2>/dev/null | sort || true)"
  HYPR_SNAPSHOT_TAKEN=1
  local wl_before
  wl_before="$(find "${XDG_RUNTIME_DIR}" -maxdepth 1 -name 'wayland-*' ! -name '*.lock' -print 2>/dev/null | sort || true)"

  # Backgrounded subshell that execs: $! IS Hyprland's own pid, no `timeout`
  # wrapper in the way (docs/traps.md #12). Env is run-xwayland.sh's host
  # shape, including the render node its header explains a host that must
  # SERVE a client needs.
  # shellcheck disable=SC2030,SC2031 # intentional: this backgrounded
  # subshell's env is scoped to the compositor it execs and is never read back
  # in the parent shell.
  (
    export HOME="${home}"
    export XDG_CONFIG_HOME="${home}/.config"
    export WAYLAND_DISPLAY="${SOCKET_NAME}"
    export AQ_NO_KMS_REQUIREMENT=1
    export AQ_FORCE_SHM=1
    export AQ_DRM_DEVICES=/dev/dri/renderD128
    if [[ -z "${XKB_CONFIG_ROOT:-}" && -d /usr/share/X11/xkb ]]; then
      export XKB_CONFIG_ROOT=/usr/share/X11/xkb
    fi
    unset HYPRLAND_INSTANCE_SIGNATURE
    unset DISPLAY
    unset WAYLAND_DEBUG
    exec "${PREFIX}/bin/Hyprland" --config "${conf}"
  ) >"${HOST_LOG}" 2>&1 &
  HOST_PID=$!
  CLEANUP_HOST_PID="${HOST_PID}"

  local waited=0
  while ! is_our_hyprland "${HOST_PID}"; do
    kill -0 "${HOST_PID}" 2>/dev/null || break
    sleep 0.1
    waited=$((waited + 1))
    [[ "${waited}" -ge 100 ]] && break
  done
  is_our_hyprland "${HOST_PID}" || return 1

  waited=0
  local wl_new=""
  while [[ "${waited}" -lt 200 ]]; do
    wl_new="$(comm -13 <(printf '%s\n' "${wl_before}") \
      <(find "${XDG_RUNTIME_DIR}" -maxdepth 1 -name 'wayland-*' ! -name '*.lock' -print 2>/dev/null | sort))"
    [[ -n "${wl_new}" ]] && break
    kill -0 "${HOST_PID}" 2>/dev/null || break
    sleep 0.1
    waited=$((waited + 1))
  done
  [[ -n "${wl_new}" ]] || return 1
  HOST_DISPLAY="$(basename -- "$(head -1 <<<"${wl_new}")")"
  # The one refusal that protects the user's live desktop, repeated here
  # because this function is a second way of arriving at the same mistake.
  if [[ "${HOST_DISPLAY}" == "wayland-1" ]]; then
    err "resolved host socket is wayland-1 — this machine's LIVE desktop. Refusing."
    return 1
  fi
  HOST_SIG="$(comm -13 <(printf '%s\n' "${HYPR_BEFORE}") \
    <(find "${HYPR_RUNTIME_DIR}" -mindepth 1 -maxdepth 1 -print 2>/dev/null | sort) | head -1)"
  [[ -n "${HOST_SIG}" ]] || return 1
  HOST_SIG="$(basename -- "${HOST_SIG}")"
  return 0
}

teardown_host() {
  if [[ -n "${HOST_PID}" ]] && kill -0 "${HOST_PID}" 2>/dev/null; then
    if is_our_hyprland "${HOST_PID}"; then
      if [[ -n "${HOST_SIG}" ]]; then
        hyprctl_i "${HOST_SIG}" dispatch exit >/dev/null 2>&1 || true
      else
        kill -TERM "${HOST_PID}" 2>/dev/null || true
      fi
      local waited=0
      while kill -0 "${HOST_PID}" 2>/dev/null && [[ "${waited}" -lt 100 ]]; do
        sleep 0.1
        waited=$((waited + 1))
      done
      if kill -0 "${HOST_PID}" 2>/dev/null && is_our_hyprland "${HOST_PID}"; then
        kill -9 "${HOST_PID}" 2>/dev/null || true
      fi
    else
      err "not signalling pid=${HOST_PID}: it no longer identity-checks as our host Hyprland"
    fi
  fi
  wait "${HOST_PID}" 2>/dev/null || true
  HOST_PID=""
  CLEANUP_HOST_PID=""
  # Sweep ONLY the runtime directories this host created. The snapshot guard
  # is load-bearing: without it every existing directory looks new, including
  # the LIVE desktop session's own.
  if [[ "${HYPR_SNAPSHOT_TAKEN}" -eq 1 ]]; then
    local d
    while IFS= read -r d; do
      [[ -n "${d}" && -d "${d}" ]] || continue
      rm -rf -- "${d}"
    done < <(comm -13 <(printf '%s\n' "${HYPR_BEFORE}") \
      <(find "${HYPR_RUNTIME_DIR}" -mindepth 1 -maxdepth 1 -print 2>/dev/null | sort))
    HYPR_SNAPSHOT_TAKEN=0
  fi
}

# xwayland_toplevel <sig> — the hyprctl clients block for the rootful server's
# own toplevel, matched by the class the snippet matches on.
xwayland_toplevel() {
  hyprctl_i "$1" clients 2>&1 |
    awk '/^Window /{blk=$0; keep=0; body=""; next}
         /^$/{if (keep) print blk "\n" body; blk=""; body=""; keep=0; next}
         {body = body $0 "\n"; if ($0 ~ /class: org\.freedesktop\.Xwayland/) keep=1}
         END{if (keep) print blk "\n" body}'
}

run_config_snippet() {
  # (a) The two shipped copies of the rule must be byte-identical. The
  # launcher registers it at runtime, the snippet is the durable twin; a drift
  # between them is invisible until a real Windows box. This is the half of
  # the Task 4 crosscheck that is clone-safe (the other half greps a
  # .superpowers evidence file, which is gitignored and cannot ship).
  local snippet_rule launcher_rule snippet_rule_n
  snippet_rule="$(grep -m1 '^windowrule[[:space:]]*=' "${SNIPPET_FILE}" | sed -E 's/^windowrule[[:space:]]*=[[:space:]]*//')"
  launcher_rule="$(grep -m1 "^WINDOW_RULE=" "${LAUNCHER_FILE}" | cut -d= -f2- | sed "s/^'//; s/'\$//")"
  # ...and there must be exactly ONE of them, or the comparison above is only
  # checking the first of several and the rest ship unchecked.
  snippet_rule_n="$(grep -cE '^windowrule[[:space:]]*=' "${SNIPPET_FILE}")"

  local home_ok conf_ok
  home_ok="${RIG_DIR}/e2e-x11shim-snippet-home"
  conf_ok="$(make_scratch_home "${home_ok}" snippet)"

  if ! launch_host "snippet" "${home_ok}" "${conf_ok}"; then
    record FAIL "config-snippet-load" "the host Hyprland with the snippet included never came up — see ${HOST_LOG}"
    record FAIL "config-snippet-effect" "skipped — host never came up"
    teardown_host
    return
  fi

  # (b) configerrors, and NOTHING ELSE. Grepping the compositor's log for
  # config errors is vacuously green: measured with a negative control in Task
  # 4 (a provably broken snippet writes zero error text to the log while
  # configerrors names every error).
  local ce ce_lines
  ce="$(hyprctl_i "${HOST_SIG}" configerrors 2>&1)"
  ce_lines="$(grep -c 'Config error' <<<"${ce}" || true)"

  # (c) the rootful server, attached to THIS host with the runner's own --host
  local effect_ev="" effect_ok=1
  if ! start_runner "snippet" --host "${HOST_DISPLAY}" --geometry 800x600 --timeout 25; then
    effect_ok=0
    effect_ev="run-xwayland.sh --host ${HOST_DISPLAY} never reported a live stack — see ${RUNNER_TRANSCRIPT}"
    # Reaped here too, not only on the happy path: leaving it unwaited would
    # keep a runner (and the nested stack it owns) alive while the host below
    # is torn down under it.
    finish_runner
  else
    local mon_json mon_w mon_h mon_scale want_w want_h block size fullscreen class
    mon_json="$(hyprctl_i "${HOST_SIG}" -j monitors 2>/dev/null)"
    mon_w="$(jq -r '.[0].width' <<<"${mon_json}" 2>/dev/null)"
    mon_h="$(jq -r '.[0].height' <<<"${mon_json}" 2>/dev/null)"
    mon_scale="$(jq -r '.[0].scale' <<<"${mon_json}" 2>/dev/null)"
    # `%d` TRUNCATES, and that is only safe because every rig run this family
    # has ever made is one output at 1280x720 @ scale 2 — an integral logical
    # size. Under a fractional scale these two numbers would disagree with the
    # compositor's own rounding and the check would go red on the arithmetic
    # rather than on the snippet. A fractional-scale rig mode has to fix this
    # line first.
    want_w="$(awk -v w="${mon_w}" -v s="${mon_scale}" 'BEGIN{printf "%d", w/s}' 2>/dev/null)"
    want_h="$(awk -v h="${mon_h}" -v s="${mon_scale}" 'BEGIN{printf "%d", h/s}' 2>/dev/null)"
    block="$(xwayland_toplevel "${HOST_SIG}")"
    size="$(sed -nE 's/^[[:space:]]*size: ([0-9]+,[0-9]+)$/\1/p' <<<"${block}" | head -1)"
    fullscreen="$(sed -nE 's/^[[:space:]]*fullscreen: ([0-9]+)$/\1/p' <<<"${block}" | head -1)"
    class="$(sed -nE 's/^[[:space:]]*class: (.*)$/\1/p' <<<"${block}" | head -1)"
    local x_screen
    x_screen="$(x_screen_size "${ST_DISPLAY}" "${ST_AUTH}")"
    if [[ "${class}" != "org.freedesktop.Xwayland" ]]; then
      effect_ok=0
      effect_ev="no toplevel with class org.freedesktop.Xwayland on the host (got '${class:-<none>}')"
    elif [[ "${size}" != "${want_w},${want_h}" ]]; then
      effect_ok=0
      effect_ev="the rootful toplevel is ${size}, not the monitor's logical size ${want_w},${want_h} (${mon_w}x${mon_h} @ scale ${mon_scale}) — the snippet's rule did not take"
    elif [[ "${fullscreen}" != "2" ]]; then
      effect_ok=0
      effect_ev="the rootful toplevel is ${size} but reports fullscreen: ${fullscreen:-<none>}, not 2"
    else
      effect_ev="snippet loaded via one 'source =' line: the rootful toplevel is class ${class}, size ${size} = the monitor's logical size (${mon_w}x${mon_h} @ scale ${mon_scale}), fullscreen: ${fullscreen}; the X screen INSIDE it followed to ${x_screen// /x} (-geometry resizes for real, no viewport)"
    fi
    finish_runner
    if [[ "${RUNNER_RC}" != "124" ]]; then
      effect_ok=0
      effect_ev="${effect_ev}; run-xwayland.sh --host exited ${RUNNER_RC}, not 124=SURVIVED"
    else
      effect_ev="${effect_ev}; runner exited 124 = SURVIVED"
    fi
  fi
  teardown_host

  # (d) the negative control for (b): a mutant copy of the snippet carrying
  # the two forms this family measured as wrong, on an otherwise identical
  # host. If configerrors stays empty for THAT, the check in (b) is worthless
  # and this suite says so instead of reporting a green nothing.
  local home_bad conf_bad ce_bad ce_bad_lines="-1"
  home_bad="${RIG_DIR}/e2e-x11shim-mutant-home"
  conf_bad="$(make_scratch_home "${home_bad}" mutant)"
  if launch_host "mutant" "${home_bad}" "${conf_bad}"; then
    ce_bad="$(hyprctl_i "${HOST_SIG}" configerrors 2>&1)"
    ce_bad_lines="$(grep -c 'Config error' <<<"${ce_bad}" || true)"
  fi
  teardown_host

  if [[ "${snippet_rule_n}" -ne 1 ]]; then
    record FAIL "config-snippet-load" "the snippet carries ${snippet_rule_n} active windowrule lines, not 1 — this check compares the FIRST against the launcher's single WINDOW_RULE, so any others would ship unchecked"
  elif [[ -z "${snippet_rule}" || "${snippet_rule}" != "${launcher_rule}" ]]; then
    record FAIL "config-snippet-load" "the snippet's rule and the launcher's WINDOW_RULE differ — snippet: '${snippet_rule}' vs launcher: '${launcher_rule}'. A rule matching no window is invisible until a real Windows box."
  elif [[ "${ce_lines}" -ne 0 || -n "${ce//[[:space:]]/}" ]]; then
    record FAIL "config-snippet-load" "hyprctl configerrors is NOT empty for the shipped snippet (${ce_lines} 'Config error' line(s)): ${ce}"
  elif [[ "${ce_bad_lines}" -le 0 ]]; then
    record FAIL "config-snippet-load" "the NEGATIVE CONTROL failed: a mutant snippet carrying windowrulev2 and the pre-v3 one-liner produced ${ce_bad_lines} 'Config error' lines (expected > 0), so the empty answer for the shipped file proves nothing. Fix the check, do not trust the green."
  else
    record PASS "config-snippet-load" "shipped snippet included with one 'source =' line: hyprctl configerrors EMPTY (0 'Config error' lines) — and that answer is worth something, because the same call on an otherwise identical host loading a mutant copy (windowrulev2 + the pre-v3 one-liner) reports ${ce_bad_lines} 'Config error' lines. Validation is configerrors ONLY: a log grep is vacuously green here, no such log channel exists. The snippet carries exactly ${snippet_rule_n} active windowrule line and it is byte-identical to the launcher's WINDOW_RULE: ${snippet_rule}"
  fi

  if [[ "${effect_ok}" -eq 1 ]]; then
    record PASS "config-snippet-effect" "${effect_ev}"
  else
    record FAIL "config-snippet-effect" "${effect_ev}"
  fi
}

# ---------------------------------------------------------------------------
# 4. Restart survival and dirty-kill recovery
# ---------------------------------------------------------------------------

run_restart_survival() {
  local i cycle_report="" all_ok=1
  for i in 1 2 3; do
    # Cycle 3 goes through the runner's OWN --client path (stimulus spawned by
    # run-xwayland.sh, with WAYLAND_DEBUG/WAYLAND_DISPLAY stripped by it and
    # torn down by its own identity-checked teardown) so the shipped flag is
    # exercised too, not just the one this script drives by hand.
    local -a extra=()
    if [[ "${i}" -eq 3 && "${CLIENT_AVAILABLE}" -eq 1 ]]; then
      extra=(--client "${PYTHON_BIN} ${STIMULUS_PY}")
    fi
    if ! start_runner "restart${i}" --geometry 640x480 --timeout 10 "${extra[@]+"${extra[@]}"}"; then
      cycle_report+="cycle${i}: FAILED to bring the stack up; "
      all_ok=0
      finish_runner
      continue
    fi
    local note=""
    if [[ "${#extra[@]}" -gt 0 ]]; then
      # Cycle 3 exists to exercise the runner's OWN --client path. If its
      # state file carries no pid for that client, the runner never spawned
      # one (or never recorded it) and this cycle measured exactly what the
      # other two did — a SURVIVED that would have looked identical.
      if [[ ! "${ST_CLIENT_PID}" =~ ^[0-9]+$ ]]; then
        cycle_report+="cycle${i}: --client was requested but the runner's state file carries no CLIENT_PID (got '${ST_CLIENT_PID}') — the shipped --client path was NOT exercised; "
        all_ok=0
      fi
      note=" (runner --client pid=${ST_CLIENT_PID:-<none>})"
    fi
    finish_runner
    if [[ "${RUNNER_RC}" == "124" ]]; then
      cycle_report+="cycle${i}: 124 SURVIVED${note}; "
    else
      cycle_report+="cycle${i}: exit ${RUNNER_RC} (wanted 124)${note}; "
      all_ok=0
    fi
  done
  if [[ "${all_ok}" -eq 1 ]]; then
    record PASS "restart-survival-3x" "3/3 full nested-stack cycles in ONE rig session, every one exit 124 = SURVIVED (never 0, which would be a clean Xwayland exit reported as DIED): ${cycle_report}"
  else
    record FAIL "restart-survival-3x" "${cycle_report}"
  fi
}

run_dirty_restart() {
  if ! start_runner "dirty" --geometry 640x480 --timeout 60; then
    record FAIL "dirty-restart-kill9" "the first instance never came up — see ${RUNNER_TRANSCRIPT}"
    finish_runner
    return
  fi
  sleep 3
  local killed_ok=1 xw_pid="${ST_XW_PID}" auth="${ST_AUTH}" disp="${ST_DISPLAY}"
  # A second identity look right at the dangerous action, not redundancy: it
  # closes the gap between the state file being written and this kill firing.
  # Refuses rather than kills on any doubt — three processes on this box share
  # the /usr/bin/Xwayland exe path.
  if ! is_xwayland_with_auth "${xw_pid}" "${auth}"; then
    killed_ok=0
    err "dirty-restart-kill9: refusing to kill pid=${xw_pid:-<unresolved>} — it does not carry our own -auth ${auth}"
  else
    kill -9 "${xw_pid}" 2>/dev/null || true
    local waited=0
    while kill -0 "${xw_pid}" 2>/dev/null && [[ "${waited}" -lt 50 ]]; do
      sleep 0.1
      waited=$((waited + 1))
    done
    kill -0 "${xw_pid}" 2>/dev/null && killed_ok=0
  fi
  finish_runner
  local died_rc="${RUNNER_RC}"

  local baseline_out baseline_rc
  baseline_out="$("${ASSERT_BASELINE_SCRIPT}" 2>&1)"
  baseline_rc=$?

  local sock="${X11_SOCKET_DIR}/X${disp#:}"
  local socket_gone="yes"
  [[ -e "${sock}" ]] && socket_gone="no"
  local cookie_gone="yes"
  [[ -e "${auth}" ]] && cookie_gone="no"

  local relaunch_rc=""
  if start_runner "dirty-restart" --geometry 640x480 --timeout 10; then
    finish_runner
    relaunch_rc="${RUNNER_RC}"
  else
    finish_runner
    relaunch_rc="never came up"
  fi

  # 137 = 128+9: `wait` on a SIGKILLed child. The runner reports DIED with
  # Xwayland's own status, which is exactly right — a killed server is not a
  # survival, and the contract must not launder it into one.
  if [[ "${killed_ok}" -eq 1 && "${died_rc}" == "137" && "${baseline_rc}" -eq 0 \
    && "${socket_gone}" == "yes" && "${cookie_gone}" == "yes" && "${relaunch_rc}" == "124" ]]; then
    record PASS "dirty-restart-kill9" "identity-checked kill -9 of the rootful server mid-run: runner reported DIED at exit 137 (=128+SIGKILL, NOT 124 and NOT 0), the rig socket still passed assert-baseline, the dead server's ${sock} and cookie were both cleaned up by the runner's backstop, and a fresh nested stack came up and exited 124 on the same rig session"
  else
    record FAIL "dirty-restart-kill9" "killed_ok=${killed_ok} died_rc=${died_rc} (wanted 137) baseline_rc=${baseline_rc} socket_gone=${socket_gone} cookie_gone=${cookie_gone} relaunch=${relaunch_rc} (wanted 124); baseline: ${baseline_out}"
  fi
}

# ---------------------------------------------------------------------------
# 5. Leftovers — the sweep, and a positive control proving it can see them
# ---------------------------------------------------------------------------

# prefix_hyprland_pids — every live Hyprland out of THIS repo's prefix,
# resolved through /proc/<pid>/exe rather than trusted from a name. Snapshotted
# before anything of ours runs: the live desktop's own Hyprland is a different
# binary, but another rig script's instance would be indistinguishable by
# identity alone, and "did not exist before this script started" is what tells
# those apart.
prefix_hyprland_pids() {
  local d pid exe out=""
  for d in /proc/[0-9]*; do
    pid="${d##*/}"
    exe="$(readlink -f "/proc/${pid}/exe" 2>/dev/null || true)"
    [[ "${exe}" == "${PREFIX}/bin/Hyprland" ]] && out+="${pid} "
  done
  printf '%s' "${out}"
}

HYPR_PIDS_BEFORE=""
X_SOCKETS_BEFORE=""

# sweep_leftovers — walks /proc; never greps a process list by name for
# anything it would act on. Three classes, each identified positively:
#
#   xwayland:<pid>  an Xwayland carrying one of THIS FAMILY's cookies
#                   (-auth $XDG_RUNTIME_DIR/wsl-desktop-x11shim-*). The live
#                   desktop's Xwayland and the host compositor's rootless one
#                   pass no -auth at all, so neither can be caught by this.
#   stimulus:<pid>  a python3 running OUR generated stimulus file (the script
#                   path is what makes this safe — python3 alone would match
#                   anything on the box).
#   hyprland:<pid>  a $PREFIX/bin/Hyprland that did not exist when this script
#                   started.
sweep_leftovers() {
  local d pid exe cmd out=""
  for d in /proc/[0-9]*; do
    pid="${d##*/}"
    exe="$(readlink -f "/proc/${pid}/exe" 2>/dev/null || true)"
    [[ -n "${exe}" ]] || continue
    if [[ "${exe}" == "${XWAYLAND_REAL}" ]]; then
      cmd="$(cmdline_of "${pid}")"
      [[ "${cmd}" == *" -auth ${AUTH_PREFIX}"* ]] && out+="xwayland:${pid} "
    elif [[ -n "${PYTHON_REAL}" && "${exe}" == "${PYTHON_REAL}" ]]; then
      cmd="$(cmdline_of "${pid}")"
      [[ "${cmd}" == *" ${STIMULUS_PY} "* ]] && out+="stimulus:${pid} "
    elif [[ "${exe}" == "${PREFIX}/bin/Hyprland" ]]; then
      grep -qw "${pid}" <<<"${HYPR_PIDS_BEFORE}" || out+="hyprland:${pid} "
    fi
  done
  printf '%s' "${out% }"
}

# run_leftover_sweep_control — a sweep that cannot see a leak is worse than no
# sweep, so this leaks one of each ON PURPOSE and requires the sweep to name
# both. The leaked X server is started against the RIG's weston directly (no
# Hyprland in between — measured to work in task2-evidence/93-), which keeps
# this control cheap and independent of the nested stack.
run_leftover_sweep_control() {
  local auth="${AUTH_PREFIX}e2e-$$-sweepctl.auth"
  local disp_file="${RIG_DIR}/e2e-x11shim-sweepctl.displayfd"
  local ctl_log="${RIG_DIR}/e2e-x11shim-sweepctl.log"
  local cookie n="" ctl_pid="" stim_ok=0

  cookie="$(od -An -tx1 -N16 /dev/urandom | tr -d ' \n')"
  rm -f -- "${auth}"
  (
    umask 077
    : >"${auth}"
  )
  chmod 600 -- "${auth}"
  XAUTHORITY="${auth}" xauth -q -f "${auth}" add ":9999" MIT-MAGIC-COOKIE-1 "${cookie}" 2>/dev/null
  : >"${disp_file}"
  : >"${ctl_log}"

  # shellcheck disable=SC2030,SC2031 # intentional: scoped to the exec'd server.
  (
    export PATH="${ORIG_PATH}"
    if [[ -n "${ORIG_LD_LIBRARY_PATH}" ]]; then
      export LD_LIBRARY_PATH="${ORIG_LD_LIBRARY_PATH}"
    else
      unset LD_LIBRARY_PATH
    fi
    export WAYLAND_DISPLAY="${SOCKET_NAME}"
    export XAUTHORITY="${auth}"
    unset DISPLAY
    unset WAYLAND_DEBUG
    unset HYPRLAND_INSTANCE_SIGNATURE
    exec "${XWAYLAND_BIN}" -displayfd 1 -shm -noreset -geometry 320x240 -auth "${auth}"
  ) >"${disp_file}" 2>"${ctl_log}" &
  ctl_pid=$!
  CLEANUP_CTL_PID="${ctl_pid}"
  CLEANUP_CTL_AUTH="${auth}"

  local waited=0
  while [[ "${waited}" -lt 100 ]]; do
    n="$(grep -m1 -E '^[0-9]+$' "${disp_file}" 2>/dev/null || true)"
    [[ -n "${n}" ]] && break
    kill -0 "${ctl_pid}" 2>/dev/null || break
    sleep 0.1
    waited=$((waited + 1))
  done

  # Same bind-attempt caveat as the -shm control (header), with teeth here: a
  # client pointed at a display we cannot show is ours would make the stimulus
  # half of this control a statement about somebody else's server.
  local ours="" ours_ok=0
  if [[ -n "${n}" ]]; then
    if ours="$(control_display_is_ours "${n}" "${ctl_pid}")"; then
      ours_ok=1
      XAUTHORITY="${auth}" xauth -q -f "${auth}" add ":${n}" MIT-MAGIC-COOKIE-1 "${cookie}" 2>/dev/null
      if [[ "${CLIENT_AVAILABLE}" -eq 1 ]] \
        && spawn_stimulus ":${n}" "${auth}" "${RIG_DIR}/e2e-x11shim-sweepctl-stimulus.log"; then
        stim_ok=1
      fi
    fi
  fi

  local seen
  seen="$(sweep_leftovers)"
  local want_xw="xwayland:${ctl_pid}" want_stim="stimulus:${STIM_PID}"
  local saw_xw="no" saw_stim="no"
  [[ -n "${n}" ]] && grep -qw -- "${want_xw}" <<<"${seen}" && saw_xw="yes"
  [[ "${stim_ok}" -eq 1 ]] && grep -qw -- "${want_stim}" <<<"${seen}" && saw_stim="yes"

  kill_stimulus
  terminate_control_server "${ctl_pid}" "${auth}" "${n}"

  if [[ -z "${n}" ]]; then
    record XFAIL "leftover-sweep-control" "could not start a deliberate leaked X server on the rig's weston, so the sweep's Xwayland half is unexercised this run — see ${ctl_log}. Stimulus half: ${saw_stim}."
    return
  fi
  if [[ "${ours_ok}" -ne 1 ]]; then
    record FAIL "leftover-sweep-control" "the control server reported :${n}, but the socket there is not its own, so no client was pointed at it and this positive control did not run as designed — ${ours}"
    return
  fi
  if [[ "${CLIENT_AVAILABLE}" -ne 1 || "${stim_ok}" -ne 1 ]]; then
    if [[ "${saw_xw}" == "yes" ]]; then
      record XFAIL "leftover-sweep-control" "the sweep caught the deliberately leaked Xwayland (${want_xw}), but no stimulus client could be started to exercise the other half: ${CLIENT_UNAVAILABLE_REASON:-the stimulus never mapped}. ${ours}"
    else
      record FAIL "leftover-sweep-control" "the sweep did NOT catch a deliberately leaked Xwayland (wanted ${want_xw}, saw: ${seen:-nothing}), and the stimulus half could not be exercised. ${ours}"
    fi
    return
  fi
  if [[ "${saw_xw}" == "yes" && "${saw_stim}" == "yes" ]]; then
    record PASS "leftover-sweep-control" "positive control: with one leaked Xwayland (pid ${ctl_pid}, our own -auth cookie) and one leaked stimulus client (pid ${want_stim#stimulus:}, our own script path) deliberately alive, the sweep named BOTH — so the empty sweep below is a result, not a check that cannot fail. Both were then torn down identity-checked. ${ours}"
  else
    record FAIL "leftover-sweep-control" "the sweep is blind: wanted ${want_xw} (saw ${saw_xw}) and ${want_stim} (saw ${saw_stim}); it reported: ${seen:-nothing}. ${ours}"
  fi
}

run_leftover_sweep() {
  local leftovers cookies
  leftovers="$(sweep_leftovers)"
  cookies="$(find "${XDG_RUNTIME_DIR}" -maxdepth 1 -name 'wsl-desktop-x11shim-*' -printf '%f ' 2>/dev/null || true)"
  if [[ -z "${leftovers}" && -z "${cookies}" ]]; then
    record PASS "no-leftover-processes" "nothing left running: no Xwayland carrying one of this family's -auth cookies, no stimulus client, no ${PREFIX}/bin/Hyprland that was not already there — all identity-resolved via /proc/<pid>/exe plus cmdline, never by name; and no cookie files left in ${XDG_RUNTIME_DIR}"
  else
    record FAIL "no-leftover-processes" "still running: ${leftovers:-none}; leftover cookie files: ${cookies:-none}"
  fi
}

# ---------------------------------------------------------------------------
# 6. X0 hygiene — the family's own law
# ---------------------------------------------------------------------------

run_x0_hygiene() {
  local x0_after socket_diff
  x0_after="$(x0_fingerprint)"
  socket_diff="$(comm -3 <(printf '%s\n' "${X_SOCKETS_BEFORE}") <(x_socket_listing) | tr '\t' ' ' | tr '\n' ';' | sed 's/;$//')"
  if [[ "${X0_BEFORE}" != "${x0_after}" ]]; then
    record FAIL "x0-untouched" "X0-HYGIENE-VIOLATION: /tmp/.X11-unix/X0 changed across this suite. before: ${X0_BEFORE} / after: ${x0_after}"
    return
  fi
  if [[ -n "${socket_diff}" ]]; then
    record FAIL "x0-untouched" "X0 itself is unchanged (${x0_after}) but ${X11_SOCKET_DIR} did not come back to its starting listing: ${socket_diff}"
    return
  fi
  # Every run also enforced it for itself: the runner exits 126 on a violation
  # and prints this line on success. Counting them proves the per-run law ran
  # as many times as there were runs, rather than trusting one end-to-end diff.
  local n_runs=0 n_ok=0 t
  for t in ${RUNNER_TRANSCRIPTS[@]+"${RUNNER_TRANSCRIPTS[@]}"}; do
    [[ -s "${t}" ]] || continue
    n_runs=$((n_runs + 1))
    grep -q 'X0 hygiene OK' "${t}" && n_ok=$((n_ok + 1))
  done
  if [[ "${n_runs}" -ne "${n_ok}" ]]; then
    record FAIL "x0-untouched" "X0 is unchanged end to end, but only ${n_ok} of ${n_runs} run-xwayland.sh runs reported their own per-run X0 check"
    return
  fi
  record PASS "x0-untouched" "/tmp/.X11-unix/X0 byte-identical before and after the whole suite (${x0_after}) — this machine's LIVE desktop socket, sharing the directory our servers bind in; ${X11_SOCKET_DIR} listing identical too, and all ${n_ok}/${n_runs} runner runs enforced the same law for themselves"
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
