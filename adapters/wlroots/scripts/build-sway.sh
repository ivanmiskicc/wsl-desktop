#!/usr/bin/env bash
set -euo pipefail

# build-sway.sh — build unpatched wlroots 0.20.2 then sway 1.12 from
# build/src into $PREFIX, using the toolchain env.sh sets up and the
# system/bootstrapped deps bootstrap-deps.sh provides. Model:
# adapters/hyprland/scripts/build-stack.sh's meson_build_project (same
# --buildtype=debugoptimized convention, per-project log file, fail-loud-
# with-log-path error reporting) — no patch machinery here, v1 ships zero
# compositor patches (global-constraints.md).
#
# wlroots must install before sway configures: sway's meson.build resolves
# `dependency('wlroots-0.20', ...)` directly via pkg-config against
# $PREFIX, so the two are built strictly in order, not in parallel.
#
# Build-time choices (see adapters/wlroots/README.md and
# .superpowers/sdd/2026-08-11-wlroots-adapter-v1/task-2-report.md for the
# full reasoning):
#   -Dwerror=false (both projects): a newer host compiler emitting a
#     warning neither project's upstream CI ever saw must not turn into a
#     hard build failure — same reasoning as bootstrap-deps.sh's
#     build_libliftoff/build_json_c.
#   -Dbackends=drm,libinput (wlroots): drops the x11 *backend* (an
#     unrelated wlroots feature from Xwayland/X11-app support — it lets
#     wlroots itself run as an X11 *client*) whose only unmet dependency on
#     this machine is xcb-util-renderutil. This adapter only ever selects
#     WLR_BACKENDS=wayland at runtime; the wayland backend is compiled
#     unconditionally regardless of this option. Not worth a new
#     bootstrap-deps.sh function for a backend never exercised.
#   -Drenderers=gles2 (wlroots): drops the vulkan renderer. All of its
#     *library* deps resolve, but wlroots' vulkan renderer also needs the
#     glslang *CLI* (glslangValidator/glslang) at build time to compile its
#     shaders, and only the glslang C++ *library* is in $PREFIX —
#     bootstrap-deps.sh's build_glslang deliberately built with
#     -DENABLE_GLSLANG_BINARIES=OFF to avoid the SPIRV-Tools dependency
#     chain that building glslang's binaries pulls in. Same call as the
#     -Dxwayland=disabled escape hatch in the task brief, applied to a
#     different optional feature: not worth reopening that chain for a
#     renderer v1 never selects (WLR_RENDERER=pixman). Pixman itself is
#     built unconditionally by wlroots regardless of this option; gles2
#     stays available at zero extra cost for v2's GPU work.
#   -Dxwayland=enabled (wlroots): all of Xwayland's build deps resolve on
#     this machine (real xwayland.pc from the system Xorg package, plus
#     every required xcb-* library) — built in per the plan's preference,
#     left runtime-disabled via sway's `xwayland disable` config directive
#     (a later task; see global-constraints.md's pinned Xwayland decision).
#   -Dexamples=false (wlroots): sway only links the wlroots library, not
#     its example/tinywl binaries.
#   -Dman-pages=disabled (sway): scdoc isn't on this machine and man-page
#     generation is optional (get_option('man-pages') defaults 'auto', so
#     it would otherwise just silently skip) — disabled explicitly instead
#     of left ambiguous.
#
# Usage:
#   build-sway.sh                    # build both, in order
#   build-sway.sh --project <name>   # (re)build just one (wlroots or sway)

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"

# shellcheck source=adapters/hyprland/scripts/env.sh
source "${SCRIPT_DIR}/../../hyprland/scripts/env.sh"

SRC_DIR="${REPO_ROOT}/build/src"
LOG_DIR="${REPO_ROOT}/build/logs"
JOBS="$(nproc)"

log() { echo "[build-sway] $*" >&2; }
err() { echo "[build-sway] ERROR: $*" >&2; }

PROJECTS=(wlroots sway)

# ---------------------------------------------------------------------------
# CLI
# ---------------------------------------------------------------------------

usage() {
  echo "Usage: $(basename -- "$0") [--project <name>]" >&2
  exit 1
}

PROJECT_FILTER=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --project)
      [[ $# -ge 2 ]] || usage
      PROJECT_FILTER="$2"
      shift 2
      ;;
    -h|--help)
      usage
      ;;
    *)
      usage
      ;;
  esac
done

if [[ -n "${PROJECT_FILTER}" ]]; then
  case " ${PROJECTS[*]} " in
    *" ${PROJECT_FILTER} "*) ;;
    *)
      err "unknown --project '${PROJECT_FILTER}'; known names: ${PROJECTS[*]}"
      exit 1
      ;;
  esac
fi

# ---------------------------------------------------------------------------
# Build functions
# ---------------------------------------------------------------------------

# meson refuses to `setup` a directory it considers already configured from
# a previous run; wipe it first so reruns (including a genuinely failed
# prior attempt) are always a clean, predictable reconfigure. Extra meson
# setup args (the per-project -D... options) are passed through as "$@".
meson_build_project() {
  local name="$1"
  shift
  local src="${SRC_DIR}/${name}" build="${SRC_DIR}/${name}/build"
  local log_file="${LOG_DIR}/${name}.log"

  rm -rf -- "${build}"
  log "${name}: meson setup — log: ${log_file}"
  if ! meson setup "${build}" "${src}" \
      --prefix="${PREFIX}" \
      --buildtype=debugoptimized \
      --wrap-mode=nodownload \
      "$@" \
      >"${log_file}" 2>&1; then
    err "${name}: meson setup failed — see ${log_file}"
    exit 1
  fi

  log "${name}: meson compile -j${JOBS}"
  if ! meson compile -C "${build}" -j"${JOBS}" >>"${log_file}" 2>&1; then
    err "${name}: build failed — see ${log_file}"
    exit 1
  fi

  log "${name}: meson install"
  if ! meson install -C "${build}" >>"${log_file}" 2>&1; then
    err "${name}: install failed — see ${log_file}"
    exit 1
  fi

  log "${name}: done"
}

build_wlroots() {
  meson_build_project wlroots \
    -Dwerror=false \
    -Dbackends=drm,libinput \
    -Drenderers=gles2 \
    -Dxwayland=enabled \
    -Dexamples=false
}

build_sway() {
  meson_build_project sway \
    -Dwerror=false \
    -Dman-pages=disabled
}

main() {
  mkdir -p -- "${LOG_DIR}"

  local -a to_build=()
  if [[ -n "${PROJECT_FILTER}" ]]; then
    to_build=("${PROJECT_FILTER}")
  else
    to_build=("${PROJECTS[@]}")
  fi

  local name
  for name in "${to_build[@]}"; do
    case "${name}" in
      wlroots) build_wlroots ;;
      sway) build_sway ;;
      *) err "internal: unknown project ${name}"; exit 1 ;;
    esac
  done

  log "build complete: ${to_build[*]}"
}

main
