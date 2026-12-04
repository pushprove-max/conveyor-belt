#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the snapshot's jq programs (snapprint(), commands/snapshot.sh) go to jq as files, never as one argument.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Bug (#2609): the snapshot's jq call passed its whole program as one argument. Linux refuses one argument over
# 131,072 bytes (Argument list too long), and the program grows with the shared definitions it holds, so one day every
# snapshot failed and the Board showed the last good one, an hour old. The build is Python now and runs no jq program;
# the print of the kept snapshot (snapprint(), commands/snapshot.sh) still builds one from its filters. Two of them are
# padded past that limit here. First ASKSNOW (a long def): snapprint() is run on a kept snapshot with recordsNow naming
# a card with a line since (so the filter holds ASKSNOW), and it must still print the snapshot with that card's ask
# left out. Then the filter it runs when the kept snapshot's notes file is not there (a long def put in it, in a copy
# of the command), and the kept snapshot must still be printed. No jq call of either may get an argument over 64 KiB.
# The same padded program given to jq as an argument fails as the snapshot did, so the pad is long enough to prove it.
t_snapargs() {
  local bin=$T/$CASE/bin main=$T/$CASE/main.jq big=$T/$CASE/args out=$T/$CASE/snap.json copy=$T/$CASE/snapshot.sh real err pad src old
  setup "[$(issue 1 2026-01-01)]"; mkdir -p "$ST" "$bin"; real=$(type -P jq) || fail "no jq on PATH"
  # A jq on PATH notes each argument's bytes in $big, copies each file after -f (a <(...) pipe, which one read empties)
  # to a file of its own, which the real jq is given, keeps the one that holds the pad in $main, then runs the real jq.
  printf '%s\n' '#!/usr/bin/env bash' "main=$(printf '%q' "$main") real=$(printf '%q' "$real") big=$(printf '%q' "$big") n=0" \
    'export LC_ALL=C; a=("$@"); for i in "${!a[@]}"; do echo "${#a[i]}" >> "$big"
      [ "${a[i]}" = -f ] && [ -n "${a[i + 1]-}" ] || continue; n=$((n + 1)); c=$main.$$.$n
      cat -- "${a[i + 1]}" > "$c" || exit 9; a[i + 1]=$c; ! grep -q padsnap "$c" || cp "$c" "$main"; done
    exec "$real" "${a[@]}"' > "$bin/jq" && chmod +x "$bin/jq" || fail "the jq shim was not made"
  pad=$(printf '%*s' 140000 '' | tr ' ' x) || fail "the pad was not made"
  # A kept snapshot older than the records, with the asks of c1 (a line since) and c2.
  printf '%s' '{"needsYou":{"asks":[{"card":"c1"},{"card":"c2"}]},"belt":[]}' > "$ST/snapshot.json" && touch -t 202601010000 "$ST/snapshot.json" \
    && : >> "$ST/cards.jsonl" || fail "the kept snapshot was not made"
  # shellcheck source=/dev/null # the engine's paths, then snapprint() and what it reads from commands/snapshot.sh
  ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; . "$SRC/conveyor.sh" state-dir > /dev/null || exit 1
    eval "$(sed -n "/^KEPT=/p; /^NOTES=/p; /^SNAPFAIL=/p; /^ASKSNOW=/p; /^GONENOW=/,/'\$/p; /^PUSHFIXNOW=/,/'\$/p; /^snapfailjson() {/,/^}/p; /^snapheld() {/,/^}/p; /^snapprint() {/,/^}/p" "$SRC/commands/snapshot.sh")"
    declare -F snapprint > /dev/null && [ -n "$ASKSNOW" ] || exit 7
    recordsnow() { printf '%s' '{"lines":["c1"],"gone":[],"blocked":[],"waiting":[],"started":[]}'; }
    ASKSNOW+=" | def padsnap: \"$pad\"; ."; PATH=$bin:$PATH snapprint ) < /dev/null > "$out" 2> "$T/$CASE/err" \
    || fail "snapprint with its filter padded past 128 KiB failed (exit $?; 7: snapprint or ASKSNOW not found): $(head -c 600 "$T/$CASE/err")"
  [ "$(jq -c '.needsYou.asks' "$out")" = '[{"card":"c2"}]' ] || fail "the padded filter did not leave out c1's ask: $(head -c 300 "$out")"
  loop snapshot --fresh > /dev/null || fail "the snapshot kept for the print exited non-zero"
  # With no notes file beside it, the print's program runs (it leaves out the kept priceNotes and repeatNotes).
  rm -f "$ST/snapshot.json.notes"
  # The pad goes in by the shell's own replace and printf (builtins): as an argument of a program it is too long too.
  src=$(< "$SRC/commands/snapshot.sh") || fail "commands/snapshot.sh could not be read"
  old="  else jf='.priceNotes = [] | .repeatNotes = []'; fi"
  [[ $src == *"$old"* ]] || fail "the print's filter was not found in commands/snapshot.sh to pad"
  printf '%s\n' "${src/"$old"/"  else jf='def padsnap: \"$pad\"; .priceNotes = [] | .repeatNotes = []'; fi"}" > "$copy" || fail "the padded copy was not written"
  # The copy runs as conveyor.sh runs the command (sourced after the engine's setup), with no argument: the print. The
  # kept snapshot dated now is not due (snapdue()), so the print starts no build in the background.
  touch "$ST/snapshot.json" || fail "the kept snapshot could not be dated now"
  # shellcheck source=/dev/null # the engine's setup, then the padded copy of the command
  ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; . "$SRC/conveyor.sh" state-dir > /dev/null || exit 1
    set --; PATH=$bin:$PATH; . "$copy" ) < /dev/null > "$out" 2> "$T/$CASE/err" \
    || fail "the print with its program padded past 128 KiB failed (exit $?): $(head -c 600 "$T/$CASE/err")"
  jq -e 'type == "object" and has("belt") and .priceNotes == []' "$out" > /dev/null || fail "the padded print gave no snapshot record: $(head -c 300 "$out")"
  [ -s "$main" ] && [ "$(wc -c < "$main")" -gt 131072 ] || fail "no jq program over 128 KiB holding the pad was read from a file: $(wc -c < "$main" 2>&1)"
  [ "$(sort -n "$big" | tail -n 1)" -le 65536 ] || fail "a jq call of snapprint got an argument of $(sort -n "$big" | tail -n 1) bytes, over 64 KiB"
  # Linux alone has the limit on one argument (MAX_ARG_STRLEN); macOS counts only the whole list, which this is under.
  [[ $OSTYPE == linux* ]] || return 0
  err=$("$real" -n "$(< "$main")" 2>&1) && fail "jq ran with the padded snapshot program as one argument: the pad proves nothing"
  [[ $err == *'Argument list too long'* ]] || fail "jq with the padded snapshot program as one argument failed for another reason: ${err:0:300}"
}

# The engine's shell files under <dir>, one a line, sorted: each *.sh and each file with no dot in its name whose first
# line is a bash #! line (lanes/research-file), in every folder but tests/ and state/ (the default state folder, where
# codecache() keeps copies of older engine versions: not the source the engine loads); no *.test.sh (a test).
jqargs_files() { # <dir>
  local f
  find "$1" \( -path "$1/tests" -o -path "$1/state" \) -prune -o -type f ! -name '*.test.sh' \( -name '*.sh' -o ! -name '*.*' \) -print | LC_ALL=C sort \
    | while IFS= read -r f; do
      [[ $f == *.sh || $(head -n 1 "$f") =~ ^\#!(/usr/bin/env\ |/bin/)bash ]] || continue; printf '%s\n' "$f"
    done
}

# Bug it catches (#2609): a jq call anywhere in the engine whose inline program is over 64 KiB, half the limit on one
# argument: a long def written into a filter, or a shared def variable that grew, as the snapshot's did. The check,
# tools/jqargs.py, reads the engine's shell files, not one run, so a call on a path no case takes is checked too. Every
# engine file is read (jqargs_files) because the check is of the whole engine. Fixture fx.sh holds the shapes it
# must flag (lines 2, 4, 5, 6 and 10: a name jqran() sets counts its jq file, which alone takes it over the limit) and
# must not (3: -f, the big value only an --arg; 8: a name of another function).
# Bug it catches too (follow-up of #2609): the scan read only conveyor/*.sh, lib/ and commands/, so a 70 KiB def in the
# swe_vlist() filter of bench/swe.sh (which snapshot() reaches through swe_versionsnow) or a jq call in foreman/ or
# lanes/ passed. The real engine files must be clean (first scan); then padded copies of those three stand in for the
# real ones in the engine's list, and each must be flagged (second scan): a file the list leaves out is not read.
# A cached engine version under state/ is not read (eng/ fixture): its appends to a shared def would count twice.
t_jqargs() {
  local fx=$T/$CASE/fx.sh bad=$T/$CASE/bad.sh eng=$T/$CASE/eng pad out rc f i want=() files=() real=()
  mkdir -p "$T/$CASE"/{bench,foreman,lanes} "$eng"/{state/v1/lib,tests}; pad=$(printf '%*s' 70000 '' | tr ' ' x)
  printf '%s\n' '#!/usr/bin/env bash' > "$eng/tool"; printf '%s\n' 'notes' > "$eng/notes"
  touch "$eng/a.sh" "$eng/state/v1/lib/b.sh" "$eng/tests/c.sh" "$eng/d.test.sh"
  [ "$(jqargs_files "$eng")" = "$(printf '%s\n' "$eng/a.sh" "$eng/tool")" ] \
    || fail "jqargs_files on $eng (a.sh, tool with a bash #!, notes, state/v1/lib/b.sh, tests/c.sh, d.test.sh) listed other files than a.sh and tool: $(jqargs_files "$eng")"
  sed "/^swe_vlist() {/,/^}/s/'split(/'def padvlist: \"$pad\"; split(/" "$SRC/bench/swe.sh" > "$T/$CASE/bench/swe.sh" \
    && f=$(grep -n padvlist "$T/$CASE/bench/swe.sh" | cut -d: -f1) && [ -n "$f" ] || fail "the swe_vlist() filter of bench/swe.sh was not padded"
  want+=("$T/$CASE/bench/swe.sh:$f")
  for f in foreman/foreman.sh lanes/research-file; do
    { cat "$SRC/$f" && printf '%s\n' "fx_pad() { jq -n 'def fxpad: \"$pad\"; 1'; }"; } > "$T/$CASE/$f" || fail "the padded copy of $f was not made"
    want+=("$T/$CASE/$f:$(wc -l < "$T/$CASE/$f" | tr -d ' ')")
  done
  mapfile -t files < <(jqargs_files "$SRC"); real=("${files[@]}")
  for i in "${!files[@]}"; do
    case ${files[i]#"$SRC"/} in bench/swe.sh | foreman/foreman.sh | lanes/research-file) files[i]=$T/$CASE/${files[i]#"$SRC"/} ;; esac
  done
  printf '%s\n' "FXBIG='def fxbig: \"$pad\";'" \
    'fx_inline() { jq -n "$FXBIG"'"' 1'; }" \
    'fx_file() { jq -n --arg v "$FXBIG" -f "$1"; }' \
    'fx_opts() { local a=(-n --arg x y); jq "${a[@]}" "$FXBIG"'"' 1'; }" \
    'fx_local() { local p x; p=$FXBIG; x=$(jq -c "$p" <<<1); }' \
    "fx_lit() { jq -n 'def fxlit: \"$pad\"; 1'; }" \
    'fx_scope() { local q; q=$FXBIG; }' \
    'fx_small() { jq -n "$q"; }' \
    "FXMID='def fxmid: \"${pad:0:$((65536 - $(wc -c < "$SRC/jq/upnext.jq") + 16))}\";'" \
    'fx_ran() { local p; jqran p upnext.jq || return 1; jq -n "$FXMID$p"; }' > "$fx" || fail "the fixture was not made"
  out=$(python3 "$SRC/tools/jqargs.py" "${real[@]}" "$fx" 2>&1); rc=$?
  [ "$rc" = 1 ] || fail "jqargs.py on the engine and $fx exited $rc, not 1: ${out:0:600}"
  [ "$(cut -d: -f1,2 <<<"$out")" = "$(printf '%s\n' "$fx:2" "$fx:4" "$fx:5" "$fx:6" "$fx:10")" ] \
    || fail "jqargs.py on the engine and $fx flagged other lines than fx.sh 2, 4, 5, 6 and 10 (an engine line here is a jq program over 64 KiB as an argument): ${out:0:900}"
  [[ $out == *"$fx:2: the jq program here is 70016 bytes as one argument, over 65536"* ]] || fail "jqargs.py measured fx.sh line 2 wrong: ${out:0:300}"
  out=$(python3 "$SRC/tools/jqargs.py" "${files[@]}" 2>&1); rc=$?
  [ "$rc" = 1 ] && [ "$(cut -d: -f1,2 <<<"$out")" = "$(printf '%s\n' "${want[@]}")" ] \
    || fail "jqargs.py on the engine with padded copies (${want[*]}) gave exit $rc and flagged other lines than those (a padded one missing is a file the list leaves out): ${out:0:900}"
  # A file it cannot follow is refused with its line, never read as it guesses.
  printf '%s\n' 'ok=1' "jq -n 'def x: 1;" > "$bad"
  out=$(python3 "$SRC/tools/jqargs.py" "$bad" 2>&1); rc=$?
  [ "$rc" = 2 ] && [ "$out" = "$bad:2: cannot read this shell: a ' is not closed" ] || fail "jqargs.py on $bad (an open quote on line 2) gave exit $rc: $out"
}

# Bug it catches (follow-up of #2609): a program given to a shell helper that passes it on to jq was never measured.
# mapput() (lib/testmap.sh) runs `jq -c "$@"`, and jqargs.py read the mapput call and the jq call apart, so a 70 KiB def
# in the mapstart() filter passed. A padded copy of lib/testmap.sh must be flagged at mapstart(), line 29. Fixture fx.sh
# holds the other shapes it must flag at the call (3: through "$@"; 5: through $1, measured as the caller's 70014-byte
# program; 7: a helper of a helper; 15: "${@:2}"; 17: "${2:-.}") and must not (9: $1 only an --arg value; 11: "$@"
# after the program, data for --args; 12: a small program; 13: no argument for $1). A default is a program too (22, and
# 23, a call that leaves out $2): archsplit() (lib/archive.sh) runs `jq ... "${4:-$ARCHTAG}"` and its calls leave out $4,
# so a padded ARCHTAG went to jq while the checker measured the missing argument as 0 and dropped the default.
# The padded pick.sh filter's size is read with `wc -c | tr -d ' '`: macOS wc pads its count with spaces.
# Bug it catches too: a helper that adds text to its caller's filter, so that neither part alone is over the limit,
# passed. packset() (lib/testfiles.sh) wraps its last argument (${!#}) in more filter text, so a 65,535-byte filter on
# its packset line of commands/pick.sh went to jq over the limit; prstate() (lib/push.sh, `local f=$2`) and moveout()
# (lib/issues.sh, `t=$1`) hold the filter in a name and add text round it (fx.sh 19, 20, a 65,530-byte filter). The same
# filter given through "$@" with no text added (21) must not be flagged.
t_jqargshelper() {
  local fx=$T/$CASE/fx.sh tm=$T/$CASE/testmap.sh pk=$T/$CASE/pick.sh pad out rc pl
  mkdir -p "$T/$CASE"; pad=$(printf '%*s' 70000 '' | tr ' ' x)
  sed "/^mapstart() {/s/'{pid:/'def padmap: \"$pad\"; {pid:/" "$SRC/lib/testmap.sh" > "$tm" \
    && [ "$(grep -n padmap "$tm" | cut -d: -f1)" = 29 ] || fail "the mapstart() filter on line 29 of lib/testmap.sh was not padded"
  # The packset line found by its filter, as an edit above it moves it.
  pl=$(grep -n "packset .*'\.pick\[\$s\] = \$l'" "$SRC/commands/pick.sh" | cut -d: -f1)
  sed "${pl:-0}s/'\.pick\[\$s\] = \$l'/'def padpick: \"${pad:0:65504}\"; .pick[\$s] = \$l'/" "$SRC/commands/pick.sh" > "$pk" \
    && [ "$(sed -n "${pl:-0}s/.*\('def padpick[^']*'\).*/\1/p" "$pk" | tr -d "'" | wc -c | tr -d ' ')" = 65536 ] \
    || fail "the packset filter on line ${pl:-(none found)} of commands/pick.sh was not padded to 65,535 bytes"
  printf '%s\n' "FXBIG='def fxbig: \"$pad\";'" \
    'fx_put() { jq -c "$@" > /dev/null; }' \
    'fx_start() { fx_put -n --argjson p 1 "$FXBIG"'"' 1'; }" \
    'fx_prog() { jq -n "$1"; }' \
    'fx_one() { fx_prog "$FXBIG"; }' \
    'fx_two() { fx_put "$@"; }' \
    'fx_deep() { fx_two -n "$FXBIG"; }' \
    'fx_val() { jq -n --arg v "$1" .; }' \
    'fx_valc() { fx_val "$FXBIG"; }' \
    'fx_data() { jq -n "\$ARGS" --args "$@"; }' \
    'fx_datac() { fx_data "$FXBIG"; }' \
    "fx_small() { fx_put -n '.'; }" \
    'fx_none() { fx_prog; }' \
    'fx_skip() { jq "${@:2}"; }' \
    'fx_skipc() { fx_skip x -n "$FXBIG"; }' \
    'fx_def() { jq -n "${2:-.}"; }' \
    'fx_defc() { fx_def a "$FXBIG"; }' \
    "FXNEAR='def fxnear: \"${pad:0:65516}\";'" \
    'fx_pr() { prstate 1 "$FXNEAR"; }' \
    'fx_mv() { moveout "$FXNEAR" --arg c 1; }' \
    'fx_near() { fx_put -n "$FXNEAR"; }' \
    'fx_tag() { jq -n "${2:-$FXBIG}"; }' \
    'fx_tagc() { fx_tag a; }' > "$fx" || fail "the fixture was not made"
  out=$(python3 "$SRC/tools/jqargs.py" "$tm" "$pk" "$SRC/lib/testfiles.sh" "$SRC/lib/push.sh" "$SRC/lib/issues.sh" "$fx" 2>&1); rc=$?
  [ "$rc" = 1 ] && [ "$(cut -d: -f1,2 <<<"$out")" = "$(printf '%s\n' "$tm:29" "$pk:$pl" "$fx:3" "$fx:5" "$fx:7" "$fx:15" "$fx:17" "$fx:19" "$fx:20" "$fx:22" "$fx:23")" ] \
    || fail "jqargs.py on $tm (mapstart() padded), $pk (packset filter padded), lib/testfiles.sh, lib/push.sh, lib/issues.sh and $fx gave exit $rc and flagged other lines than testmap.sh 29, pick.sh $pl and fx.sh 3, 5, 7, 15, 17, 19, 20, 22 and 23 (a program a helper passes to jq, adds text to, or gives as a default): ${out:0:900}"
  [[ $out == *"$fx:23: the jq program here is 70014 bytes as one argument, over 65536"* ]] || fail "jqargs.py did not measure fx.sh line 23, a call that leaves out \$2, as the default \$FXBIG fx_tag() gives jq: ${out:0:900}"
  [[ $out == *"$fx:5: the jq program here is 70014 bytes as one argument, over 65536"* ]] || fail "jqargs.py did not measure fx.sh line 5 as the program fx_one() gives fx_prog(): ${out:0:900}"
}
