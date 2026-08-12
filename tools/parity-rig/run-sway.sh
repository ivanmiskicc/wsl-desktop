#!/usr/bin/env bash
set -euo pipefail

# run-sway.sh — launch the built sway ($PREFIX/bin/sway) nested on the
# parity rig's socket, with the wlroots-adapter env, against a scratch HOME
# regenerated fresh on every run. Never touches the real ~/.config. Mirrors
# run-hyprland.sh's shape (scratch HOME, --log/--timeout, SURVIVED/DIED
# contract) — see that script for the fuller rationale behind each piece;
# comments here only cover what's different for sway/wlroots.
#
# Usage: run-sway.sh [--log <file>] [--timeout <secs>] [--config <file>]
#   --log <file>     capture sway's stdout+stderr here (default:
#                     build/rig/sway.log). Unlike Hyprland, sway writes no
#                     separate runtime-dir log of its own — everything it
#                     logs goes to stderr (sway_log() -> vfprintf(stderr,
#                     ...), confirmed by reading sway/log.c) — so --log's
#                     redirection is the complete capture; there is no
#                     second file to rescue before a cleanup step deletes it.
#   --timeout <secs> how long to let it run before TERM (default 10)
#   --config <file>  use this config instead of generating the minimal
#                     scratch one below. HOME/XDG_CONFIG_HOME still point at
#                     the scratch home either way.
#
# Exit code mirrors `timeout`'s convention: 124 means sway was still running
# at the timeout ("survived") — a claim about that ONE instant, proven by
# an is_our_sway() check made right then, not an ongoing claim about
# every moment after. 125 is a third, distinct outcome — IDENTITY-LOST:
# that same check failed on the pid this script was tracking right BEFORE
# the timeout's TERM would have been sent, so this script refused to
# signal it and refused to call it SURVIVED either (fix round 1,
# review-caught: that case used to silently fall through to 124). A later
# identity-check failure, after TERM was already sent to a verified pid
# (e.g. it doesn't die within the kill-after grace period, or something
# else reuses the pid first), does NOT downgrade a 124 to 125 — SURVIVED
# was already true at the timeout instant and nothing afterward unmakes
# it; that case is logged (not silent) and the KILL is skipped rather
# than risking it on an unverified pid (fix round 2, review-caught — see
# the inline comment at that branch). Anything else is how sway actually
# died (its own exit status).
#
# Socket resolution for follow-up commands (e.g. swaymsg -t get_outputs
# while this script is still blocked on the run): sway's own IPC socket
# path is deterministic — $XDG_RUNTIME_DIR/sway-ipc.<uid>.<pid>.sock,
# keyed off sway's OWN pid (ipc_user_sockaddr(), sway/ipc-server.c) — but
# `SWAYSOCK` only ever lands in sway's *own* process environment
# (setenv(), same file), never back in this script's shell or any sibling
# shell, so a caller in another process can't just read it from the
# environment. This script resolves it and writes it to
# <scratch-home>/.sway-socket as soon as sway itself is up, for exactly
# that use: `swaymsg -s "$(cat build/rig/sway-home/.sway-socket)" ...`
# while this script's own timeout is still counting down.
#
# pid-safety (v0.1 lesson, docs/traps.md #12): `timeout CMD` forks CMD as a
# child rather than exec-replacing itself with it, so `$!` right after
# `timeout CMD &` is the wrapper's pid, not CMD's — sending a signal meant
# for CMD to that pid only kills the wrapper and orphans CMD, still
# running, invisibly. This script sidesteps that class of bug rather than
# working around it: it backgrounds a subshell that `exec`s sway directly
# (no `timeout` involved), so `$!` right after backgrounding IS sway's own
# pid, always, with no pgrep-diff or signature-discovery step needed. The
# timeout behavior itself (TERM after N seconds, KILL after 5 more if TERM
# didn't take) is then implemented directly against that known-good pid.

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/../.." >/dev/null 2>&1 && pwd)"

RIG_DIR="${REPO_ROOT}/build/rig"
SCRATCH_HOME="${RIG_DIR}/sway-home"
SOCKET_NAME="wsl-parity-0"
RUN_TIMEOUT_SECS=10
KILL_AFTER_SECS=5

log() { echo "[run-sway] $*" >&2; }
err() { echo "[run-sway] ERROR: $*" >&2; }

usage() {
  echo "Usage: $(basename -- "$0") [--log <file>] [--timeout <secs>] [--config <file>]" >&2
  exit 1
}

# is_our_sway <pid> — positive identity check, not just "the pid we happen
# to be holding". Same discriminator as run-hyprland.sh/e2e.sh's
# is_our_hyprland: this script only ever execs ${PREFIX}/bin/sway (this
# build); a system-packaged sway, if one were ever installed and running,
# would be a different binary entirely. Re-checked right before any kill,
# not just trusted from discovery time, to close the gap between "this is
# the pid we launched" and "this is still the same process at that pid"
# (pid reuse after an unrelated crash).
is_our_sway() {
  local pid="$1" exe
  [[ -n "${pid}" ]] || return 1
  exe="$(readlink -f "/proc/${pid}/exe" 2>/dev/null || true)"
  [[ -n "${exe}" && "${exe}" == "${PREFIX}/bin/sway" ]]
}

# generate_scratch_config <config_file> — minimal, exec-free: `xwayland
# disable` per the pinned v1 decision (global-constraints.md), plus
# `swaybg_command -` (below), and nothing else. No `bar { ... }` block:
# sway only ever spawns swaybar processes for bars present in
# config->bars (sway/config/bar.c's load_swaybars(), driven entirely by
# parsed `bar` blocks — config->bars starts as an empty list,
# sway/config.c:220), so omitting the block entirely is sufficient to keep
# swaybar from ever spawning — no need for a `bar { mode invisible }`
# workaround. No `input`/`exec`/idle lines either.
#
# `swaybg_command -` matters more than it looks: unlike swaybar,
# spawn_swaybg() (sway/config/output.c:1232) runs unconditionally at the
# end of every config load/reload (sway/config.c:536) regardless of
# whether any `output ... bg` directive is present — confirmed live, not
# just by reading the source: an earlier run of this exact minimal config
# (with no `swaybg_command` line at all) spawned a bare, argument-less
# `swaybg` child anyway. The one escape hatch is `swaybg_command -`
# (cmd_swaybg_command, sway/commands/swaybg_command.c): the literal `-`
# leaves config->swaybg_command NULL, and spawn_swaybg()'s very first line
# is `if (!config->swaybg_command) { return true; }` — a clean no-op, no
# fork. Without this, swaybg is a real untracked child this script's
# pid-safety discipline has no handle on.
generate_scratch_config() {
  local config_file="$1"
  rm -rf -- "${SCRATCH_HOME}"
  mkdir -p -- "$(dirname -- "${config_file}")"
  cat >"${config_file}" <<'EOF'
xwayland disable
swaybg_command -
EOF
}

CLEANUP_SWAY_PID=""

# emergency_cleanup — guarantees no leftover sway process survives this
# script even on an unexpected abort (Ctrl-C, an unhandled error). Identity
# re-checked right before the kill (is_our_sway) per the pid-safety
# reasoning above. No-op on the happy path (CLEANUP_SWAY_PID is cleared
# before normal exit).
emergency_cleanup() {
  local ec=$?
  if [[ -n "${CLEANUP_SWAY_PID}" ]] && is_our_sway "${CLEANUP_SWAY_PID}" && kill -0 "${CLEANUP_SWAY_PID}" 2>/dev/null; then
    err "emergency cleanup: killing leftover sway pid=${CLEANUP_SWAY_PID}"
    kill -9 "${CLEANUP_SWAY_PID}" 2>/dev/null || true
  fi
  exit "${ec}"
}
trap emergency_cleanup EXIT

main() {
  local log_target="${RIG_DIR}/sway.log"
  local run_timeout="${RUN_TIMEOUT_SECS}"
  local config_override=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --log)
        [[ $# -ge 2 ]] || usage
        log_target="$2"
        shift 2
        ;;
      --timeout)
        [[ $# -ge 2 ]] || usage
        [[ "$2" =~ ^[0-9]+$ ]] || { err "--timeout wants whole seconds, got '$2'"; exit 1; }
        run_timeout="$2"
        shift 2
        ;;
      --config)
        [[ $# -ge 2 ]] || usage
        config_override="$2"
        shift 2
        ;;
      *) usage ;;
    esac
  done

  [[ -n "${XDG_RUNTIME_DIR:-}" ]] || { err "XDG_RUNTIME_DIR is not set"; exit 1; }
  [[ -S "${XDG_RUNTIME_DIR}/${SOCKET_NAME}" ]] || {
    err "rig socket ${XDG_RUNTIME_DIR}/${SOCKET_NAME} not found — start it first: tools/parity-rig/rig.sh start"
    exit 1
  }

  # shellcheck source=adapters/hyprland/scripts/env.sh
  source "${REPO_ROOT}/adapters/hyprland/scripts/env.sh"
  [[ -x "${PREFIX}/bin/sway" ]] || {
    err "${PREFIX}/bin/sway not found — build it first (adapters/wlroots/scripts/build-sway.sh)"
    exit 1
  }

  local config_file
  if [[ -n "${config_override}" ]]; then
    config_file="${config_override}"
    mkdir -p -- "${SCRATCH_HOME}"
  else
    config_file="${SCRATCH_HOME}/.config/sway/config"
    generate_scratch_config "${config_file}"
  fi
  mkdir -p -- "$(dirname -- "${log_target}")"
  : >"${log_target}"

  local socket_file="${SCRATCH_HOME}/.sway-socket"
  rm -f -- "${socket_file}"

  log "launching sway (timeout ${run_timeout}s) — log: ${log_target}"

  # HOME/XDG_CONFIG_HOME are the scratch home (never the real ~/.config;
  # --config is also passed explicitly as a second, redundant guarantee,
  # same discipline as run-hyprland.sh). XDG_RUNTIME_DIR is inherited
  # as-is — that's where Wayland sockets live, including the rig's own.
  # WLR_BACKENDS/WLR_RENDERER are the wlroots-adapter env (global-
  # constraints.md); no AQ_*/HYPRLAND_* vars belong on this path. SWAYSOCK
  # is explicitly unset before exec — never let an ambient value (e.g. from
  # some other sway this shell interacted with earlier) leak in; sway sets
  # its own via ipc_server_init() regardless, but this matches the same
  # "never trust ambient state" discipline as e2e.sh unsetting
  # HYPRLAND_INSTANCE_SIGNATURE (docs/traps.md #13's lesson, same shape one
  # compositor over).
  #
  # XKB_CONFIG_ROOT: libxkbcommon is built into build/prefix (same as the
  # Hyprland adapter's own copy — bootstrap-deps.sh's build_libxkbcommon),
  # so it looks for keymap data under $PREFIX/share/X11/xkb, which has none.
  # Point it at the system data (read-only, no sudo) — same fix as
  # run-hyprland.sh, same underlying cause, confirmed by ldd on this build.
  (
    export HOME="${SCRATCH_HOME}"
    export XDG_CONFIG_HOME="${SCRATCH_HOME}/.config"
    export WAYLAND_DISPLAY="${SOCKET_NAME}"
    export WLR_BACKENDS=wayland
    export WLR_RENDERER=pixman
    unset SWAYSOCK
    if [[ -z "${XKB_CONFIG_ROOT:-}" && -d /usr/share/X11/xkb ]]; then
      export XKB_CONFIG_ROOT=/usr/share/X11/xkb
    fi
    exec "${PREFIX}/bin/sway" --config "${config_file}"
  ) >"${log_target}" 2>&1 &
  local sway_pid=$!
  CLEANUP_SWAY_PID="${sway_pid}"

  # Wait for the exec above to actually land (the backgrounded subshell is
  # bash, briefly, before it execs sway — poll /proc/<pid>/exe rather than
  # trusting the pid is already sway the instant $! is assigned) or for it
  # to die first (bad config, missing dep, etc.).
  local waited=0
  while ! is_our_sway "${sway_pid}"; do
    if ! kill -0 "${sway_pid}" 2>/dev/null; then
      break
    fi
    sleep 0.1
    waited=$((waited + 1))
    if [[ "${waited}" -ge 100 ]]; then # 10s
      break
    fi
  done

  if is_our_sway "${sway_pid}"; then
    echo "${XDG_RUNTIME_DIR}/sway-ipc.$(id -u).${sway_pid}.sock" >"${socket_file}"
    log "sway pid=${sway_pid} socket=$(cat -- "${socket_file}")"
  else
    log "sway did not reach exec within ${waited}00ms (or died first) — see ${log_target}"
  fi

  # Manual equivalent of `timeout --signal=TERM --kill-after=5`, against
  # the pid we know for certain is sway's own (see header comment on why
  # this script doesn't use the `timeout` binary here). Polls in 0.2s
  # ticks, so the tick budget is run_timeout/kill-after seconds * 5.
  local elapsed=0 status
  while kill -0 "${sway_pid}" 2>/dev/null && [[ "${elapsed}" -lt $((run_timeout * 5)) ]]; do
    sleep 0.2
    elapsed=$((elapsed + 1))
  done
  if kill -0 "${sway_pid}" 2>/dev/null; then
    if ! is_our_sway "${sway_pid}"; then
      # Identity lost right at the one moment it matters most: about to
      # send the timeout's TERM to a pid this script can no longer verify
      # is still sway (pid reuse after an unrelated crash, most likely).
      # Fix round 1 (review) caught this falling through to status=124
      # below — SURVIVED, the one outcome this whole check exists to rule
      # out. Refusing the kill AND refusing to call it SURVIVED: a
      # distinct exit status (125, mirroring GNU timeout's own "timeout
      # itself failed" code — this is our control logic failing to verify
      # safety, not the child process's own outcome) that no caller can
      # mistake for either SURVIVED or a normal DIED exit code.
      err "IDENTITY-LOST: pid=${sway_pid} no longer identity-checks as ${PREFIX}/bin/sway right before this run's TERM would have been sent — refusing to signal it, and refusing to report SURVIVED"
      status=125
    else
      kill -TERM "${sway_pid}" 2>/dev/null || true
      local kill_waited=0
      while kill -0 "${sway_pid}" 2>/dev/null && [[ "${kill_waited}" -lt $((KILL_AFTER_SECS * 5)) ]]; do
        sleep 0.2
        kill_waited=$((kill_waited + 1))
      done
      if kill -0 "${sway_pid}" 2>/dev/null; then
        if is_our_sway "${sway_pid}"; then
          kill -KILL "${sway_pid}" 2>/dev/null || true
        else
          # Post-TERM identity loss (fix round 2, review-caught): unlike
          # the pre-TERM case above, this does NOT put SURVIVED in doubt.
          # We only ever reach this `else` branch (kill -TERM already
          # sent) after is_our_sway passed at the moment TERM was sent —
          # the exact instant run_timeout was reached, which is the whole
          # claim SURVIVED makes. Whatever is alive under this pid now,
          # ${KILL_AFTER_SECS}s later, either (a) really is still sway and
          # the identity re-check hit a transient procfs glitch, or (b) is
          # an unrelated process that reused the pid after the real sway
          # already exited in response to TERM — in both cases the safe
          # move is the one every is_our_sway() call in this codebase
          # makes: refuse the kill on any doubt rather than risk
          # `kill -KILL` on the wrong process. That safety has a real
          # cost, logged here rather than hidden: if (a), this pid is left
          # running past the promised kill-after grace period with no
          # further cleanup attempt — CLEANUP_SWAY_PID is cleared
          # unconditionally right after this block, so the emergency-abort
          # trap has nothing left to act on either. Same "leave it, don't
          # guess" tradeoff e2e.sh's identical identity-recheck-before-kill
          # discipline makes for Hyprland.
          err "post-TERM identity loss: pid=${sway_pid} no longer identity-checks as ${PREFIX}/bin/sway ${KILL_AFTER_SECS}s after TERM (which was verified sent to genuine sway) — skipping KILL, leaving it alone. SURVIVED still stands: proven true before TERM was ever sent, unaffected by what happens after"
        fi
      fi
      status=124
    fi
  else
    # `wait "${sway_pid}"; status=$?` looks equivalent but isn't under
    # `set -e`: a plain `wait` for a process that died with a nonzero
    # status (any real crash) is itself a nonzero-exit simple command, so
    # `-e` would abort the script right there, before `status=$?` ever
    # runs — the DIED case below would never log, and CLEANUP_SWAY_PID
    # would never clear (fix round 2, review-caught). Wrapping it as an
    # if/else condition (same idiom run-hyprland.sh uses for its own
    # `timeout` wait) makes it -e-exempt, same as every other status-only
    # check in this script.
    if wait "${sway_pid}" 2>/dev/null; then
      status=0
    else
      status=$?
    fi
  fi
  CLEANUP_SWAY_PID=""

  case "${status}" in
    124) log "SURVIVED: still running after ${run_timeout}s (timeout sent TERM) — see ${log_target}" ;;
    125) log "IDENTITY-LOST: not reporting SURVIVED or DIED — see ${log_target}" ;;
    *) log "DIED: exit status ${status} — see ${log_target}" ;;
  esac
  exit "${status}"
}

main "$@"
