#!/usr/bin/env bash
set -euo pipefail

# fetch-sources.sh — clone the pinned wlroots + sway tags into build/src/,
# then (re)write adapters/wlroots/sources.lock. Model: adapters/hyprland/
# scripts/fetch-sources.sh (same lock format, idempotence, --refetch, and
# stderr-logging discipline), adapted for two projects on two different
# upstream hosts instead of one GitHub org.
#
# v1 ships zero compositor patches (global-constraints.md), so both
# checkouts are shallow (depth 1) — no later task needs full history to
# branch and `git am` patches onto, unlike aquamarine/Hyprland in the
# hyprland adapter.
#
# Idempotent: re-running with everything already present just verifies each
# checkout's pinned tag against the lock and exits quickly without touching
# the network.
#
# Usage:
#   fetch-sources.sh                  # fetch/verify everything
#   fetch-sources.sh --refetch <name> # force a clean re-fetch of one project
#                                      # (wlroots or sway)

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/../../.." >/dev/null 2>&1 && pwd)"
SRC_DIR="${REPO_ROOT}/build/src"
LOCK_FILE="${REPO_ROOT}/adapters/wlroots/sources.lock"

# "<name> <url> <tag>" — sway's meson.build pins wlroots_version =
# ['>=0.20.0', '<0.21.0'], so these two tags are upgraded together.
PROJECTS=(
  "wlroots https://gitlab.freedesktop.org/wlroots/wlroots.git 0.20.2"
  "sway https://github.com/swaywm/sway.git 1.12"
)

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
  known=""
  for entry in "${PROJECTS[@]}"; do
    known+=" ${entry%% *}"
  done
  case " ${known} " in
    *" ${REFETCH_NAME} "*) ;;
    *)
      err "unknown --refetch target '${REFETCH_NAME}'; known names:${known}"
      exit 1
      ;;
  esac
fi

mkdir -p -- "${SRC_DIR}"

# Look up the sha recorded for a given project name in the current lock file,
# if any. Empty output means "no prior record" (first run, or new project).
lock_sha_for() {
  local name="$1"
  [[ -f "${LOCK_FILE}" ]] || return 0
  awk -v n="${name}" '$1 == n { print $3 }' "${LOCK_FILE}"
}

# Clone (or verify an existing checkout of) one pinned project. Prints the
# "<name> <tag> <sha>" lock line for it on stdout.
#
# Two complementary defenses against a clone interrupted mid-transfer, which
# would otherwise leave `dest` existing-but-corrupt and *permanently*
# trusted by a bare `[[ -d "${dest}" ]]` check every later run — failing
# the tag/sha verify below (or worse, silently resolving against an
# unrelated enclosing checkout) until a human manually `rm -rf`s it. Ported
# from adapters/hyprland/scripts/bootstrap-deps.sh's git_shallow_clone():
#
#   1. Detect: if `dest` exists but has no `.git` of its own, or
#      `git rev-parse --verify -q HEAD` fails in it (not a valid checkout —
#      e.g. a leftover from a kill/crash mid-clone, or any other
#      corruption), remove it and re-clone instead of trusting it. The
#      `-e "${dest}/.git"` precondition matters on its own, not just as a
#      belt-and-suspenders check: dest lives inside this repo's own working
#      tree (build/src, under REPO_ROOT), and git's directory discovery
#      walks up to an *enclosing* repo whenever a subdirectory has no
#      `.git` of its own — so a bare `git -C "${dest}" rev-parse HEAD`
#      would silently "succeed" against wsl-desktop's own HEAD even when
#      dest has no checkout at all, defeating the whole check.
#   2. Prevent recurrence: clone into a fresh sibling tmp path and rename
#      into place only once `git clone` itself exits 0, so `dest` can never
#      come into existence in a partial state to begin with — a kill
#      mid-clone leaves only the orphaned tmp dir behind, `dest` stays
#      absent, and the next run cleanly re-clones.
clone_or_verify() {
  local name="$1" url="$2" tag="$3"
  local dest="${SRC_DIR}/${name}"

  if [[ "${REFETCH_NAME}" == "${name}" && -d "${dest}" ]]; then
    log "${name}: --refetch requested, removing ${dest}"
    rm -rf -- "${dest}"
  fi

  if [[ -d "${dest}" ]]; then
    if [[ -e "${dest}/.git" ]] && git -C "${dest}" rev-parse --verify -q HEAD >/dev/null 2>&1; then
      : # valid checkout — fall through to the tag/sha verify below
    else
      log "${name}: ${dest} exists but is not a valid git checkout (likely an interrupted clone) — removing and re-cloning"
      rm -rf -- "${dest}"
    fi
  fi

  if [[ -d "${dest}" ]]; then
    local expected_sha actual_sha
    expected_sha="$(lock_sha_for "${name}")"
    # Resolve the pinned TAG's commit, not HEAD: a shallow --branch clone
    # leaves HEAD detached at the tag already, but resolving via the tag
    # name (not HEAD) keeps this check meaningful even if something else
    # ever moves the checkout off that commit.
    actual_sha="$(git -C "${dest}" rev-parse "${tag}^{commit}")"
    if [[ -n "${expected_sha}" && "${actual_sha}" != "${expected_sha}" ]]; then
      err "${name}: tag ${tag} (${actual_sha}) does not match sources.lock (${expected_sha})."
      err "${name}: run with --refetch ${name} to force a clean re-clone."
      exit 1
    fi
    log "${name}: already present at ${actual_sha}, skipping clone"
  else
    log "${name}: cloning ${url} @ ${tag} (shallow)"
    local tmp_dest
    tmp_dest="$(mktemp -u -- "${dest}.tmp.XXXXXX")"
    if ! git clone --quiet --branch "${tag}" --depth 1 -- "${url}" "${tmp_dest}"; then
      rm -rf -- "${tmp_dest}"
      err "${name}: git clone ${url} @ ${tag} failed"
      exit 1
    fi
    mv -- "${tmp_dest}" "${dest}"
  fi

  local sha
  sha="$(git -C "${dest}" rev-parse "${tag}^{commit}")"
  printf '%s %s %s\n' "${name}" "${tag}" "${sha}"
}

main() {
  local -a lock_lines=()
  local entry name url tag line

  for entry in "${PROJECTS[@]}"; do
    read -r name url tag <<<"${entry}"
    line="$(clone_or_verify "${name}" "${url}" "${tag}")"
    lock_lines+=("${line}")
  done

  local tmp_lock
  tmp_lock="$(mktemp "${LOCK_FILE}.XXXXXX")"
  printf '%s\n' "${lock_lines[@]}" >"${tmp_lock}"
  mv -- "${tmp_lock}" "${LOCK_FILE}"
  log "wrote ${LOCK_FILE} (${#lock_lines[@]} lines)"
}

main "$@"
