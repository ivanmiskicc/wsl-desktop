#!/usr/bin/env bash
set -euo pipefail

# run-kwin.sh — the KWin family's rig runner: bring up a seat-bearing,
# dmabuf-less Wayland host on the parity rig and nest an UNPATCHED stock
# /usr/bin/kwin_wayland inside it for a bounded run, then tear it down in
# reverse order with every kill identity-checked.
#
# Usage: run-kwin.sh [--log <file>] [--timeout <secs>] [--geometry WxH]
#                    [--client <cmd>] [--host <wayland-display>]
#                    [--dbus session|none] [--debug-rules]
#
#   --log <file>     KWin's own stdout+stderr (default build/rig/kwin.log).
#                    Sidecars derived from it are where the evidence lives:
#                      <file>.kwin.log     KWin's stderr: Qt/categorized
#                                          diagnostics AND the WAYLAND_DEBUG
#                                          wire trace, interleaved on purpose
#                                          (see WHERE KWIN'S OUTPUT GOES).
#                      <file>.client.log   the --client stimulus' output
#                      <file>.host.log     the intermediate host's own output
#                      <file>.dbusaddr     the private bus address (below)
#                      <file>.state        KEY=VALUE facts about the live stack
#   --timeout <secs> how long to hold KWin up before tearing down (default 30,
#                    the thesis floor).
#   --geometry WxH   feeds --width/--height (default 1024x768, which is also
#                    KWin's own computed default per `kwin_wayland --help`).
#   --client <cmd>   shell command to run as a client of KWIN'S OWN socket
#                    once it is up. See THE STIMULUS' WAYLAND_DISPLAY below —
#                    this is the one env var that must be SET rather than
#                    stripped, and getting it wrong measures the wrong
#                    compositor.
#   --host <display> attach to an already-running Wayland host on that socket
#                    instead of launching the intermediate sway. Refuses
#                    wayland-1. `--host wsl-parity-0` is the H0 rung (the bare
#                    weston rig, expected to DIE — see THE HOST LADDER).
#   --dbus           `session` (default) runs KWin under dbus-run-session with
#                    a private bus that dies with the run; `none` runs it with
#                    no session bus at all, which is how the D-Bus fatality
#                    question is measured.
#   --debug-rules    also set QT_LOGGING_RULES="kwin_*.debug=true". Off by
#                    default because it is loud; the compositing-backend probe
#                    turns it on.
#
# EXIT CONTRACT, inherited from run-sway.sh / run-xwayland.sh:
#   124 SURVIVED      — KWin was still running, and still identity-checked, at
#                       the timeout instant. A claim about that ONE instant.
#   125 IDENTITY-LOST — the tracked pid stopped identity-checking right BEFORE
#                       this run's TERM would have been sent: we refuse to
#                       signal it AND refuse to call it SURVIVED. A later
#                       identity failure, after TERM was already sent to a
#                       verified pid, does NOT downgrade a 124 — SURVIVED was
#                       already true at the timeout instant and nothing
#                       afterward unmakes it; that case is logged and the KILL
#                       is skipped rather than risked on an unverified pid.
#   126 SOCKET-MISMATCH — KWin reported serving a socket other than the one
#                       this run named. Every figure from such a run describes
#                       a socket we did not ask for, so no verdict is reported.
#                       Same shape as run-xwayland.sh's X0-hygiene 126: a
#                       violation that must not be loseable behind a green run.
#   127 READ-BACK-MISSING — KWin never printed its socket announcement, which
#                       QT_FORCE_STDERR_LOGGING=1 guarantees it prints. Means
#                       the log capture is broken, NOT that the socket is fine.
#   *   DIED          — KWin's own exit status. 0 is a real outcome here (a
#                       clean compositor exit is still not SURVIVED) and
#                       callers must treat it as a named FAIL, never as pass.
#
# ---------------------------------------------------------------------------
# THE IDENTITY LAW, AND WHY THIS FAMILY CANNOT USE THE OTHER THREE FAMILIES'
# ---------------------------------------------------------------------------
# Every previous family identifies its process with `readlink /proc/<pid>/exe`
# and compares the realpath. THAT CHECK CANNOT WORK HERE, and the failure is
# silent and inverted. Measured (task2-evidence/m2-identity-cap-sys-nice.txt):
#
#   $ getcap /usr/bin/kwin_wayland
#   /usr/bin/kwin_wayland cap_sys_nice=ep
#
# A binary carrying file capabilities runs NON-DUMPABLE, so the kernel makes
# /proc/<pid>/exe, /proc/<pid>/environ, maps and fd/ root-owned. The user who
# launched KWin cannot read them: `readlink -f /proc/<pid>/exe` returns the
# EMPTY STRING while the process is alive and healthy. This is not yama and
# not hidepid — ptrace_scope is 0 on this box and a capability-less weston is
# fully readable from the same shell.
#
# The consequence is not "the kill is refused". It is worse: an exe-equality
# check answers "this is not our process" for a compositor that is running
# fine, so a runner built on it reports DIED for a run that SURVIVED. That is
# not hypothetical — the scratch probe that discovered this printed
# `kwin_pid=<none>` and then `*** KWIN DEAD before 12s ***` while `ps` showed
# the same kwin_wayland alive and serving its socket for 2m40s, and a direct
# TERM to it killed it in one second.
#
# So identity here is a conjunction built only from what a non-dumpable
# process still exposes, and it is strictly stronger than a bare exe compare:
#   1. STRUCTURE — the pid is a child of the wrapper WE forked (ppid, /proc
#      stat field 4), or the pid we forked directly when --dbus none.
#   2. NAME      — /proc/<pid>/comm == "kwin_wayland" (readable; "kwin_wayland"
#      is 12 chars so it is not truncated by comm's 15-char limit).
#   3. OUR OWN TOKEN — /proc/<pid>/cmdline carries THIS RUN's `-s <socket>`
#      name, which is generated per-run and cannot collide with another
#      kwin_wayland, including the distro unit's.
#   4. PID-REUSE DEFENCE — /proc/<pid>/stat field 22 (starttime, in clock
#      ticks since boot) is captured at discovery and re-compared before every
#      signal. This is what replaces the exe check: exe defends against a
#      recycled pid by identifying the program, starttime defends against it
#      by identifying the PROCESS INSTANCE, which is the stronger claim.
# Never `pgrep -x kwin_wayland` for anything that signals (trap 5).
#
# ---------------------------------------------------------------------------
# TRAP 12, THIRD HAT: dbus-run-session FORKS ITS CHILD
# ---------------------------------------------------------------------------
# The plan asks for "a backgrounded subshell that execs so $! is the
# compositor". With a bus in the way that is IMPOSSIBLE, and the measurement
# is in task2-evidence/m1-dbus-run-session-exec-probe.txt:
#
#   ( exec dbus-run-session -- sleep 30 ) &   =>  $! is dbus-run-session,
#   which forks TWO children: dbus-daemon and the program.
#
# So $! is a wrapper pid, exactly like `timeout` in trap 12 and exactly like a
# backgrounded function call in trap 22 — a third shape of the same bug. Worse
# than either, this one leaks on the obvious teardown: sending TERM to the
# dbus-run-session pid orphans BOTH the daemon AND the program to PID 1, still
# running (measured — the probe left a `dbus-daemon --nofork --print-address 4
# --session` reparented to init, which is the resident-daemon leak the project
# switched away from dbus-launch to avoid).
#
# The correct order, also measured in the same file: TERM THE CHILD. KWin
# exits, dbus-run-session notices, reaps its own daemon, and exits by itself.
# Nothing is left behind and no signal is ever sent to the wrapper.
#
# The bus address is captured without ever reading KWin's environ (which is
# root-owned, above): dbus-run-session runs a one-line shell that writes
# $DBUS_SESSION_BUS_ADDRESS to a file and then EXECS KWin, so no extra process
# survives the exec and the pid we track is still the compositor's own.
#
# ---------------------------------------------------------------------------
# WHERE KWIN'S OUTPUT GOES: THE LOG STAYS FULL, THE DIAGNOSTICS VANISH
# ---------------------------------------------------------------------------
# Qt6 on Fedora sends qCWarning/qCDebug to the SYSTEMD JOURNAL, not to stderr,
# whenever it thinks stderr has no console. QT_FORCE_STDERR_LOGGING=1 is what
# brings them back, and this script sets it unconditionally.
#
# THE FAILURE IS NOT AN EMPTY LOG. That is worth stating plainly because an
# earlier version of this comment claimed exactly that, from a probe that also
# had no WAYLAND_DEBUG — two variables at once, and the wrong law drawn from it.
# Measured properly with WAYLAND_DEBUG=1 in BOTH arms, i.e. the configuration
# this script actually uses (task2-evidence/qt-logging-law.txt):
#
#   without the flag : 3976 bytes, 50 lines, ALL of them libwayland wire trace,
#                      ZERO Qt lines. Cause of death ABSENT. Socket
#                      announcement ABSENT. Both found in the journal instead.
#   with the flag    : 4333 bytes, 55 lines — the same 50 wire lines plus the 5
#                      Qt lines, including both of the above.
#
# So libwayland keeps the log looking perfectly healthy while every diagnostic
# Qt would have printed is missing from it. That is STRICTLY WORSE than an
# empty log: an empty log is obviously broken, whereas a plausibly-full log
# missing exactly the lines you would grep for passes a "the log is non-empty"
# sanity check forever, makes an error-absence grep vacuously green (trap 3 /
# trap 20, one library over), and silently disables the socket read-back guard
# further down, which has nothing to read back.
#
# THE LAW: never guard on log-non-empty. Guard on the PRESENCE of a line KWin
# is known to print — which is exactly what setting the flag guarantees, and
# why the read-back below treats a missing announcement as a named failure
# rather than as a pass.
#
# QT_LOGGING_TO_CONSOLE=1 also works but prints its own deprecation warning
# telling you to use the other one, so it is not used here.
#
# WAYLAND_DEBUG=1 also writes to stderr, so the wire trace and the diagnostics
# land in ONE file on purpose: they are the same process' account of the same
# run and separating them would lose their ordering. Wire lines are matched by
# their own `interface@id.message` shape, never by a bare substring.
#
# ---------------------------------------------------------------------------
# THE HOST LADDER
# ---------------------------------------------------------------------------
# KWin's nested backend hard-requires wl_seat and dies at connect time without
# one, and the headless rig advertises none. The rungs, in the plan's order:
#   H0  `--host wsl-parity-0`   bare weston. NEGATIVE CONTROL, expected DEATH.
#   H1  (default)               sway 1.12 with WLR_RENDERER=pixman, launched by
#                               this script on the rig. wlroots creates a seat
#                               unconditionally; the pixman renderer has no
#                               dmabuf. Seat-bearing AND dmabuf-less is the
#                               WSLg shape, and BOTH halves must be read off
#                               the registry KWIN ITSELF receives before any
#                               conclusion — a dmabuf-advertising host makes
#                               the thesis vacuous, not passed.
#   H2  `--host wsl-parity-0`   with the rig started `--rdp`; see the report.
#
# ---------------------------------------------------------------------------
# THE STIMULUS' WAYLAND_DISPLAY — set, not stripped
# ---------------------------------------------------------------------------
# The other families strip WAYLAND_DISPLAY from stimulus clients so a toolkit
# cannot silently become a client of the wrong compositor. Here the client MUST
# be a Wayland client — of KWin. So WAYLAND_DEBUG is stripped (it would
# interleave a second wire stream into the log whose attach count is the
# thesis) and WAYLAND_DISPLAY is REPLACED: the outer session's value is
# discarded and KWin's own `-s` socket name is exported in its place. DISPLAY
# is unset so an X11-capable toolkit cannot take that route instead.
#
# ---------------------------------------------------------------------------
# TRAP 24: env.sh must not follow the stock binary
# ---------------------------------------------------------------------------
# Sourcing adapters/hyprland/scripts/env.sh (needed for $PREFIX/bin/sway) puts
# build/prefix/lib64 ahead of the system in LD_LIBRARY_PATH, and that prefix
# has its own libxkbcommon. Stock /usr/bin/kwin_wayland links libxkbcommon, so
# letting it inherit that would substitute a different library into the binary
# whose behaviour this run is measuring. PATH/LD_LIBRARY_PATH are captured
# before the source and restored for KWin and for every stimulus client.

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/../.." >/dev/null 2>&1 && pwd)"

# Captured BEFORE env.sh is sourced — see TRAP 24 above.
ORIG_PATH="${PATH}"
ORIG_LD_LIBRARY_PATH="${LD_LIBRARY_PATH:-}"

RIG_DIR="${REPO_ROOT}/build/rig"
SCRATCH_HOME="${RIG_DIR}/kwin-home"
HOST_SCRATCH_HOME="${RIG_DIR}/kwin-host-home"
SOCKET_NAME="wsl-parity-0"
RUN_TIMEOUT_SECS=30
KILL_AFTER_SECS=5
KWIN_BIN="${WSLDESK_TEST_KWIN:-/usr/bin/kwin_wayland}"

# Per-run socket name. NEVER let KWin default to wayland-0 (its own documented
# default, `kwin_wayland --help`), which is two steps from this machine's live
# desktop on wayland-1. $$ makes it unique per invocation and it doubles as
# this run's cmdline identity token.
KWIN_SOCKET="wsl-kwin-$$"

HOST_PID=""
HOST_KIND=""
WRAPPER_PID=""
KWIN_PID=""
KWIN_STARTTIME=""
CLIENT_PID=""
CLIENT_STARTTIME=""
STATE_FILE=""
HOST_LAUNCHED_BY_US=0

log() { echo "[run-kwin] $*" >&2; }
err() { echo "[run-kwin] ERROR: $*" >&2; }

usage() {
  echo "Usage: $(basename -- "$0") [--log <file>] [--timeout <secs>] [--geometry WxH] [--client <cmd>] [--host <wayland-display>] [--dbus session|none] [--debug-rules]" >&2
  exit 1
}

# ---------------------------------------------------------------------------
# Identity primitives. Everything here reads only /proc entries that stay
# readable on a non-dumpable process (see THE IDENTITY LAW).
# ---------------------------------------------------------------------------

# cmdline_of <pid> — /proc/<pid>/cmdline space-delimited with leading AND
# trailing spaces, so callers match whole arguments with " -flag value "
# patterns and never half-match a longer one.
cmdline_of() {
  local pid="$1" raw
  raw="$(tr '\0' ' ' <"/proc/${pid}/cmdline" 2>/dev/null || true)"
  printf ' %s ' "${raw}"
}

comm_of() {
  local pid="$1"
  cat "/proc/${pid}/comm" 2>/dev/null || true
}

# starttime_of <pid> — field 22 of /proc/<pid>/stat, the process' start time in
# clock ticks since boot. Read with the comm field stripped first: comm is
# parenthesised and may itself contain spaces, so positional awk on the raw
# line is wrong for any process whose name has one.
starttime_of() {
  local pid="$1" raw
  raw="$(cat "/proc/${pid}/stat" 2>/dev/null || true)"
  [[ -n "${raw}" ]] || return 0
  printf '%s' "${raw#*) }" | awk '{print $20}'
}

# ppid_of <pid> — field 4 of /proc/<pid>/stat, same comm-stripping reason.
ppid_of() {
  local pid="$1" raw
  raw="$(cat "/proc/${pid}/stat" 2>/dev/null || true)"
  [[ -n "${raw}" ]] || return 0
  printf '%s' "${raw#*) }" | awk '{print $2}'
}

# is_our_kwin <pid> — the four-way conjunction from the header. Re-evaluated
# right before any signal, never trusted from discovery time.
is_our_kwin() {
  local pid="$1"
  [[ -n "${pid}" ]] || return 1
  [[ -d "/proc/${pid}" ]] || return 1
  [[ "$(comm_of "${pid}")" == "kwin_wayland" ]] || return 1
  # STRUCTURE: with a bus, KWin is the wrapper's child and must stay so — if it
  # were ever reparented, the pid we hold is no longer the process we forked.
  # Skipped when --dbus none, where there is no wrapper and $! was KWin itself.
  if [[ -n "${WRAPPER_PID}" ]]; then
    [[ "$(ppid_of "${pid}")" == "${WRAPPER_PID}" ]] || return 1
  fi
  local cmd
  cmd="$(cmdline_of "${pid}")"
  # Our own per-run socket token. Accept both spellings we might have passed.
  [[ "${cmd}" == *" -s ${KWIN_SOCKET} "* || "${cmd}" == *" --socket ${KWIN_SOCKET} "* ]] || return 1
  # Pid-reuse defence: the process instance must be the one we discovered.
  if [[ -n "${KWIN_STARTTIME}" ]]; then
    [[ "$(starttime_of "${pid}")" == "${KWIN_STARTTIME}" ]] || return 1
  fi
  return 0
}

is_our_host_sway() {
  local pid="$1" exe
  [[ -n "${pid}" ]] || return 1
  # sway is NOT capability-bearing, so the inherited exe check is valid for it
  # and is kept — do-not-harmonize cuts both ways (docs/traps.md #15 coda).
  exe="$(readlink -f "/proc/${pid}/exe" 2>/dev/null || true)"
  [[ -n "${exe}" && "${exe}" == "${PREFIX}/bin/sway" ]]
}

# ---------------------------------------------------------------------------
# Runtime-dir / socket hygiene. $XDG_RUNTIME_DIR is the REAL one, shared with
# this machine's live desktop on wayland-1: nothing here is ever removed by
# guess, only by the snapshot diff or by our own generated name.
# ---------------------------------------------------------------------------

WL_BEFORE=""

snapshot_wayland_sockets() {
  WL_BEFORE="$(find "${XDG_RUNTIME_DIR}" -maxdepth 1 -name 'wayland-*' ! -name '*.lock' -print 2>/dev/null | sort || true)"
}

new_wayland_sockets() {
  comm -13 <(printf '%s\n' "${WL_BEFORE}") \
    <(find "${XDG_RUNTIME_DIR}" -maxdepth 1 -name 'wayland-*' ! -name '*.lock' -print 2>/dev/null | sort)
}

# remove_own_kwin_socket — KWin does NOT clean up its own socket when it dies
# on the connect-time fatal path (measured on H0: wsl-kwin-<n> and its .lock
# both survived the process). Only ever the name THIS run generated.
remove_own_kwin_socket() {
  [[ -n "${KWIN_SOCKET}" ]] || return 0
  local s="${XDG_RUNTIME_DIR}/${KWIN_SOCKET}"
  if [[ -e "${s}" || -e "${s}.lock" ]]; then
    log "removing our own leftover socket ${s}{,.lock}"
    rm -f -- "${s}" "${s}.lock"
  fi
}

# ---------------------------------------------------------------------------
# Emergency cleanup
# ---------------------------------------------------------------------------

emergency_cleanup() {
  local ec=$?
  if [[ -n "${CLIENT_PID}" ]] && kill -0 "${CLIENT_PID}" 2>/dev/null \
    && [[ -n "${CLIENT_STARTTIME}" && "$(starttime_of "${CLIENT_PID}")" == "${CLIENT_STARTTIME}" ]]; then
    err "emergency cleanup: killing leftover stimulus client pid=${CLIENT_PID}"
    kill -9 "${CLIENT_PID}" 2>/dev/null || true
  fi
  if [[ -n "${KWIN_PID}" ]] && is_our_kwin "${KWIN_PID}" && kill -0 "${KWIN_PID}" 2>/dev/null; then
    err "emergency cleanup: killing leftover kwin_wayland pid=${KWIN_PID}"
    kill -9 "${KWIN_PID}" 2>/dev/null || true
  fi
  # The wrapper is never signalled directly (trap 12 third hat) — it exits on
  # its own once its child is gone. It only gets a KILL here if it somehow
  # outlives an emergency abort, and then only after KWin is already down, so
  # there is no child left to orphan.
  if [[ -n "${WRAPPER_PID}" ]] && kill -0 "${WRAPPER_PID}" 2>/dev/null; then
    local w=0
    while kill -0 "${WRAPPER_PID}" 2>/dev/null && [[ "${w}" -lt 20 ]]; do
      sleep 0.1
      w=$((w + 1))
    done
    if kill -0 "${WRAPPER_PID}" 2>/dev/null; then
      kill -9 "${WRAPPER_PID}" 2>/dev/null || true
    fi
  fi
  if [[ "${HOST_LAUNCHED_BY_US}" -eq 1 && -n "${HOST_PID}" ]] \
    && is_our_host_sway "${HOST_PID}" && kill -0 "${HOST_PID}" 2>/dev/null; then
    err "emergency cleanup: killing leftover host sway pid=${HOST_PID}"
    kill -9 "${HOST_PID}" 2>/dev/null || true
  fi
  [[ -n "${STATE_FILE}" ]] && rm -f -- "${STATE_FILE}"
  remove_own_kwin_socket
  exit "${ec}"
}
trap emergency_cleanup EXIT

# ---------------------------------------------------------------------------
# The intermediate host (H1): sway with the pixman renderer
# ---------------------------------------------------------------------------

# generate_host_config — run-sway.sh's minimal scratch config, and the reasons
# are that script's: no `bar` block so swaybar never spawns, `swaybg_command -`
# so spawn_swaybg() no-ops instead of forking an untracked child, and
# `xwayland disable` because this host exists only to supply wl_seat.
#
# NOTE, deliberately not harmonized (docs/traps.md #15 coda): no `output ...
# mode WxH@RHz` line appears here at all. Trap 15 is that a refresh rate on a
# sway custom mode makes wlroots' nested backend reject the mode and silently
# disable the only output, producing alive-but-blank. Omitting the output line
# entirely sidesteps the whole hazard, and KWin sizes its OWN nested output
# with --width/--height regardless of what the host's output is.
generate_host_config() {
  local config_file="$1"
  rm -rf -- "${HOST_SCRATCH_HOME}"
  mkdir -p -- "$(dirname -- "${config_file}")"
  cat >"${config_file}" <<'EOF'
xwayland disable
swaybg_command -
EOF
}

# launch_host_sway <host-log> — sets the GLOBAL HOST_DISPLAY, and must never
# be called through command substitution.
#
# It used to `printf` the resolved socket name and be called as
# `host_display="$(launch_host_sway ...)"`. That is a subshell, so every
# assignment it made — HOST_PID, HOST_KIND, HOST_LAUNCHED_BY_US — was
# discarded the moment it returned. The parent then had HOST_LAUNCHED_BY_US=0,
# teardown_host() returned immediately, and every run LEAKED its host sway and
# that sway's wayland-N socket. Five of them accumulated before the empty
# HOST_PID= line in a state file gave it away. Same family as trap 22: the
# shell forked where the code read as though it had not.
HOST_DISPLAY=""
launch_host_sway() {
  local host_log="$1"
  [[ -S "${XDG_RUNTIME_DIR}/${SOCKET_NAME}" ]] || {
    err "rig socket ${XDG_RUNTIME_DIR}/${SOCKET_NAME} not found — start it first: tools/parity-rig/rig.sh start"
    exit 1
  }
  [[ -x "${PREFIX}/bin/sway" ]] || {
    err "${PREFIX}/bin/sway not found — build it first (adapters/wlroots/scripts/build-sway.sh)"
    exit 1
  }

  local config_file="${HOST_SCRATCH_HOME}/.config/sway/config"
  generate_host_config "${config_file}"
  snapshot_wayland_sockets

  log "launching intermediate host sway (WLR_RENDERER=pixman) on ${SOCKET_NAME}"
  # Backgrounded subshell that execs: $! IS sway's own pid. sway carries no
  # file capabilities, so unlike KWin it stays exe-checkable.
  # shellcheck disable=SC2030 # scoped to the launched host, never read back
  (
    export HOME="${HOST_SCRATCH_HOME}"
    export XDG_CONFIG_HOME="${HOST_SCRATCH_HOME}/.config"
    export WAYLAND_DISPLAY="${SOCKET_NAME}"
    export WLR_BACKENDS=wayland
    export WLR_RENDERER=pixman
    unset SWAYSOCK
    unset WAYLAND_DEBUG
    unset DISPLAY
    if [[ -z "${XKB_CONFIG_ROOT:-}" && -d /usr/share/X11/xkb ]]; then
      export XKB_CONFIG_ROOT=/usr/share/X11/xkb
    fi
    exec "${PREFIX}/bin/sway" --config "${config_file}"
  ) >"${host_log}" 2>&1 &
  HOST_PID=$!
  HOST_LAUNCHED_BY_US=1
  HOST_KIND="sway-pixman"

  local waited=0
  while ! is_our_host_sway "${HOST_PID}"; do
    kill -0 "${HOST_PID}" 2>/dev/null || break
    sleep 0.1
    waited=$((waited + 1))
    [[ "${waited}" -ge 100 ]] && break
  done
  is_our_host_sway "${HOST_PID}" || {
    err "host sway never reached exec (or died first) — see ${host_log}"
    exit 1
  }

  waited=0
  local wl_new=""
  while [[ "${waited}" -lt 200 ]]; do
    wl_new="$(new_wayland_sockets)"
    [[ -n "${wl_new}" ]] && break
    kill -0 "${HOST_PID}" 2>/dev/null || break
    sleep 0.1
    waited=$((waited + 1))
  done
  [[ -n "${wl_new}" ]] || {
    err "host sway created no new wayland-* socket within 20s — see ${host_log}"
    exit 1
  }
  local resolved
  resolved="$(basename -- "$(head -1 <<<"${wl_new}")")"
  if [[ "${resolved}" == "wayland-1" ]]; then
    err "resolved host socket is wayland-1 — that is this machine's LIVE desktop. Refusing to continue."
    exit 1
  fi
  log "host sway pid=${HOST_PID} socket=${resolved}"
  HOST_DISPLAY="${resolved}"
}

teardown_host() {
  [[ "${HOST_LAUNCHED_BY_US}" -eq 1 ]] || return 0
  [[ -n "${HOST_PID}" ]] || return 0
  if is_our_host_sway "${HOST_PID}" && kill -0 "${HOST_PID}" 2>/dev/null; then
    kill -TERM "${HOST_PID}" 2>/dev/null || true
    local waited=0
    while kill -0 "${HOST_PID}" 2>/dev/null && [[ "${waited}" -lt 100 ]]; do
      sleep 0.1
      waited=$((waited + 1))
    done
    if kill -0 "${HOST_PID}" 2>/dev/null; then
      if is_our_host_sway "${HOST_PID}"; then
        err "host sway did not exit within 10s — KILL to identity-checked pid=${HOST_PID}"
        kill -KILL "${HOST_PID}" 2>/dev/null || true
      else
        err "post-TERM identity loss on host sway pid=${HOST_PID} — skipping KILL"
      fi
    fi
  fi
  wait "${HOST_PID}" 2>/dev/null || true
  HOST_PID=""
}

# ---------------------------------------------------------------------------
# Stimulus client
# ---------------------------------------------------------------------------

teardown_client() {
  [[ -n "${CLIENT_PID}" ]] || return 0
  if [[ -z "${CLIENT_STARTTIME}" || "$(starttime_of "${CLIENT_PID}")" != "${CLIENT_STARTTIME}" ]]; then
    [[ -d "/proc/${CLIENT_PID}" ]] \
      && err "not signalling client pid=${CLIENT_PID}: start time no longer matches the instance resolved at spawn"
    CLIENT_PID=""
    return 0
  fi
  kill -TERM "${CLIENT_PID}" 2>/dev/null || true
  local waited=0
  while kill -0 "${CLIENT_PID}" 2>/dev/null && [[ "${waited}" -lt 30 ]]; do
    sleep 0.1
    waited=$((waited + 1))
  done
  if kill -0 "${CLIENT_PID}" 2>/dev/null; then
    if [[ "$(starttime_of "${CLIENT_PID}")" == "${CLIENT_STARTTIME}" ]]; then
      kill -KILL "${CLIENT_PID}" 2>/dev/null || true
    else
      err "post-TERM identity loss on client pid=${CLIENT_PID} — skipping KILL"
    fi
  fi
  CLIENT_PID=""
}

# ---------------------------------------------------------------------------
# KWin teardown — the child, never the wrapper (trap 12 third hat)
# ---------------------------------------------------------------------------

# kill_kwin_now — the failure-path shutdown, for when the run is already over
# and no verdict about survival is being made. Identity-checked TERM, bounded
# wait, identity-checked KILL. The happy path does NOT use this: it has its own
# inline TERM so the 124/125 reasoning stays visible where the decision is made.
kill_kwin_now() {
  [[ -n "${KWIN_PID}" ]] || return 0
  if ! is_our_kwin "${KWIN_PID}"; then
    err "not signalling pid=${KWIN_PID}: it does not satisfy the identity conjunction"
    return 0
  fi
  kill -TERM "${KWIN_PID}" 2>/dev/null || true
  local waited=0
  while kill -0 "${KWIN_PID}" 2>/dev/null && [[ "${waited}" -lt $((KILL_AFTER_SECS * 5)) ]]; do
    sleep 0.2
    waited=$((waited + 1))
  done
  if kill -0 "${KWIN_PID}" 2>/dev/null && is_our_kwin "${KWIN_PID}"; then
    kill -KILL "${KWIN_PID}" 2>/dev/null || true
  fi
  reap_wrapper
}

# reap_wrapper — after KWin is down, dbus-run-session exits on its own and
# takes its private bus with it. We only WAIT for it; sending it a signal is
# what orphans the daemon, so this function never does.
reap_wrapper() {
  [[ -n "${WRAPPER_PID}" ]] || return 0
  local waited=0
  while kill -0 "${WRAPPER_PID}" 2>/dev/null && [[ "${waited}" -lt 100 ]]; do
    sleep 0.1
    waited=$((waited + 1))
  done
  if kill -0 "${WRAPPER_PID}" 2>/dev/null; then
    err "dbus-run-session wrapper pid=${WRAPPER_PID} still alive 10s after KWin exited — its bus may leak; recording rather than signalling it"
  fi
  wait "${WRAPPER_PID}" 2>/dev/null || true
}

# ---------------------------------------------------------------------------

main() {
  local log_target="${RIG_DIR}/kwin.log"
  local run_timeout="${RUN_TIMEOUT_SECS}"
  local geometry="1024x768"
  local client_cmd=""
  local host_display=""
  local dbus_mode="session"
  local debug_rules=0

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --log)
        [[ $# -ge 2 ]] || usage
        log_target="$2"; shift 2 ;;
      --timeout)
        [[ $# -ge 2 ]] || usage
        [[ "$2" =~ ^[0-9]+$ ]] || { err "--timeout wants whole seconds, got '$2'"; exit 1; }
        run_timeout="$2"; shift 2 ;;
      --geometry)
        [[ $# -ge 2 ]] || usage
        [[ "$2" =~ ^[0-9]+x[0-9]+$ ]] || { err "--geometry wants WxH, got '$2'"; exit 1; }
        geometry="$2"; shift 2 ;;
      --client)
        [[ $# -ge 2 ]] || usage
        client_cmd="$2"; shift 2 ;;
      --host)
        [[ $# -ge 2 ]] || usage
        host_display="$2"; shift 2 ;;
      --dbus)
        [[ $# -ge 2 ]] || usage
        case "$2" in
          session|none) dbus_mode="$2" ;;
          *) err "--dbus wants session|none, got '$2'"; exit 1 ;;
        esac
        shift 2 ;;
      --debug-rules)
        debug_rules=1; shift ;;
      *) usage ;;
    esac
  done

  [[ -n "${XDG_RUNTIME_DIR:-}" ]] || { err "XDG_RUNTIME_DIR is not set"; exit 1; }
  [[ -x "${KWIN_BIN}" ]] || { err "${KWIN_BIN} not found — sudo dnf install kwin"; exit 1; }

  # Scratch HOME is regenerated per run, exactly as run-sway.sh:120 does for
  # its own. This is not hygiene theatre: KWin WRITES here. A round-1 battery
  # left a KWin-authored kwinrc (Desktops/Tiling/Xwayland groups) and a
  # kwinoutputconfig.json carrying a remembered 1024x768 mode, and those
  # persisted into every later run — which is why geometry run B read back a
  # mode it had never been asked for. A compositor that remembers state across
  # runs makes every "same host, one variable changed" comparison a lie, and
  # Task 4's cascade proof is exactly that shape, so it depends on this reset.
  #
  # TASK 4, READ THIS BEFORE PROVING THE XDG CASCADE: the kwinrc that appears
  # in this directory is KWIN'S OWN, not ours — it arrives carrying [Desktops],
  # [Tiling] and [Xwayland] groups nobody in this project wrote. So the cascade
  # proof must separate OUR cascaded keys from keys KWIN AUTHORED ITSELF:
  # finding a key in $XDG_CONFIG_HOME/kwinrc proves nothing about the cascade
  # by itself, and "the file changed" proves even less.
  rm -rf -- "${SCRATCH_HOME}"
  mkdir -p -- "${SCRATCH_HOME}/.config"

  local kwin_log="${log_target}.kwin.log"
  local client_log="${log_target}.client.log"
  local host_log="${log_target}.host.log"
  local addr_file="${log_target}.dbusaddr"
  STATE_FILE="${log_target}.state"
  mkdir -p -- "$(dirname -- "${log_target}")"
  : >"${log_target}"; : >"${kwin_log}"; : >"${client_log}"; : >"${host_log}"
  rm -f -- "${STATE_FILE}" "${addr_file}"

  # shellcheck source=adapters/hyprland/scripts/env.sh
  source "${REPO_ROOT}/adapters/hyprland/scripts/env.sh"

  # -------------------------------------------------------------------
  # 1. The Wayland host
  # -------------------------------------------------------------------
  if [[ -n "${host_display}" ]]; then
    # A Wayland display name is a BARE NAME, never a path: libwayland resolves
    # it against $XDG_RUNTIME_DIR. Rejecting any '/' therefore costs nothing
    # legitimate and closes a real hole — a string compare against the literal
    # "wayland-1" is bypassable by spelling, and `--host ./wayland-1` resolves
    # to exactly the same live-desktop socket while walking straight past the
    # refusal. Belt and braces: reject separators first, then compare the
    # RESOLVED PATH rather than the name, so no spelling of the live socket
    # (./wayland-1, sub/../wayland-1, an absolute path, a symlink to it) can
    # reach it.
    if [[ "${host_display}" == */* ]]; then
      err "--host wants a bare Wayland display name, not a path: got '${host_display}'"
      exit 1
    fi
    [[ -S "${XDG_RUNTIME_DIR}/${host_display}" ]] \
      || { err "--host socket ${XDG_RUNTIME_DIR}/${host_display} does not exist"; exit 1; }
    local host_real live_real
    host_real="$(readlink -f -- "${XDG_RUNTIME_DIR}/${host_display}" 2>/dev/null || true)"
    live_real="$(readlink -f -- "${XDG_RUNTIME_DIR}/wayland-1" 2>/dev/null || true)"
    if [[ -n "${live_real}" && "${host_real}" == "${live_real}" ]]; then
      err "--host '${host_display}' resolves to ${host_real}, which is this machine's LIVE desktop session (wayland-1). Refusing."
      exit 1
    fi
    HOST_KIND="attached:${host_display}"
    log "attaching to existing Wayland host: ${host_display}"
  else
    # NOT `$(...)` — see launch_host_sway's comment. It sets globals.
    launch_host_sway "${host_log}"
    host_display="${HOST_DISPLAY}"
  fi

  # -------------------------------------------------------------------
  # 2. KWin. argv is a law: our own --socket ALWAYS, --xwayland NEVER
  #    (v1 decision), --drm/--virtual never (they would select a different
  #    backend entirely).
  # -------------------------------------------------------------------
  local width="${geometry%x*}" height="${geometry#*x}"
  local -a kwin_argv=(
    --wayland-display "${host_display}"
    -s "${KWIN_SOCKET}"
    --width "${width}"
    --height "${height}"
  )

  rm -f -- "${XDG_RUNTIME_DIR}/${KWIN_SOCKET}" "${XDG_RUNTIME_DIR}/${KWIN_SOCKET}.lock"

  log "launching kwin_wayland (dbus=${dbus_mode}, host=${host_display}, socket=${KWIN_SOCKET}, ${width}x${height}, timeout ${run_timeout}s)"
  log "argv: ${KWIN_BIN} ${kwin_argv[*]}"

  # The env every path shares. QT_FORCE_STDERR_LOGGING is what makes this log
  # non-empty at all (see WHERE KWIN'S OUTPUT GOES). LANG is set because with a
  # stripped environment KWin warns about a non-UTF-8 locale on every run.
  # shellcheck disable=SC2030,SC2031 # intentional: scoped to the launched
  # compositor and its wrapper, never read back in the parent shell.
  (
    export PATH="${ORIG_PATH}"
    if [[ -n "${ORIG_LD_LIBRARY_PATH}" ]]; then
      export LD_LIBRARY_PATH="${ORIG_LD_LIBRARY_PATH}"
    else
      unset LD_LIBRARY_PATH
    fi
    export HOME="${SCRATCH_HOME}"
    export XDG_CONFIG_HOME="${SCRATCH_HOME}/.config"
    export XDG_DATA_HOME="${SCRATCH_HOME}/.local/share"
    export XDG_CACHE_HOME="${SCRATCH_HOME}/.cache"
    export XDG_STATE_HOME="${SCRATCH_HOME}/.local/state"
    export WAYLAND_DISPLAY="${host_display}"
    export WAYLAND_DEBUG=1
    export QT_FORCE_STDERR_LOGGING=1
    export LANG="${LANG:-C.UTF-8}"
    if [[ "${debug_rules}" -eq 1 ]]; then
      export QT_LOGGING_RULES="kwin_*.debug=true"
    fi
    unset DISPLAY
    unset SWAYSOCK
    unset HYPRLAND_INSTANCE_SIGNATURE
    # No KWIN_*, no AQ_*, no HYPRLAND_*, no WLR_* is exported on this path —
    # KWin auto-selects its compositor from what the host advertises and the
    # v1 launcher sets no compositor env var at all (plan §Architecture).
    if [[ "${dbus_mode}" == "none" ]]; then
      # UNSETTING DBUS_SESSION_BUS_ADDRESS DOES NOT MEAN "NO BUS", and getting
      # this wrong measures the opposite of what it claims. libdbus falls back
      # to the well-known path $XDG_RUNTIME_DIR/bus when the variable is
      # absent, and on a developer's machine that file is THE USER'S LIVE SESSION BUS.
      # Measured: `env -u DBUS_SESSION_BUS_ADDRESS dbus-send --session ...
      # GetId` succeeds and returns the live bus' id. So a "no bus" run built
      # on unset would quietly have been a "the user's real bus" run, and the
      # D-Bus fatality answer would have been about the wrong bus.
      # Pointing the variable at a path that cannot exist is the only way to
      # deny a bus without unsetting XDG_RUNTIME_DIR, which Wayland needs.
      export DBUS_SESSION_BUS_ADDRESS="unix:path=${SCRATCH_HOME}/no-such-bus"
      unset DBUS_SESSION_BUS_PID
      exec "${KWIN_BIN}" "${kwin_argv[@]}"
    else
      # The inner shell writes the private bus address and then EXECS KWin, so
      # it leaves no extra process behind and the pid we resolve is still the
      # compositor's own. This is the only way to learn the address: KWin's
      # /proc/<pid>/environ is root-owned (THE IDENTITY LAW).
      # shellcheck disable=SC2016 # single quotes are REQUIRED: the address is
      # expanded by the inner shell dbus-run-session starts, where the variable
      # actually exists, not by this one, where it does not.
      exec dbus-run-session -- bash -c \
        'printf "%s" "${DBUS_SESSION_BUS_ADDRESS}" >"$1"; shift; exec "$@"' \
        _ "${addr_file}" "${KWIN_BIN}" "${kwin_argv[@]}"
    fi
  ) >"${log_target}" 2>"${kwin_log}" &
  local tracked_pid=$!

  # Resolve KWin's own pid. With a bus, $! is the dbus-run-session WRAPPER and
  # KWin is its child (trap 12 third hat); without one, $! is KWin itself
  # because the subshell exec'd it directly.
  if [[ "${dbus_mode}" == "none" ]]; then
    WRAPPER_PID=""
    local waited=0
    while [[ "${waited}" -lt 200 ]]; do
      if [[ "$(comm_of "${tracked_pid}")" == "kwin_wayland" ]]; then
        KWIN_PID="${tracked_pid}"
        KWIN_STARTTIME="$(starttime_of "${tracked_pid}")"
        break
      fi
      kill -0 "${tracked_pid}" 2>/dev/null || break
      sleep 0.1
      waited=$((waited + 1))
    done
  else
    WRAPPER_PID="${tracked_pid}"
    local waited=0
    while [[ "${waited}" -lt 200 ]]; do
      local p
      for p in $(ps --ppid "${WRAPPER_PID}" -o pid= 2>/dev/null); do
        if [[ "$(comm_of "${p}")" == "kwin_wayland" ]]; then
          KWIN_PID="${p}"
          KWIN_STARTTIME="$(starttime_of "${p}")"
          break
        fi
      done
      [[ -n "${KWIN_PID}" ]] && break
      kill -0 "${WRAPPER_PID}" 2>/dev/null || break
      sleep 0.1
      waited=$((waited + 1))
    done
  fi

  local status
  if [[ -z "${KWIN_PID}" ]]; then
    # KWin never appeared, or died before we could see it. Either way the run
    # is over; collect its own status honestly.
    err "kwin_wayland pid never resolved — it died during startup or never started"
    if [[ -n "${WRAPPER_PID}" ]]; then
      if wait "${WRAPPER_PID}" 2>/dev/null; then status=0; else status=$?; fi
    else
      if wait "${tracked_pid}" 2>/dev/null; then status=0; else status=$?; fi
    fi
    err "exit status ${status} — see ${kwin_log}"
    teardown_host
    finish "${status}" "${run_timeout}" "${kwin_log}"
  fi

  if ! is_our_kwin "${KWIN_PID}"; then
    err "IDENTITY-LOST at discovery: pid=${KWIN_PID} does not satisfy the identity conjunction"
    teardown_host
    finish 125 "${run_timeout}" "${kwin_log}"
  fi
  log "kwin_wayland pid=${KWIN_PID} (wrapper=${WRAPPER_PID:-none}) starttime=${KWIN_STARTTIME}"

  # The socket KWin actually serves must be the one we asked for. KWin prints
  # it itself ("Accepting client connections on sockets: QList(...)"), so this
  # is a read-back of the compositor's own claim, not just a file test.
  local waited=0
  while [[ "${waited}" -lt 100 ]]; do
    [[ -S "${XDG_RUNTIME_DIR}/${KWIN_SOCKET}" ]] && break
    kill -0 "${KWIN_PID}" 2>/dev/null || break
    sleep 0.1
    waited=$((waited + 1))
  done
  # Socket read-back. Two named failures, no silent skip.
  #
  # An EMPTY read-back used to fall through silently, which made this guard
  # vacuous under exactly the condition that matters: without
  # QT_FORCE_STDERR_LOGGING the "Accepting client connections" line goes to the
  # journal, so the grep finds nothing and the guard "passes". Now that the
  # runner sets that flag unconditionally, the line is GUARANTEED to be there,
  # so its absence means something is wrong with the log capture itself and is
  # reported as its own failure rather than shrugged off.
  #
  # A MISMATCH is fatal here, and that is a deliberate departure from the
  # x11shim LAUNCHER's precedent rather than an oversight. That launcher's
  # assert_socket_is_ours() is explicitly non-fatal, with the reason written
  # down: it runs when a user's session is already up and "a wrong answer here
  # is something the user must be TOLD, loudly, not something to tear a working
  # session down over". This is not a launcher. It is a rig instrument whose
  # whole output is a verdict, and the RUNNER precedent in the same family is
  # run-xwayland.sh's X0-hygiene violation, which overrides the outcome code
  # rather than printing a warning next to a green result. Serving a socket
  # other than the one we asked for would invalidate every figure in the run
  # AND put us next to the live desktop's namespace, so it takes the same
  # shape: its own exit code that no caller can mistake for SURVIVED or DIED.
  local reported_socket
  reported_socket="$(grep -o 'Accepting client connections on sockets: QList([^)]*)' "${kwin_log}" 2>/dev/null | head -1 || true)"
  if [[ -z "${reported_socket}" ]]; then
    err "SOCKET READ-BACK MISSING: KWin never printed its 'Accepting client connections on sockets' line to ${kwin_log}."
    err "  QT_FORCE_STDERR_LOGGING=1 is set by this script precisely so that line exists; its absence means the log capture is broken, not that the socket is fine."
    teardown_client
    kill_kwin_now
    teardown_host
    finish 127 "${run_timeout}" "${kwin_log}"
  fi
  if [[ "${reported_socket}" != *"\"${KWIN_SOCKET}\""* ]]; then
    err "SOCKET MISMATCH: KWin reports [${reported_socket}] but this run asked for ${KWIN_SOCKET}"
    err "  Every figure from this run would describe a socket we did not name. Refusing to report a verdict."
    teardown_client
    kill_kwin_now
    teardown_host
    finish 126 "${run_timeout}" "${kwin_log}"
  fi

  {
    echo "HOST_DISPLAY=${host_display}"
    echo "HOST_KIND=${HOST_KIND}"
    echo "HOST_PID=${HOST_PID}"
    echo "KWIN_PID=${KWIN_PID}"
    echo "KWIN_STARTTIME=${KWIN_STARTTIME}"
    echo "KWIN_WRAPPER_PID=${WRAPPER_PID}"
    echo "KWIN_SOCKET=${KWIN_SOCKET}"
    echo "KWIN_LOG=${kwin_log}"
    echo "KWIN_GEOMETRY=${width}x${height}"
    echo "DBUS_MODE=${dbus_mode}"
    echo "DBUS_ADDR_FILE=${addr_file}"
    echo "REPORTED_SOCKET=${reported_socket}"
    echo "TIMEOUT=${run_timeout}"
  } >"${STATE_FILE}"
  log "state: ${STATE_FILE}"

  # -------------------------------------------------------------------
  # 3. Optional stimulus client, on KWIN'S OWN socket
  # -------------------------------------------------------------------
  if [[ -n "${client_cmd}" ]]; then
    log "spawning stimulus client on ${KWIN_SOCKET}: ${client_cmd}"
    # shellcheck disable=SC2030,SC2031 # scoped to the client, never read back
    (
      export PATH="${ORIG_PATH}"
      if [[ -n "${ORIG_LD_LIBRARY_PATH}" ]]; then
        export LD_LIBRARY_PATH="${ORIG_LD_LIBRARY_PATH}"
      else
        unset LD_LIBRARY_PATH
      fi
      unset WAYLAND_DEBUG
      unset DISPLAY
      unset SWAYSOCK
      unset HYPRLAND_INSTANCE_SIGNATURE
      # SET, not stripped — see THE STIMULUS' WAYLAND_DISPLAY in the header.
      export WAYLAND_DISPLAY="${KWIN_SOCKET}"
      export HOME="${SCRATCH_HOME}"
      export XDG_CONFIG_HOME="${SCRATCH_HOME}/.config"
      exec bash -c "exec ${client_cmd}"
    ) >"${client_log}" 2>&1 &
    CLIENT_PID=$!
    local cwait=0
    while [[ "${cwait}" -lt 50 ]]; do
      # Wait for the inner exec to land: while it is still bash, comm is bash.
      [[ "$(comm_of "${CLIENT_PID}")" != "bash" ]] && break
      kill -0 "${CLIENT_PID}" 2>/dev/null || break
      sleep 0.1
      cwait=$((cwait + 1))
    done
    CLIENT_STARTTIME="$(starttime_of "${CLIENT_PID}")"
    log "stimulus client pid=${CLIENT_PID} comm=$(comm_of "${CLIENT_PID}") starttime=${CLIENT_STARTTIME}"
    {
      echo "CLIENT_PID=${CLIENT_PID}"
      echo "CLIENT_COMM=$(comm_of "${CLIENT_PID}")"
      echo "CLIENT_STARTTIME=${CLIENT_STARTTIME}"
      echo "CLIENT_LOG=${client_log}"
    } >>"${STATE_FILE}"
  fi

  # -------------------------------------------------------------------
  # 4. Hold it up, then tear down in reverse order
  # -------------------------------------------------------------------
  local elapsed=0
  while kill -0 "${KWIN_PID}" 2>/dev/null && [[ "${elapsed}" -lt $((run_timeout * 5)) ]]; do
    sleep 0.2
    elapsed=$((elapsed + 1))
  done

  rm -f -- "${STATE_FILE}"
  STATE_FILE=""

  if kill -0 "${KWIN_PID}" 2>/dev/null; then
    if ! is_our_kwin "${KWIN_PID}"; then
      err "IDENTITY-LOST: pid=${KWIN_PID} no longer satisfies the identity conjunction right before this run's TERM would have been sent — refusing to signal it, and refusing to report SURVIVED"
      status=125
    else
      teardown_client
      # THE CHILD, never the wrapper (trap 12 third hat).
      kill -TERM "${KWIN_PID}" 2>/dev/null || true
      local kill_waited=0
      while kill -0 "${KWIN_PID}" 2>/dev/null && [[ "${kill_waited}" -lt $((KILL_AFTER_SECS * 5)) ]]; do
        sleep 0.2
        kill_waited=$((kill_waited + 1))
      done
      if kill -0 "${KWIN_PID}" 2>/dev/null; then
        if is_our_kwin "${KWIN_PID}"; then
          kill -KILL "${KWIN_PID}" 2>/dev/null || true
        else
          # Post-TERM identity loss does NOT put SURVIVED in doubt: TERM was
          # only ever sent to a pid that passed the check at the timeout
          # instant, which is the whole of what SURVIVED claims.
          err "post-TERM identity loss: pid=${KWIN_PID} no longer identity-checks ${KILL_AFTER_SECS}s after a TERM verified sent to our own KWin — skipping KILL, leaving it alone. SURVIVED still stands."
        fi
      fi
      status=124
    fi
  else
    teardown_client
    if [[ -n "${WRAPPER_PID}" ]]; then
      if wait "${WRAPPER_PID}" 2>/dev/null; then status=0; else status=$?; fi
    else
      if wait "${tracked_pid}" 2>/dev/null; then status=0; else status=$?; fi
    fi
  fi

  reap_wrapper
  teardown_host
  finish "${status}" "${run_timeout}" "${kwin_log}"
}

# finish <status> <run_timeout> <kwin_log> — single exit path. Never returns.
finish() {
  local status="$1" run_timeout="$2" kwin_log="$3"
  case "${status}" in
    124) log "SURVIVED: kwin_wayland still running and still identity-checked after ${run_timeout}s (TERM sent) — see ${kwin_log}" ;;
    125) log "IDENTITY-LOST: not reporting SURVIVED or DIED — see ${kwin_log}" ;;
    126) log "SOCKET-MISMATCH: refusing to report a verdict — see ${kwin_log}" ;;
    127) log "READ-BACK-MISSING: refusing to report a verdict — see ${kwin_log}" ;;
    *)   log "DIED: kwin_wayland exit status ${status} — see ${kwin_log}" ;;
  esac

  remove_own_kwin_socket

  KWIN_PID=""
  CLIENT_PID=""
  WRAPPER_PID=""
  HOST_PID=""

  trap - EXIT
  exit "${status}"
}

main "$@"
