#!/usr/bin/env bash
# Deviation from global-constraints.md's `set -euo pipefail` default: like
# tests/launcher-dryrun.sh, tests/launcher-sway-dryrun.sh and
# tools/parity-rig/e2e.sh, this script runs many independent assertions and
# keeps going past individual failures so the summary at the end is complete —
# `-e` would abort the whole battery at the first FAIL.
set -uo pipefail

# launcher-x11shim-dryrun.sh — the x11shim sibling of the other two launcher
# suites: exercises integration/launcher/xwayland-wsl's dry-run contract
# (WSLDESK_DRY_RUN=1: one `EXPORT name=value` line per env var it would set,
# one `ACTION <desc>` line per side effect, nothing side-effectful happens,
# exit 0), per Task 3 of
# docs/superpowers/plans/2026-08-12-x11shim-adapter-v1.md as amended by the
# free-display-scan ruling in that plan's ledger.
#
# WHAT IS ACTUALLY BEING PROTECTED HERE, in order of how badly it fails when
# it breaks:
#
#   1. THE DISPLAY SCAN. Getting this wrong does not throw an error — it
#      silently STEALS the display of the X server the user's Wayland session
#      already runs, orphaning it (measured, task2-evidence/60-). Sections 2-4
#      drive the scan through fixtures: a fake /proc/net/unix and a fake
#      /tmp/.X11-unix, wired in through the launcher's own
#      WSLDESK_TEST_PROC_NET_UNIX / WSLDESK_TEST_X11DIR hooks, so the answer
#      is deterministic on any machine and every one of the three probes gets
#      exercised on its own.
#   2. THE ARGV. `-shm` missing, `-rootful` present or `-fullscreen` back
#      instead of `-geometry` are all invisible until a real WSLg box. The
#      normal case asserts the WHOLE argv string, exactly.
#   3. THE WINDOW RULE. A rule string the compositor rejects is invisible too
#      — Hyprland answers a bad `windowrule` with a message and exit code 0.
#      The exact v3 string is asserted, and the two syntaxes that do NOT work
#      on the shipped compositor are asserted absent.
#
# Sections 8 and 9 are NOT dry runs despite this file's name, for the reason
# the sway suite gives about its own sections 6-7: they share every piece of
# the isolation machinery here, and the guard they check (refuse-to-run-
# ourselves) is a precondition failure that fires identically in both modes.
# Nothing in them starts an X server: the guard runs before the scan, before
# the cookie and before any spawn, and each of them also points
# WSLDESK_TEST_XWAYLAND at a path that does not exist, so a regression that
# got past the guard would fail to exec rather than leave a real server
# behind.
#
# Every invocation runs the launcher under `env -i` with a minimal fixed PATH,
# a fresh scratch HOME and a fresh scratch XDG_RUNTIME_DIR (never the real
# ones), and the scan pointed at fixtures — this is what makes the mocked
# environment isolated rather than merely assumed to be, and the final section
# verifies the real /tmp/.X11-unix was not touched by any of it.

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/.." >/dev/null 2>&1 && pwd)"
LAUNCHER="${REPO_ROOT}/integration/launcher/xwayland-wsl"
COMMON_SH="${REPO_ROOT}/integration/launcher/wsl-common.sh"

# What the launcher ships as defaults. Asserted, not re-derived from the
# launcher: a test that reads its expectations out of the file under test
# cannot notice that file changing.
DEFAULT_XWAYLAND="/usr/bin/Xwayland"
DEFAULT_GEOMETRY="1280x720"
WINDOW_RULE='match:class ^(org\.freedesktop\.Xwayland)$, fullscreen 1'

log() { echo "[launcher-x11shim-dryrun] $*" >&2; }
err() { echo "[launcher-x11shim-dryrun] $*" >&2; }

# ---------------------------------------------------------------------------
# Result tracking (same shape as the other two suites)
# ---------------------------------------------------------------------------

RESULT_NAMES=()
RESULT_STATUS=()
RESULT_EVIDENCE=()
OVERALL_RC=0

record() {
  local status="$1" name="$2" evidence="$3"
  RESULT_NAMES+=("${name}")
  RESULT_STATUS+=("${status}")
  RESULT_EVIDENCE+=("${evidence}")
  case "${status}" in
    PASS) log "PASS: ${name} — ${evidence}" ;;
    SKIP) log "SKIP: ${name} — ${evidence}" ;;
    *)
      err "FAIL: ${name} — ${evidence}"
      OVERALL_RC=1
      ;;
  esac
}

print_summary() {
  echo >&2
  echo "================= launcher-x11shim-dryrun.sh summary =================" >&2
  local i pass_n=0 fail_n=0 skip_n=0
  for i in "${!RESULT_NAMES[@]}"; do
    printf '%-62s %-5s %s\n' "${RESULT_NAMES[$i]}" "${RESULT_STATUS[$i]}" "${RESULT_EVIDENCE[$i]}" >&2
    case "${RESULT_STATUS[$i]}" in
      PASS) pass_n=$((pass_n + 1)) ;;
      SKIP) skip_n=$((skip_n + 1)) ;;
      *) fail_n=$((fail_n + 1)) ;;
    esac
  done
  echo "======================================================================" >&2
  if [[ "${OVERALL_RC}" -eq 0 ]]; then
    log "ALL CHECKS PASSED (${pass_n} passed, ${skip_n} skipped)"
  else
    err "SOME CHECKS FAILED (${pass_n} passed, ${fail_n} failed, ${skip_n} skipped)"
  fi
}

# ---------------------------------------------------------------------------
# Fixtures + isolated invocation
# ---------------------------------------------------------------------------

SCRATCH_BASE="$(mktemp -d)"
# shellcheck disable=SC2317  # only called via the trap below; false positive
# on this script's size (same class as env.sh's disable).
cleanup() { rm -rf -- "${SCRATCH_BASE}"; }
trap cleanup EXIT

# A stub `hyprctl`, so the window-rule branch is exercised deterministically
# on any machine rather than only where hyprctl happens to be installed. It is
# never actually run: the dry-run contract announces the call instead of
# making it, and only `command -v hyprctl` has to succeed.
STUB_BIN="${SCRATCH_BASE}/stub-bin"
mkdir -p -- "${STUB_BIN}"
cat >"${STUB_BIN}/hyprctl" <<'EOF'
#!/usr/bin/env bash
echo "STUB-HYPRCTL-RAN $*"
exit 0
EOF
chmod +x -- "${STUB_BIN}/hyprctl"

# make_fixture <label> <spec> ... — builds a scratch X11 socket directory and
# a scratch /proc/net/unix, and echoes nothing; the caller passes the paths in
# via run_launcher. Specs, each naming ONE display number as busy in ONE way,
# so a test can isolate a single probe:
#
#   abstract:N   an abstract socket @<dir>/X<N> in /proc/net/unix — the
#                load-bearing probe: nothing on the filesystem shows it
#   bound:N      a pathname socket <dir>/X<N> in /proc/net/unix with NO
#                directory entry — the orphaned-server case a takeover leaves
#                behind
#   bound_:N     a pathname socket <dir>/X<N>_ in /proc/net/unix — the second
#                socket a rootless Xwayland listens on
#   file:N       a socket FILE at <dir>/X<N> with no /proc entry — a stale
#                leftover, and still not ours to reuse
#   file_:N      a socket file at <dir>/X<N>_
#   lock:N       a lock file at <parent>/.X<N>-lock — the weakest signal
#                (nothing honours it), still avoided
FIXTURE_DIR=""
FIXTURE_PROC=""

make_fixture() {
  local label="$1"
  shift
  local base="${SCRATCH_BASE}/fx-${label}"
  FIXTURE_DIR="${base}/.X11-unix"
  FIXTURE_PROC="${base}/proc-net-unix"
  rm -rf -- "${base}"
  mkdir -p -- "${FIXTURE_DIR}"

  # Column layout copied from the real thing, so the launcher's awk is parsing
  # what it will parse in production:
  #   Num RefCount Protocol Flags Type St Inode Path
  echo "Num       RefCount Protocol Flags    Type St Inode Path" >"${FIXTURE_PROC}"

  local spec kind n inode=900000
  for spec in "$@"; do
    kind="${spec%%:*}"
    n="${spec##*:}"
    inode=$((inode + 1))
    case "${kind}" in
      abstract) echo "0000000000000000: 00000002 00000000 00010000 0001 01 ${inode} @${FIXTURE_DIR}/X${n}" >>"${FIXTURE_PROC}" ;;
      bound) echo "0000000000000000: 00000002 00000000 00010000 0001 01 ${inode} ${FIXTURE_DIR}/X${n}" >>"${FIXTURE_PROC}" ;;
      bound_) echo "0000000000000000: 00000002 00000000 00010000 0001 01 ${inode} ${FIXTURE_DIR}/X${n}_" >>"${FIXTURE_PROC}" ;;
      file) : >"${FIXTURE_DIR}/X${n}" ;;
      file_) : >"${FIXTURE_DIR}/X${n}_" ;;
      lock) : >"${base}/.X${n}-lock" ;;
      *)
        err "make_fixture: unknown spec '${spec}'"
        exit 2
        ;;
    esac
  done
}

LAST_STDOUT=""
LAST_STDERR=""
LAST_EXIT=0
LAST_HOME=""
LAST_RUNTIME=""
FIXTURE_BEFORE=""

# snapshot_dir <dir> — every entry as name:inode:mtime, sorted. The same shape
# the real-/tmp/.X11-unix guard at the end of this file uses, and for the same
# reason: it catches a file created, replaced or removed, and unlike a
# `find -newer` comparison it does not quietly depend on two operations landing
# in different clock ticks.
snapshot_dir() {
  find "$1" -mindepth 1 -maxdepth 1 -printf '%f:%i:%T@\n' 2>/dev/null | sort || true
}

# run_launcher <label> [VAR=VAL ...] [-- <launcher args>] — runs the launcher
# under `env -i` with a minimal PATH (plus the stub bin), a fresh scratch HOME
# and XDG_RUNTIME_DIR unique to <label>, WSLDESK_DRY_RUN=1, and the scan
# pointed at whatever make_fixture last built. Captures stdout/stderr/exit.
run_launcher() {
  local label="$1"
  shift
  LAST_HOME="${SCRATCH_BASE}/${label}-home"
  LAST_RUNTIME="${SCRATCH_BASE}/${label}-run"
  mkdir -p -- "${LAST_HOME}" "${LAST_RUNTIME}"
  local out_file="${SCRATCH_BASE}/${label}.stdout"
  local err_file="${SCRATCH_BASE}/${label}.stderr"

  local -a envs=()
  while [[ $# -gt 0 && "$1" != "--" ]]; do
    envs+=("$1")
    shift
  done
  [[ "${1:-}" == "--" ]] && shift

  # Taken immediately before the launcher runs, so assert_no_side_effects
  # compares against the fixture as the launcher found it rather than against
  # a timestamp from whenever make_fixture happened to finish.
  FIXTURE_BEFORE="$(snapshot_dir "${FIXTURE_DIR}")"

  env -i \
    PATH="${STUB_BIN}:/usr/bin:/bin" \
    HOME="${LAST_HOME}" \
    USER="${USER:-tester}" \
    XDG_RUNTIME_DIR="${LAST_RUNTIME}" \
    WSLDESK_DRY_RUN=1 \
    WSLDESK_TEST_X11DIR="${FIXTURE_DIR}" \
    WSLDESK_TEST_PROC_NET_UNIX="${FIXTURE_PROC}" \
    "${envs[@]}" \
    "${LAUNCHER}" "$@" >"${out_file}" 2>"${err_file}"
  LAST_EXIT=$?

  LAST_STDOUT="$(cat -- "${out_file}")"
  LAST_STDERR="$(cat -- "${err_file}")"
}

# announced_auth_path — the cookie path out of the run's own output. The path
# carries the launcher's pid, so an "exact argv" assertion has to read it back
# rather than hardcode it; everything else in the line is still compared
# byte-for-byte.
announced_auth_path() {
  grep -oE "${LAST_RUNTIME}/wsl-desktop-x11shim-[0-9]+\.auth" <<<"${LAST_STDOUT}" | head -1
}

# assert_took_display <label> <n> — the scan's answer, from the two places it
# has to agree: the exported DISPLAY and the argv.
assert_took_display() {
  local label="$1" n="$2"
  if grep -qxF "EXPORT DISPLAY=:${n}" <<<"${LAST_STDOUT}"; then
    record PASS "${label}: took :${n}" "EXPORT DISPLAY=:${n}"
  else
    record FAIL "${label}: took :${n}" "stdout=${LAST_STDOUT}"
  fi
  if grep -qE "^ACTION spawn \S+ :${n} " <<<"${LAST_STDOUT}"; then
    record PASS "${label}: argv asks the server for :${n} explicitly, as its first argument" "ACTION spawn ... :${n} ..."
  else
    record FAIL "${label}: argv asks the server for :${n} explicitly, as its first argument" "stdout=${LAST_STDOUT}"
  fi
}

# assert_no_side_effects <label> — the dry-run contract's central promise, in
# the two places this launcher could break it.
assert_no_side_effects() {
  local label="$1" leftovers sockets
  leftovers="$(find "${LAST_RUNTIME}" -maxdepth 1 -name 'wsl-desktop-x11shim-*' -printf '%f ' 2>/dev/null || true)"
  if [[ -z "${leftovers}" ]]; then
    record PASS "${label}: dry run wrote no auth cookie" "nothing matching wsl-desktop-x11shim-* in the scratch XDG_RUNTIME_DIR"
  else
    record FAIL "${label}: dry run wrote no auth cookie" "found: ${leftovers}"
  fi
  sockets="$(snapshot_dir "${FIXTURE_DIR}")"
  if [[ "${sockets}" == "${FIXTURE_BEFORE}" ]]; then
    record PASS "${label}: dry run left the socket dir untouched" "name, inode and mtime identical before/after the run"
  else
    record FAIL "${label}: dry run left the socket dir untouched" "before: ${FIXTURE_BEFORE} after: ${sockets}"
  fi
}

# ---------------------------------------------------------------------------
# Safety net: whatever the isolation above does or does not achieve, this
# suite must not disturb the real X11 socket directory — it holds this
# machine's LIVE X0 (and gdm's X1024/X1025).
# ---------------------------------------------------------------------------

REAL_X11_DIR="/tmp/.X11-unix"
REAL_X11_BEFORE="$(find "${REAL_X11_DIR}" -mindepth 1 -maxdepth 1 -printf '%f:%i:%T@\n' 2>/dev/null | sort || true)"

# ---------------------------------------------------------------------------
# 1. Refusals — every one of them fires in dry-run mode too, because an
# environment that cannot support a session is a precondition failure, not a
# side effect being simulated.
# ---------------------------------------------------------------------------

test_refuse_without_wayland_display() {
  make_fixture "no-wl"
  run_launcher "refuse-no-wayland-display"

  if [[ "${LAST_EXIT}" -ne 0 ]]; then
    record PASS "refuse: nonzero exit without WAYLAND_DISPLAY" "exit=${LAST_EXIT}"
  else
    record FAIL "refuse: nonzero exit without WAYLAND_DISPLAY" "expected nonzero exit, got 0"
  fi

  if grep -q "WAYLAND_DISPLAY is not set" <<<"${LAST_STDERR}"; then
    record PASS "refuse: clear error message" "stderr mentions WAYLAND_DISPLAY"
  else
    record FAIL "refuse: clear error message" "stderr was: ${LAST_STDERR}"
  fi

  if grep -q "^\[xwayland-wsl\] " <<<"${LAST_STDERR}"; then
    record PASS "refuse: diagnostics are tagged [xwayland-wsl]" "wsl-common.sh honored WSLDESK_LOG_TAG"
  else
    record FAIL "refuse: diagnostics are tagged [xwayland-wsl]" "stderr was: ${LAST_STDERR}"
  fi

  if [[ -z "${LAST_STDOUT}" ]]; then
    record PASS "refuse: no EXPORT/ACTION lines on refusal" "stdout empty"
  else
    record FAIL "refuse: no EXPORT/ACTION lines on refusal" "stdout was: ${LAST_STDOUT}"
  fi
}

test_refuse_without_xdg_runtime_dir() {
  make_fixture "no-runtime"
  local out rc
  out="$(env -i PATH="/usr/bin:/bin" HOME="${SCRATCH_BASE}/no-runtime-home" USER="${USER:-tester}" \
    WSLDESK_DRY_RUN=1 WAYLAND_DISPLAY=wayland-0 \
    WSLDESK_TEST_X11DIR="${FIXTURE_DIR}" WSLDESK_TEST_PROC_NET_UNIX="${FIXTURE_PROC}" \
    "${LAUNCHER}" 2>&1)"
  rc=$?

  if [[ "${rc}" -ne 0 ]] && grep -q "XDG_RUNTIME_DIR is not set" <<<"${out}"; then
    record PASS "refuse: no XDG_RUNTIME_DIR (nowhere private for the cookie)" "exit=${rc}, message names the variable"
  else
    record FAIL "refuse: no XDG_RUNTIME_DIR (nowhere private for the cookie)" "exit=${rc} output=${out}"
  fi
  if ! grep -q "^ACTION " <<<"${out}"; then
    record PASS "refuse: no XDG_RUNTIME_DIR announces nothing" "no ACTION line"
  else
    record FAIL "refuse: no XDG_RUNTIME_DIR announces nothing" "output=${out}"
  fi
}

test_refuse_malformed_geometry() {
  make_fixture "bad-geom"
  # A refresh rate is the tempting mistake: WSLDESK_MODE takes WxH@Hz, and
  # Xwayland's -geometry does not.
  run_launcher "bad-geom" WAYLAND_DISPLAY=wayland-0 WSLDESK_X11_GEOMETRY=1920x1080@60

  if [[ "${LAST_EXIT}" -ne 0 ]]; then
    record PASS "refuse: malformed WSLDESK_X11_GEOMETRY" "exit=${LAST_EXIT}"
  else
    record FAIL "refuse: malformed WSLDESK_X11_GEOMETRY" "expected nonzero exit, got 0"
  fi
  if grep -q "is not in WxH form" <<<"${LAST_STDERR}"; then
    record PASS "refuse: malformed geometry names the expected form" "stderr says WxH"
  else
    record FAIL "refuse: malformed geometry names the expected form" "stderr=${LAST_STDERR}"
  fi
}

test_refuse_unreadable_proc_net_unix() {
  make_fixture "no-proc"
  # The abstract-socket probe is the only signal that reliably distinguishes a
  # live server from a leftover file. Without it, guessing is how the takeover
  # happens — so this must refuse rather than degrade to the weak checks.
  run_launcher "no-proc" WAYLAND_DISPLAY=wayland-0 WSLDESK_TEST_PROC_NET_UNIX="${SCRATCH_BASE}/definitely-not-here"

  if [[ "${LAST_EXIT}" -ne 0 ]]; then
    record PASS "refuse: unreadable /proc/net/unix (no abstract-socket probe)" "exit=${LAST_EXIT}"
  else
    record FAIL "refuse: unreadable /proc/net/unix (no abstract-socket probe)" "expected nonzero exit, got 0 — it scanned on the weak signals alone"
  fi
  if grep -q "abstract-socket probe cannot run" <<<"${LAST_STDERR}" && grep -q "Refusing to guess" <<<"${LAST_STDERR}"; then
    record PASS "refuse: unreadable /proc/net/unix says why" "stderr explains the probe and refuses to guess"
  else
    record FAIL "refuse: unreadable /proc/net/unix says why" "stderr=${LAST_STDERR}"
  fi
}

test_refuse_no_free_display() {
  local -a specs=()
  local i
  for ((i = 0; i <= 32; i++)); do specs+=("abstract:${i}"); done
  make_fixture "all-taken" "${specs[@]}"
  run_launcher "all-taken" WAYLAND_DISPLAY=wayland-0

  if [[ "${LAST_EXIT}" -ne 0 ]]; then
    record PASS "refuse: no free display in :0-:32" "exit=${LAST_EXIT}"
  else
    record FAIL "refuse: no free display in :0-:32" "expected nonzero exit, got 0 — it picked a number something else is serving"
  fi
  if grep -q "no free X display number" <<<"${LAST_STDERR}"; then
    record PASS "refuse: no free display says so plainly" "stderr names the exhausted range"
  else
    record FAIL "refuse: no free display says so plainly" "stderr=${LAST_STDERR}"
  fi
}

test_refuse_nesting() {
  make_fixture "nesting" abstract:0
  run_launcher "nesting" WAYLAND_DISPLAY=wayland-0 DISPLAY=:7 \
    XAUTHORITY="${SCRATCH_BASE}/nesting-run/wsl-desktop-x11shim-4242.auth"

  if [[ "${LAST_EXIT}" -ne 0 ]]; then
    record PASS "refuse: nesting inside a session this launcher started" "exit=${LAST_EXIT}"
  else
    record FAIL "refuse: nesting inside a session this launcher started" "expected nonzero exit, got 0"
  fi
  if grep -q "stack a second rootful X server" <<<"${LAST_STDERR}"; then
    record PASS "refuse: nesting says what would have happened" "stderr explains the stacking"
  else
    record FAIL "refuse: nesting says what would have happened" "stderr=${LAST_STDERR}"
  fi
}

test_ordinary_display_is_not_a_refusal() {
  # The plan's original step 2 would have refused ANY live DISPLAY. Under the
  # no-takeover ruling that is every normal WSLg session, so what must happen
  # instead is: run, take a free number, and SAY that the existing display was
  # left alone.
  make_fixture "existing-display" abstract:0 bound:1
  run_launcher "existing-display" WAYLAND_DISPLAY=wayland-0 DISPLAY=:1

  if [[ "${LAST_EXIT}" -eq 0 ]]; then
    record PASS "a pre-existing DISPLAY is not a refusal" "exit=0"
  else
    record FAIL "a pre-existing DISPLAY is not a refusal" "exit=${LAST_EXIT} stderr=${LAST_STDERR}"
  fi
  assert_took_display "existing DISPLAY" 2
  if grep -q "your session's own X11 is untouched: DISPLAY=:1" <<<"${LAST_STDERR}"; then
    record PASS "a pre-existing DISPLAY is reported as untouched" "stderr names DISPLAY=:1 and says it is untouched"
  else
    record FAIL "a pre-existing DISPLAY is reported as untouched" "stderr=${LAST_STDERR}"
  fi
}

# ---------------------------------------------------------------------------
# 2. The normal run: the whole argv, the two exports, and nothing else
# ---------------------------------------------------------------------------

test_normal_run() {
  # :0 held by an abstract socket (WSLg's own, in the real world), :1 by a
  # rootless Xwayland's pathname pair — so :2 is the first free number.
  make_fixture "normal" abstract:0 bound:0 bound:1 bound_:1 file:1
  run_launcher "normal" WAYLAND_DISPLAY=wayland-0

  if [[ "${LAST_EXIT}" -eq 0 ]]; then
    record PASS "normal: exits 0" "exit=${LAST_EXIT}"
  else
    record FAIL "normal: exits 0" "exit=${LAST_EXIT} stderr=${LAST_STDERR}"
  fi

  assert_took_display "normal" 2

  local auth
  auth="$(announced_auth_path)"
  if [[ -n "${auth}" ]]; then
    record PASS "normal: the cookie lives under XDG_RUNTIME_DIR, one per run" "${auth}"
  else
    record FAIL "normal: the cookie lives under XDG_RUNTIME_DIR, one per run" "no wsl-desktop-x11shim-<pid>.auth path in stdout: ${LAST_STDOUT}"
    return
  fi

  # THE ARGV, byte for byte. Everything about this line is load-bearing: the
  # explicit :2 first (no -displayfd display picking), -displayfd kept as the
  # readiness barrier, -shm (the whole thesis), -noreset, -geometry rather
  # than -fullscreen, and our own per-run -auth (the identity discriminator).
  local expected="ACTION spawn ${DEFAULT_XWAYLAND} :2 -displayfd 1 -shm -noreset -geometry ${DEFAULT_GEOMETRY} -auth ${auth}"
  if grep -qxF "${expected}" <<<"${LAST_STDOUT}"; then
    record PASS "normal: EXACT argv" "${expected}"
  else
    record FAIL "normal: EXACT argv" "expected '${expected}', stdout=${LAST_STDOUT}"
  fi

  # ...and the individual flags again, so a failure says WHICH part broke
  # rather than just that a long string differs. These are the three the
  # plan's mutation law names.
  local spawn_line
  spawn_line="$(grep -m1 '^ACTION spawn ' <<<"${LAST_STDOUT}")"
  if grep -qE ' -shm( |$)' <<<"${spawn_line}"; then
    record PASS "normal: argv carries -shm" "present"
  else
    record FAIL "normal: argv carries -shm" "line=${spawn_line} — without it Xwayland takes the glamor path that dies on WSLg's vgem main device"
  fi
  if grep -qE ' -rootful( |$)' <<<"${spawn_line}"; then
    record FAIL "normal: argv carries no -rootful" "line=${spawn_line} — -rootful is not a flag; Xwayland exits 1 on it. Rootful is the ABSENCE of -rootless"
  else
    record PASS "normal: argv carries no -rootful" "absent"
  fi
  if grep -qE ' -rootless( |$)' <<<"${spawn_line}"; then
    record FAIL "normal: argv carries no -rootless" "line=${spawn_line} — rootless is the opposite of this whole family"
  else
    record PASS "normal: argv carries no -rootless" "absent"
  fi
  if grep -qE " -geometry ${DEFAULT_GEOMETRY}( |$)" <<<"${spawn_line}"; then
    record PASS "normal: argv uses -geometry, with the default size" "-geometry ${DEFAULT_GEOMETRY}"
  else
    record FAIL "normal: argv uses -geometry, with the default size" "line=${spawn_line}"
  fi
  if grep -qE ' -fullscreen( |$)' <<<"${spawn_line}"; then
    record FAIL "normal: argv never uses -fullscreen" "line=${spawn_line} — -fullscreen pins the X screen at 640x480 and viewport-stretches it, and its fullscreen:2 state makes a fullscreen rule toggle it OFF (task2-evidence/71-caseE-*)"
  else
    record PASS "normal: argv never uses -fullscreen" "absent"
  fi
  if grep -qE ' -ac( |$)| -glamor( |$)' <<<"${spawn_line}"; then
    record FAIL "normal: argv carries neither -ac nor -glamor" "line=${spawn_line}"
  else
    record PASS "normal: argv carries neither -ac nor -glamor" "absent"
  fi
  if grep -qE ' -displayfd 1( |$)' <<<"${spawn_line}"; then
    record PASS "normal: -displayfd kept as the readiness barrier" "present alongside the explicit :2"
  else
    record FAIL "normal: -displayfd kept as the readiness barrier" "line=${spawn_line}"
  fi

  # Exactly two exports, and they are X11's own names.
  local export_count
  export_count="$(grep -c '^EXPORT ' <<<"${LAST_STDOUT}" || true)"
  if [[ "${export_count}" -eq 2 ]]; then
    record PASS "normal: exactly 2 EXPORT lines" "count=${export_count}"
  else
    record FAIL "normal: exactly 2 EXPORT lines" "count=${export_count}, stdout=${LAST_STDOUT}"
  fi
  if grep -qxF "EXPORT XAUTHORITY=${auth}" <<<"${LAST_STDOUT}"; then
    record PASS "normal: EXPORT XAUTHORITY=<this run's cookie>" "present"
  else
    record FAIL "normal: EXPORT XAUTHORITY=<this run's cookie>" "stdout=${LAST_STDOUT}"
  fi

  # The spec violation this family could commit: it runs INSIDE a Hyprland
  # session, so leaking one of that adapter's variables would be easy and
  # invisible. Checked as prefixes so a variable nobody has invented yet is
  # caught too, then named individually so a rename cannot quietly leave the
  # prefix check standing alone.
  local leaked_prefix
  leaked_prefix="$(grep -E '^EXPORT (AQ_|HYPRLAND_|WLR_)' <<<"${LAST_STDOUT}" || true)"
  if [[ -z "${leaked_prefix}" ]]; then
    record PASS "normal: no EXPORT AQ_*/HYPRLAND_*/WLR_* leakage" "no line matches ^EXPORT (AQ_|HYPRLAND_|WLR_)"
  else
    record FAIL "normal: no EXPORT AQ_*/HYPRLAND_*/WLR_* leakage" "found: ${leaked_prefix}"
  fi
  local other_vars=(AQ_NO_KMS_REQUIREMENT AQ_DRM_DEVICES AQ_WAYLAND_MODE HYPRLAND_FORCE_SOFTWARE HYPRLAND_EGL_PREFER_GBM HYPRLAND_IMPLICIT_FINISH HYPRLAND_INSTANCE_SIGNATURE MESA_LOADER_DRIVER_OVERRIDE GALLIUM_DRIVER WLR_BACKENDS WLR_RENDERER LD_LIBRARY_PATH LIBGL_ALWAYS_SOFTWARE)
  local leaked="" v
  for v in "${other_vars[@]}"; do
    grep -q "^EXPORT ${v}=" <<<"${LAST_STDOUT}" && leaked="${leaked}${v} "
  done
  if [[ -z "${leaked}" ]]; then
    record PASS "normal: none of the other families' vars are exported" "none of: ${other_vars[*]}"
  else
    record FAIL "normal: none of the other families' vars are exported" "found: ${leaked}"
  fi

  # No sudo on this path at all — this launcher needs no privilege of any kind.
  if grep -qF 'sudo' <<<"${LAST_STDOUT}"; then
    record FAIL "normal: no sudo ACTION lines" "found: $(grep -F sudo <<<"${LAST_STDOUT}")"
  else
    record PASS "normal: no sudo ACTION lines" "no ACTION mentions sudo"
  fi

  # The build prefix must never appear: a stock Xwayland loading this repo's
  # libraries is the LD_LIBRARY_PATH trap Task 2 documented.
  if grep -qF 'build/prefix' <<<"${LAST_STDOUT}${LAST_STDERR}"; then
    record FAIL "normal: no build/prefix path leaks into the launcher's output" "found: $(grep -F 'build/prefix' <<<"${LAST_STDOUT}${LAST_STDERR}")"
  else
    record PASS "normal: no build/prefix path leaks into the launcher's output" "absent from stdout and stderr"
  fi

  # The scan has to SAY what it did (ruling: no silent numbers).
  if grep -q "display scan: :0 taken" <<<"${LAST_STDERR}" && grep -q ":2 free — taking :2" <<<"${LAST_STDERR}"; then
    record PASS "normal: the scan prints the whole trail, not just its answer" "stderr shows every number it rejected and why"
  else
    record FAIL "normal: the scan prints the whole trail, not just its answer" "stderr=${LAST_STDERR}"
  fi

  assert_no_side_effects "normal"
}

# ---------------------------------------------------------------------------
# 3. The scan, one probe at a time. Each of these is a display number that
# LOOKS free to two of the three checks.
# ---------------------------------------------------------------------------

test_scan_abstract_only() {
  # The load-bearing case: :1 has an abstract socket and NOTHING on the
  # filesystem — no socket file, no lock. This is exactly what a live X server
  # that protects its display looks like (measured: this machine's own :0), and
  # a scan that only stats /tmp would take :1 and orphan it.
  make_fixture "abstract-only" abstract:0 abstract:1
  run_launcher "abstract-only" WAYLAND_DISPLAY=wayland-0

  assert_took_display "abstract-only" 2
  if grep -q ":1 taken (abstract-socket)" <<<"${LAST_STDERR}"; then
    record PASS "scan: an abstract socket alone marks a display taken" "the trail names the abstract socket as the reason for :1"
  else
    record FAIL "scan: an abstract socket alone marks a display taken" "stderr=${LAST_STDERR}"
  fi
}

test_scan_reason_names_the_abstract_socket_when_there_is_one() {
  # A live X server normally holds BOTH sockets on its number, and
  # /proc/net/unix lists them in kernel order — this machine's own :0 lists
  # the pathname one first. Whichever comes first, the trail must name the
  # abstract socket, because that is the one that actually protects the
  # display. Both orderings are checked, so this cannot pass by luck.
  make_fixture "both-order-a" bound:0 abstract:0
  run_launcher "both-order-a" WAYLAND_DISPLAY=wayland-0
  if grep -q ":0 taken (abstract-socket)" <<<"${LAST_STDERR}"; then
    record PASS "scan: names the abstract socket when a display has both (pathname listed first)" "trail says abstract-socket, not the pathname socket beside it"
  else
    record FAIL "scan: names the abstract socket when a display has both (pathname listed first)" "stderr=${LAST_STDERR}"
  fi

  make_fixture "both-order-b" abstract:0 bound:0
  run_launcher "both-order-b" WAYLAND_DISPLAY=wayland-0
  if grep -q ":0 taken (abstract-socket)" <<<"${LAST_STDERR}"; then
    record PASS "scan: names the abstract socket when a display has both (abstract listed first)" "trail says abstract-socket in either /proc ordering"
  else
    record FAIL "scan: names the abstract socket when a display has both (abstract listed first)" "stderr=${LAST_STDERR}"
  fi
}

test_scan_orphaned_bind() {
  # A pathname socket bound in /proc/net/unix whose directory entry is GONE:
  # the displaced server after somebody else's takeover. Still listening, still
  # not ours to land on.
  make_fixture "orphan" abstract:0 bound:1
  run_launcher "orphan" WAYLAND_DISPLAY=wayland-0

  assert_took_display "orphaned bind" 2
  if grep -q ":1 taken (listening-pathname-socket)" <<<"${LAST_STDERR}"; then
    record PASS "scan: a bind with no directory entry still marks a display taken" "trail names the listening pathname socket"
  else
    record FAIL "scan: a bind with no directory entry still marks a display taken" "stderr=${LAST_STDERR}"
  fi
}

test_scan_second_socket() {
  # Hyprland's rootless Xwayland listens on X<N>_ as well as X<N> — a scan
  # that only knows about X<N> would think the number was free the moment the
  # main socket file was missing.
  make_fixture "underscore" abstract:0 file_:1
  run_launcher "underscore" WAYLAND_DISPLAY=wayland-0

  assert_took_display "second socket X<N>_" 2
  if grep -qE ":1 taken \(socket file .*/X1_\)" <<<"${LAST_STDERR}"; then
    record PASS "scan: the rootless X<N>_ socket marks a display taken" "trail names X1_"
  else
    record FAIL "scan: the rootless X<N>_ socket marks a display taken" "stderr=${LAST_STDERR}"
  fi
}

test_scan_second_socket_listening() {
  # The same X<N>_ socket as above, but LISTENING rather than a leftover file
  # — the shape a live rootless Xwayland actually has, visible only in
  # /proc/net/unix. It is the one case that needs the trailing underscore
  # stripped before the display number can be read at all, and without this
  # test that strip can be deleted with the suite staying green (the only
  # other fixture carrying a bound_ entry has :1 taken three other ways).
  make_fixture "underscore-proc" abstract:0 bound_:1
  run_launcher "underscore-proc" WAYLAND_DISPLAY=wayland-0

  assert_took_display "second socket X<N>_ in /proc" 2
  if grep -q ":1 taken (listening-pathname-socket)" <<<"${LAST_STDERR}"; then
    record PASS "scan: a LISTENING X<N>_ socket marks a display taken" "trail names the listening pathname socket for :1"
  else
    record FAIL "scan: a LISTENING X<N>_ socket marks a display taken" "stderr=${LAST_STDERR}"
  fi
}

test_scan_stale_file_and_lock() {
  # The two weak signals on their own. Neither proves a live server, and both
  # are still respected: being conservative here costs a display number, and
  # being wrong the other way costs somebody their session.
  make_fixture "weak" abstract:0 file:1 lock:2
  run_launcher "weak" WAYLAND_DISPLAY=wayland-0

  assert_took_display "weak signals" 3
  if grep -qE ":1 taken \(socket file .*/X1\)" <<<"${LAST_STDERR}" && grep -qE ":2 taken \(lock file .*/\.X2-lock\)" <<<"${LAST_STDERR}"; then
    record PASS "scan: a stale socket file and a lock file are both respected" "trail names both"
  else
    record FAIL "scan: a stale socket file and a lock file are both respected" "stderr=${LAST_STDERR}"
  fi
}

test_scan_takes_zero_when_free() {
  # Nothing is running: :0 is genuinely free and is what "lowest free" means.
  # This is also the control for every case above — it proves they skip
  # numbers because the fixtures say so, not because the scan starts at :1.
  make_fixture "empty"
  run_launcher "empty" WAYLAND_DISPLAY=wayland-0

  assert_took_display "nothing taken" 0
}

test_scan_takes_the_lowest_free_below_a_taken_one() {
  # :0 and :2 busy, :1 free — a free number BELOW a busy one. Every other
  # case in this section has its taken numbers running contiguously up from
  # :0, which a scan that simply jumped past the highest taken number would
  # satisfy just as well. This is the one that says "lowest free" and means
  # it, and it also pins that the scan STOPS at the first free number rather
  # than surveying the whole range.
  make_fixture "gap" abstract:0 abstract:2
  run_launcher "gap" WAYLAND_DISPLAY=wayland-0

  assert_took_display "a gap below a taken number" 1
  if grep -qF "display scan: :0 taken (abstract-socket), :1 free — taking :1" <<<"${LAST_STDERR}"; then
    record PASS "scan: takes the lowest free number, not the one after the highest taken" "the trail ends at :1 and never reaches the busy :2"
  else
    record FAIL "scan: takes the lowest free number, not the one after the highest taken" "stderr=${LAST_STDERR}"
  fi
}

test_scan_max_is_inclusive() {
  # :0-:31 busy leaves exactly one candidate, and it is the last number the
  # scan is allowed to consider. An off-by-one in the loop bound turns this
  # into a refusal — and the no-free-display refusal below cannot tell the
  # two apart, because it fills :0-:32 and would refuse either way.
  local -a specs=()
  local i
  for ((i = 0; i <= 31; i++)); do specs+=("abstract:${i}"); done
  make_fixture "scanmax" "${specs[@]}"
  run_launcher "scanmax" WAYLAND_DISPLAY=wayland-0

  assert_took_display "the last number in range" 32
}

# ---------------------------------------------------------------------------
# 4. Env overrides and the session command
# ---------------------------------------------------------------------------

test_geometry_override() {
  make_fixture "geom" abstract:0
  run_launcher "geom" WAYLAND_DISPLAY=wayland-0 WSLDESK_X11_GEOMETRY=1600x900

  if grep -qE '^ACTION spawn \S+ :1 -displayfd 1 -shm -noreset -geometry 1600x900 -auth ' <<<"${LAST_STDOUT}"; then
    record PASS "WSLDESK_X11_GEOMETRY: used verbatim, in -geometry's slot" "1600x900"
  else
    record FAIL "WSLDESK_X11_GEOMETRY: used verbatim, in -geometry's slot" "stdout=${LAST_STDOUT}"
  fi
  if grep -qF "${DEFAULT_GEOMETRY}" <<<"${LAST_STDOUT}"; then
    record FAIL "WSLDESK_X11_GEOMETRY: the default is not also present" "found ${DEFAULT_GEOMETRY} in: ${LAST_STDOUT}"
  else
    record PASS "WSLDESK_X11_GEOMETRY: the default is not also present" "no ${DEFAULT_GEOMETRY} anywhere in stdout"
  fi
}

test_session_from_env() {
  make_fixture "session-env" abstract:0
  run_launcher "session-env" WAYLAND_DISPLAY=wayland-0 WSLDESK_X11_SESSION='i3 --shmlog-size 0'

  # A command STRING needs a shell to parse it; that is the only reason
  # bash -c appears here, and the test says so out loud because the argv form
  # below deliberately does NOT get one.
  if grep -qxF "ACTION run the session command as a supervised child: bash -c i3 --shmlog-size 0" <<<"${LAST_STDOUT}"; then
    record PASS "WSLDESK_X11_SESSION: run through bash -c, supervised" "exact ACTION line matched"
  else
    record FAIL "WSLDESK_X11_SESSION: run through bash -c, supervised" "stdout=${LAST_STDOUT}"
  fi
  if grep -q "TERM the identity-checked X server" <<<"${LAST_STDOUT}"; then
    record PASS "WSLDESK_X11_SESSION: teardown on session exit is announced" "ACTION names the identity-checked TERM"
  else
    record FAIL "WSLDESK_X11_SESSION: teardown on session exit is announced" "stdout=${LAST_STDOUT}"
  fi
}

test_session_from_argv() {
  make_fixture "session-argv" abstract:0
  run_launcher "session-argv" WAYLAND_DISPLAY=wayland-0 -- xterm -geometry 80x24

  if grep -qxF "ACTION run the session command as a supervised child: xterm -geometry 80x24" <<<"${LAST_STDOUT}"; then
    record PASS "argv session: run directly, with no shell in between" "exact ACTION line matched"
  else
    record FAIL "argv session: run directly, with no shell in between" "stdout=${LAST_STDOUT}"
  fi
  if grep -q "^ACTION run the session command as a supervised child: bash -c" <<<"${LAST_STDOUT}"; then
    record FAIL "argv session: no shell is interposed" "an argv session was wrapped in bash -c: ${LAST_STDOUT}"
  else
    record PASS "argv session: no shell is interposed" "no bash -c on this path"
  fi
}

test_no_session() {
  make_fixture "no-session" abstract:0
  run_launcher "no-session" WAYLAND_DISPLAY=wayland-0

  if grep -qxF "ACTION no session command: leave the server up and print how to reach it" <<<"${LAST_STDOUT}"; then
    record PASS "no session: the bare server is announced, not an exec" "exact ACTION line matched"
  else
    record FAIL "no session: the bare server is announced, not an exec" "stdout=${LAST_STDOUT}"
  fi
  if grep -q "^ACTION exec" <<<"${LAST_STDOUT}"; then
    record FAIL "no session: nothing is exec'd on any path" "found an exec ACTION: ${LAST_STDOUT}"
  else
    record PASS "no session: nothing is exec'd on any path" "the session is supervised, never exec'd — an exec'd session cannot be followed by an identity-checked TERM"
  fi
}

# ---------------------------------------------------------------------------
# 5. The window rule
# ---------------------------------------------------------------------------

test_window_rule_under_hyprland() {
  make_fixture "rule" abstract:0
  run_launcher "rule" WAYLAND_DISPLAY=wayland-0 HYPRLAND_INSTANCE_SIGNATURE=sig_123

  # -i is not decoration: an ambient HYPRLAND_INSTANCE_SIGNATURE silently
  # redirects any hyprctl call that omits it (docs/traps.md #13).
  local expected="ACTION hyprctl -i sig_123 keyword windowrule ${WINDOW_RULE}"
  if grep -qxF "${expected}" <<<"${LAST_STDOUT}"; then
    record PASS "window rule: exact v3 rule string, with an explicit -i" "${expected}"
  else
    record FAIL "window rule: exact v3 rule string, with an explicit -i" "expected '${expected}', stdout=${LAST_STDOUT}"
  fi

  # Match on class, never title: the title embeds the runtime display number
  # (`Xwayland on :%s%s`), so a title rule matches nothing the moment the scan
  # picks a different number.
  if grep -qE '^ACTION hyprctl .*title:' <<<"${LAST_STDOUT}"; then
    record FAIL "window rule: matches on class, never title" "a title matcher appeared: ${LAST_STDOUT}"
  else
    record PASS "window rule: matches on class, never title" "no title matcher"
  fi

  # The two syntaxes that do NOT work on the compositor this project builds.
  # Hyprland 0.56.2 answers the old one-liner with "invalid field fullscreen:
  # missing a value", and the windowrulev2 KEYWORD with "windowrulev2 is
  # deprecated. Correct syntax can be found on the wiki." — both measured
  # against the live compositor in task3-evidence/15-windowrule-syntax.txt,
  # and hyprctl exits 0 for both, so nothing else would notice.
  if grep -qF 'windowrulev2' <<<"${LAST_STDOUT}"; then
    record FAIL "window rule: never windowrulev2" "Hyprland 0.56.2 answers windowrulev2 with 'windowrulev2 is deprecated' and still exits 0: ${LAST_STDOUT}"
  else
    record PASS "window rule: never windowrulev2" "absent"
  fi
  if grep -qE '^ACTION hyprctl .*keyword windowrule (fullscreen|float|maximize|pin),' <<<"${LAST_STDOUT}"; then
    record FAIL "window rule: not the pre-v3 '<effect>, <matchers>' one-liner" "0.56.2 rejects it with 'invalid field ...: missing a value': ${LAST_STDOUT}"
  else
    record PASS "window rule: not the pre-v3 '<effect>, <matchers>' one-liner" "the rule is in match:/effect pair form"
  fi

  # Registered BEFORE the server starts: Hyprland matches rules when a window
  # is mapped, so a rule applied afterwards would do nothing for our toplevel,
  # and the alternative (dispatching fullscreen at a live window) is a TOGGLE.
  local rule_line spawn_line
  rule_line="$(grep -n '^ACTION hyprctl ' <<<"${LAST_STDOUT}" | head -1 | cut -d: -f1)"
  spawn_line="$(grep -n '^ACTION spawn ' <<<"${LAST_STDOUT}" | head -1 | cut -d: -f1)"
  if [[ -n "${rule_line}" && -n "${spawn_line}" && "${rule_line}" -lt "${spawn_line}" ]]; then
    record PASS "window rule: registered before the server is spawned" "rule at line ${rule_line}, spawn at line ${spawn_line}"
  else
    record FAIL "window rule: registered before the server is spawned" "rule line '${rule_line}', spawn line '${spawn_line}' — a rule applied after the toplevel maps does nothing for it"
  fi

  # And nothing is dispatched at a live window, ever.
  if grep -qE '^ACTION hyprctl .*dispatch' <<<"${LAST_STDOUT}"; then
    record FAIL "window rule: no dispatch at a live window" "found a dispatch: ${LAST_STDOUT} — 'fullscreen' is a toggle, and against a window that is already fullscreen it turns it OFF"
  else
    record PASS "window rule: no dispatch at a live window" "keyword only"
  fi
}

test_window_rule_absent_without_hyprland() {
  make_fixture "no-rule" abstract:0
  run_launcher "no-rule" WAYLAND_DISPLAY=wayland-0

  if grep -q '^ACTION hyprctl' <<<"${LAST_STDOUT}"; then
    record FAIL "window rule: nothing announced without HYPRLAND_INSTANCE_SIGNATURE" "found: ${LAST_STDOUT}"
  else
    record PASS "window rule: nothing announced without HYPRLAND_INSTANCE_SIGNATURE" "no hyprctl ACTION"
  fi
  if grep -q "host is not Hyprland" <<<"${LAST_STDERR}"; then
    record PASS "window rule: says why it skipped the rule" "stderr explains the host is not Hyprland"
  else
    record FAIL "window rule: says why it skipped the rule" "stderr=${LAST_STDERR}"
  fi
  if [[ "${LAST_EXIT}" -eq 0 ]]; then
    record PASS "window rule: a non-Hyprland host is not an error" "exit=0 — the rule is advisory, the server is not"
  else
    record FAIL "window rule: a non-Hyprland host is not an error" "exit=${LAST_EXIT}"
  fi
}

# ---------------------------------------------------------------------------
# 6. The test hook, and the keymap step
# ---------------------------------------------------------------------------

test_xwayland_test_hook() {
  make_fixture "hook" abstract:0
  local stub="${SCRATCH_BASE}/stub-xwayland"
  : >"${stub}"
  chmod +x -- "${stub}"
  run_launcher "hook" WAYLAND_DISPLAY=wayland-0 WSLDESK_TEST_XWAYLAND="${stub}"

  if grep -qE "^ACTION spawn ${stub} :1 -displayfd 1 -shm " <<<"${LAST_STDOUT}"; then
    record PASS "WSLDESK_TEST_XWAYLAND: the announced binary is the hook's" "${stub}"
  else
    record FAIL "WSLDESK_TEST_XWAYLAND: the announced binary is the hook's" "stdout=${LAST_STDOUT}"
  fi
}

test_keymap_probe_announced() {
  make_fixture "keymap" abstract:0
  run_launcher "keymap" WAYLAND_DISPLAY=wayland-0

  # Probe FIRST, load only if the compositor did not supply the mapping —
  # nested Xwayland takes the compositor's keymap over wl_keyboard.keymap, and
  # overwriting a keymap that already arrived would be rude at best.
  if grep -qE '^ACTION probe :1 for <FK24> -> Super_L .*load .*/\.config/hypr/wsl-keymap\.xkb .*only if that mapping is missing' <<<"${LAST_STDOUT}"; then
    record PASS "keymap: probe announced before any load, with the conditional stated" "ACTION line matched"
  else
    record FAIL "keymap: probe announced before any load, with the conditional stated" "stdout=${LAST_STDOUT}"
  fi
}

# ---------------------------------------------------------------------------
# 7. Install shape: the launcher and wsl-common.sh install together
# ---------------------------------------------------------------------------

test_missing_wsl_common() {
  make_fixture "lonely" abstract:0
  local bindir="${SCRATCH_BASE}/lonely-bin"
  local home="${SCRATCH_BASE}/lonely-home"
  local rundir="${SCRATCH_BASE}/lonely-run"
  mkdir -p -- "${bindir}" "${home}" "${rundir}"
  cp -- "${LAUNCHER}" "${bindir}/xwayland-wsl"
  chmod +x -- "${bindir}/xwayland-wsl"

  local out rc
  out="$(env -i PATH="/usr/bin:/bin" HOME="${home}" USER="${USER:-tester}" XDG_RUNTIME_DIR="${rundir}" \
    WSLDESK_DRY_RUN=1 WAYLAND_DISPLAY=wayland-0 \
    WSLDESK_TEST_X11DIR="${FIXTURE_DIR}" WSLDESK_TEST_PROC_NET_UNIX="${FIXTURE_PROC}" \
    "${bindir}/xwayland-wsl" 2>&1)"
  rc=$?

  if [[ "${rc}" -ne 0 ]] && grep -qF "wsl-common.sh is not next to this launcher" <<<"${out}"; then
    record PASS "no wsl-common.sh next to it: refuses, and says so plainly" "exit=${rc}"
  else
    record FAIL "no wsl-common.sh next to it: refuses, and says so plainly" "exit=${rc} output=${out}"
  fi

  # The positive control: the same copy works once the shared file is beside
  # it — i.e. the launcher resolves it relative to ITS OWN path.
  cp -- "${COMMON_SH}" "${bindir}/wsl-common.sh"
  out="$(env -i PATH="/usr/bin:/bin" HOME="${home}" USER="${USER:-tester}" XDG_RUNTIME_DIR="${rundir}" \
    WSLDESK_DRY_RUN=1 WAYLAND_DISPLAY=wayland-0 \
    WSLDESK_TEST_X11DIR="${FIXTURE_DIR}" WSLDESK_TEST_PROC_NET_UNIX="${FIXTURE_PROC}" \
    "${bindir}/xwayland-wsl" 2>/dev/null)"
  rc=$?
  if [[ "${rc}" -eq 0 ]] && grep -q '^ACTION spawn ' <<<"${out}"; then
    record PASS "installed copy (launcher + wsl-common.sh) runs" "exit=${rc}, full dry run completed"
  else
    record FAIL "installed copy (launcher + wsl-common.sh) runs" "exit=${rc} output=${out}"
  fi
}

# ---------------------------------------------------------------------------
# 8. refuse_self_exec, the shared guard this launcher adds to wsl-common.sh
#
# Two ways to point this launcher at itself, and the nastier one is unique to
# this family: name it as its own SESSION COMMAND and every pass starts
# another X server before starting another copy of itself. The sway launcher's
# measured 2488 recursive passes in 15s (task-wave-evidence/) had no X servers
# in them.
#
# Both runs below are REAL (no WSLDESK_DRY_RUN) because the guard fires before
# the scan, the cookie and any spawn — and both are wrapped in `timeout` so a
# regression fails this suite instead of eating the machine, with the refusal
# COUNTED: exactly one is the proof it refused rather than recursed.
# ---------------------------------------------------------------------------

install_launcher_as() {
  local bindir="$1" name="$2"
  mkdir -p -- "${bindir}"
  cp -- "${LAUNCHER}" "${bindir}/${name}"
  cp -- "${COMMON_SH}" "${bindir}/wsl-common.sh"
  chmod +x -- "${bindir}/${name}"
}

test_self_exec_as_session_command() {
  make_fixture "selfexec" abstract:0
  local bindir="${SCRATCH_BASE}/selfexec-bin"
  local home="${SCRATCH_BASE}/selfexec-home"
  local rundir="${SCRATCH_BASE}/selfexec-run"
  mkdir -p -- "${home}" "${rundir}"
  install_launcher_as "${bindir}" "xwayland-wsl"

  local out rc
  out="$(timeout 20 env -i PATH="${bindir}:/usr/bin:/bin" HOME="${home}" USER="${USER:-tester}" \
    XDG_RUNTIME_DIR="${rundir}" WAYLAND_DISPLAY=wayland-0 \
    WSLDESK_TEST_X11DIR="${FIXTURE_DIR}" WSLDESK_TEST_PROC_NET_UNIX="${FIXTURE_PROC}" \
    WSLDESK_TEST_XWAYLAND="${SCRATCH_BASE}/no-such-xwayland" \
    WSLDESK_X11_SESSION="xwayland-wsl" \
    "${bindir}/xwayland-wsl" 2>&1)"
  rc=$?

  if [[ "${rc}" -eq 124 ]]; then
    record FAIL "self-exec (session command): refuses instead of recursing" "TIMED OUT — it is running itself over and over, starting an X server each pass"
    return
  fi
  if [[ "${rc}" -ne 0 ]]; then
    record PASS "self-exec (session command): refuses with a nonzero exit" "exit=${rc}"
  else
    record FAIL "self-exec (session command): refuses with a nonzero exit" "expected nonzero, got 0 — output=${out}"
  fi

  local refusals
  refusals="$(grep -cF "refusing to run" <<<"${out}" || true)"
  if [[ "${refusals}" -eq 1 ]]; then
    record PASS "self-exec (session command): refused exactly once (no recursion)" "1 refusal in the whole transcript"
  else
    record FAIL "self-exec (session command): refused exactly once (no recursion)" "counted ${refusals} — output=${out}"
  fi

  if grep -q "as the session command" <<<"${out}"; then
    record PASS "self-exec (session command): the refusal names how it was about to be used" "message says 'as the session command'"
  else
    record FAIL "self-exec (session command): the refusal names how it was about to be used" "output=${out}"
  fi

  # The guard has to fire BEFORE anything is created, or a "refusal" still
  # leaves a cookie and possibly a server behind.
  local leftovers
  leftovers="$(find "${rundir}" -maxdepth 1 -name 'wsl-desktop-x11shim-*' -printf '%f ' 2>/dev/null || true)"
  if [[ -z "${leftovers}" ]]; then
    record PASS "self-exec (session command): refused before anything was created" "no cookie in the scratch XDG_RUNTIME_DIR"
  else
    record FAIL "self-exec (session command): refused before anything was created" "found: ${leftovers}"
  fi
}

test_self_exec_as_xwayland() {
  make_fixture "selfexec-x" abstract:0
  local bindir="${SCRATCH_BASE}/selfexec-x-bin"
  local home="${SCRATCH_BASE}/selfexec-x-home"
  local rundir="${SCRATCH_BASE}/selfexec-x-run"
  mkdir -p -- "${home}" "${rundir}"
  install_launcher_as "${bindir}" "xwayland-wsl"

  # Installed under the X server's own name and pointed at as the server: the
  # misnamed-install shape, one layer further in than the sway launcher's.
  local out rc
  out="$(timeout 20 env -i PATH="${bindir}:/usr/bin:/bin" HOME="${home}" USER="${USER:-tester}" \
    XDG_RUNTIME_DIR="${rundir}" WAYLAND_DISPLAY=wayland-0 \
    WSLDESK_TEST_X11DIR="${FIXTURE_DIR}" WSLDESK_TEST_PROC_NET_UNIX="${FIXTURE_PROC}" \
    WSLDESK_TEST_XWAYLAND="${bindir}/xwayland-wsl" \
    "${bindir}/xwayland-wsl" 2>&1)"
  rc=$?

  if [[ "${rc}" -ne 0 && "${rc}" -ne 124 ]] && grep -q "as the X server binary" <<<"${out}"; then
    record PASS "self-exec (X server binary): refuses" "exit=${rc}, message says 'as the X server binary'"
  else
    record FAIL "self-exec (X server binary): refuses" "exit=${rc} output=${out}"
  fi
}

test_self_exec_refuses_in_dry_run_too() {
  make_fixture "selfexec-dry" abstract:0
  local bindir="${SCRATCH_BASE}/selfexec-dry-bin"
  local home="${SCRATCH_BASE}/selfexec-dry-home"
  local rundir="${SCRATCH_BASE}/selfexec-dry-run"
  mkdir -p -- "${home}" "${rundir}"
  install_launcher_as "${bindir}" "xwayland-wsl"

  local out rc
  out="$(timeout 20 env -i PATH="${bindir}:/usr/bin:/bin" HOME="${home}" USER="${USER:-tester}" \
    XDG_RUNTIME_DIR="${rundir}" WSLDESK_DRY_RUN=1 WAYLAND_DISPLAY=wayland-0 \
    WSLDESK_TEST_X11DIR="${FIXTURE_DIR}" WSLDESK_TEST_PROC_NET_UNIX="${FIXTURE_PROC}" \
    WSLDESK_X11_SESSION="xwayland-wsl" \
    "${bindir}/xwayland-wsl" 2>&1)"
  rc=$?

  if [[ "${rc}" -ne 0 && "${rc}" -ne 124 ]]; then
    record PASS "self-exec (dry run): refused too" "exit=${rc} — a broken install is a precondition failure, not a simulated side effect"
  else
    record FAIL "self-exec (dry run): refused too" "exit=${rc} output=${out}"
  fi
  if grep -q '^ACTION ' <<<"${out}"; then
    record FAIL "self-exec (dry run): announces nothing it cannot do" "found ACTION lines: ${out}"
  else
    record PASS "self-exec (dry run): announces nothing it cannot do" "no ACTION line"
  fi
}

test_normal_session_command_is_not_refused() {
  # The positive control for section 8's guard: a session command that
  # resolves somewhere other than this launcher must pass straight through.
  # Without it, a refuse_self_exec that refused EVERYTHING would still show
  # green above.
  make_fixture "notself" abstract:0

  run_launcher "notself" WAYLAND_DISPLAY=wayland-0 WSLDESK_X11_SESSION="/bin/sh -c true"

  if [[ "${LAST_EXIT}" -eq 0 ]] && grep -q '^ACTION run the session command' <<<"${LAST_STDOUT}"; then
    record PASS "self-exec guard: an ordinary session command runs untouched" "exit=0 and the session is announced"
  else
    record FAIL "self-exec guard: an ordinary session command runs untouched" "exit=${LAST_EXIT} stdout=${LAST_STDOUT} stderr=${LAST_STDERR}"
  fi
}

# ---------------------------------------------------------------------------

main() {
  test_refuse_without_wayland_display
  test_refuse_without_xdg_runtime_dir
  test_refuse_malformed_geometry
  test_refuse_unreadable_proc_net_unix
  test_refuse_no_free_display
  test_refuse_nesting
  test_ordinary_display_is_not_a_refusal

  test_normal_run

  test_scan_abstract_only
  test_scan_reason_names_the_abstract_socket_when_there_is_one
  test_scan_orphaned_bind
  test_scan_second_socket
  test_scan_second_socket_listening
  test_scan_stale_file_and_lock
  test_scan_takes_zero_when_free
  test_scan_takes_the_lowest_free_below_a_taken_one
  test_scan_max_is_inclusive

  test_geometry_override
  test_session_from_env
  test_session_from_argv
  test_no_session

  test_window_rule_under_hyprland
  test_window_rule_absent_without_hyprland

  test_xwayland_test_hook
  test_keymap_probe_announced

  test_missing_wsl_common

  test_self_exec_as_session_command
  test_self_exec_as_xwayland
  test_self_exec_refuses_in_dry_run_too
  test_normal_session_command_is_not_refused

  # The real socket directory, unchanged. This holds the live desktop's X0;
  # a suite that disturbed it would be a worse bug than anything it tests.
  local real_after
  real_after="$(find "${REAL_X11_DIR}" -mindepth 1 -maxdepth 1 -printf '%f:%i:%T@\n' 2>/dev/null | sort || true)"
  if [[ "${real_after}" == "${REAL_X11_BEFORE}" ]]; then
    record PASS "real ${REAL_X11_DIR} untouched (name, inode and mtime)" "identical before/after the whole suite"
  else
    record FAIL "real ${REAL_X11_DIR} untouched (name, inode and mtime)" "before: ${REAL_X11_BEFORE} after: ${real_after}"
  fi

  print_summary
  exit "${OVERALL_RC}"
}

main "$@"
