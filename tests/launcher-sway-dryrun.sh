#!/usr/bin/env bash
# Deviation from global-constraints.md's `set -euo pipefail` default: like
# tests/launcher-dryrun.sh and tools/parity-rig/e2e.sh, this script runs many
# independent assertions and keeps going past individual failures so the
# summary at the end is complete — `-e` would abort the whole battery at the
# first FAIL.
set -uo pipefail

# launcher-sway-dryrun.sh — the sway sibling of tests/launcher-dryrun.sh:
# exercises integration/launcher/sway's dry-run contract (WSLDESK_DRY_RUN=1:
# one `EXPORT name=value` line per env var it would set, one `ACTION <desc>`
# line per side effect, nothing side-effectful actually happens, exit 0) per
# Task 4 of docs/superpowers/plans/2026-08-11-wlroots-adapter-v1.md:
#   1. no WAYLAND_DISPLAY            -> must refuse
#   2. normal run                    -> EXACTLY the 2 WLR_ exports, and no
#                                       AQ_*/HYPRLAND_* leakage whatsoever
#   3. WSLDESK_MODE override         -> query skipped, value used verbatim
# plus the two keymap branches, a malformed-override refusal, and the
# install-shape check that the launcher fails loudly when wsl-common.sh
# isn't next to it.
#
# Sections 6 and 7 are NOT dry runs, despite this script's name. They stay
# here rather than in a sibling file because they share every piece of the
# isolation machinery above and assert on the same launcher's same step 3,
# and a second script would have had to copy all of it to say less:
#
#   6. one REAL launcher run per keymap branch, into a scratch HOME with a
#      stub `sway` first on a scratch PATH, asserting the ~/.config/sway/
#      wsl-generated.conf that actually lands on disk. Everything above
#      asserts the dry run's ACTION line, which is a SEPARATE string in
#      the launcher from the heredoc that writes the file — the two could
#      drift and nothing would notice. This reads the file.
#   7. the step 5 self-exec guard: installed as `sway` on PATH, the
#      launcher must refuse rather than exec itself (measured at 833
#      recursive passes in 5s before the guard existed).
#
# Every invocation runs the launcher under `env -i` with a minimal, fixed
# PATH and a fresh scratch HOME (never the real one) — this is what makes
# the mocked environments actually isolated rather than merely assumed to
# be, and it is itself part of what this script verifies. The real runs in
# sections 6-7 are held to the same rule, plus one more: they never exec
# anything but a stub of our own making.
#
# Why no d3d12/GPU cases (the hyprland suite's env3): there is no GPU
# branch to exercise. v1 is pixman-only by design, which is exactly why
# check "exactly 2 EXPORT lines" is the load-bearing one here.

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/.." >/dev/null 2>&1 && pwd)"
LAUNCHER="${REPO_ROOT}/integration/launcher/sway"
COMMON_SH="${REPO_ROOT}/integration/launcher/wsl-common.sh"
KEYMAP_SRC="${REPO_ROOT}/integration/keymap/wsl-keymap.xkb"

log() { echo "[launcher-sway-dryrun] $*" >&2; }
err() { echo "[launcher-sway-dryrun] $*" >&2; }

# ---------------------------------------------------------------------------
# Result tracking (same shape as tests/launcher-dryrun.sh)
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
  echo "================== launcher-sway-dryrun.sh summary ==================" >&2
  local i pass_n=0 fail_n=0 skip_n=0
  for i in "${!RESULT_NAMES[@]}"; do
    printf '%-58s %-5s %s\n' "${RESULT_NAMES[$i]}" "${RESULT_STATUS[$i]}" "${RESULT_EVIDENCE[$i]}" >&2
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
# Isolated launcher invocation
# ---------------------------------------------------------------------------

SCRATCH_BASE="$(mktemp -d)"
# shellcheck disable=SC2317  # only called via the trap below; false
# positive on this script's size (same class as env.sh's disable).
cleanup() { rm -rf -- "${SCRATCH_BASE}"; }
trap cleanup EXIT

LAST_STDOUT=""
LAST_STDERR=""
LAST_EXIT=0
LAST_HOME=""

# run_launcher <label> [VAR=VAL ...] — runs the launcher under `env -i`
# (nothing ambient leaks in) with only a minimal PATH, a fresh scratch $HOME
# unique to <label>, and WSLDESK_DRY_RUN=1 plus whatever VAR=VAL pairs the
# caller adds. Captures stdout/stderr/exit into LAST_*.
run_launcher() {
  local label="$1"
  shift
  LAST_HOME="${SCRATCH_BASE}/${label}"
  mkdir -p -- "${LAST_HOME}"
  local out_file="${SCRATCH_BASE}/${label}.stdout"
  local err_file="${SCRATCH_BASE}/${label}.stderr"

  env -i \
    PATH="/usr/bin:/bin" \
    HOME="${LAST_HOME}" \
    USER="${USER:-tester}" \
    WSLDESK_DRY_RUN=1 \
    "$@" \
    "${LAUNCHER}" >"${out_file}" 2>"${err_file}"
  LAST_EXIT=$?

  LAST_STDOUT="$(cat -- "${out_file}")"
  LAST_STDERR="$(cat -- "${err_file}")"
}

# assert_no_refresh_rate_in_mode <label> — the one assertion here whose
# failure mode is invisible everywhere else. sway's parser accepts
# `output * mode 1920x1080@60Hz` and `sway --validate` passes it, but
# wlroots' wayland backend rejects any custom mode with a nonzero refresh
# ("Refresh rates are not supported", backend/wayland/output.c's
# output_test), and sway answers that rejection by DISABLING the only
# output while still logging "Commit of 1 outputs succeeded" — a
# compositor that runs, answers IPC, and never presents a frame. Measured
# both ways on the parity rig; tools/parity-rig/e2e-sway.sh's
# generated-mode-line and mode-line-refresh-trap checks are the runtime
# half of this guard. So: the mode directive must carry a WxH and nothing
# else, however tempting the queried @Hz is.
assert_no_refresh_rate_in_mode() {
  local label="$1" offending
  offending="$(grep -oE 'output \* mode [0-9]+x[0-9]+@[^;)]*' <<<"${LAST_STDOUT}" || true)"
  if [[ -z "${offending}" ]]; then
    record PASS "${label}: mode directive carries no refresh rate" "no 'output * mode WxH@...' in the announced config"
  else
    record FAIL "${label}: mode directive carries no refresh rate" "found: ${offending} — wlroots' wayland backend rejects a nonzero refresh and sway disables the output in response (alive-but-blank)"
  fi
}

# assert_no_generated_config <label> — the dry-run contract's central
# promise: this file must never exist afterward.
assert_no_generated_config() {
  local label="$1"
  local conf="${SCRATCH_BASE}/${label}/.config/sway/wsl-generated.conf"
  if [[ ! -e "${conf}" ]]; then
    record PASS "${label}: dry run wrote no config file" "checked ${conf}"
  else
    record FAIL "${label}: dry run wrote no config file" "found ${conf}"
  fi
}

# ---------------------------------------------------------------------------
# Safety net: never touch the REAL user's sway config, regardless of the
# env -i isolation above actually working. Snapshot before, compare after.
# ---------------------------------------------------------------------------

REAL_GENERATED_CONF="${HOME}/.config/sway/wsl-generated.conf"
REAL_CONF_BEFORE=""
if [[ -e "${REAL_GENERATED_CONF}" ]]; then
  REAL_CONF_BEFORE="$(cat -- "${REAL_GENERATED_CONF}")"
fi

# ---------------------------------------------------------------------------
# 1. no WAYLAND_DISPLAY -> must refuse
# ---------------------------------------------------------------------------

test_refuse_without_wayland_display() {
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

  if grep -q "^\[sway\] " <<<"${LAST_STDERR}"; then
    record PASS "refuse: diagnostics are tagged [sway]" "wsl-common.sh honored WSLDESK_LOG_TAG"
  else
    record FAIL "refuse: diagnostics are tagged [sway]" "stderr was: ${LAST_STDERR}"
  fi

  if [[ -z "${LAST_STDOUT}" ]]; then
    record PASS "refuse: no EXPORT/ACTION lines on refusal" "stdout empty"
  else
    record FAIL "refuse: no EXPORT/ACTION lines on refusal" "stdout was: ${LAST_STDOUT}"
  fi
}

# ---------------------------------------------------------------------------
# 2. normal run: exactly the 2 WLR exports, nothing from the Hyprland path
# ---------------------------------------------------------------------------

test_normal_run() {
  run_launcher "normal" WAYLAND_DISPLAY=wayland-0

  if [[ "${LAST_EXIT}" -eq 0 ]]; then
    record PASS "normal: exits 0" "exit=${LAST_EXIT}"
  else
    record FAIL "normal: exits 0" "exit=${LAST_EXIT} stderr=${LAST_STDERR}"
  fi

  local expected=(
    "EXPORT WLR_BACKENDS=wayland"
    "EXPORT WLR_RENDERER=pixman"
  )
  local e
  for e in "${expected[@]}"; do
    if grep -qxF "${e}" <<<"${LAST_STDOUT}"; then
      record PASS "normal: ${e}" "present"
    else
      record FAIL "normal: ${e}" "missing from stdout: ${LAST_STDOUT}"
    fi
  done

  local export_count
  export_count="$(grep -c '^EXPORT ' <<<"${LAST_STDOUT}" || true)"
  if [[ "${export_count}" -eq 2 ]]; then
    record PASS "normal: exactly 2 EXPORT lines" "count=${export_count}"
  else
    record FAIL "normal: exactly 2 EXPORT lines" "count=${export_count}, stdout=${LAST_STDOUT}"
  fi

  # The spec violation this suite exists to catch: AQ_* belongs to
  # aquamarine and HYPRLAND_* to the Hyprland patch series. Neither has any
  # business on the wlroots path — checked as prefixes, so a variable
  # nobody has invented yet is caught too.
  local leaked_prefix
  leaked_prefix="$(grep -E '^EXPORT (AQ_|HYPRLAND_)' <<<"${LAST_STDOUT}" || true)"
  if [[ -z "${leaked_prefix}" ]]; then
    record PASS "normal: no EXPORT AQ_*/HYPRLAND_* leakage" "no line matches ^EXPORT (AQ_|HYPRLAND_)"
  else
    record FAIL "normal: no EXPORT AQ_*/HYPRLAND_* leakage" "found: ${leaked_prefix}"
  fi

  # ...and named individually, so a rename on the Hyprland side can't
  # quietly turn the prefix check above into the only thing standing here.
  local hypr_vars=(AQ_NO_KMS_REQUIREMENT AQ_DRM_DEVICES AQ_WAYLAND_MODE HYPRLAND_FORCE_SOFTWARE HYPRLAND_EGL_PREFER_GBM HYPRLAND_IMPLICIT_FINISH MESA_LOADER_DRIVER_OVERRIDE GALLIUM_DRIVER)
  local leaked="" v
  for v in "${hypr_vars[@]}"; do
    grep -q "^EXPORT ${v}=" <<<"${LAST_STDOUT}" && leaked="${leaked}${v} "
  done
  if [[ -z "${leaked}" ]]; then
    record PASS "normal: none of the Hyprland-path vars are exported" "none of: ${hypr_vars[*]}"
  else
    record FAIL "normal: none of the Hyprland-path vars are exported" "found: ${leaked}"
  fi

  # The Hyprland launcher's steps 2 and 3 (vgem/DRM, /tmp/.X11-unix) must
  # not run here at all — no sudo is ever announced on this path.
  local sudo_lines
  sudo_lines="$(grep -F 'sudo' <<<"${LAST_STDOUT}" || true)"
  if [[ -z "${sudo_lines}" ]]; then
    record PASS "normal: no sudo/vgem/X11-unix ACTION lines" "no ACTION mentions sudo"
  else
    record FAIL "normal: no sudo/vgem/X11-unix ACTION lines" "found: ${sudo_lines}"
  fi

  if grep -qF "ACTION query the Windows primary display's real mode" <<<"${LAST_STDOUT}"; then
    record PASS "normal: mode query is announced, not executed" "ACTION line present"
  else
    record FAIL "normal: mode query is announced, not executed" "stdout=${LAST_STDOUT}"
  fi

  if grep -qxF "ACTION write ${LAST_HOME}/.config/sway/wsl-generated.conf (output * mode 1920x1080, host refresh 60Hz deliberately omitted; xkb_file directive commented out — ${LAST_HOME}/.config/sway/wsl-keymap.xkb is not installed)" <<<"${LAST_STDOUT}"; then
    record PASS "normal: config write announced with the sway-syntax mode" "output * mode 1920x1080 (no refresh rate)"
  else
    record FAIL "normal: config write announced with the sway-syntax mode" "stdout=${LAST_STDOUT}"
  fi

  assert_no_refresh_rate_in_mode "normal"

  # The restore loop is shared with the Hyprland launcher but must carry
  # sway's own window title. wlroots names its outputs WL-<n> (output.c
  # "WL-%zu"), so the toplevel is "wlroots - WL-1" — confirmed on the rig
  # in task3-evidence/sway-wire.log. WAYLAND-<n> is aquamarine's naming;
  # asserting the exact string is what keeps that confusion from shipping,
  # since nothing else here would notice a pattern that matches no window.
  if grep -qF "restore-window.ps1 (find 'wlroots - WL*'" <<<"${LAST_STDOUT}"; then
    record PASS "normal: window-restore loop uses the wlroots WL-<n> title pattern" "present"
  else
    record FAIL "normal: window-restore loop uses the wlroots WL-<n> title pattern" "stdout=${LAST_STDOUT}"
  fi

  if grep -qF "aquamarine" <<<"${LAST_STDOUT}"; then
    record FAIL "normal: no aquamarine title pattern on the sway path" "found it in: ${LAST_STDOUT}"
  else
    record PASS "normal: no aquamarine title pattern on the sway path" "absent"
  fi

  # Belt and braces on the same fact: aquamarine's WAYLAND-<n> naming must
  # not appear anywhere in the sway launcher's output either.
  if grep -qF "WAYLAND" <<<"${LAST_STDOUT}"; then
    record FAIL "normal: no WAYLAND-<n> output naming on the sway path" "found it in: ${LAST_STDOUT}"
  else
    record PASS "normal: no WAYLAND-<n> output naming on the sway path" "absent"
  fi

  if grep -qxF "ACTION exec sway" <<<"${LAST_STDOUT}"; then
    record PASS "normal: announces exec sway (from PATH)" "present"
  else
    record FAIL "normal: announces exec sway (from PATH)" "stdout=${LAST_STDOUT}"
  fi

  assert_no_generated_config "normal"
}

# ---------------------------------------------------------------------------
# 3. WSLDESK_MODE override: skips the query, uses the value verbatim
# ---------------------------------------------------------------------------

test_mode_override() {
  run_launcher "mode-override" WAYLAND_DISPLAY=wayland-0 WSLDESK_MODE=2560x1440@144

  # The override's geometry is used verbatim; its refresh is parsed off and
  # reported, never handed to sway (see assert_no_refresh_rate_in_mode).
  if grep -qF "output * mode 2560x1440, host refresh 144Hz deliberately omitted" <<<"${LAST_STDOUT}"; then
    record PASS "WSLDESK_MODE override: geometry used verbatim, refresh reported not applied" "present"
  else
    record FAIL "WSLDESK_MODE override: geometry used verbatim, refresh reported not applied" "stdout=${LAST_STDOUT}"
  fi

  assert_no_refresh_rate_in_mode "WSLDESK_MODE override"

  if grep -qF "ACTION query the Windows primary display's real mode" <<<"${LAST_STDOUT}"; then
    record FAIL "WSLDESK_MODE override: query skipped entirely" "an ACTION line for the query still appeared"
  else
    record PASS "WSLDESK_MODE override: query skipped entirely" "no query ACTION line"
  fi

  local export_count
  export_count="$(grep -c '^EXPORT ' <<<"${LAST_STDOUT}" || true)"
  if [[ "${export_count}" -eq 2 ]]; then
    record PASS "WSLDESK_MODE override: still exactly 2 EXPORT lines" "count=${export_count}"
  else
    record FAIL "WSLDESK_MODE override: still exactly 2 EXPORT lines" "count=${export_count}"
  fi

  assert_no_generated_config "mode-override"
}

test_mode_override_malformed() {
  run_launcher "mode-malformed" WAYLAND_DISPLAY=wayland-0 WSLDESK_MODE=1920x1080

  if [[ "${LAST_EXIT}" -ne 0 ]]; then
    record PASS "WSLDESK_MODE malformed: refused" "exit=${LAST_EXIT}"
  else
    record FAIL "WSLDESK_MODE malformed: refused" "expected nonzero exit, got 0"
  fi

  if grep -qF "is not in WxH@Hz form" <<<"${LAST_STDERR}"; then
    record PASS "WSLDESK_MODE malformed: names the expected form" "stderr says WxH@Hz"
  else
    record FAIL "WSLDESK_MODE malformed: names the expected form" "stderr=${LAST_STDERR}"
  fi
}

# ---------------------------------------------------------------------------
# 4. The two keymap branches. Naming an xkb_file sway cannot read is fatal
# at config load (sway/commands/input.c:91 -> sway/main.c:359-361, verified
# with `sway --validate` in .superpowers/.../task4-evidence/), so the
# directive is only written uncommented when the file is actually there.
# ---------------------------------------------------------------------------

test_keymap_absent() {
  run_launcher "keymap-absent" WAYLAND_DISPLAY=wayland-0

  if grep -qF "xkb_file directive commented out" <<<"${LAST_STDOUT}"; then
    record PASS "keymap absent: config ACTION says the directive is commented out" "present"
  else
    record FAIL "keymap absent: config ACTION says the directive is commented out" "stdout=${LAST_STDOUT}"
  fi

  if grep -qF "cp integration/keymap/wsl-keymap.xkb" <<<"${LAST_STDERR}"; then
    record PASS "keymap absent: stderr names the exact fix" "cp instruction present"
  else
    record FAIL "keymap absent: stderr names the exact fix" "stderr=${LAST_STDERR}"
  fi

  if [[ "${LAST_EXIT}" -eq 0 ]]; then
    record PASS "keymap absent: still exits 0 (degraded, not fatal)" "exit=${LAST_EXIT}"
  else
    record FAIL "keymap absent: still exits 0 (degraded, not fatal)" "exit=${LAST_EXIT}"
  fi
}

test_keymap_present() {
  local label="keymap-present"
  local home="${SCRATCH_BASE}/${label}"
  mkdir -p -- "${home}/.config/sway"
  cp -- "${KEYMAP_SRC}" "${home}/.config/sway/wsl-keymap.xkb"

  run_launcher "${label}" WAYLAND_DISPLAY=wayland-0

  if grep -qxF "ACTION write ${home}/.config/sway/wsl-generated.conf (output * mode 1920x1080, host refresh 60Hz deliberately omitted; input * xkb_file ${home}/.config/sway/wsl-keymap.xkb)" <<<"${LAST_STDOUT}"; then
    record PASS "keymap present: xkb_file directive is written uncommented" "full ACTION line matched"
  else
    record FAIL "keymap present: xkb_file directive is written uncommented" "stdout=${LAST_STDOUT}"
  fi

  if grep -qF "is installed — wiring it in" <<<"${LAST_STDERR}"; then
    record PASS "keymap present: logs that it found the keymap" "log line present"
  else
    record FAIL "keymap present: logs that it found the keymap" "stderr=${LAST_STDERR}"
  fi

  assert_no_generated_config "${label}"
}

# ---------------------------------------------------------------------------
# 5. Install shape: the launcher and wsl-common.sh install together, so a
# launcher copied on its own must fail loudly rather than half-run.
# ---------------------------------------------------------------------------

test_missing_wsl_common() {
  local bindir="${SCRATCH_BASE}/lonely-bin"
  local home="${SCRATCH_BASE}/lonely-home"
  mkdir -p -- "${bindir}" "${home}"
  cp -- "${LAUNCHER}" "${bindir}/sway"
  chmod +x -- "${bindir}/sway"

  local out rc
  out="$(env -i PATH="/usr/bin:/bin" HOME="${home}" USER="${USER:-tester}" \
    WSLDESK_DRY_RUN=1 WAYLAND_DISPLAY=wayland-0 "${bindir}/sway" 2>&1)"
  rc=$?

  if [[ "${rc}" -ne 0 ]]; then
    record PASS "no wsl-common.sh next to it: refuses" "exit=${rc}"
  else
    record FAIL "no wsl-common.sh next to it: refuses" "expected nonzero exit, got 0"
  fi

  if grep -qF "wsl-common.sh is not next to this launcher" <<<"${out}"; then
    record PASS "no wsl-common.sh next to it: says so plainly" "message present"
  else
    record FAIL "no wsl-common.sh next to it: says so plainly" "output=${out}"
  fi

  # And the positive control: the same copy works once the shared file is
  # beside it — i.e. the launcher resolves it relative to ITS OWN path, not
  # the repo it happened to be run from.
  cp -- "${COMMON_SH}" "${bindir}/wsl-common.sh"
  out="$(env -i PATH="/usr/bin:/bin" HOME="${home}" USER="${USER:-tester}" \
    WSLDESK_DRY_RUN=1 WAYLAND_DISPLAY=wayland-0 "${bindir}/sway" 2>/dev/null)"
  rc=$?
  if [[ "${rc}" -eq 0 ]] && grep -qxF "ACTION exec sway" <<<"${out}"; then
    record PASS "installed copy (launcher + wsl-common.sh) runs" "exit=${rc}, full dry run completed"
  else
    record FAIL "installed copy (launcher + wsl-common.sh) runs" "exit=${rc} output=${out}"
  fi
}

# ---------------------------------------------------------------------------
# 6. REAL runs: assert the generated config FILE, not the ACTION line
#
# Everything above this point reads the dry-run announcement. That
# announcement is built by its own `announce_action` call in
# step3_write_generated_config, several lines away from the heredoc that
# writes the real file — same function, two independent strings. A change
# to one and not the other is invisible to every assertion above, and the
# thing that would break is the file, not the announcement. So: run the
# launcher for real, let it write, and grep what landed on disk.
#
# Made safe by a stub `sway` first on PATH: the launcher's last act is
# `exec sway`, and the stub is what it lands on — no compositor starts,
# nothing needs a display. The stub also reports the environment it was
# exec'd into, which is the only place this suite sees WLR_BACKENDS/
# WLR_RENDERER actually EXPORTED rather than announced.
# ---------------------------------------------------------------------------

STUB_BIN="${SCRATCH_BASE}/stub-bin"
STUB_MARKER="STUB-SWAY-EXECD"

make_sway_stub() {
  mkdir -p -- "${STUB_BIN}"
  cat >"${STUB_BIN}/sway" <<EOF
#!/usr/bin/env bash
# Stand-in for the real compositor, exec'd by the launcher's step 5.
echo "${STUB_MARKER} argv0=\$0 argc=\$#"
echo "${STUB_MARKER}-ENV WLR_BACKENDS=\${WLR_BACKENDS:-<unset>} WLR_RENDERER=\${WLR_RENDERER:-<unset>}"
exit 0
EOF
  chmod +x -- "${STUB_BIN}/sway"
}

# run_launcher_real <label> [VAR=VAL ...] — same isolation as
# run_launcher, minus WSLDESK_DRY_RUN and plus the stub ahead of the
# system PATH. WSLDESK_MODE is supplied by the caller so no PowerShell
# query is ever attempted.
run_launcher_real() {
  local label="$1"
  shift
  LAST_HOME="${SCRATCH_BASE}/${label}"
  mkdir -p -- "${LAST_HOME}"
  local out_file="${SCRATCH_BASE}/${label}.stdout"
  local err_file="${SCRATCH_BASE}/${label}.stderr"

  env -i \
    PATH="${STUB_BIN}:/usr/bin:/bin" \
    HOME="${LAST_HOME}" \
    USER="${USER:-tester}" \
    WAYLAND_DISPLAY=wayland-0 \
    "$@" \
    "${LAUNCHER}" >"${out_file}" 2>"${err_file}"
  LAST_EXIT=$?

  LAST_STDOUT="$(cat -- "${out_file}")"
  LAST_STDERR="$(cat -- "${err_file}")"
}

# assert_generated_file_mode_line <label> <conf> <geometry> <refresh> —
# the geometry-only rule (docs/traps.md #15) checked against the written
# file. A refresh rate here is the alive-but-blank failure: sway parses
# it, wlroots' wayland backend rejects the custom mode, sway disables its
# only output and still reports success.
assert_generated_file_mode_line() {
  local label="$1" conf="$2" geometry="$3" refresh="$4"

  if grep -qxF "output * mode ${geometry}" -- "${conf}"; then
    record PASS "${label}: written config has 'output * mode ${geometry}'" "exact line found in ${conf}"
  else
    record FAIL "${label}: written config has 'output * mode ${geometry}'" "file was: $(cat -- "${conf}")"
  fi

  local offending
  offending="$(grep -nE '^[[:space:]]*output \* mode [0-9]+x[0-9]+@' -- "${conf}" || true)"
  if [[ -z "${offending}" ]]; then
    record PASS "${label}: no refresh rate on any written mode directive" "no '^output * mode WxH@' line in ${conf}"
  else
    record FAIL "${label}: no refresh rate on any written mode directive" "found: ${offending}"
  fi

  # The queried rate is not silently dropped — it is preserved as prose so
  # the next reader knows the omission was a decision. Asserted because a
  # future edit could "simplify" the comment away and take the only
  # explanation of the trap with it.
  if grep -qF "${refresh}Hz" -- "${conf}"; then
    record PASS "${label}: host refresh ${refresh}Hz recorded in a comment" "present in ${conf}"
  else
    record FAIL "${label}: host refresh ${refresh}Hz recorded in a comment" "file was: $(cat -- "${conf}")"
  fi
}

# assert_stub_reached <label> — the stub ran, so step 5 handed over: the
# self-exec guard did NOT fire on a legitimately-resolved sway. This is
# the positive control for section 7 (the guard compares realpaths, and
# the stub's is nothing like the launcher's).
assert_stub_reached() {
  local label="$1"

  if grep -qF "${STUB_MARKER} argv0=" <<<"${LAST_STDOUT}"; then
    record PASS "${label}: exec reached the stub sway" "marker on stdout"
  else
    record FAIL "${label}: exec reached the stub sway" "stdout=${LAST_STDOUT} stderr=${LAST_STDERR}"
  fi

  if grep -qF "refusing to exec" <<<"${LAST_STDERR}"; then
    record FAIL "${label}: self-exec guard stays out of the way of a real sway" "guard fired against the stub: ${LAST_STDERR}"
  else
    record PASS "${label}: self-exec guard stays out of the way of a real sway" "no refusal; stub's realpath differs from the launcher's"
  fi

  if grep -qF "${STUB_MARKER}-ENV WLR_BACKENDS=wayland WLR_RENDERER=pixman" <<<"${LAST_STDOUT}"; then
    record PASS "${label}: the two WLR_ vars are really exported into the compositor" "stub saw WLR_BACKENDS=wayland WLR_RENDERER=pixman"
  else
    record FAIL "${label}: the two WLR_ vars are really exported into the compositor" "stub reported: $(grep -F "${STUB_MARKER}-ENV" <<<"${LAST_STDOUT}" || echo '<no env line>')"
  fi
}

test_real_run_keymap_absent() {
  local label="real-keymap-absent"
  make_sway_stub
  run_launcher_real "${label}" WSLDESK_MODE=2560x1440@144

  local conf="${SCRATCH_BASE}/${label}/.config/sway/wsl-generated.conf"

  if [[ "${LAST_EXIT}" -eq 0 ]]; then
    record PASS "${label}: exits 0" "exit=${LAST_EXIT}"
  else
    record FAIL "${label}: exits 0" "exit=${LAST_EXIT} stderr=${LAST_STDERR}"
  fi

  if [[ -f "${conf}" ]]; then
    record PASS "${label}: the generated config was actually written" "${conf} exists"
  else
    record FAIL "${label}: the generated config was actually written" "${conf} is missing"
    return
  fi

  assert_generated_file_mode_line "${label}" "${conf}" "2560x1440" "144"

  # Keymap absent: the directive must be present but COMMENTED. An
  # uncommented xkb_file naming a file sway cannot read is not a degraded
  # keymap, it is a compositor that refuses to start
  # (sway/commands/input.c:91 -> sway/main.c:359-361).
  if grep -qE '^# input \* xkb_file .*/wsl-keymap\.xkb$' -- "${conf}"; then
    record PASS "${label}: xkb_file directive written commented out" "'# input * xkb_file ...' present"
  else
    record FAIL "${label}: xkb_file directive written commented out" "file was: $(cat -- "${conf}")"
  fi

  if grep -qE '^[[:space:]]*input \* xkb_file' -- "${conf}"; then
    record FAIL "${label}: no LIVE xkb_file directive without the keymap" "found an uncommented directive: $(grep -nE '^[[:space:]]*input \* xkb_file' -- "${conf}")"
  else
    record PASS "${label}: no LIVE xkb_file directive without the keymap" "every xkb_file line is commented"
  fi

  assert_stub_reached "${label}"
}

test_real_run_keymap_present() {
  local label="real-keymap-present"
  local home="${SCRATCH_BASE}/${label}"
  make_sway_stub
  mkdir -p -- "${home}/.config/sway"
  cp -- "${KEYMAP_SRC}" "${home}/.config/sway/wsl-keymap.xkb"

  run_launcher_real "${label}" WSLDESK_MODE=1600x900@60

  local conf="${home}/.config/sway/wsl-generated.conf"

  if [[ -f "${conf}" ]]; then
    record PASS "${label}: the generated config was actually written" "${conf} exists"
  else
    record FAIL "${label}: the generated config was actually written" "${conf} is missing"
    return
  fi

  assert_generated_file_mode_line "${label}" "${conf}" "1600x900" "60"

  if grep -qxF "input * xkb_file ${home}/.config/sway/wsl-keymap.xkb" -- "${conf}"; then
    record PASS "${label}: xkb_file directive written LIVE with the real path" "exact line found"
  else
    record FAIL "${label}: xkb_file directive written LIVE with the real path" "file was: $(cat -- "${conf}")"
  fi

  assert_stub_reached "${label}"
}

# ---------------------------------------------------------------------------
# 7. The step 5 self-exec guard
#
# Installed as `sway` on PATH, `exec sway` finds the launcher itself and
# runs it again, forever — 833 passes in 5 seconds when this was measured
# (task6-evidence/install-name-recursion-probe.txt), presenting as a hang
# with nothing naming the cause. Both invocations below are wrapped in
# `timeout` so a regression here fails this suite instead of eating the
# machine, and the refusal is counted, not just matched: exactly one
# occurrence is the proof that it refused instead of recursing.
# ---------------------------------------------------------------------------

install_launcher_as_sway() {
  local bindir="$1"
  mkdir -p -- "${bindir}"
  cp -- "${LAUNCHER}" "${bindir}/sway"
  cp -- "${COMMON_SH}" "${bindir}/wsl-common.sh"
  chmod +x -- "${bindir}/sway"
}

test_self_exec_guard() {
  local bindir="${SCRATCH_BASE}/selfexec-bin"
  local home="${SCRATCH_BASE}/selfexec-home"
  mkdir -p -- "${home}"
  install_launcher_as_sway "${bindir}"

  local out rc
  out="$(timeout 20 env -i PATH="${bindir}:/usr/bin:/bin" HOME="${home}" \
    USER="${USER:-tester}" WAYLAND_DISPLAY=wayland-0 WSLDESK_MODE=1920x1080@60 \
    "${bindir}/sway" 2>&1)"
  rc=$?

  if [[ "${rc}" -eq 124 ]]; then
    record FAIL "self-exec: refuses instead of recursing" "TIMED OUT — the launcher is exec'ing itself (this is the 833-passes bug)"
    return
  fi

  if [[ "${rc}" -ne 0 ]]; then
    record PASS "self-exec: refuses with a nonzero exit" "exit=${rc}"
  else
    record FAIL "self-exec: refuses with a nonzero exit" "expected nonzero, got 0 — output=${out}"
  fi

  local refusals
  refusals="$(grep -cF "refusing to exec" <<<"${out}" || true)"
  if [[ "${refusals}" -eq 1 ]]; then
    record PASS "self-exec: refused exactly once (no recursion)" "1 refusal in the whole transcript"
  else
    record FAIL "self-exec: refused exactly once (no recursion)" "counted ${refusals} refusals — output=${out}"
  fi

  # The message has to name the way out, or it is just a different hang.
  if grep -qF "sway-wsl" <<<"${out}" && grep -qF "docs/install-wsl-sway.md" <<<"${out}"; then
    record PASS "self-exec: the refusal names the fix" "message points at the sway-wsl name and its install doc"
  else
    record FAIL "self-exec: the refusal names the fix" "output=${out}"
  fi

  # Nothing was written and nothing was left running: the guard sits after
  # step 3, so the config file IS expected — what must not exist is a
  # second generation of this process. Proven by the single-refusal count
  # above; here we just confirm it got far enough to be the real path.
  if [[ -f "${home}/.config/sway/wsl-generated.conf" ]]; then
    record PASS "self-exec: refusal happens at step 5, after the config write" "wsl-generated.conf present, so the guard is the only thing that stopped it"
  else
    record FAIL "self-exec: refusal happens at step 5, after the config write" "no config written — it failed earlier than the guard"
  fi
}

test_self_exec_guard_dry_run() {
  local bindir="${SCRATCH_BASE}/selfexec-dry-bin"
  local home="${SCRATCH_BASE}/selfexec-dry-home"
  mkdir -p -- "${home}"
  install_launcher_as_sway "${bindir}"

  local out rc
  out="$(timeout 20 env -i PATH="${bindir}:/usr/bin:/bin" HOME="${home}" \
    USER="${USER:-tester}" WSLDESK_DRY_RUN=1 WAYLAND_DISPLAY=wayland-0 \
    "${bindir}/sway" 2>&1)"
  rc=$?

  if [[ "${rc}" -ne 0 && "${rc}" -ne 124 ]]; then
    record PASS "self-exec (dry run): refused too" "exit=${rc} — a broken install is a precondition failure, not a simulated side effect"
  else
    record FAIL "self-exec (dry run): refused too" "exit=${rc} output=${out}"
  fi

  if grep -qF "ACTION exec sway" <<<"${out}"; then
    record FAIL "self-exec (dry run): does not announce an exec that cannot happen" "found 'ACTION exec sway' in: ${out}"
  else
    record PASS "self-exec (dry run): does not announce an exec that cannot happen" "no ACTION exec line"
  fi
}

# ---------------------------------------------------------------------------

main() {
  test_refuse_without_wayland_display
  test_normal_run
  test_mode_override
  test_mode_override_malformed
  test_keymap_absent
  test_keymap_present
  test_missing_wsl_common
  test_real_run_keymap_absent
  test_real_run_keymap_present
  test_self_exec_guard
  test_self_exec_guard_dry_run

  if [[ -e "${REAL_GENERATED_CONF}" ]]; then
    if [[ "$(cat -- "${REAL_GENERATED_CONF}")" == "${REAL_CONF_BEFORE}" ]]; then
      record PASS "real \$HOME/.config/sway/wsl-generated.conf untouched" "unchanged"
    else
      record FAIL "real \$HOME/.config/sway/wsl-generated.conf untouched" "content changed — this test script wrote to the real HOME"
    fi
  elif [[ -z "${REAL_CONF_BEFORE}" ]]; then
    record PASS "real \$HOME/.config/sway/wsl-generated.conf untouched" "still absent, as before"
  fi

  print_summary
  exit "${OVERALL_RC}"
}

main "$@"
