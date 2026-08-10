#!/usr/bin/env bash
set -euo pipefail

# bootstrap-deps.sh — build every dependency the system is missing into
# build/prefix, without ever touching a package manager or sudo.
#
# Pattern: each dependency has a probe (pkg-config for most; a scratch
# `cmake --find-package`-style configure for glaze, which has no .pc) and a
# build_<name> function. If the probe already resolves, the build is
# skipped. Idempotent: re-running after a partial/failed run only (re)builds
# what still doesn't resolve; a dependency whose build already completed
# resolves via env.sh's PKG_CONFIG_PATH/CMAKE_PREFIX_PATH and is skipped.
#
# Dependency sources live in build/deps/<name>/src, out-of-tree build dirs
# (meson/cmake) in build/deps/<name>/build; everything installs into
# $PREFIX (build/prefix). Lua is the exception: Task 2's fetch-sources.sh
# already unpacked it at build/deps/lua-<ver>, and lua.org's Makefile builds
# in place.
#
# Usage: adapters/hyprland/scripts/bootstrap-deps.sh

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"

# Snapshot the pre-env.sh search paths so probes can tell "the system already
# has this" (resolves without $PREFIX) apart from "a previous run of this
# script already built it into $PREFIX" (resolves only with $PREFIX).
# SYSTEM_PATH matters too, not just PKG_CONFIG_PATH/CMAKE_PREFIX_PATH: cmake's
# find_package(CONFIG) also derives candidate prefixes from PATH (stripping a
# trailing /bin), and env.sh puts $PREFIX/bin on PATH — so glaze's "is this
# truly a system package" probe has to run with the pre-env.sh PATH too, or
# cmake finds $PREFIX/share/glaze via PATH regardless of CMAKE_PREFIX_PATH.
SYSTEM_PATH="${PATH}"
SYSTEM_PKG_CONFIG_PATH="${PKG_CONFIG_PATH:-}"
SYSTEM_CMAKE_PREFIX_PATH="${CMAKE_PREFIX_PATH:-}"

# shellcheck source=adapters/hyprland/scripts/env.sh
source "${SCRIPT_DIR}/env.sh"

DEPS_DIR="${REPO_ROOT}/build/deps"
JOBS="$(nproc)"

mkdir -p -- "${DEPS_DIR}" "${PREFIX}"

log() { echo "[bootstrap-deps] $*" >&2; }
err() { echo "[bootstrap-deps] ERROR: $*" >&2; }

# Ordered so the summary table prints deps in build order.
ORDER=()
declare -A STATUS # name -> system|built|skipped

record() {
  local name="$1" status="$2"
  if [[ -z "${STATUS[${name}]:-}" ]]; then
    ORDER+=("${name}")
  fi
  STATUS["${name}"]="${status}"
}

# ---------------------------------------------------------------------------
# Generic helpers
# ---------------------------------------------------------------------------

# git_shallow_clone <dest> <url> <tag>
# Idempotent: leaves an existing, valid checkout alone (a prior partial
# build may have already configured it in place). dest is always
# .../<dep-name>/src, so the dep name for logging is dest's
# grandparent-relative basename.
#
# Two complementary defenses against a clone interrupted mid-transfer, which
# would otherwise leave `dest` existing-but-corrupt and *permanently*
# trusted by the `[[ -d "${dest}" ]]` check every later run — failing
# configure/build against a broken tree until a human manually `rm -rf`s it:
#
#   1. Detect: if `dest` exists but `git rev-parse HEAD` fails in it (not a
#      valid checkout — e.g. a leftover from a kill/crash before this fix
#      existed, or any other corruption), remove it and re-clone instead of
#      trusting it.
#   2. Prevent recurrence: clone into a fresh sibling tmp path and rename
#      into place only once `git clone` itself exits 0, so from here on
#      `dest` can never come into existence in a partial state to begin
#      with — a kill mid-clone leaves only the orphaned tmp dir behind,
#      `dest` stays absent, and the next run cleanly re-clones.
git_shallow_clone() {
  local dest="$1" url="$2" tag="$3"
  local dep_name
  dep_name="$(basename -- "$(dirname -- "${dest}")")"

  if [[ -d "${dest}" ]]; then
    # `-e "${dest}/.git"` first, not just `git -C "${dest}" rev-parse`
    # alone: dest lives inside this repo's own working tree, and git's
    # directory discovery walks up to an *enclosing* repo whenever a
    # subdirectory has no `.git` of its own — so a bare rev-parse check
    # would silently "succeed" against wsl-desktop's own HEAD even when
    # dest has no checkout at all, defeating the whole check.
    if [[ -e "${dest}/.git" ]] && git -C "${dest}" rev-parse --verify -q HEAD >/dev/null 2>&1; then
      log "${dep_name}: source already present at ${dest}, skipping clone"
      return
    fi
    log "${dep_name}: ${dest} exists but is not a valid git checkout (likely an interrupted clone) — removing and re-cloning"
    rm -rf -- "${dest}"
  fi

  log "${dep_name}: cloning ${url} @ ${tag}"
  mkdir -p -- "$(dirname -- "${dest}")"
  local tmp_dest
  tmp_dest="$(mktemp -u -- "${dest}.tmp.XXXXXX")"
  if ! git clone --quiet --depth 1 --branch "${tag}" -- "${url}" "${tmp_dest}"; then
    rm -rf -- "${tmp_dest}"
    return 1
  fi
  mv -- "${tmp_dest}" "${dest}"
}

# meson_build <name> <src-dir> <build-dir> [extra meson setup args...]
# Wipes any stale build-dir from a previous failed/partial run so `meson
# setup` never trips over "directory already configured" and reruns are
# always a clean, predictable reconfigure.
meson_build() {
  local name="$1" src="$2" build="$3"
  shift 3
  rm -rf -- "${build}"
  log "${name}: meson setup"
  meson setup "${build}" "${src}" \
    --prefix="${PREFIX}" \
    --buildtype=release \
    --wrap-mode=nodownload \
    "$@"
  log "${name}: meson compile -j${JOBS}"
  meson compile -C "${build}" -j"${JOBS}"
  log "${name}: meson install"
  meson install -C "${build}"
}

# ---------------------------------------------------------------------------
# meson (the tool itself) — pip3 install --user, lands in ~/.local/bin which
# env.sh already put on PATH.
# ---------------------------------------------------------------------------

ensure_meson() {
  if command -v meson >/dev/null 2>&1; then
    log "meson: found $(command -v meson) ($(meson --version))"
    record meson-tool system
    return
  fi
  log "meson: not found, installing with pip3 install --user meson"
  pip3 install --user meson
  command -v meson >/dev/null 2>&1 || { err "meson: pip3 install --user meson did not put meson on PATH"; exit 1; }
  record meson-tool built
}

# ---------------------------------------------------------------------------
# hwdata v0.410 — plain (non-autotools) configure script, data files + .pc.
# https://github.com/vcrhonek/hwdata
# ---------------------------------------------------------------------------

build_hwdata() {
  local src="${DEPS_DIR}/hwdata/src"
  git_shallow_clone "${src}" https://github.com/vcrhonek/hwdata.git v0.410
  log "hwdata: configure + make install"
  ( cd "${src}" && ./configure --prefix="${PREFIX}" && make -j"${JOBS}" && make install )
}

# ---------------------------------------------------------------------------
# libdisplay-info 0.4.0 — meson. Optionally uses hwdata (required: false) for
# di-edid-decode's PNP vendor lookups, so build hwdata first.
# https://gitlab.freedesktop.org/emersion/libdisplay-info
# ---------------------------------------------------------------------------

build_libdisplay_info() {
  local src="${DEPS_DIR}/libdisplay-info/src" build="${DEPS_DIR}/libdisplay-info/build"
  git_shallow_clone "${src}" https://gitlab.freedesktop.org/emersion/libdisplay-info.git 0.4.0
  meson_build libdisplay-info "${src}" "${build}"
}

# ---------------------------------------------------------------------------
# libliftoff v0.5.0 — meson. werror=true is its default; turn it off so a
# newer host compiler emitting a warning the upstream CI never saw can't
# turn into a hard failure.
# https://gitlab.freedesktop.org/emersion/libliftoff
# ---------------------------------------------------------------------------

build_libliftoff() {
  local src="${DEPS_DIR}/libliftoff/src" build="${DEPS_DIR}/libliftoff/build"
  git_shallow_clone "${src}" https://gitlab.freedesktop.org/emersion/libliftoff.git v0.5.0
  meson_build libliftoff "${src}" "${build}" -Dwerror=false
}

# ---------------------------------------------------------------------------
# libxkbcommon xkbcommon-1.13.2 — meson, full build (base + x11) so both
# come from one consistent build: the system only has base xkbcommon 1.8.1,
# not libxkbcommon-x11. Installing our own base library into $PREFIX too is
# intentional (PKG_CONFIG_PATH puts $PREFIX first) so nothing links the x11
# extension against a different xkbcommon build than everything else.
#
# -Denable-tools=false: the xkbcli-info tool fails to compile in this
# release when xkeyboard-config's extensions paths resolve empty (a real
# upstream bug — tools/info.c reads DFLT_XKB_CONFIG_*_EXTENSIONS_PATH
# unconditionally, but config.h only defines those macros when the derived
# path is non-empty). We only need the libraries and their .pc files, not
# the CLI tools, so skip building them instead of patching upstream.
# https://github.com/xkbcommon/libxkbcommon
# ---------------------------------------------------------------------------

build_libxkbcommon() {
  local src="${DEPS_DIR}/libxkbcommon/src" build="${DEPS_DIR}/libxkbcommon/build"
  git_shallow_clone "${src}" https://github.com/xkbcommon/libxkbcommon.git xkbcommon-1.13.2
  meson_build libxkbcommon "${src}" "${build}" -Denable-x11=true -Denable-tools=false
}

# ---------------------------------------------------------------------------
# file/libmagic FILE5_48 — autotools, but built from the astron.com release
# tarball (ships a pre-generated ./configure) instead of a git clone, which
# would need autoreconf.
# https://astron.com/pub/file/
# ---------------------------------------------------------------------------

build_libmagic() {
  local dep_dir="${DEPS_DIR}/file" src="${DEPS_DIR}/file/src"
  local version=5.48
  if [[ ! -d "${src}" ]]; then
    mkdir -p -- "${dep_dir}"
    local tarball="${dep_dir}/file-${version}.tar.gz"
    log "file: downloading file-${version}.tar.gz from astron.com"
    curl -fsSL --max-time 120 -o "${tarball}" "https://astron.com/pub/file/file-${version}.tar.gz"
    tar -xzf "${tarball}" -C "${dep_dir}"
    rm -f -- "${tarball}"
    mv -- "${dep_dir}/file-${version}" "${src}"
  else
    log "file: source already present at ${src}, skipping download"
  fi
  log "file: configure + make install"
  ( cd "${src}" && ./configure --prefix="${PREFIX}" && make -j"${JOBS}" && make install )
}

# ---------------------------------------------------------------------------
# glaze v7.2.0 — header-only, cmake install. Version pinned to match
# Hyprland v0.56.2's CMakeLists.txt find_package(glaze 7...<8) / its own
# FetchContent fallback (GLAZE_VERSION v7.2.0).
# https://github.com/stephenberry/glaze
# ---------------------------------------------------------------------------

# glaze ships no pkg-config file — it's a CMake package (glazeConfig.cmake
# under share/glaze). Probe by actually running find_package() the same way
# Hyprland's CMakeLists.txt will, against the given CMAKE_PREFIX_PATH.
#
# No RETURN trap here on purpose: `trap ... RETURN` set inside a function is
# not function-scoped in bash — it keeps firing on every later function
# return in the script, against a `probe_dir` that no longer exists once
# this function's locals are gone, which crashes under `set -u`. Clean up
# explicitly on every path instead.
glaze_found() {
  local cmake_prefix_path="$1"
  local probe_dir rc
  probe_dir="$(mktemp -d)"
  cat >"${probe_dir}/CMakeLists.txt" <<'EOF'
cmake_minimum_required(VERSION 3.19)
project(glaze_probe NONE)
find_package(glaze 7...<8 REQUIRED)
EOF
  rc=0
  CMAKE_PREFIX_PATH="${cmake_prefix_path}" cmake -S "${probe_dir}" -B "${probe_dir}/build" >/dev/null 2>&1 || rc=1
  rm -rf -- "${probe_dir}"
  return "${rc}"
}

build_glaze() {
  local src="${DEPS_DIR}/glaze/src" build="${DEPS_DIR}/glaze/build"
  git_shallow_clone "${src}" https://github.com/stephenberry/glaze.git v7.2.0
  rm -rf -- "${build}"
  log "glaze: cmake configure"
  # glaze_DEVELOPER_MODE defaults ON for a top-level configure (which this
  # is, standalone in build/deps/glaze) via cmake_dependent_option(...
  # "PROJECT_IS_TOP_LEVEL" OFF) in cmake/variables.cmake. That pulls in
  # dev-mode.cmake's test suite, which needs boost::asio and other deps we
  # neither have nor want for a header-only install — force it off.
  cmake -S "${src}" -B "${build}" \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX="${PREFIX}" \
    -Dglaze_DEVELOPER_MODE=OFF \
    -Dglaze_BUILD_EXAMPLES=OFF
  log "glaze: cmake build + install"
  cmake --build "${build}" -j"${JOBS}" --target install
}

# ---------------------------------------------------------------------------
# lua 5.5.x — Task 2 already fetched build/deps/lua-5.5.x. lua.org ships no
# pkg-config file, so we write one after install.
#
# Pinned range is >=5.5 <5.6 (global-constraints.md), not "whatever lua
# resolves" — this machine's system lua.pc is 5.4.0, which pkg-config
# happily resolves but does NOT satisfy the pin, so this dependency cannot
# use the generic pc_need() (which would wrongly accept it as "system").
# ---------------------------------------------------------------------------

# lua_in_range <version> — true for any 5.5.y, matching ">=5.5 <5.6".
lua_in_range() {
  local v="$1" major minor
  major="${v%%.*}"
  minor="${v#*.}"
  minor="${minor%%.*}"
  [[ "${major}" == "5" && "${minor}" == "5" ]]
}

lua_src_dir() {
  find "${DEPS_DIR}" -maxdepth 1 -mindepth 1 -type d -name 'lua-5.5.*' -print | sort -V | tail -n1
}

build_lua() {
  local src
  src="$(lua_src_dir)"
  if [[ -z "${src}" ]]; then
    err "lua: no build/deps/lua-5.5.* directory found — run fetch-sources.sh first"
    exit 1
  fi
  local version
  version="$(basename -- "${src}")"
  version="${version#lua-}"

  log "lua: make linux + make install (${version})"
  ( cd "${src}" && make linux MYCFLAGS=-fPIC -j"${JOBS}" && make install INSTALL_TOP="${PREFIX}" )

  mkdir -p -- "${PREFIX}/lib/pkgconfig"
  sed \
    -e "s#@PREFIX@#${PREFIX}#g" \
    -e "s#@VERSION@#${version}#g" \
    >"${PREFIX}/lib/pkgconfig/lua.pc" <<'EOF'
prefix=@PREFIX@
libdir=${prefix}/lib
includedir=${prefix}/include

Name: Lua
Description: An Extensible Extension Language
Version: @VERSION@
Libs: -L${libdir} -llua -lm -ldl
Cflags: -I${includedir}
EOF
}

# need_lua — pc_need's system/skipped/built pattern, but gated on the
# resolved version actually being in range instead of merely resolving.
need_lua() {
  local v

  if v="$(PKG_CONFIG_PATH="${SYSTEM_PKG_CONFIG_PATH}" pkg-config --modversion lua 2>/dev/null)" && lua_in_range "${v}"; then
    log "lua: system package satisfies '>=5.5 <5.6' (${v})"
    record lua system
    return
  fi

  if v="$(pkg-config --modversion lua 2>/dev/null)" && lua_in_range "${v}"; then
    log "lua: already built into \$PREFIX by a previous run (${v})"
    record lua skipped
    return
  fi

  log "lua: no lua in range '>=5.5 <5.6' resolvable via pkg-config, building"
  build_lua

  v="$(pkg-config --modversion lua 2>/dev/null)" || { err "lua: build_lua completed but lua still doesn't resolve via pkg-config"; exit 1; }
  lua_in_range "${v}" || { err "lua: build_lua completed but resolved version ${v} is not in range '>=5.5 <5.6'"; exit 1; }
  log "lua: built, now resolves (${v})"
  record lua built
}

# ---------------------------------------------------------------------------
# librsvg 2.62.3 — meson + cargo. hyprgraphics' CMakeLists.txt lists
# librsvg-2.0 in its REQUIRED pkg_check_modules deps (no NOT_FOUND
# fallback), so unlike libspng (which hyprgraphics does not actually use —
# only its packaging metadata mentions it) this one is genuinely mandatory.
#
# Needs rustc >= 1.92.0 (librsvg's MSRV); this machine's default rustup
# toolchain may be older, so bump it with `rustup update stable` first —
# that's a user-level (~/.rustup) toolchain update, not a system package.
# ---------------------------------------------------------------------------

LIBRSVG_MSRV="1.92.0"

ensure_rustc_msrv() {
  local have
  have="$(rustc --version | awk '{print $2}')"
  if [[ "$(printf '%s\n' "${LIBRSVG_MSRV}" "${have}" | sort -V | head -n1)" == "${LIBRSVG_MSRV}" ]]; then
    log "rustc: ${have} satisfies librsvg's MSRV ${LIBRSVG_MSRV}"
    return
  fi
  log "rustc: ${have} is older than librsvg's MSRV ${LIBRSVG_MSRV}, running rustup update stable"
  rustup update stable
  have="$(rustc --version | awk '{print $2}')"
  if [[ "$(printf '%s\n' "${LIBRSVG_MSRV}" "${have}" | sort -V | head -n1)" != "${LIBRSVG_MSRV}" ]]; then
    err "rustc: still ${have} after rustup update stable, need >= ${LIBRSVG_MSRV}"
    exit 1
  fi
}

# librsvg's meson.build hard-requires the `cargo-cbuild` program (from the
# cargo-c crate) to drive the Rust half of the build — `cargo install
# cargo-c` if it's not already on PATH. User-level (~/.cargo/bin), not a
# system package.
ensure_cargo_c() {
  if command -v cargo-cbuild >/dev/null 2>&1; then
    log "cargo-cbuild: found $(command -v cargo-cbuild)"
    return
  fi
  log "cargo-cbuild: not found, running cargo install cargo-c"
  cargo install cargo-c
  command -v cargo-cbuild >/dev/null 2>&1 || { err "cargo-cbuild: cargo install cargo-c did not put cargo-cbuild on PATH"; exit 1; }
}

build_librsvg() {
  ensure_rustc_msrv
  ensure_cargo_c
  local src="${DEPS_DIR}/librsvg/src" build="${DEPS_DIR}/librsvg/build"
  git_shallow_clone "${src}" https://gitlab.gnome.org/GNOME/librsvg.git 2.62.3
  meson_build librsvg "${src}" "${build}" \
    -Dintrospection=disabled \
    -Dvala=disabled \
    -Ddocs=disabled \
    -Dtests=false \
    -Dpixbuf-loader=disabled \
    -Drsvg-convert=disabled
}

# ---------------------------------------------------------------------------
# need() { pkg-config --exists "$1" || build_"$2"; } pattern, generalized to
# accept >1 pkg-config name (e.g. hyprgraphics wants libmagic, which is the
# .pc name; xkbcommon-x11 is its own .pc distinct from base xkbcommon) and
# to record system/built/skipped status for the summary table. "system"
# means it resolves without $PREFIX at all; "skipped" means it only resolves
# once $PREFIX is on PKG_CONFIG_PATH (a previous run already built it here);
# "built" means this run built it.
# ---------------------------------------------------------------------------

pc_need() {
  local status_name="$1" build_fn="$2"
  shift 2
  local pc_names=("$@")

  if PKG_CONFIG_PATH="${SYSTEM_PKG_CONFIG_PATH}" pkg-config --exists "${pc_names[@]}"; then
    log "${status_name}: system package satisfies '${pc_names[*]}' ($(pkg-config --modversion "${pc_names[0]}"))"
    record "${status_name}" system
    return
  fi

  if pkg-config --exists "${pc_names[@]}"; then
    log "${status_name}: already built into \$PREFIX by a previous run ($(pkg-config --modversion "${pc_names[0]}"))"
    record "${status_name}" skipped
    return
  fi

  log "${status_name}: '${pc_names[*]}' not resolvable via pkg-config, building"
  "${build_fn}"

  if ! pkg-config --exists "${pc_names[@]}"; then
    err "${status_name}: ${build_fn} completed but '${pc_names[*]}' still doesn't resolve via pkg-config"
    exit 1
  fi
  log "${status_name}: built, now resolves ($(pkg-config --modversion "${pc_names[0]}"))"
  record "${status_name}" built
}

main() {
  ensure_meson

  pc_need hwdata build_hwdata hwdata
  pc_need libdisplay-info build_libdisplay_info libdisplay-info
  pc_need libliftoff build_libliftoff libliftoff
  pc_need xkbcommon-x11 build_libxkbcommon xkbcommon-x11
  pc_need libmagic build_libmagic libmagic
  pc_need librsvg-2.0 build_librsvg librsvg-2.0

  if PATH="${SYSTEM_PATH}" glaze_found "${SYSTEM_CMAKE_PREFIX_PATH}"; then
    log "glaze: system package satisfies find_package(glaze)"
    record glaze system
  elif glaze_found "${CMAKE_PREFIX_PATH}"; then
    log "glaze: already built into \$PREFIX by a previous run"
    record glaze skipped
  else
    log "glaze: not found, building"
    build_glaze
    glaze_found "${CMAKE_PREFIX_PATH}" || { err "glaze: build_glaze completed but find_package(glaze) still fails"; exit 1; }
    log "glaze: built, now resolves"
    record glaze built
  fi

  need_lua

  echo
  echo "dependency bootstrap summary:"
  printf '%-18s %s\n' "dep" "status"
  printf '%-18s %s\n' "---" "------"
  for name in "${ORDER[@]}"; do
    printf '%-18s %s\n' "${name}" "${STATUS[${name}]}"
  done
}

main "$@"
