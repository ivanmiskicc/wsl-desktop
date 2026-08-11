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
# GNU readline 8.3 — autotools release tarball from ftp.gnu.org (like
# libmagic above, no git clone: readline's canonical distribution is
# release tarballs, not a tagged git repo). Hyprland's hyprctl subproject
# (hyprctl/CMakeLists.txt) pkg_check_modules's plain "readline"; this
# machine's libreadline.so.8 came in only as some other package's runtime
# dependency — no readline-devel, so no headers, no .pc, no unversioned
# .so. 8.3 ships its own readline.pc.in (older releases didn't), so a
# plain ./configure && make install would be enough for the *static* lib
# — but its shlib/Makefile builds the *shared* one (what we actually
# want) with an empty SHLIB_LIBS on this host's linux flavor, even though
# configure's own TERMCAP_LIB detection correctly found `-ltermcap`
# resolves (confirmed separately: /usr/lib64/libtermcap.so exists and
# links fine). The result is a libreadline.so with UP/BC/PC/tgetent/etc.
# left as unresolved externals it expects the *loading program* to
# provide — invisible when bash loads it (bash links ncurses itself), but
# once $PREFIX/lib is on every process's LD_LIBRARY_PATH (env.sh), any
# other readline-linked system tool that doesn't *also* link ncurses
# itself (this box's `awk`/gawk, at least) picks up our copy and crashes
# with "undefined symbol: UP" — self-inflicted, no downstream user
# needed: build-stack.sh's own `awk` call broke immediately. Overriding
# SHLIB_LIBS=-ltermcap on the make invocation (the exact value configure
# already decided TERMCAP_LIB should be) makes the .so self-contained.
#
# That still leaves readline.pc itself broken for anyone doing
# `pkg-config --cflags` (not just --libs): it carries a
# `Requires.private: termcap` line, and this system has no termcap.pc at
# all (only the bare .so — see above), so pkg-config hard-fails
# resolving it ("Package 'termcap' ... not found") for *every* query,
# cflags included, which is exactly the flags Hyprland's hyprctl target
# needs. Now that libreadline.so links -ltermcap itself, nothing actually
# needs that Requires.private line to be resolvable — strip it.
# https://ftp.gnu.org/gnu/readline/
# ---------------------------------------------------------------------------

build_readline() {
  local dep_dir="${DEPS_DIR}/readline" src="${DEPS_DIR}/readline/src"
  local version=8.3
  if [[ ! -d "${src}" ]]; then
    mkdir -p -- "${dep_dir}"
    local tarball="${dep_dir}/readline-${version}.tar.gz"
    log "readline: downloading readline-${version}.tar.gz from ftp.gnu.org"
    curl -fsSL --max-time 120 -o "${tarball}" "https://ftp.gnu.org/gnu/readline/readline-${version}.tar.gz"
    tar -xzf "${tarball}" -C "${dep_dir}"
    rm -f -- "${tarball}"
    mv -- "${dep_dir}/readline-${version}" "${src}"
  else
    log "readline: source already present at ${src}, skipping download"
  fi
  log "readline: configure + make install (SHLIB_LIBS=-ltermcap, see comment above)"
  ( cd "${src}" && ./configure --prefix="${PREFIX}" && make -j"${JOBS}" SHLIB_LIBS=-ltermcap && make install SHLIB_LIBS=-ltermcap )
  log "readline: stripping unresolvable Requires.private: termcap from readline.pc (see comment above)"
  sed -i '/^Requires\.private:\s*termcap\s*$/d' "${PREFIX}/lib/pkgconfig/readline.pc"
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
# Needs rustc >= 1.92.0 (librsvg's MSRV). If the toolchain already on PATH is
# older, install the MSRV as its OWN rustup toolchain and select it for this
# process tree with RUSTUP_TOOLCHAIN — never `rustup update stable` and never
# `rustup default`. Both of those mutate state shared with every other Rust
# project on the machine (the `stable` channel's contents, or which toolchain
# every unqualified `cargo` invocation gets); nothing this script does to make
# ONE optional dependency build is allowed to change what the rest of the
# user's system compiles with. `rustup toolchain install <version>` only adds a
# toolchain, and RUSTUP_TOOLCHAIN scopes the choice to this script and the
# builds it spawns.
#
# With librsvg2-devel documented in docs/install-wsl.md §1 this path rarely
# fires at all — it is the from-source fallback for a system that lacks it.
# ---------------------------------------------------------------------------

LIBRSVG_MSRV="1.92.0"

ensure_rustc_msrv() {
  local have
  have="$(rustc --version | awk '{print $2}')"
  if [[ "$(printf '%s\n' "${LIBRSVG_MSRV}" "${have}" | sort -V | head -n1)" == "${LIBRSVG_MSRV}" ]]; then
    log "rustc: ${have} satisfies librsvg's MSRV ${LIBRSVG_MSRV}"
    return
  fi
  log "rustc: ${have} is older than librsvg's MSRV ${LIBRSVG_MSRV}, installing toolchain ${LIBRSVG_MSRV} (scoped to this build, global default untouched)"
  rustup toolchain install "${LIBRSVG_MSRV}" --profile minimal
  export RUSTUP_TOOLCHAIN="${LIBRSVG_MSRV}"
  have="$(rustc --version | awk '{print $2}')"
  if [[ "$(printf '%s\n' "${LIBRSVG_MSRV}" "${have}" | sort -V | head -n1)" != "${LIBRSVG_MSRV}" ]]; then
    err "rustc: still ${have} under RUSTUP_TOOLCHAIN=${LIBRSVG_MSRV}, need >= ${LIBRSVG_MSRV}"
    exit 1
  fi
  log "rustc: now ${have} via RUSTUP_TOOLCHAIN=${RUSTUP_TOOLCHAIN}"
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
# pugixml v1.16 — cmake, ships its own pkg-config template. Needed by
# hyprwayland-scanner (the first project in build-stack.sh's order) to
# parse the wayland protocol XML it scans.
# https://github.com/zeux/pugixml
# ---------------------------------------------------------------------------

build_pugixml() {
  local src="${DEPS_DIR}/pugixml/src" build="${DEPS_DIR}/pugixml/build"
  git_shallow_clone "${src}" https://github.com/zeux/pugixml.git v1.16
  rm -rf -- "${build}"
  log "pugixml: cmake configure"
  cmake -S "${src}" -B "${build}" \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX="${PREFIX}" \
    -DBUILD_SHARED_LIBS=ON
  log "pugixml: cmake build + install"
  cmake --build "${build}" -j"${JOBS}" --target install
}

# ---------------------------------------------------------------------------
# wayland-protocols 1.49 — meson. Hyprland v0.56.2 requires
# wayland-protocols>=1.49; this machine's system package is 1.48, one patch
# release short, so pkg-config genuinely can't satisfy the pin and this one
# has to be built into $PREFIX despite a close system version existing.
#
# 1.49's XML uses the `frozen` interface attribute, added to wayland core's
# protocol.dtd only in wayland 1.25 (this machine has system wayland
# 1.24.0). wayland-protocols' own meson build optionally self-generates
# convenience enum headers (installed to include/wayland-protocols/*-enum.h)
# by running `wayland-scanner --strict enum-header` against every protocol
# XML; with the older DTD, `--strict` hard-fails validating any 1.49
# protocol using `frozen` (color-management-v1.xml, at least — confirmed by
# direct testing).
#
# Originally (this adapter's first consumer, Hyprland/aquamarine) that
# generation step was skippable outright: Hyprland/aquamarine consume the
# *.xml files directly via hyprwayland-scanner, never wayland-protocols' own
# generated headers, so the fix here used to be shadowing wayland-scanner
# with a deliberately-too-old-to-match .pc file to make wayland-protocols'
# `dependency('wayland-scanner', ..., required: false).found()` check
# report "not found" and skip the whole step. The wlroots adapter (task 2)
# broke that assumption: wlroots 0.20.2's own public headers (e.g.
# include/wlr/types/wlr_color_management_v1.h) directly
# `#include <wayland-protocols/color-management-v1-enum.h>`, so these
# headers are no longer optional/unused — without them in $PREFIX,
# wlroots' build falls back to /usr/include/wayland-protocols' pre-existing
# copy (from this machine's older, system-package wayland-protocols 1.48),
# which lacks entries 1.49 added (e.g. windows_bt2100), producing an
# internally-inconsistent generated header, and wlroots fails to compile.
#
# Fix: still shadow wayland-scanner (needed either way — dep_scanner.found()
# has no other effect in wayland-protocols' meson.build than gating this one
# step, so nothing else changes), but the shadow .pc's `wayland_scanner`
# variable now points at a wrapper script that strips `--strict` and execs
# the real wayland-scanner, instead of pointing nowhere via a fake
# too-low version. Without `--strict` the same DTD check runs as a
# non-fatal warning on stderr and still emits complete, correct output for
# every protocol, `frozen` included — confirmed by direct testing. This
# still doesn't require building our own newer libwayland/wayland-scanner
# just to get a newer bundled DTD, which would be a much bigger dependency
# to take on for one validation flag.
# https://gitlab.freedesktop.org/wayland/wayland-protocols
# ---------------------------------------------------------------------------

build_wayland_protocols() {
  local src="${DEPS_DIR}/wayland-protocols/src" build="${DEPS_DIR}/wayland-protocols/build"
  git_shallow_clone "${src}" https://gitlab.freedesktop.org/wayland/wayland-protocols.git 1.49

  local shim_dir="${DEPS_DIR}/wayland-protocols/scanner-shim"
  mkdir -p -- "${shim_dir}"

  local real_scanner_version
  real_scanner_version="$(wayland-scanner --version 2>&1 | awk '{print $2}')"
  [[ -n "${real_scanner_version}" ]] || { err "wayland-protocols: couldn't parse 'wayland-scanner --version' output"; exit 1; }

  local wrapper="${shim_dir}/wayland-scanner-nostrict"
  cat >"${wrapper}" <<'WRAPEOF'
#!/usr/bin/env bash
# Strip --strict before exec'ing the real wayland-scanner — see
# build_wayland_protocols's comment in bootstrap-deps.sh.
set -euo pipefail
args=()
for arg in "$@"; do
  [[ "${arg}" == "--strict" ]] && continue
  args+=("${arg}")
done
exec wayland-scanner "${args[@]}"
WRAPEOF
  chmod +x -- "${wrapper}"

  cat >"${shim_dir}/wayland-scanner.pc" <<EOF
Name: Wayland Scanner (--strict stripped by wsl-desktop bootstrap-deps.sh)
Description: wraps the real wayland-scanner (version ${real_scanner_version}) to drop --strict, so wayland-protocols' self-generated enum headers build against this machine's older DTD (see build_wayland_protocols comment in bootstrap-deps.sh)
Version: ${real_scanner_version}
wayland_scanner=${wrapper}
EOF

  rm -rf -- "${build}"
  log "wayland-protocols: meson setup (wayland-scanner wrapped to drop --strict)"
  PKG_CONFIG_PATH="${shim_dir}:${PKG_CONFIG_PATH}" meson setup "${build}" "${src}" \
    --prefix="${PREFIX}" \
    --buildtype=release \
    --wrap-mode=nodownload \
    -Dtests=false
  log "wayland-protocols: meson compile -j${JOBS}"
  meson compile -C "${build}" -j"${JOBS}"
  log "wayland-protocols: meson install"
  meson install -C "${build}"
}

# need_wayland_protocols — pc_need's system/skipped/built pattern, but (like
# need_lua) gated on a version constraint rather than mere resolution: the
# system package genuinely resolves via pkg-config (1.48), just one patch
# release below the >=1.49 pin, so pc_need's plain `--exists` would wrongly
# accept it. Also checks a representative installed enum header
# (xdg-shell-enum.h — a stable, always-generated protocol), not just the
# pkg-config version: a $PREFIX build from before the wlroots adapter
# (task 2) resolves the version fine but has no include/wayland-protocols/
# at all (the old too-old-version scanner shim skipped that step
# entirely), which must be detected as incomplete and rebuilt rather than
# reported as already satisfied.
need_wayland_protocols() {
  local v

  if PKG_CONFIG_PATH="${SYSTEM_PKG_CONFIG_PATH}" pkg-config --exists 'wayland-protocols >= 1.49'; then
    v="$(PKG_CONFIG_PATH="${SYSTEM_PKG_CONFIG_PATH}" pkg-config --modversion wayland-protocols)"
    log "wayland-protocols: system package satisfies '>=1.49' (${v})"
    record wayland-protocols system
    return
  fi

  if pkg-config --exists 'wayland-protocols >= 1.49' && [[ -f "${PREFIX}/include/wayland-protocols/xdg-shell-enum.h" ]]; then
    v="$(pkg-config --modversion wayland-protocols)"
    log "wayland-protocols: already built into \$PREFIX by a previous run (${v}, enum headers present)"
    record wayland-protocols skipped
    return
  fi

  log "wayland-protocols: no complete wayland-protocols>=1.49 (incl. enum headers) resolvable via pkg-config, building"
  build_wayland_protocols

  pkg-config --exists 'wayland-protocols >= 1.49' || { err "wayland-protocols: build_wayland_protocols completed but wayland-protocols>=1.49 still doesn't resolve"; exit 1; }
  [[ -f "${PREFIX}/include/wayland-protocols/xdg-shell-enum.h" ]] || { err "wayland-protocols: build_wayland_protocols completed but ${PREFIX}/include/wayland-protocols/xdg-shell-enum.h is still missing"; exit 1; }
  v="$(pkg-config --modversion wayland-protocols)"
  log "wayland-protocols: built, now resolves (${v})"
  record wayland-protocols built
}

# ---------------------------------------------------------------------------
# muparser v2.3.5 — cmake, ships its own pkg-config template.
# https://github.com/beltoforion/muparser
# ---------------------------------------------------------------------------

build_muparser() {
  local src="${DEPS_DIR}/muparser/src" build="${DEPS_DIR}/muparser/build"
  git_shallow_clone "${src}" https://github.com/beltoforion/muparser.git v2.3.5
  rm -rf -- "${build}"
  log "muparser: cmake configure"
  cmake -S "${src}" -B "${build}" \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX="${PREFIX}" \
    -DENABLE_SAMPLES=OFF \
    -DENABLE_OPENMP=OFF
  log "muparser: cmake build + install"
  cmake --build "${build}" -j"${JOBS}" --target install
}

# ---------------------------------------------------------------------------
# Little-CMS (lcms2) lcms2.19 — autotools, but (like hwdata) the release tag
# ships a pre-generated ./configure so no autoreconf is needed.
# https://github.com/mm2/Little-CMS
# ---------------------------------------------------------------------------

build_lcms2() {
  local src="${DEPS_DIR}/lcms2/src"
  git_shallow_clone "${src}" https://github.com/mm2/Little-CMS.git lcms2.19
  log "lcms2: configure + make install"
  ( cd "${src}" && ./configure --prefix="${PREFIX}" && make -j"${JOBS}" && make install )
}

# ---------------------------------------------------------------------------
# libei 1.6.0 — meson. Provides both libei-1.0 (client) and libeis-1.0
# (server); Hyprland only needs libeis-1.0, but building both is the normal
# way to consume this project. liboeffis (needs a system D-Bus/systemd
# dependency) and tests/docs are disabled — none of that is needed here.
# https://gitlab.freedesktop.org/libinput/libei
# ---------------------------------------------------------------------------

build_libei() {
  local src="${DEPS_DIR}/libei/src" build="${DEPS_DIR}/libei/build"
  git_shallow_clone "${src}" https://gitlab.freedesktop.org/libinput/libei.git 1.6.0
  meson_build libei "${src}" "${build}" \
    -Dtests=disabled \
    -Dliboeffis=disabled \
    -Dlibei=enabled \
    -Dlibeis=enabled
}

# ---------------------------------------------------------------------------
# glslang 16.5.0 — cmake, CMake-CONFIG-only package (no .pc file); Hyprland
# links glslang::glslang / glslang::glslang-default-resource-limits /
# glslang::SPIRV for its shader compiler. ENABLE_OPT and the glslang
# binaries/tests all pull in SPIRV-Tools, which we don't have and don't
# need just to get the glslang *library* — disable them.
# https://github.com/KhronosGroup/glslang
# ---------------------------------------------------------------------------

# Probe by running find_package() the same way Hyprland's CMakeLists.txt
# will, against the given CMAKE_PREFIX_PATH — glslang has no pkg-config
# file, so pc_need's pattern doesn't apply. Mirrors glaze_found below.
#
# `project(glslang_probe CXX)`, not `NONE` like glaze_found: glslang-config
# .cmake does `find_dependency(Threads)`, and FindThreads.cmake itself
# hard-errors ("only works if either C or CXX language is enabled") unless a
# compiler is enabled — glaze's config has no such dependency, so its NONE
# probe is fine, but glslang's needs a real language enabled to even load.
glslang_found() {
  local cmake_prefix_path="$1"
  local probe_dir rc
  probe_dir="$(mktemp -d)"
  cat >"${probe_dir}/CMakeLists.txt" <<'EOF'
cmake_minimum_required(VERSION 3.19)
project(glslang_probe CXX)
find_package(glslang CONFIG REQUIRED)
EOF
  rc=0
  CMAKE_PREFIX_PATH="${cmake_prefix_path}" cmake -S "${probe_dir}" -B "${probe_dir}/build" >/dev/null 2>&1 || rc=1
  rm -rf -- "${probe_dir}"
  return "${rc}"
}

build_glslang() {
  local src="${DEPS_DIR}/glslang/src" build="${DEPS_DIR}/glslang/build"
  git_shallow_clone "${src}" https://github.com/KhronosGroup/glslang.git 16.5.0
  rm -rf -- "${build}"
  log "glslang: cmake configure"
  # CMAKE_INSTALL_LIBDIR=lib, not GNUInstallDirs' Fedora-default lib64:
  # find_package(CONFIG) only appends lib/cmake/<name> (and share/cmake
  # /<name>) to a *user-supplied* CMAKE_PREFIX_PATH entry — lib64/cmake is
  # apparently only tried for CMAKE_SYSTEM_PREFIX_PATH roots (/usr,
  # /usr/local), not ours. Installing glslang's *-config.cmake under lib64
  # left it unfindable via CMAKE_PREFIX_PATH="${PREFIX}" even though the
  # file was right there. Same reasoning applies to build-stack.sh's own
  # cmake projects (hyprwayland-scanner ships a CONFIG package aquamarine
  # and Hyprland both find_package() by name).
  cmake -S "${src}" -B "${build}" \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX="${PREFIX}" \
    -DCMAKE_INSTALL_LIBDIR=lib \
    -DGLSLANG_TESTS=OFF \
    -DENABLE_GLSLANG_BINARIES=OFF \
    -DENABLE_OPT=OFF \
    -DBUILD_EXTERNAL=OFF \
    -DGLSLANG_ENABLE_INSTALL=ON
  log "glslang: cmake build + install"
  cmake --build "${build}" -j"${JOBS}" --target install
}

# ---------------------------------------------------------------------------
# json-c 0.19 — cmake, ships its own pkg-config template
# (json-c.pc.in -> json-c.pc). Needed by the wlroots/sway adapter: sway's
# meson.build requires json-c>=0.13 for config parsing and IPC, and this
# machine has no json-c package at all (not even an older system one).
#
# DISABLE_WERROR=ON for the same reason as libliftoff's -Dwerror=false
# above: a newer host compiler emitting a warning upstream's CI never saw
# must not turn into a hard failure. BUILD_APPS=OFF skips json-c's own
# demo/test binaries (json_parse, etc.) — sway only links the library.
# CMAKE_INSTALL_LIBDIR=lib for the same find_package/pkg-config-path
# consistency reason as every other cmake dependency here.
# https://github.com/json-c/json-c
# ---------------------------------------------------------------------------

build_json_c() {
  local src="${DEPS_DIR}/json-c/src" build="${DEPS_DIR}/json-c/build"
  git_shallow_clone "${src}" https://github.com/json-c/json-c.git json-c-0.19-20260627
  rm -rf -- "${build}"
  log "json-c: cmake configure"
  cmake -S "${src}" -B "${build}" \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX="${PREFIX}" \
    -DCMAKE_INSTALL_LIBDIR=lib \
    -DDISABLE_WERROR=ON \
    -DBUILD_APPS=OFF
  log "json-c: cmake build + install"
  cmake --build "${build}" -j"${JOBS}" --target install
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
  pc_need readline build_readline readline
  pc_need librsvg-2.0 build_librsvg librsvg-2.0
  pc_need pugixml build_pugixml pugixml
  need_wayland_protocols
  pc_need muparser build_muparser muparser
  pc_need lcms2 build_lcms2 lcms2
  pc_need libeis-1.0 build_libei libeis-1.0
  pc_need json-c build_json_c json-c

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

  if PATH="${SYSTEM_PATH}" glslang_found "${SYSTEM_CMAKE_PREFIX_PATH}"; then
    log "glslang: system package satisfies find_package(glslang)"
    record glslang system
  elif glslang_found "${CMAKE_PREFIX_PATH}"; then
    log "glslang: already built into \$PREFIX by a previous run"
    record glslang skipped
  else
    log "glslang: not found, building"
    build_glslang
    glslang_found "${CMAKE_PREFIX_PATH}" || { err "glslang: build_glslang completed but find_package(glslang) still fails"; exit 1; }
    log "glslang: built, now resolves"
    record glslang built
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
