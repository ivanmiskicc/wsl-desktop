#!/usr/bin/env bash
# wsl-common.sh — the plumbing shared by the wsl-desktop launchers
# (integration/launcher/hyprland and integration/launcher/sway).
#
# SOURCED, never executed: this file only defines constants and functions.
# It deliberately does not `set -euo pipefail` — the sourcing launcher
# already does, and a sourced file changing the caller's shell options
# would be a surprise. It must live in the SAME DIRECTORY as the launcher
# that sources it (both launchers resolve it relative to their own path),
# so installing a launcher to ~/.local/bin means installing this next to
# it — see docs/install-wsl.md.
#
# WSLDESK_LOG_TAG must be set by the sourcing launcher BEFORE the source
# line: log()/err() print "[<tag>] ..." so each launcher's diagnostics stay
# exactly what they were when it carried its own copy of these functions.
#
# What lives here is only what BOTH launchers genuinely need:
#   * dry-run plumbing — is_dry_run/announce_action/set_env, i.e. the
#     EXPORT/ACTION contract both launchers' test suites parse
#   * log/err
#   * WSLDESK_HOME resolution and the .ps1 paths under it
#   * invoke_powershell_ps1 (wslpath -w + -File, never -Command)
#   * require_wslg — the refuse-without-WAYLAND_DISPLAY guard
#   * query_display_mode / resolve_scale — the WSLDESK_MODE and
#     WSLDESK_SCALE overrides and the host display-mode query behind them
#   * schedule_window_restore — the backgrounded restore-window.ps1 retry
#     loop and the winmode.ps1 fullscreen handoff after it
#
# What deliberately does NOT live here, though the hyprland launcher has
# it: the vgem/modprobe advisory and its DRI owning-group detection, and
# the whole /tmp/.X11-unix converger (classify_x11_unix and the four
# fix_x11_unix_* branches). Both are specific to a compositor that needs a
# DRM node and an Xwayland: sway v1 renders with pixman (no DRM node) and
# ships `xwayland disable`, so it calls neither, and moving code with
# exactly one caller into a shared file buys nothing but distance between
# a function and the thing that uses it.
#
# Not every function here is called by both launchers either:
# resolve_scale is hyprland-only in v1 (sway's generated config carries no
# scale directive). It lives here because WSLDESK_SCALE is a shared
# contract name whose one validator should not fork the day sway starts
# emitting `output * scale`.

# ---------------------------------------------------------------------------
# Diagnostics + the dry-run contract
# ---------------------------------------------------------------------------

# Fallback tag only; every launcher sets this to its own name.
WSLDESK_LOG_TAG="${WSLDESK_LOG_TAG:-wsl-desktop}"

log() { echo "[${WSLDESK_LOG_TAG}] $*" >&2; }
err() { echo "[${WSLDESK_LOG_TAG}] ERROR: $*" >&2; }

is_dry_run() { [[ "${WSLDESK_DRY_RUN:-0}" == "1" ]]; }

# announce_action / set_env write the dry-run contract's two line shapes to
# stdout (the "product" of a dry run, kept separate from log()/err()'s
# stderr diagnostics so a test can reliably parse just the contract lines).
announce_action() { echo "ACTION $*"; }

set_env() {
  local name="$1" value="$2"
  if is_dry_run; then
    echo "EXPORT ${name}=${value}"
  else
    export "${name}=${value}"
  fi
}

# ---------------------------------------------------------------------------
# Shared constants
# ---------------------------------------------------------------------------

WSLDESK_HOME="${WSLDESK_HOME:-${XDG_DATA_HOME:-${HOME}/.local/share}/wsl-desktop}"
GET_DISPLAY_MODE_PS1="${WSLDESK_HOME}/get-display-mode.ps1"
RESTORE_WINDOW_PS1="${WSLDESK_HOME}/restore-window.ps1"
WINMODE_PS1="${WSLDESK_HOME}/winmode.ps1"

WINDOW_RESTORE_MAX_ATTEMPTS=30
WINDOW_RESTORE_RETRY_INTERVAL=1

# Dry-run-only stand-in for the real display mode: never seen by a real
# run (which either uses WSLDESK_MODE or the actual PowerShell query), it
# exists purely so the mode-derived EXPORT/ACTION lines have a
# deterministic value a test can assert on without WSL/powershell.exe
# present.
DRY_RUN_MODE_PLACEHOLDER="1920x1080@60"

# ---------------------------------------------------------------------------
# PowerShell interop
# ---------------------------------------------------------------------------

# invoke_powershell_ps1 <script> [args...] — returns 2 if powershell.exe is
# not on PATH (off-WSL / interop unavailable), otherwise runs the script
# and returns its exit code. Always -File, never -Command.
invoke_powershell_ps1() {
  local script="$1"
  shift
  if ! command -v powershell.exe >/dev/null 2>&1; then
    return 2
  fi
  local win_path="${script}"
  if command -v wslpath >/dev/null 2>&1; then
    win_path="$(wslpath -w -- "${script}" 2>/dev/null || printf '%s' "${script}")"
  fi
  powershell.exe -NoProfile -ExecutionPolicy Bypass -File "${win_path}" "$@"
}

# ---------------------------------------------------------------------------
# Refuse without WAYLAND_DISPLAY
# ---------------------------------------------------------------------------

# A missing WAYLAND_DISPLAY is an environment precondition failure, not a
# side effect: it is refused identically in dry-run and real runs.
require_wslg() {
  if [[ -z "${WAYLAND_DISPLAY:-}" ]]; then
    err "WAYLAND_DISPLAY is not set — WSLg does not appear to be available."
    err "This launcher only runs inside a WSL2 distro with WSLg enabled (Windows 11, or Windows 10 21H2+ with WSLg installed)."
    exit 1
  fi
}

# ---------------------------------------------------------------------------
# Host display mode + scale
# ---------------------------------------------------------------------------

# query_display_mode sets RESULT_MODE to WxH@Hz — from WSLDESK_MODE if the
# user set it, else from the Windows primary display. Exits nonzero with a
# clear message on a malformed override, a missing powershell.exe, or a
# query that fails or answers something unparseable.
RESULT_MODE=""

query_display_mode() {
  if [[ -n "${WSLDESK_MODE:-}" ]]; then
    if [[ ! "${WSLDESK_MODE}" =~ ^[0-9]+x[0-9]+@[0-9]+$ ]]; then
      err "WSLDESK_MODE='${WSLDESK_MODE}' is not in WxH@Hz form."
      exit 1
    fi
    RESULT_MODE="${WSLDESK_MODE}"
    return 0
  fi

  if is_dry_run; then
    # WMI lies about both resolution and refresh — get-display-mode.ps1
    # uses EnumDisplaySettings via P/Invoke instead. Never actually
    # invoked in dry-run; see DRY_RUN_MODE_PLACEHOLDER above.
    announce_action "query the Windows primary display's real mode via powershell.exe -File get-display-mode.ps1 (EnumDisplaySettings, not WMI)"
    RESULT_MODE="${DRY_RUN_MODE_PLACEHOLDER}"
    return 0
  fi

  local out rc
  # `out="$(...)"; rc=$?` reads correctly but isn't safe here: the sourcing
  # launchers run under `set -e`, where a command substitution that exits
  # nonzero makes the whole assignment a failing simple command and aborts
  # the script before `rc=$?` is ever reached — so every branch below
  # (including the powershell.exe-missing message) would be dead on exactly
  # the failures they exist to explain. Wrapping the assignment as an
  # if/else condition makes it -e-exempt; same idiom as
  # tools/parity-rig/run-hyprland.sh's and run-sway.sh's status captures.
  if out="$(invoke_powershell_ps1 "${GET_DISPLAY_MODE_PS1}")"; then
    rc=0
  else
    rc=$?
  fi
  if [[ "${rc}" -eq 2 ]]; then
    err "powershell.exe not found on PATH — this launcher only works inside WSL with Windows interop enabled."
    err "Set WSLDESK_MODE=WxH@Hz to skip this query and run anyway."
    exit 1
  elif [[ "${rc}" -ne 0 ]]; then
    err "get-display-mode.ps1 failed (exit ${rc}). Set WSLDESK_MODE=WxH@Hz to override and skip this query."
    exit 1
  fi

  out="$(printf '%s' "${out}" | tr -d '\r\n ')"
  if [[ ! "${out}" =~ ^[0-9]+x[0-9]+@[0-9]+$ ]]; then
    err "get-display-mode.ps1 returned unexpected output: '${out}'"
    exit 1
  fi
  # shellcheck disable=SC2034  # this function's output, read by the sourcing launcher
  RESULT_MODE="${out}"
}

# resolve_scale sets RESULT_SCALE from WSLDESK_SCALE (default 1), refusing
# anything that is not a number. Called by the hyprland launcher; sway v1's
# generated config has no scale directive (see this file's header).
RESULT_SCALE=""

resolve_scale() {
  local scale="${WSLDESK_SCALE:-1}"
  if [[ ! "${scale}" =~ ^[0-9]+(\.[0-9]+)?$ ]]; then
    err "WSLDESK_SCALE='${scale}' is not a number."
    exit 1
  fi
  # shellcheck disable=SC2034  # this function's output, read by the sourcing launcher
  RESULT_SCALE="${scale}"
}

# ---------------------------------------------------------------------------
# Background window restore -> winmode.ps1 fullscreen
# ---------------------------------------------------------------------------

# schedule_window_restore <window-title-pattern> — WSLg maps the host
# window minimized, so this backgrounds a retry loop that un-minimizes,
# positions and foregrounds it, then hands off to winmode.ps1 for
# borderless fullscreen.
#
# The pattern argument names the toplevel each compositor's Wayland
# backend creates — "aquamarine - WAYLAND-1" for Hyprland, "wlroots -
# WL-1" for sway (wlroots numbers its outputs WL-<n>; WAYLAND-<n> is
# aquamarine's convention) — and is what appears in the dry-run ACTION
# line.
#
# It is also passed through to both .ps1 scripts as -TitlePattern, which
# is what makes it more than documentation. Both default to the
# aquamarine pattern when the argument is omitted, so the value the
# Hyprland launcher passes here is byte-identical to what those scripts
# would have used on their own — but they are separately installed files
# (docs/install-wsl.md step 5), so a half-upgraded WSLDESK_HOME with an
# older restore-window.ps1/winmode.ps1 next to a newer wsl-common.sh will
# have PowerShell reject the unknown parameter. Install them together.
schedule_window_restore() {
  local title_pattern="$1"

  if is_dry_run; then
    announce_action "background retry loop (up to ${WINDOW_RESTORE_MAX_ATTEMPTS}x, ${WINDOW_RESTORE_RETRY_INTERVAL}s apart): restore-window.ps1 (find '${title_pattern}', SW_RESTORE, position, foreground), then winmode.ps1 fullscreen"
    return 0
  fi

  if ! command -v powershell.exe >/dev/null 2>&1; then
    log "powershell.exe not found — skipping window restore/fullscreen (the compositor will still start; its window may stay minimized)"
    return 0
  fi

  # Backgrounded and disowned so it survives the launcher's final exec:
  # exec replaces only this process's own image, it never touches
  # already-forked children, but disown keeps this shell's job control
  # from waiting on it.
  (
    attempt=0
    while [[ "${attempt}" -lt "${WINDOW_RESTORE_MAX_ATTEMPTS}" ]]; do
      if invoke_powershell_ps1 "${RESTORE_WINDOW_PS1}" -TitlePattern "${title_pattern}" >/dev/null 2>&1; then
        if [[ -f "${WINMODE_PS1}" ]]; then
          invoke_powershell_ps1 "${WINMODE_PS1}" fullscreen -TitlePattern "${title_pattern}" >/dev/null 2>&1 || true
        fi
        exit 0
      fi
      attempt=$((attempt + 1))
      sleep "${WINDOW_RESTORE_RETRY_INTERVAL}"
    done
  ) &
  disown
}
