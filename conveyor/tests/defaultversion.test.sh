#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Tests for atomic USES-protected per-user default version pointer (issue #3805, slice 3).
# Covers atomic publish + USES registration + older prune() regex compatibility, concurrent upgrade/prune locking,
# interrupted install/publish failure safety, and rollback. Uses FIFO barriers and no sleep polls.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/install.sh"

# Adds commits C, C2, and D2 to the coderepo fixture and installs all five read-only into $V so A and B sit outside
# the default keepVersions=3 retention window.
_dv_four() {
  setup '[]'; coderepo
  local C2
  git -C "$D" commit -q --allow-empty -m C && C=$(git -C "$D" rev-parse HEAD) \
    && git -C "$D" commit -q --allow-empty -m C2 && C2=$(git -C "$D" rev-parse HEAD) \
    && git -C "$D" commit -q --allow-empty -m D2 && D2=$(git -C "$D" rev-parse HEAD) \
    && git -C "$D" push -q origin main || fail "could not push extra commits C, C2, and D2"
  local s
  for s in "$A" "$B" "$C" "$C2" "$D2"; do
    bash "$D/conveyor/conveyor.sh" install "$s" >/dev/null 2>&1 || fail "install of $s failed"
  done
  jq -n --arg a "$A" --arg b "$B" --arg c "$C" --arg c2 "$C2" --arg d "$D2" \
    '{commit: $d, taken: [$a, $b, $c, $c2, $d]}' > "$R/.git/conveyor-engine.json" || fail "could not write ENGINE"
  jq 'del(.plugin.commit) | .plugin.follow = "main"' "$R/.conveyor/project.json" > "$T/$CASE/p" \
    && mv "$T/$CASE/p" "$R/.conveyor/project.json" || fail "could not update pack"
}

# Bug caught: default_version_set() was never wired to install/take, failed to publish versions/<sha>/ atomically,
# duplicated or omitted USES registration, skipped older prune()'s grep pattern, published a refused commit in take,
# or allowed real take()/prune() to delete or overwrite the default commit.
t_defaultverpublish() {
  local d=$T/$CASE C D2 E F dv uses scanned out rc
  _dv_four
  dv=$XDG_DATA_HOME/conveyor/default-version
  uses=$XDG_DATA_HOME/conveyor/uses
  # Real caller path: conveyor.sh install publishes the latest installed commit D2.
  [ "$(cat "$dv")" = "versions/$D2/" ] || fail "conveyor.sh install did not publish $D2: $(cat "$dv" 2>/dev/null)"
  # Real caller path: conveyor.sh install A publishes A atomically and registers USES once across repeat calls.
  out=$(bash "$D/conveyor/conveyor.sh" install "$A" 2>&1) || fail "conveyor.sh install $A failed: $out"
  out=$(bash "$D/conveyor/conveyor.sh" install "$A" 2>&1) || fail "repeat conveyor.sh install $A failed: $out"
  [ "$(cat "$dv")" = "versions/$A/" ] || fail "default-version did not hold versions/$A/: $(cat "$dv" 2>/dev/null)"
  [ "$(grep -cxF -- "$dv" "$uses")" = 1 ] || fail "USES did not list $dv once: $(cat "$uses" 2>/dev/null)"
  # Exact scan older prune() implementations run over USES to extract protected 40-hex commits.
  scanned=$(while IFS= read -r f; do grep -oE 'versions/[0-9a-f]{40}/' "$f" 2>/dev/null | cut -c10-49; done < "$uses")
  [ "$scanned" = "$A" ] || fail "older prune() USES scan did not extract $A: got '$scanned'"
  # No stray temp files left beside default-version (only the file itself and its .lock).
  out=$(find "${dv%/*}" -maxdepth 1 -name 'default-version.*' ! -name 'default-version.lock')
  [ -z "$out" ] || fail "stray temp file left beside default-version: $out"
  # Malformed commit id, missing commit, and non-read-only commit must fail without changing pointer or USES.
  # shellcheck disable=SC2016 # expanded inside fx_in
  fx_in '
    . "$HERE/lib/install.sh" || exit 9
    [ "$DEFAULT_VERSION" = "'"$dv"'" ] || exit 10
    ! default_version_set "deadbeef" > "'"$d"'/bad1.out" 2>&1 || exit 13
    ! default_version_set "eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee" > "'"$d"'/bad2.out" 2>&1 || exit 14
    chmod u+w "$VERSIONS/'"$B"'" || exit 15
    ! default_version_set "'"$B"'" > "'"$d"'/bad3.out" 2>&1 || exit 16
    chmod a-w "$VERSIONS/'"$B"'" || exit 17
  '
  [ "$RC" = 0 ] || fail "t_defaultverpublish failed (exit $RC): $(cat "$d/run.out" "$d"/bad*.out 2>/dev/null)"
  # Real caller path: no-op take -> taken -> prune() keeps default commit A (does not overwrite rollback) and removes B.
  out=$(cd "$R" && bash "$D/conveyor/conveyor.sh" take 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "conveyor.sh take failed (rc=$rc): $out"
  [ "$(cat "$dv")" = "versions/$A/" ] && [ -d "$V/$A" ] && [ ! -e "$V/$B" ] && [ -d "$V/$C" ] && [ -d "$V/$D2" ] \
    || fail "take()/prune() did not keep default $A and newest ($C, $D2) while dropping $B: dv=$(cat "$dv" 2>/dev/null) out=$out"
  # Real caller path: take accepting a new valid commit E publishes E as default-version.
  git -C "$D" commit -q --allow-empty -m E && E=$(git -C "$D" rev-parse HEAD) \
    && git -C "$D" push -q origin main || fail "could not push commit E"
  out=$(cd "$R" && bash "$D/conveyor/conveyor.sh" take 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$(cat "$dv")" = "versions/$E/" ] \
    || fail "conveyor.sh take did not publish accepted commit $E (rc=$rc): dv=$(cat "$dv" 2>/dev/null) out=$out"
  # Real caller path: take refusing commit F (pack check fails) must not publish F and must prune it.
  # Push F from a separate clone so $D stays at E (otherwise RAN=$F makes prune() keep $F as the running engine).
  git clone -q "$D.git" "$d/push" && printf '#!/usr/bin/env bash\necho "bad pack" >&2\nexit 1\n' > "$d/push/conveyor/lib/pack.sh" \
    && git -C "$d/push" config user.email t@example.com && git -C "$d/push" config user.name T \
    && git -C "$d/push" commit -qam F && F=$(git -C "$d/push" rev-parse HEAD) \
    && git -C "$d/push" push -q origin main || fail "could not push refused commit F"
  out=$(cd "$R" && bash "$D/conveyor/conveyor.sh" take 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$(cat "$dv")" = "versions/$E/" ] && [ ! -e "$V/$F" ] \
    || fail "conveyor.sh take published or kept refused commit $F (rc=$rc): dv=$(cat "$dv" 2>/dev/null) out=$out"
  chmod -R u+w "$V" 2>/dev/null || :
}

# Bug caught: missing DEFAULT_VERSION.lock allowed a concurrent prune() to delete the commit being upgraded to.
# Order 1: upgrade acquires DEFAULT_VERSION.lock first; prune() must wait, then read USES and keep A while removing B.
t_defaultverupfirst() {
  local d=$T/$CASE C D2 dv f_locked f_go f_flock pid1 pid2 rc1 rc2 msg
  _dv_four
  dv=$XDG_DATA_HOME/conveyor/default-version
  f_locked=$d/locked.fifo; f_go=$d/go.fifo; f_flock=$d/flock.fifo
  mkfifo "$f_locked" "$f_go" "$f_flock" || fail "mkfifo failed"
  (
    trap '[ -e "'"$d"'/sent1" ] || echo failed > "'"$f_locked"'"' EXIT
    # shellcheck disable=SC2016 # expanded inside fx_load
    fx_load '
      eval "_real_installed() $(declare -f installed | tail -n +2)"
      installed() {
        _real_installed "$@" || return 1
        : > "'"$d"'/sent1"
        echo locked > "'"$f_locked"'"
        cat "'"$f_go"'" >/dev/null
      }
      default_version_set "'"$A"'"
    ' > "$d/up1.out" 2>&1
  ) & pid1=$!
  IFS= read -r msg < "$f_locked" || fail "upgrade did not reach lock"
  [ "$msg" = locked ] || { wait "$pid1" 2>/dev/null || :; fail "upgrade failed before lock: $(cat "$d/up1.out" 2>/dev/null)"; }
  ( ! flock -n 9 ) 9>>"$dv.lock" || { echo go > "$f_go"; wait "$pid1" 2>/dev/null || :; fail "default_version_set did not hold $dv.lock"; }
  (
    trap '[ -e "'"$d"'/saw1" ] || echo no-flock > "'"$f_flock"'"' EXIT
    # shellcheck disable=SC2016 # expanded inside fx_load
    fx_load '
      flock() { : > "'"$d"'/saw1"; echo at-flock > "'"$f_flock"'"; command flock "$@"; }
      prune
    ' > "$d/pr1.out" 2>&1
  ) & pid2=$!
  IFS= read -r msg < "$f_flock" || fail "prune did not signal flock status"
  [ "$msg" = at-flock ] || { echo go > "$f_go"; wait "$pid1" "$pid2" 2>/dev/null || :; fail "prune() did not lock $dv.lock ($msg): $(cat "$d/pr1.out" 2>/dev/null)"; }
  echo go > "$f_go"
  wait "$pid1"; rc1=$?
  wait "$pid2"; rc2=$?
  [ "$rc1" = 0 ] && [ "$rc2" = 0 ] \
    || fail "order 1 failed (up=$rc1 pr=$rc2): $(cat "$d/up1.out" "$d/pr1.out" 2>/dev/null)"
  [ "$(cat "$dv")" = "versions/$A/" ] && [ -d "$V/$A" ] && [ ! -e "$V/$B" ] \
    || fail "order 1 did not keep newly published default $A and prune $B: dv=$(cat "$dv" 2>/dev/null)"
  chmod -R u+w "$V" 2>/dev/null || :
}

# Bug caught: missing DEFAULT_VERSION.lock allowed default_version_set() to publish a dangling pointer to a commit
# that a concurrent prune() was deleting.
# Order 2: prune() holds DEFAULT_VERSION.lock and deletes B first; upgrade waits, fails installed() ro, and keeps A.
t_defaultverprunefirst() {
  local d=$T/$CASE C D2 dv f_locked f_go f_flock pid1 pid2 rc1 rc2 msg
  _dv_four
  dv=$XDG_DATA_HOME/conveyor/default-version
  f_locked=$d/locked.fifo; f_go=$d/go.fifo; f_flock=$d/flock.fifo
  mkfifo "$f_locked" "$f_go" "$f_flock" || fail "mkfifo failed"
  # shellcheck disable=SC2016 # expanded inside fx_in
  fx_in 'default_version_set "'"$A"'"'
  [ "$RC" = 0 ] || fail "initial default_version_set failed: $(cat "$d/run.out" 2>/dev/null)"
  (
    trap '[ -e "'"$d"'/sent2" ] || echo failed > "'"$f_locked"'"' EXIT
    # shellcheck disable=SC2016 # expanded inside fx_load
    fx_load '
      eval "_real_inflight() $(declare -f inflight | tail -n +2)"
      inflight() {
        _real_inflight "$@"
        : > "'"$d"'/sent2"
        echo locked > "'"$f_locked"'"
        cat "'"$f_go"'" >/dev/null
      }
      prune
    ' > "$d/pr2.out" 2>&1
  ) & pid1=$!
  IFS= read -r msg < "$f_locked" || fail "prune did not reach lock"
  [ "$msg" = locked ] || { wait "$pid1" 2>/dev/null || :; fail "prune failed before lock: $(cat "$d/pr2.out" 2>/dev/null)"; }
  ( ! flock -n 9 ) 9>>"$dv.lock" || { echo go > "$f_go"; wait "$pid1" 2>/dev/null || :; fail "prune() did not hold $dv.lock"; }
  (
    trap '[ -e "'"$d"'/saw2" ] || echo no-flock > "'"$f_flock"'"' EXIT
    # shellcheck disable=SC2016 # expanded inside fx_load
    fx_load '
      flock() { : > "'"$d"'/saw2"; echo at-flock > "'"$f_flock"'"; command flock "$@"; }
      default_version_set "'"$B"'"
    ' > "$d/up2.out" 2>&1
  ) & pid2=$!
  IFS= read -r msg < "$f_flock" || fail "upgrade did not signal flock status"
  [ "$msg" = at-flock ] || { echo go > "$f_go"; wait "$pid1" "$pid2" 2>/dev/null || :; fail "default_version_set() did not lock $dv.lock ($msg): $(cat "$d/up2.out" 2>/dev/null)"; }
  echo go > "$f_go"
  wait "$pid1"; rc1=$?
  wait "$pid2"; rc2=$?
  [ "$rc1" = 0 ] && [ "$rc2" != 0 ] \
    || fail "order 2 expected prune=0 and upgrade!=0 (pr=$rc1 up=$rc2): $(cat "$d/pr2.out" "$d/up2.out" 2>/dev/null)"
  [ ! -e "$V/$B" ] && [ "$(cat "$dv")" = "versions/$A/" ] \
    || fail "order 2 published dangling pointer or left $B: dv=$(cat "$dv" 2>/dev/null)"
  chmod -R u+w "$V" 2>/dev/null || :
}

# Bug caught: interrupted install (leftover .part.* dir, writable/tampered target) or failed publish (USES
# unwritable or rename blocked by directory) corrupted default-version or leaked temp files.
t_defaultverinterrupt() {
  local d=$T/$CASE dv uses stray
  setup '[]'; coderepo
  dv=$XDG_DATA_HOME/conveyor/default-version
  uses=$XDG_DATA_HOME/conveyor/uses
  bash "$D/conveyor/conveyor.sh" install "$A" >/dev/null 2>&1 || fail "install of $A failed"
  # Simulate an interrupted install of B: leftover .part.* directory and no final $V/$B directory.
  mkdir -p "$V/$B.part.abc123" || fail "could not create .part dir"
  # shellcheck disable=SC2016 # expanded inside fx_in
  fx_in '
    . "$HERE/lib/install.sh" || exit 9
    default_version_set "'"$A"'" || exit 10
    # 1. Missing target with leftover .part.* directory leaves A intact.
    ! default_version_set "'"$B"'" > "'"$d"'/part.out" 2>&1 || exit 11
    [ "$(cat "'"$dv"'")" = "versions/'"$A"'/" ] || exit 12
    # 2. Tampered target (extra untracked file) fails installed() ro and leaves A intact.
    git clone -q "'"$D.git"'" "$VERSIONS/'"$B"'" 2>/dev/null && git -C "$VERSIONS/'"$B"'" checkout -q --detach "'"$B"'" || exit 13
    echo dirty > "$VERSIONS/'"$B"'/dirty" && chmod -R a-w "$VERSIONS/'"$B"'" || exit 14
    ! default_version_set "'"$B"'" > "'"$d"'/dirty.out" 2>&1 || exit 15
    [ "$(cat "'"$dv"'")" = "versions/'"$A"'/" ] || exit 16
    chmod -R u+w "$VERSIONS/'"$B"'" && rm -rf "$VERSIONS/'"$B"'" || exit 17
    # 3. Clean install of B, but USES is a directory so registration fails before rename (even as root).
    install "'"$B"'" "'"$D.git"'" >/dev/null || exit 18
    mv "'"$uses"'" "'"$uses"'.bak" && mkdir -p "'"$uses"'" || exit 19
    ! default_version_set "'"$B"'" > "'"$d"'/uses.out" 2>&1 || exit 20
    [ "$(cat "'"$dv"'")" = "versions/'"$A"'/" ] || exit 21
    rmdir "'"$uses"'" && mv "'"$uses"'.bak" "'"$uses"'" || exit 22
    # 4. Rename blocked by directory at DEFAULT_VERSION cleans up temp file and returns non-zero.
    mv "'"$dv"'" "'"$dv"'.bak" && mkdir -p "'"$dv"'" || exit 23
    ! default_version_set "'"$B"'" > "'"$d"'/mv.out" 2>&1 || exit 24
    rmdir "'"$dv"'" && mv "'"$dv"'.bak" "'"$dv"'" || exit 25
  '
  [ "$RC" = 0 ] || fail "t_defaultverinterrupt failed (exit $RC): $(cat "$d/run.out" "$d"/*.out 2>/dev/null)"
  [ "$(cat "$dv")" = "versions/$A/" ] || fail "interrupted update changed default-version: $(cat "$dv")"
  stray=$(find "${dv%/*}" -maxdepth 1 -name 'default-version.*' ! -name 'default-version.lock')
  [ -z "$stray" ] || fail "failed publish left stray temp files: $stray"
  chmod -R u+w "$V" 2>/dev/null || :
}

# Bug caught: rollback from B back to A duplicated USES entries, failed to switch prune() protection from B to A,
# or allowed rolling back to a missing/pruned commit.
t_defaultverrollback() {
  local d=$T/$CASE C D2 dv uses out
  _dv_four
  dv=$XDG_DATA_HOME/conveyor/default-version
  uses=$XDG_DATA_HOME/conveyor/uses
  # Start at A, upgrade to B, roll back to A via real conveyor.sh install caller.
  out=$(bash "$D/conveyor/conveyor.sh" install "$A" 2>&1) || fail "install $A failed: $out"
  out=$(bash "$D/conveyor/conveyor.sh" install "$B" 2>&1) || fail "install $B failed: $out"
  [ "$(cat "$dv")" = "versions/$B/" ] || fail "expected B after upgrade: $(cat "$dv" 2>/dev/null)"
  out=$(bash "$D/conveyor/conveyor.sh" install "$A" 2>&1) || fail "rollback install $A failed: $out"
  [ "$(cat "$dv")" = "versions/$A/" ] || fail "expected A after rollback: $(cat "$dv" 2>/dev/null)"
  [ "$(grep -cxF -- "$dv" "$uses")" = 1 ] || fail "USES duplicated $dv: $(cat "$uses" 2>/dev/null)"
  # shellcheck disable=SC2016 # expanded inside fx_in
  fx_in '
    . "$HERE/lib/install.sh" || exit 9
    # After rollback to A, prune() protects A and removes unreferenced B.
    prune > "'"$d"'/prune.out" 2>&1 || exit 16
    [ -d "$VERSIONS/'"$A"'" ] && [ ! -e "$VERSIONS/'"$B"'" ] || exit 17
    # Rolling back to pruned commit B fails and leaves A as the default version.
    ! default_version_set "'"$B"'" > "'"$d"'/bad.out" 2>&1 || exit 18
    [ "$(cat "'"$dv"'")" = "versions/'"$A"'/" ] || exit 19
  '
  [ "$RC" = 0 ] || fail "t_defaultverrollback failed (exit $RC): $(cat "$d/run.out" "$d"/*.out 2>/dev/null)"
  chmod -R u+w "$V" 2>/dev/null || :
}
