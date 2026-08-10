#!/usr/bin/env bash
set -euo pipefail

# fetch-sources.sh — clone the pinned Hyprland-ecosystem repos and download the
# pinned Lua release into build/, then (re)write adapters/hyprland/sources.lock.
#
# Idempotent: re-running with everything already present just verifies each
# checkout against the lock and exits quickly without touching the network
# for git repos already on disk.
#
# Usage:
#   fetch-sources.sh                  # fetch/verify everything
#   fetch-sources.sh --refetch <name> # force a clean re-fetch of one project
#                                      # (repo name, or "lua")

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/../../.." >/dev/null 2>&1 && pwd)"
SRC_DIR="${REPO_ROOT}/build/src"
DEPS_DIR="${REPO_ROOT}/build/deps"
LOCK_FILE="${REPO_ROOT}/adapters/hyprland/sources.lock"

GITHUB_ORG_URL="https://github.com/hyprwm"

# "<name> <tag> <clone-mode>" — clone-mode is "full" (tags + history, for
# projects later tasks branch and patch) or "shallow" (depth-1, build-only).
PROJECTS=(
  "hyprwayland-scanner v0.4.6 shallow"
  "hyprutils v0.14.0 shallow"
  "hyprlang v0.6.8 shallow"
  "hyprgraphics v0.5.1 shallow"
  "hyprcursor v0.1.13 shallow"
  "hyprwire v0.3.1 shallow"
  "hyprland-protocols v0.7.0 shallow"
  "aquamarine v0.14.0 full"
  "Hyprland v0.56.2 full"
)

AQUAMARINE_SHA_PREFIX="a79fb21"
HYPRLAND_SHA_PREFIX="efb5099"

LUA_FTP_URL="https://www.lua.org/ftp/"
LUA_MIN_MINOR=5
LUA_MAX_MINOR=5

REFETCH_NAME=""

usage() {
  echo "Usage: $(basename -- "$0") [--refetch <name>]" >&2
  exit 1
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --refetch)
      [[ $# -ge 2 ]] || usage
      REFETCH_NAME="$2"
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

# Both go to stderr: clone_or_verify's stdout (the lock line) is captured via
# command substitution, so anything printed here must not land on stdout.
log() { echo "[fetch-sources] $*" >&2; }
err() { echo "[fetch-sources] ERROR: $*" >&2; }

if [[ -n "${REFETCH_NAME}" ]]; then
  known="lua"
  for entry in "${PROJECTS[@]}"; do
    known+=" ${entry%% *}"
  done
  case " ${known} " in
    *" ${REFETCH_NAME} "*) ;;
    *)
      err "unknown --refetch target '${REFETCH_NAME}'; known names: ${known}"
      exit 1
      ;;
  esac
fi

mkdir -p -- "${SRC_DIR}" "${DEPS_DIR}"

# Look up the sha recorded for a given project name in the current lock file,
# if any. Empty output means "no prior record" (first run, or new project).
lock_sha_for() {
  local name="$1"
  [[ -f "${LOCK_FILE}" ]] || return 0
  awk -v n="${name}" '$1 == n { print $3 }' "${LOCK_FILE}"
}

# Clone (or verify an existing checkout of) one pinned project. Prints the
# "<name> <tag> <sha>" lock line for it on stdout.
clone_or_verify() {
  local name="$1" tag="$2" mode="$3"
  local dest="${SRC_DIR}/${name}"
  local url="${GITHUB_ORG_URL}/${name}"

  if [[ "${REFETCH_NAME}" == "${name}" && -d "${dest}" ]]; then
    log "${name}: --refetch requested, removing ${dest}"
    rm -rf -- "${dest}"
  fi

  if [[ -d "${dest}" ]]; then
    local expected_sha actual_sha
    expected_sha="$(lock_sha_for "${name}")"
    # Resolve the pinned TAG's commit, not HEAD: later tasks check out a
    # patch-authoring branch on top of this tag in aquamarine/Hyprland, and
    # re-running this script must keep verifying the pin, not the branch tip.
    actual_sha="$(git -C "${dest}" rev-parse "${tag}^{commit}")"
    if [[ -n "${expected_sha}" && "${actual_sha}" != "${expected_sha}" ]]; then
      err "${name}: tag ${tag} (${actual_sha}) does not match sources.lock (${expected_sha})."
      err "${name}: run with --refetch ${name} to force a clean re-clone."
      exit 1
    fi
    log "${name}: already present at ${actual_sha}, skipping clone"
  else
    log "${name}: cloning ${url} @ ${tag} (${mode})"
    if [[ "${mode}" == "full" ]]; then
      git clone --quiet --branch "${tag}" --no-single-branch -- "${url}" "${dest}"
    else
      git clone --quiet --branch "${tag}" --depth 1 -- "${url}" "${dest}"
    fi
  fi

  local sha
  sha="$(git -C "${dest}" rev-parse "${tag}^{commit}")"

  case "${name}" in
    aquamarine)
      if [[ "${sha}" != "${AQUAMARINE_SHA_PREFIX}"* ]]; then
        err "aquamarine tag ${tag} (${sha}) does not start with the required pin prefix ${AQUAMARINE_SHA_PREFIX}"
        exit 1
      fi
      ;;
    Hyprland)
      if [[ "${sha}" != "${HYPRLAND_SHA_PREFIX}"* ]]; then
        err "Hyprland tag ${tag} (${sha}) does not start with the required pin prefix ${HYPRLAND_SHA_PREFIX}"
        exit 1
      fi
      ;;
  esac

  printf '%s %s %s\n' "${name}" "${tag}" "${sha}"
}

# Download and extract the newest 5.5.x Lua release into build/deps/, unless
# a matching tree is already there (or --refetch lua forces a fresh pull).
fetch_lua() {
  local existing
  existing="$(find "${DEPS_DIR}" -maxdepth 1 -mindepth 1 -type d -name 'lua-5.5.*' -print | sort -V | tail -n1)"

  if [[ "${REFETCH_NAME}" == "lua" && -n "${existing}" ]]; then
    log "lua: --refetch requested, removing ${existing}"
    rm -rf -- "${existing}"
    existing=""
  fi

  if [[ -n "${existing}" ]]; then
    log "lua: already present at ${existing}, skipping download"
    return
  fi

  log "lua: querying ${LUA_FTP_URL} for the newest 5.5.x release"
  local index
  index="$(curl -fsSL --max-time 30 "${LUA_FTP_URL}")"

  local version
  # "|| true": under pipefail, grep finding zero matches makes the whole
  # pipeline (and thus this assignment) fail, which set -e would treat as a
  # fatal error before the -z check below ever runs. Degrade a genuine
  # zero-match case to an empty $version instead, so the check below fires.
  version="$(grep -oE 'lua-5\.5\.[0-9]+\.tar\.gz' <<<"${index}" \
    | sed -e 's/^lua-//' -e 's/\.tar\.gz$//' \
    | sort -V -u | tail -n1)" || true

  if [[ -z "${version}" ]]; then
    err "no lua-5.5.x tarball found on ${LUA_FTP_URL}"
    exit 1
  fi

  local major minor
  major="$(cut -d. -f1 <<<"${version}")"
  minor="$(cut -d. -f2 <<<"${version}")"
  if (( major != 5 || minor < LUA_MIN_MINOR || minor > LUA_MAX_MINOR )); then
    err "resolved lua version ${version} is outside the required >=5.5 <5.6 range"
    exit 1
  fi

  local tarball="lua-${version}.tar.gz"
  local url="${LUA_FTP_URL}${tarball}"
  local tmp_tarball
  tmp_tarball="$(mktemp "${DEPS_DIR}/lua-download.XXXXXX")"

  log "lua: downloading ${url}"
  curl -fsSL --max-time 120 -o "${tmp_tarball}" "${url}"
  tar -xzf "${tmp_tarball}" -C "${DEPS_DIR}"
  rm -f -- "${tmp_tarball}"

  if [[ ! -d "${DEPS_DIR}/lua-${version}" ]]; then
    err "extracting ${tarball} did not produce ${DEPS_DIR}/lua-${version}"
    exit 1
  fi

  log "lua: extracted ${DEPS_DIR}/lua-${version}"
}

main() {
  local -a lock_lines=()
  local entry name tag mode line

  for entry in "${PROJECTS[@]}"; do
    read -r name tag mode <<<"${entry}"
    line="$(clone_or_verify "${name}" "${tag}" "${mode}")"
    lock_lines+=("${line}")
  done

  fetch_lua

  local tmp_lock
  tmp_lock="$(mktemp "${LOCK_FILE}.XXXXXX")"
  printf '%s\n' "${lock_lines[@]}" >"${tmp_lock}"
  mv -- "${tmp_lock}" "${LOCK_FILE}"
  log "wrote ${LOCK_FILE} (${#lock_lines[@]} lines)"
}

main "$@"
