#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases for the shared guarded atomic writer used by the CLI updater and the self-updater.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Runs a shell snippet with both updaters loaded under an isolated $XDG_CONFIG_HOME/$XDG_CACHE_HOME.
_uw_run() { # <dir> <snippet>
  local d=$1 body=$2
  XDG_CONFIG_HOME=$d/config XDG_CACHE_HOME=$d/cache XDG_DATA_HOME=$d/data fx_load '
    . "$HERE/lib/machine.sh"
    . "$HERE/lib/cliupdate.sh"
    . "$HERE/lib/selfupdate.sh"
    . "$HERE/lib/selfupdateapply.sh"
    '"$body"
}

_uw_no_temps() { # <dir> <prefix>
  local left
  left=$(find "$1" -maxdepth 2 -name "${2}.*" -print)
  [ -z "$left" ] || fail "leftover temp file(s): $left"
}

# Bug caught: cliupdate and selfupdate duplicated separate temp-file writers instead of routing state and cache writes
# through the one shared guarded writer p_write_atomic().
t_updatewriteshared() {
  local d=$T/$CASE log=$T/$CASE/calls.log out rc expected
  setup '[]'
  mkdir -p "$d/config/conveyor/machine" "$d/cache/conveyor"
  # shellcheck disable=SC2016 # expanded inside fx_load
  out=$(_uw_run "$d" '
    declare -F p_write_atomic >/dev/null || { echo "missing p_write_atomic" >&2; exit 10; }
    eval "$(declare -f p_write_atomic | sed "1s/^p_write_atomic/_real_p_write_atomic/")"
    p_write_atomic() { printf "%s|%s\n" "$1" "$2" >> "'"$log"'"; _real_p_write_atomic "$@"; }
    _cu_state_write "{\"cli\":1}" || exit 11
    _su_state_write "{\"self\":1}" || exit 12
    _cu_cache_write "'"$d"'/cache/conveyor/cli-versions.json" "{\"c\":1}" || exit 13
    _su_cache_write "'"$d"'/cache/conveyor/update-check.json" "{\"s\":1}" || exit 14
  ' 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "shared writer check failed (rc=$rc): $out"
  expected=$(printf '%s\n' \
    "$d/config/conveyor/machine/cli-update.json|state" \
    "$d/config/conveyor/machine/self-update.json|state" \
    "$d/cache/conveyor/cli-versions.json|cache" \
    "$d/cache/conveyor/update-check.json|cache")
  [ "$(cat "$log")" = "$expected" ] || fail "unexpected writer calls: got=$(cat "$log") expected=$expected"
  _uw_no_temps "$d/config/conveyor/machine" cli-update.json
  _uw_no_temps "$d/config/conveyor/machine" self-update.json
  _uw_no_temps "$d/cache/conveyor" cli-versions.json
  _uw_no_temps "$d/cache/conveyor" update-check.json
}

# Verifies a write fails with rc=1, empty stdout, and the exact refusal message on stderr.
_uw_refuse() { # <dir> <case_label> <expected_stderr> <snippet>
  local d=$1 label=$2 want=$3 body=$4 out err rc
  _uw_run "$d" "$body" >"$d/refuse.out" 2>"$d/refuse.err"; rc=$?
  out=$(cat "$d/refuse.out")
  err=$(cat "$d/refuse.err")
  rm -f "$d/refuse.out" "$d/refuse.err"
  [ "$rc" = 1 ] && [ -z "$out" ] && [ "$err" = "$want" ] \
    || fail "$label not refused cleanly on stderr (rc=$rc stdout='$out' stderr='$err' want='$want')"
}

# Bug caught: self-update state/cache writes accepted symlinks and directories (mv -f moved the temp file into a
# directory and reported success), refusals leaked to stdout instead of stderr, or CLI updater messages drifted.
t_updatewriterefuse() {
  local d=$T/$CASE mach cache sentinel dangling
  setup '[]'
  mach=$d/config/conveyor/machine
  cache=$d/cache/conveyor
  sentinel=$d/sentinel.json
  dangling=$d/does-not-exist.json
  mkdir -p "$mach" "$cache"
  printf '{"keep":"sentinel"}\n' > "$sentinel"

  # 1. Self-update state write to symlink pointing at sentinel file.
  ln -s "$sentinel" "$mach/self-update.json"
  _uw_refuse "$d" "su state symlink" \
    "conveyor: refusing symlink state path: $mach/self-update.json" \
    '_su_state_write "{\"bad\":1}"'
  [ -L "$mach/self-update.json" ] && [ "$(cat "$sentinel")" = '{"keep":"sentinel"}' ] \
    || fail "su state symlink target was modified"
  _uw_no_temps "$mach" self-update.json
  rm -f "$mach/self-update.json"

  # 2. Self-update state write to dangling symlink.
  ln -s "$dangling" "$mach/self-update.json"
  _uw_refuse "$d" "su state dangling symlink" \
    "conveyor: refusing symlink state path: $mach/self-update.json" \
    '_su_state_write "{\"bad\":2}"'
  [ -L "$mach/self-update.json" ] && [ ! -e "$dangling" ] \
    || fail "su state dangling symlink target was created or replaced"
  _uw_no_temps "$mach" self-update.json
  rm -f "$mach/self-update.json"

  # 3. Self-update state write to directory (on main, mv -f moves temp file inside it and returns 0).
  mkdir "$mach/self-update.json"
  _uw_refuse "$d" "su state directory" \
    "conveyor: refusing non-regular state path: $mach/self-update.json" \
    '_su_state_write "{\"bad\":3}"'
  [ -d "$mach/self-update.json" ] && [ -z "$(ls -A "$mach/self-update.json")" ] \
    || fail "su state directory was modified: entries=$(ls -A "$mach/self-update.json" 2>/dev/null)"
  _uw_no_temps "$mach" self-update.json
  rmdir "$mach/self-update.json"

  # 4. Self-update cache write to symlink and directory.
  ln -s "$sentinel" "$cache/update-check.json"
  _uw_refuse "$d" "su cache symlink" \
    "conveyor: refusing symlink cache path: $cache/update-check.json" \
    '_su_cache_write "'"$cache"'/update-check.json" "{\"bad\":4}"'
  [ "$(cat "$sentinel")" = '{"keep":"sentinel"}' ] || fail "su cache symlink target was modified"
  rm -f "$cache/update-check.json"
  mkdir "$cache/update-check.json"
  _uw_refuse "$d" "su cache directory" \
    "conveyor: refusing non-regular cache path: $cache/update-check.json" \
    '_su_cache_write "'"$cache"'/update-check.json" "{\"bad\":5}"'
  [ -z "$(ls -A "$cache/update-check.json")" ] || fail "su cache directory was modified"
  rmdir "$cache/update-check.json"

  # 5. CLI updater state and cache keep exact refusal text on stderr and return code 1.
  ln -s "$sentinel" "$mach/cli-update.json"
  _uw_refuse "$d" "cu state symlink" \
    "conveyor: refusing symlink state path: $mach/cli-update.json" \
    '_cu_state_write "{\"bad\":6}"'
  [ "$(cat "$sentinel")" = '{"keep":"sentinel"}' ] || fail "cu state symlink target was modified"
  rm -f "$mach/cli-update.json"
  mkdir "$mach/cli-update.json"
  _uw_refuse "$d" "cu state directory" \
    "conveyor: refusing non-regular state path: $mach/cli-update.json" \
    '_cu_state_write "{\"bad\":7}"'
  [ -z "$(ls -A "$mach/cli-update.json")" ] || fail "cu state directory was modified"
  rmdir "$mach/cli-update.json"
  ln -s "$sentinel" "$cache/cli-versions.json"
  _uw_refuse "$d" "cu cache symlink" \
    "conveyor: refusing symlink cache path: $cache/cli-versions.json" \
    '_cu_cache_write "'"$cache"'/cli-versions.json" "{\"bad\":8}"'
  rm -f "$cache/cli-versions.json"

  # 6. Empty and trailing-slash paths are refused on stderr without creating files or directories.
  _uw_refuse "$d" "empty path" \
    "conveyor: refusing empty state path" \
    'p_write_atomic "" state "{\"bad\":9}"'
  _uw_refuse "$d" "trailing-slash path" \
    "conveyor: refusing non-regular state path: $d/newdir/" \
    'p_write_atomic "'"$d"'/newdir/" state "{\"bad\":10}"'
  [ ! -e "$d/newdir" ] || fail "trailing-slash path created $d/newdir"
}

# Bug caught: replacing an existing state or cache file through the shared writer failed to update contents, failed to
# create a missing parent directory, or left temp files behind.
t_updatewritenormal() {
  local d=$T/$CASE mach cache out rc
  setup '[]'
  mach=$d/config/conveyor/machine
  cache=$d/cache/nested/conveyor
  mkdir -p "$mach"
  printf '{"old":"cu"}\n' > "$mach/cli-update.json"
  printf '{"old":"su"}\n' > "$mach/self-update.json"
  out=$(_uw_run "$d" '
    _cu_state_write "{\"new\":\"cu\"}" || exit 11
    _su_state_write "{\"new\":\"su\"}" || exit 12
    _cu_cache_write "'"$cache"'/cli-versions.json" "{\"cache\":\"cu\"}" || exit 13
    _su_cache_write "'"$cache"'/update-check.json" "{\"cache\":\"su\"}" || exit 14
  ' 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "normal write failed (rc=$rc): $out"
  [ "$(cat "$mach/cli-update.json")" = '{"new":"cu"}' ] || fail "cu state not replaced"
  [ "$(cat "$mach/self-update.json")" = '{"new":"su"}' ] || fail "su state not replaced"
  [ "$(cat "$cache/cli-versions.json")" = '{"cache":"cu"}' ] || fail "cu cache not written"
  [ "$(cat "$cache/update-check.json")" = '{"cache":"su"}' ] || fail "su cache not written"
  _uw_no_temps "$mach" cli-update.json
  _uw_no_temps "$mach" self-update.json
  _uw_no_temps "$cache" cli-versions.json
  _uw_no_temps "$cache" update-check.json
}
