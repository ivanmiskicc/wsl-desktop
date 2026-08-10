# shellcheck shell=bash
# env.sh — build/runtime environment for the Hyprland/WSLg adapter toolchain.
#
# Meant to be sourced, never executed: it has no shebang on purpose (a
# shebang here would invite `./env.sh`, which only mutates a throwaway
# subshell) and it does not touch shell options, so sourcing it can't change
# `set -e`/`set -u`/etc. in the caller. Safe to source more than once.
#
#   source adapters/hyprland/scripts/env.sh
#
# Exports PREFIX=$REPO_ROOT/build/prefix (where bootstrap-deps.sh installs
# every dependency the system lacks) and wires PATH / PKG_CONFIG_PATH /
# LD_LIBRARY_PATH / CMAKE_PREFIX_PATH so later scripts and builds see it
# ahead of the system, plus $HOME/.local/bin for pip-installed meson/ninja.
#
# Must be sourced from bash, not zsh or any other shell: the repo-root
# resolution below depends on bash's ${BASH_SOURCE[0]}. Under a login shell
# other than bash (this machine's default is zsh), that array is empty, so
# without this guard the path math below would silently walk up from the
# wrong directory and export a bogus PREFIX instead of failing loudly. If
# your login shell isn't bash, run `bash -c 'source env.sh && ...'` or start
# a `bash` subshell first.
if [[ -z "${BASH_VERSION:-}" ]]; then
  echo "env.sh: must be sourced from bash (got: ${0##*/} / \$BASH_VERSION unset)" >&2
  # `return` is what fires when this file is sourced (the documented,
  # intended usage) and stops right here without killing the caller's
  # shell. The `exit` only matters if someone runs it directly instead of
  # sourcing it, where a bare `return` would just print bash's own
  # "can only \`return' from a function or sourced script" and fall
  # through to the exports below with an empty PREFIX — shellcheck can't
  # see that `return` fails in that case, hence the disable.
  # shellcheck disable=SC2317
  return 1 2>/dev/null || exit 1
fi

_env_sh_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
REPO_ROOT="$(cd -- "${_env_sh_dir}/../../.." >/dev/null 2>&1 && pwd)"
unset _env_sh_dir
export REPO_ROOT

export PREFIX="${REPO_ROOT}/build/prefix"

export PATH="${PREFIX}/bin:${HOME}/.local/bin:${PATH}"
export PKG_CONFIG_PATH="${PREFIX}/lib64/pkgconfig:${PREFIX}/lib/pkgconfig:${PREFIX}/share/pkgconfig${PKG_CONFIG_PATH:+:${PKG_CONFIG_PATH}}"
export LD_LIBRARY_PATH="${PREFIX}/lib64:${PREFIX}/lib${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}"
export CMAKE_PREFIX_PATH="${PREFIX}"
