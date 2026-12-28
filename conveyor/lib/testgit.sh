# SPDX-License-Identifier: Apache-2.0
# The git settings of a test run (docs/configuration.md, Git settings of a test run).
# Tests can commit without a signing key, a disk flush or the host's Git identity.
testgit() { # <file>
  rm -f "$1" || return 1
  printf '%s\n' '[user]' ' name = Test' ' email = test@example.com' '[core]' ' fsync = none' \
    '[gc]' ' auto = 0' '[commit]' ' gpgsign = false' '[advice]' ' detachedHead = false' > "$1" &&
    export GIT_CONFIG_GLOBAL="$1"
}

testhome() { # <private home>
  local manager=${XDG_RUNTIME_DIR:-/run/user/$UID}/systemd/private
  local host=${XDG_CONFIG_HOME:-$HOME/.config}/conveyor/host.json
  local board=${XDG_DATA_HOME:-$HOME/.local/share}/conveyor/board-venv
  [ -n "${CARGO_HOME:-}" ] || [ ! -d "$HOME/.cargo" ] || export CARGO_HOME=$HOME/.cargo
  [ -n "${RUSTUP_HOME:-}" ] || [ ! -d "$HOME/.rustup" ] || export RUSTUP_HOME=$HOME/.rustup
  export HOME=$1
  export XDG_CONFIG_HOME=$HOME/.config XDG_CACHE_HOME=$HOME/.cache XDG_DATA_HOME=$HOME/.local/share XDG_RUNTIME_DIR=$HOME/run XDG_STATE_HOME=$HOME/.local/state
  mkdir -p "$XDG_CONFIG_HOME/conveyor" "$XDG_CACHE_HOME" "$XDG_DATA_HOME/conveyor" "$XDG_STATE_HOME" &&
    mkdir -m 700 "$XDG_RUNTIME_DIR" && testgit "$HOME/.gitconfig" || return 1
  # systemd-run --user --scope connects directly to the manager, even with a session bus address.
  if [ -S "$manager" ]; then
    mkdir -m 700 "$XDG_RUNTIME_DIR/systemd" && ln -s "$manager" "$XDG_RUNTIME_DIR/systemd/private" || return 1
  fi
  if [ -e "$host" ]; then
    jq -e '{reserveCores,testSlots,testSlotsDir,testTmpMB,testTmpWaitSec}' "$host" > "$XDG_CONFIG_HOME/conveyor/host.json" || return 1
  fi
  [ ! -d "$board" ] || ln -s "$board" "$XDG_DATA_HOME/conveyor/board-venv"
}
