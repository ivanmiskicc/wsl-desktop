#!/usr/bin/env bash
set -euo pipefail

# build-stack.sh — build the 9 pinned hyprwm projects from build/src into
# $PREFIX, in dependency order, using the toolchain env.sh sets up and the
# system/bootstrapped deps bootstrap-deps.sh provides.
#
# Order: hyprwayland-scanner, hyprutils, hyprlang, hyprgraphics, hyprcursor,
# hyprwire, hyprland-protocols (meson — the pinned v0.7.0 has no cmake),
# aquamarine, Hyprland. All cmake projects: RelWithDebInfo, -j$(nproc),
# install to $PREFIX.
#
# Usage:
#   build-stack.sh                        # build everything, in order
#   build-stack.sh --project <name>       # (re)build just one project
#   build-stack.sh --fresh                # aquamarine/Hyprland only: drop
#                                          # the wsl-desktop branch, re-
#                                          # checkout the pinned tag, re-
#                                          # apply patches via git am
#   build-stack.sh --project Hyprland --fresh
#
# <name> is one of: hyprwayland-scanner hyprutils hyprlang hyprgraphics
# hyprcursor hyprwire hyprland-protocols aquamarine Hyprland
#
# Patch workflow (aquamarine, Hyprland only — see global-constraints.md's
# patch artifact policy): adapters/hyprland/patches/{aquamarine,hyprland}/
# holds committed *.patch files. If patches exist and the project's
# build/src checkout has no `wsl-desktop` branch yet, this script creates
# one from the pinned tag and applies them with `git am`. If `wsl-desktop`
# already exists, its checkout state is left alone (iteration mode) — this
# script never resets or deletes it except under explicit --fresh. Both
# patch dirs are populated (aquamarine: A1-A7 as 17 patches; hyprland:
# H1-H4 as 4), so aquamarine and Hyprland build from a patched branch; the
# other seven build straight from their pinned-tag checkout.

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"

# shellcheck source=adapters/hyprland/scripts/env.sh
source "${SCRIPT_DIR}/env.sh"

SRC_DIR="${REPO_ROOT}/build/src"
PATCHES_DIR="${REPO_ROOT}/adapters/hyprland/patches"
LOCK_FILE="${REPO_ROOT}/adapters/hyprland/sources.lock"
LOG_DIR="${REPO_ROOT}/build/logs"
JOBS="$(nproc)"

log() { echo "[build-stack] $*" >&2; }
err() { echo "[build-stack] ERROR: $*" >&2; }

# Ordered "<name>:<system>" — system is cmake or meson. build/src's own
# checkout directory name is the key (note the capital H in "Hyprland",
# matching fetch-sources.sh/sources.lock).
PROJECTS=(
  "hyprwayland-scanner:cmake"
  "hyprutils:cmake"
  "hyprlang:cmake"
  "hyprgraphics:cmake"
  "hyprcursor:cmake"
  "hyprwire:cmake"
  "hyprland-protocols:meson"
  "aquamarine:cmake"
  "Hyprland:cmake"
)

# ---------------------------------------------------------------------------
# CLI
# ---------------------------------------------------------------------------

usage() {
  echo "Usage: $(basename -- "$0") [--project <name>] [--fresh]" >&2
  exit 1
}

PROJECT_FILTER=""
FRESH=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --project)
      [[ $# -ge 2 ]] || usage
      PROJECT_FILTER="$2"
      shift 2
      ;;
    --fresh)
      FRESH=1
      shift
      ;;
    -h|--help)
      usage
      ;;
    *)
      usage
      ;;
  esac
done

known_names() {
  local entry
  for entry in "${PROJECTS[@]}"; do
    printf '%s ' "${entry%%:*}"
  done
}

if [[ -n "${PROJECT_FILTER}" ]]; then
  case " $(known_names) " in
    *" ${PROJECT_FILTER} "*) ;;
    *)
      err "unknown --project '${PROJECT_FILTER}'; known names: $(known_names)"
      exit 1
      ;;
  esac
fi

# ---------------------------------------------------------------------------
# Patch handling (aquamarine, Hyprland only)
# ---------------------------------------------------------------------------

is_patched_project() {
  case "$1" in
    aquamarine|Hyprland) return 0 ;;
    *) return 1 ;;
  esac
}

# patches dir names are lowercase ("hyprland"); build/src's checkout is
# capitalized ("Hyprland") to match the upstream repo name.
patches_dir_for() {
  printf '%s' "${PATCHES_DIR}/$(tr '[:upper:]' '[:lower:]' <<<"$1")"
}

lock_tag_for() {
  awk -v n="$1" '$1 == n { print $2 }' "${LOCK_FILE}"
}

has_wsl_desktop_branch() {
  git -C "$1" show-ref --verify --quiet "refs/heads/wsl-desktop"
}

# Empty output = no patches. -mindepth/-maxdepth 1 so find can't match
# anything unexpected under a stray subdirectory (there is none today —
# just .gitkeep).
patch_files_for() {
  find "$1" -maxdepth 1 -mindepth 1 -name '*.patch' -print | sort
}

# ensure_hyprland_submodules — no-op unless <name> is Hyprland (aquamarine
# has no .gitmodules). Hyprland's CMakeLists.txt falls back to
# `add_subdirectory("subprojects/udis86")` whenever udis86 doesn't resolve
# via pkg-config or find_library (true here: this fork of udis86 has no
# tagged releases to build into $PREFIX like a normal bootstrap-deps.sh
# dependency — canihavesomecoffee/udis86's HEAD *is* the pin, matching
# .gitmodules exactly) — but fetch-sources.sh's `git clone` never
# populates submodules, so that subdirectory is empty until initialized
# here. hyprland-protocols and tracy are also declared submodules but
# their fallback paths are never reached in this build (our own
# hyprland-protocols pkg-config resolves; USE_TRACY is off by default),
# so only udis86 is actually initialized — no point cloning subprojects
# nothing here ever builds.
ensure_hyprland_submodules() {
  local name="$1"
  [[ "${name}" == "Hyprland" ]] || return 0
  local src="${SRC_DIR}/${name}"
  if ! git -C "${src}" submodule update --init -- subprojects/udis86; then
    err "${name}: git submodule update --init subprojects/udis86 failed"
    exit 1
  fi
}

# in_progress_am <src_dir> — true if <src_dir> has a `git am` session left
# unresolved (its .git/rebase-apply dir still exists — the same state
# directory `git rebase`'s apply backend uses, but only `git am` is ever
# run by this script). Resolved via `git rev-parse --git-dir` rather than
# assuming "<src>/.git" so it also works if <src> is ever a linked
# worktree, where .git is a file, not a directory.
in_progress_am() {
  local src="$1" gitdir
  gitdir="$(git -C "${src}" rev-parse --git-dir 2>/dev/null)" || return 1
  [[ "${gitdir}" == /* ]] || gitdir="${src}/${gitdir}"
  [[ -d "${gitdir}/rebase-apply" ]]
}

# ensure_patched_checkout <name> — no-op unless <name> is aquamarine or
# Hyprland. See this script's header comment and global-constraints.md's
# patch artifact policy for the full workflow. Every git call here is
# guarded like cmake_build/meson_build_project's build steps: a failure
# names the project and stops the script. A failed `git am` additionally
# runs `git am --abort` before exiting, so the checkout is never left
# mid-am (which would otherwise let the *next* invocation's
# has_wsl_desktop_branch check mistake the conflicted tree for a normal
# iteration-mode checkout and hand it straight to cmake_build) — and as a
# second line of defense, an unresolved mid-am state found on entry (e.g.
# from a manually interrupted `git am`, or the abort above itself failing)
# is treated as a hard error rather than silently falling into iteration
# mode.
ensure_patched_checkout() {
  local name="$1"
  is_patched_project "${name}" || return 0

  local src="${SRC_DIR}/${name}" pdir tag
  pdir="$(patches_dir_for "${name}")"
  tag="$(lock_tag_for "${name}")"
  [[ -n "${tag}" ]] || { err "${name}: no pinned tag recorded in ${LOCK_FILE}"; exit 1; }

  local -a patches=()
  while IFS= read -r p; do [[ -n "${p}" ]] && patches+=("${p}"); done < <(patch_files_for "${pdir}")

  if [[ "${FRESH}" -eq 1 ]]; then
    if in_progress_am "${src}"; then
      log "${name}: --fresh, aborting an in-progress git am first"
      git -C "${src}" am --abort || { err "${name}: git am --abort failed"; exit 1; }
    fi
    if has_wsl_desktop_branch "${src}"; then
      log "${name}: --fresh, dropping existing wsl-desktop branch"
      git -C "${src}" checkout --quiet "${tag}" || { err "${name}: git checkout ${tag} failed"; exit 1; }
      git -C "${src}" branch -D wsl-desktop >&2 || { err "${name}: git branch -D wsl-desktop failed"; exit 1; }
    else
      log "${name}: --fresh, re-checking out pinned tag ${tag}"
      git -C "${src}" checkout --quiet "${tag}" || { err "${name}: git checkout ${tag} failed"; exit 1; }
    fi
  fi

  if in_progress_am "${src}"; then
    err "${name}: checkout at ${src} has an unresolved git am (a previous patch application failed and was never aborted) — rerun with --fresh to reset it, or resolve manually"
    exit 1
  fi

  if has_wsl_desktop_branch "${src}"; then
    log "${name}: wsl-desktop branch already exists, leaving checkout as-is (iteration mode)"
    return 0
  fi

  if [[ "${#patches[@]}" -eq 0 ]]; then
    log "${name}: no patches in ${pdir}, building pinned tag ${tag} as-is"
    git -C "${src}" checkout --quiet "${tag}" || { err "${name}: git checkout ${tag} failed"; exit 1; }
    return 0
  fi

  log "${name}: applying ${#patches[@]} patch(es) onto a fresh wsl-desktop branch from ${tag}"
  git -C "${src}" checkout --quiet -B wsl-desktop "${tag}" || { err "${name}: git checkout -B wsl-desktop failed"; exit 1; }
  if ! git -C "${src}" am --quiet "${patches[@]}"; then
    err "${name}: git am failed applying patches from ${pdir}"
    if git -C "${src}" am --abort; then
      err "${name}: aborted the failed git am — checkout is back at ${tag} on branch wsl-desktop"
    else
      err "${name}: git am --abort also failed — checkout at ${src} may be left mid-am, resolve manually"
    fi
    exit 1
  fi
}

# ---------------------------------------------------------------------------
# Build functions
# ---------------------------------------------------------------------------

# CMAKE_INSTALL_LIBDIR=lib, not GNUInstallDirs' Fedora-default lib64: cmake's
# find_package(CONFIG) only appends lib/cmake/<name> (and share/...) to a
# user-supplied CMAKE_PREFIX_PATH entry, not lib64/cmake/<name> — that
# suffix is only tried for CMAKE_SYSTEM_PREFIX_PATH roots (/usr,
# /usr/local). hyprwayland-scanner installs a CONFIG-mode CMake package
# that both aquamarine and Hyprland find_package() by name; under lib64 it
# would build fine here but be unfindable by them. See the identical note
# in bootstrap-deps.sh's build_glslang for how this was actually caught.
# This machine has a full, older hyprwm stack already installed system-wide
# (it's someone's live Hyprland desktop — see global-constraints.md). That
# creates a second, nastier version-shadowing problem beyond the lib64/lib
# one above: CMake's FindPkgConfig module force-sets
# PKG_CONFIG_ALLOW_SYSTEM_LIBS=1 before calling pkg-config (so it always
# gets an explicit -L for every dependency, even ones in "default" system
# dirs), then resolves each -l<name> to an absolute path via find_library
# using an *accumulating* HINTS list built by walking the combined -L/-l
# token stream left to right (see _pkg_find_libs in
# /usr/share/cmake/Modules/FindPkgConfig.cmake). Any -L a project's
# CMakeLists.txt already picked up for an *earlier*, unrelated system
# library in the same pkg_check_modules(...) call stays in that
# accumulated HINTS list for every -l after it — so once e.g. libdrm's
# system -L/usr/lib64 has been seen, a *later* hyprutils>=0.14.0 in the
# same call can resolve to the stale system libhyprutils.so (this
# machine's older ecosystem package) instead of the one this script just
# built into $PREFIX, even though hyprutils.pc itself correctly resolved
# from $PREFIX. This is silent — the .so exists, it just lacks newer
# symbols — so it only surfaces as a build-time or (worse) runtime
# failure somewhere downstream, not a configure error. Confirmed present
# on this box for hyprutils/hyprlang/hyprcursor/aquamarine, all four of
# which the system also ships. fix_pkgconfig_lib_cache below is a general,
# CMakeLists-agnostic fix: after configuring, check every pkgcfg_lib_*
# cache entry FindPkgConfig created, and if $PREFIX has its own build of
# that exact library but the cache entry points elsewhere, force it back.
#
# Blocking /usr/lib64 wholesale via CMAKE_IGNORE_PATH was tried first and
# rejected: it also hides genuinely system-only libraries these projects
# need (GLESv2/EGL for find_package(OpenGL COMPONENTS GLES3), which have
# no $PREFIX build at all), turning that REQUIRED find_package into a
# hard configure failure.
fix_pkgconfig_lib_cache() {
  local src="$1" build="$2"
  local cache="${build}/CMakeCache.txt"
  [[ -f "${cache}" ]] || return 0

  local -a overrides=()
  local line var cached_path base libname our_path
  while IFS= read -r line; do
    var="${line%%:FILEPATH=*}"
    cached_path="${line#*:FILEPATH=}"
    [[ "${cached_path}" == "${PREFIX}"/* ]] && continue
    base="$(basename -- "${cached_path}")"
    libname="${base#lib}"
    libname="${libname%%.so*}"
    our_path=""
    if [[ -e "${PREFIX}/lib/lib${libname}.so" ]]; then
      our_path="${PREFIX}/lib/lib${libname}.so"
    elif [[ -e "${PREFIX}/lib64/lib${libname}.so" ]]; then
      our_path="${PREFIX}/lib64/lib${libname}.so"
    fi
    [[ -n "${our_path}" ]] || continue
    log "  ${var}: cmake picked ${cached_path}, but \$PREFIX has its own lib${libname} — forcing ${our_path}"
    overrides+=("-D${var}:FILEPATH=${our_path}")
  done < <(grep -E '^pkgcfg_lib_[A-Za-z0-9_]+:FILEPATH=' "${cache}")

  [[ "${#overrides[@]}" -gt 0 ]] || return 0
  cmake -S "${src}" -B "${build}" "${overrides[@]}"
}

# extra_cxx_flags_for <name> — per-project CXX flag escape hatch. Empty
# for everyone except Hyprland, which needs one compiler-toolchain
# compatibility shim (see hyprland-cxx-compat.hpp: this machine's
# libstdc++ hasn't implemented std::ranges::starts_with yet, which
# src/helpers/MiscFunctions.cpp uses). -include force-includes it ahead
# of every translation unit without touching the pinned checkout itself.
extra_cxx_flags_for() {
  case "$1" in
    Hyprland) printf -- '-include %s/hyprland-cxx-compat.hpp' "${SCRIPT_DIR}" ;;
    *) printf '' ;;
  esac
}

cmake_build() {
  local name="$1" src="${SRC_DIR}/${1}" build="${SRC_DIR}/${1}/build"
  local log_file="${LOG_DIR}/${name}.log"
  local extra_cxx_flags
  extra_cxx_flags="$(extra_cxx_flags_for "${name}")"

  log "${name}: cmake configure (RelWithDebInfo) — log: ${log_file}"
  if ! cmake -S "${src}" -B "${build}" \
      -DCMAKE_BUILD_TYPE=RelWithDebInfo \
      -DCMAKE_INSTALL_PREFIX="${PREFIX}" \
      -DCMAKE_INSTALL_LIBDIR=lib \
      -DCMAKE_CXX_FLAGS="${extra_cxx_flags}" \
      >"${log_file}" 2>&1; then
    err "${name}: cmake configure failed — see ${log_file}"
    exit 1
  fi

  if ! fix_pkgconfig_lib_cache "${src}" "${build}" >>"${log_file}" 2>&1; then
    err "${name}: correcting pkg-config library resolution failed — see ${log_file}"
    exit 1
  fi

  log "${name}: cmake build -j${JOBS}"
  if ! cmake --build "${build}" -j"${JOBS}" >>"${log_file}" 2>&1; then
    err "${name}: build failed — see ${log_file}"
    exit 1
  fi

  log "${name}: cmake install"
  if ! cmake --install "${build}" >>"${log_file}" 2>&1; then
    err "${name}: install failed — see ${log_file}"
    exit 1
  fi

  log "${name}: done"
}

meson_build_project() {
  local name="$1" src="${SRC_DIR}/${1}" build="${SRC_DIR}/${1}/build"
  local log_file="${LOG_DIR}/${name}.log"

  # meson refuses to `setup` a directory it considers already configured
  # from a previous run; wipe it first so reruns (including a genuinely
  # failed prior attempt) are always a clean, predictable reconfigure.
  rm -rf -- "${build}"
  log "${name}: meson setup — log: ${log_file}"
  if ! meson setup "${build}" "${src}" \
      --prefix="${PREFIX}" \
      --buildtype=debugoptimized \
      --wrap-mode=nodownload \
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

system_for() {
  local name="$1" entry
  for entry in "${PROJECTS[@]}"; do
    if [[ "${entry%%:*}" == "${name}" ]]; then
      printf '%s' "${entry##*:}"
      return 0
    fi
  done
  return 1
}

main() {
  mkdir -p -- "${LOG_DIR}"

  local -a to_build=()
  if [[ -n "${PROJECT_FILTER}" ]]; then
    to_build=("${PROJECT_FILTER}")
  else
    local entry
    for entry in "${PROJECTS[@]}"; do
      to_build+=("${entry%%:*}")
    done
  fi

  local name system
  for name in "${to_build[@]}"; do
    system="$(system_for "${name}")"

    ensure_patched_checkout "${name}"
    ensure_hyprland_submodules "${name}"

    case "${system}" in
      cmake) cmake_build "${name}" ;;
      meson) meson_build_project "${name}" ;;
      *) err "internal: unknown build system for ${name}"; exit 1 ;;
    esac
  done

  log "build complete: ${to_build[*]}"
}

main
