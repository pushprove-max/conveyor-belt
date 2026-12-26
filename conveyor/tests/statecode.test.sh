#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 180
# Engine cases: keep codecache and Board files outside the project checkout (issue #3990), remove legacy copies
# under conveyor/state/ only when unused, resolve the Board folder via hooks/units-feed-dir.sh, and warn in
# doctor/setup when an ESLint flat config does not ignore conveyor/state/**.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

. "$(dirname "${BASH_SOURCE[0]}")/helpers/install.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/serve.sh"

# Whole-checkout lint used by t_statecode_clean: fails if any JS/TS file lies anywhere in <dir> outside .git.
sc_whole_lint() {
  local hits
  hits=$(find "$1" -path "$1/.git" -prune -o -type f \( -name '*.js' -o -name '*.mjs' -o -name '*.cjs' -o -name '*.ts' \) -print)
  [ -z "$hits" ] || { printf 'lint found JS/TS in checkout:\n%s\n' "$hits" >&2; return 1; }
}

# Bug caught: codecache and the Board folder lived under $MAIN/conveyor/state/, so after a loop and Board ran,
# whole-checkout lint in the main checkout failed on Conveyor's JS/TS files; also checks state-dir flags,
# distinct folders for two checkouts sharing a repo name, and units-feed-dir.sh for new and older engines.
t_statecodeclean() {
  local out dash cdir r2 d2 oldeng svc xdg j
  setup '[]'
  coderepo
  dash=$SRC/../.claude/scripts/dashboard.sh
  # loop: verifies a real loop start writes no JS/TS file into conveyor/state
  loop run > "$STUB/loop.out" 2>&1 || fail "loop run failed: $(cat "$STUB/loop.out")"
  fx_in 'codecache "$A" "$D"'; [ "$RC" = 0 ] && cdir=$(cat "$T/$CASE/run.out") || fail "codecache failed: $(cat "$T/$CASE/run.out")"
  [ -n "$cdir" ] || fail "codecache printed no path"
  case $cdir in "$R"/*) fail "codecache wrote inside the project checkout: $cdir" ;; esac
  [ -f "$cdir/lib/card.sh" ] || fail "codecache did not populate $cdir"

  out=$(CONVEYOR_MAIN=$R bash "$SRC/conveyor.sh" state-dir) || fail "state-dir failed"
  [ "$out" = "$ST" ] || fail "state-dir changed: got $out, expected $ST"
  out=$(CONVEYOR_MAIN=$R bash "$SRC/conveyor.sh" state-dir --dashboard 2>&1) || fail "state-dir --dashboard failed: $out"
  case $out in "$R"/*) fail "state-dir --dashboard pointed inside the checkout: $out" ;; esac
  local boarddir=$out
  out=$(CONVEYOR_MAIN=$R bash "$SRC/conveyor.sh" state-dir --codecache 2>&1) || fail "state-dir --codecache failed: $out"
  [ "$out" = "${cdir%/*/conveyor}" ] || fail "state-dir --codecache ($out) disagreed with codecache() (${cdir%/*/conveyor})"
  if CONVEYOR_MAIN=$R bash "$SRC/conveyor.sh" state-dir --unknown >/dev/null 2>&1; then
    fail "state-dir accepted an unknown flag"
  fi

  # Two checkouts with the same folder name get distinct external folders.
  r2=$T/$CASE/other/main
  mkdir -p "$r2" && git -C "$r2" init -q || fail "second repo init failed"
  d2=$(CONVEYOR_MAIN=$r2 bash "$SRC/conveyor.sh" state-dir --dashboard) || fail "second state-dir --dashboard failed"
  [ "$d2" != "$boarddir" ] || fail "two checkouts named main shared one dashboard folder: $d2"

  # Run the Board's copy_view + alive with no CONVEYOR_DASHBOARD_DIR override.
  # shellcheck disable=SC2016 # expanded inside the bash -c that sources dashboard.sh
  out=$(CONVEYOR_MAIN=$R env -u CONVEYOR_DASHBOARD_DIR bash -c '
    source <(sed "/^case \"\${1:-}\" in/,\$d" "$0")
    ensure_board; ensure_out; mkdir -p "$OUT"
    copy_view && alive && printf "%s\n" "$OUT"
  ' "$dash" 2>&1) || fail "Board copy_view/alive failed: $out"
  [ "$out" = "$boarddir" ] || fail "Board OUT ($out) disagreed with state-dir --dashboard ($boarddir)"
  [ -f "$boarddir/index.html" ] && [ -f "$boarddir/alive.js" ] && [ -f "$boarddir/vendor/xterm/xterm.js" ] \
    || fail "Board did not populate $boarddir"

  # Confirm conveyor/state holds zero JS/TS files and whole-checkout lint passes (and catches a planted .js file).
  sc_whole_lint "$R" || fail "whole-checkout lint failed after loop and Board ran"
  printf 'export const x = 1;\n' > "$ST/probe.js"
  ! sc_whole_lint "$R" 2>/dev/null || fail "sc_whole_lint did not catch a planted .js file in conveyor/state"
  rm -f "$ST/probe.js"

  # units-feed-dir.sh resolves the new Board folder for this engine, and keeps <state-dir>/dashboard for an old engine.
  xdg=$T/$CASE/xdg-cfg
  mkdir -p "$xdg/systemd/user" "$T/$CASE/h" "$T/$CASE/h/Library/LaunchAgents"
  if [ "$(uname -s)" = Darwin ]; then
    svc=$T/$CASE/h/Library/LaunchAgents/com.conveyor.dashboard.plist
    printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict><key>ProgramArguments</key><array><string>/bin/bash</string><string>%s</string><string>--loop</string></array><key>EnvironmentVariables</key><dict><key>CONVEYOR_MAIN</key><string>%s</string><key>XDG_DATA_HOME</key><string>%s</string></dict></dict></plist>\n' \
      "$SRC/../.claude/scripts/dashboard.sh" "$R" "$XDG_DATA_HOME" > "$svc"
  else
    svc=$xdg/systemd/user/dashboard.service
    printf '[Service]\nExecStart="/bin/bash" "%s" --loop\nEnvironment="CONVEYOR_MAIN=%s"\nEnvironment="XDG_DATA_HOME=%s"\n' \
      "$SRC/../.claude/scripts/dashboard.sh" "$R" "$XDG_DATA_HOME" > "$svc"
  fi
  out=$(HOME=$T/$CASE/h XDG_CONFIG_HOME=$xdg bash "$SRC/../hooks/units-feed-dir.sh" 2>&1) \
    || fail "units-feed-dir.sh failed for new engine: $out"
  [ "$out" = "$boarddir" ] || fail "units-feed-dir.sh returned $out, expected $boarddir"

  oldeng=$T/$CASE/oldeng
  mkdir -p "$oldeng/conveyor/commands" "$oldeng/conveyor/lib" "$oldeng/.claude/scripts"
  cp "$SRC/conveyor.sh" "$oldeng/conveyor/conveyor.sh"
  cp -a "$SRC/conveyor/lib/." "$oldeng/conveyor/lib/" 2>/dev/null || cp -a "$SRC/lib/." "$oldeng/conveyor/lib/"
  cp -a "$SRC/commands/." "$oldeng/conveyor/commands/"
  printf '# SPDX-License-Identifier: Apache-2.0\necho "$ST"\n' > "$oldeng/conveyor/commands/state-dir.sh"
  : > "$oldeng/.claude/scripts/dashboard.sh"
  if [ "$(uname -s)" = Darwin ]; then
    j=$T/$CASE/h/Library/LaunchAgents/com.conveyor.dashboard.plist
    printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict><key>ProgramArguments</key><array><string>/bin/bash</string><string>%s</string><string>--loop</string></array><key>EnvironmentVariables</key><dict><key>CONVEYOR_MAIN</key><string>%s</string></dict></dict></plist>\n' \
      "$oldeng/.claude/scripts/dashboard.sh" "$R" > "$j"
  else
    printf '[Service]\nExecStart="/bin/bash" "%s" --loop\nEnvironment="CONVEYOR_MAIN=%s"\n' \
      "$oldeng/.claude/scripts/dashboard.sh" "$R" > "$svc"
  fi
  out=$(HOME=$T/$CASE/h XDG_CONFIG_HOME=$xdg bash "$SRC/../hooks/units-feed-dir.sh" 2>&1) \
    || fail "units-feed-dir.sh failed for older engine: $out"
  [ "$out" = "$ST/dashboard" ] || fail "units-feed-dir.sh old engine returned $out, expected $ST/dashboard"
}

# Bug caught: after moving codecache outside conveyor/state/, a card in flight or a new commit could not find the
# cache, or codesweep deleted legacy $ST/codecache while a live card or lock still used it (or failed to remove it
# once idle and unlocked).
t_statecodelegacycache() {
  local out cdir
  setup "[$(issue 5 2026-01-01)]"
  mkdir -p "$T/$CASE/cards"
  coderepo
  fx_in 'codecachedir'; [ "$RC" = 0 ] && cdir=$(cat "$T/$CASE/run.out") || fail "codecachedir failed: $(cat "$T/$CASE/run.out")"
  mkdir -p "$ST/codecache/oldcommit" && printf 'x\n' > "$ST/codecache/oldcommit/f.js"
  : > "$ST/codecache/.use"

  # Card c-6 loads $B from the new cache while live card c-5 holds .code.pid -> legacy $ST/codecache stays.
  out=$(serveeng "$D/conveyor" 'RAN=$A
    me=$BASHPID; ln -s "$me"$'"'\t'"'"$(p_started "$me")" "$CARDS/c-5.code.pid" && mkdir -p "$CARDS/c-5.code"
    ( cardload "$B" c-6 && echo "on $RAN" )
    codesweep
    [ -d "$ST/codecache/oldcommit" ] && echo "legacy kept live"
    rm -rf "$CARDS/c-5.code" "$CARDS/c-5.code.pid"
    ( flock -s 9; codesweep ) 9<"$ST/codecache/.use"
    [ -d "$ST/codecache/oldcommit" ] && echo "legacy kept locked"
    codesweep
    [ ! -e "$ST/codecache" ] && echo "legacy dropped"' 2>&1)
  grep -qxF "on $B" <<<"$out" || fail "cardload did not load $B from new codecache: $out"
  [ -d "$cdir/$A.bundle/conveyor" ] && [ -d "$cdir/$B.bundle/conveyor" ] || fail "new codecache $cdir missing $A or $B: $(ls -A "$cdir" 2>&1)"
  grep -qxF "legacy kept live" <<<"$out" || fail "codesweep removed legacy $ST/codecache while card c-5 was live: $out"
  grep -qxF "legacy kept locked" <<<"$out" || fail "codesweep removed legacy $ST/codecache while .use was locked: $out"
  grep -qxF "legacy dropped" <<<"$out" || fail "codesweep did not remove idle legacy $ST/codecache: $out"

  # A symlink at $ST/codecache is left alone.
  ln -s "$T/$CASE/target" "$ST/codecache"
  mkdir -p "$T/$CASE/target"
  serveeng "$D/conveyor" 'codesweep' >/dev/null 2>&1
  [ -L "$ST/codecache" ] || fail "codesweep removed a symlink at $ST/codecache"
}

# Bug caught: drop_legacy_dashboard removed $ST/dashboard before the new folder was populated, when
# CONVEYOR_DASHBOARD_DIR was overridden, or while .publish.lock was held, or left it behind once unused.
t_statecodelegacydash() {
  local out dash boarddir
  setup '[]'
  dash=$SRC/../.claude/scripts/dashboard.sh
  boarddir=$(CONVEYOR_MAIN=$R bash "$SRC/conveyor.sh" state-dir --dashboard) || fail "state-dir --dashboard failed"
  mkdir -p "$ST/dashboard/cache" "$boarddir"
  printf 'old\n' > "$ST/dashboard/data.js"
  : > "$ST/dashboard/cache/.publish.lock"

  # Override (arg 0): kept.
  # shellcheck disable=SC2016
  CONVEYOR_MAIN=$R CONVEYOR_DASHBOARD_DIR=$boarddir bash -c '
    source <(sed "/^case \"\${1:-}\" in/,\$d" "$0")
    ensure_board; ensure_out; drop_legacy_dashboard 0
  ' "$dash" || fail "drop_legacy_dashboard errored on override"
  [ -d "$ST/dashboard" ] || fail "drop_legacy_dashboard removed $ST/dashboard despite CONVEYOR_DASHBOARD_DIR override"

  # Default path without index.html: kept.
  # shellcheck disable=SC2016
  CONVEYOR_MAIN=$R env -u CONVEYOR_DASHBOARD_DIR bash -c '
    source <(sed "/^case \"\${1:-}\" in/,\$d" "$0")
    ensure_board; ensure_out; drop_legacy_dashboard 1
  ' "$dash" || fail "drop_legacy_dashboard errored without index.html"
  [ -d "$ST/dashboard" ] || fail "drop_legacy_dashboard removed $ST/dashboard before $boarddir/index.html existed"

  # Default path with index.html, but .publish.lock held: kept.
  printf '<html></html>\n' > "$boarddir/index.html"
  # shellcheck disable=SC2016
  CONVEYOR_MAIN=$R env -u CONVEYOR_DASHBOARD_DIR bash -c '
    source <(sed "/^case \"\${1:-}\" in/,\$d" "$0")
    ensure_board; ensure_out
    ( flock -s 9; drop_legacy_dashboard 1 ) 9<"$1"
  ' "$dash" "$ST/dashboard/cache/.publish.lock" || fail "drop_legacy_dashboard errored under lock"
  [ -d "$ST/dashboard" ] || fail "drop_legacy_dashboard removed $ST/dashboard while .publish.lock was held"

  # Default path with index.html, unlocked and unused: removed.
  # shellcheck disable=SC2016
  out=$(CONVEYOR_MAIN=$R env -u CONVEYOR_DASHBOARD_DIR bash -c '
    source <(sed "/^case \"\${1:-}\" in/,\$d" "$0")
    ensure_board; ensure_out; drop_legacy_dashboard 1
  ' "$dash" 2>&1) || fail "drop_legacy_dashboard failed: $out"
  [ ! -e "$ST/dashboard" ] || fail "drop_legacy_dashboard did not remove idle $ST/dashboard"
}

# Bug caught: doctor and setup gave no hint when a project's ESLint flat config did not ignore conveyor/state/**
# (or only mentioned it in a comment), or printed a false note when it did ignore it or had no flat config.
t_statecodeeslint() {
  local out
  setup '[]'
  fx_in '. "$HERE/lib/doctor.sh" && eslint_state_note "$MAIN"'; out=$(cat "$T/$CASE/run.out")
  [ -z "$out" ] || fail "printed ESLint note with no eslint.config.*: $out"

  printf 'export default [{ rules: {} }];\n' > "$R/eslint.config.js"
  fx_in '. "$HERE/lib/doctor.sh" && eslint_state_note "$MAIN"'; out=$(cat "$T/$CASE/run.out")
  grep -q "eslint.config.js does not leave out conveyor/state/\*\*" <<<"$out" \
    && grep -q "{ ignores: \['conveyor/state/\*\*'\] }" <<<"$out" \
    || fail "missing ESLint note for bare eslint.config.js: $out"

  printf '// ignores: ["conveyor/state/**"]\nexport default [{ rules: {} }];\n' > "$R/eslint.config.js"
  fx_in '. "$HERE/lib/doctor.sh" && eslint_state_note "$MAIN"'; out=$(cat "$T/$CASE/run.out")
  grep -q "conveyor/state/\*\*" <<<"$out" || fail "commented ignore suppressed ESLint note: $out"

  printf "export default [{ ignores: ['conveyor/state/**'] }];\n" > "$R/eslint.config.js"
  fx_in '. "$HERE/lib/doctor.sh" && eslint_state_note "$MAIN"'; out=$(cat "$T/$CASE/run.out")
  [ -z "$out" ] || fail "printed ESLint note when conveyor/state/** is ignored: $out"

  rm -f "$R/eslint.config.js"
  printf 'export default [{ ignores: ["**/conveyor/state/**"] }];\n' > "$R/eslint.config.mjs"
  fx_in '. "$HERE/lib/doctor.sh" && eslint_state_note "$MAIN"'; out=$(cat "$T/$CASE/run.out")
  [ -z "$out" ] || fail "printed ESLint note when **/conveyor/state/** is ignored in eslint.config.mjs: $out"
}
