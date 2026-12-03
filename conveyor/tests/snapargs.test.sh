#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the snapshot's jq programs (lib/snapshot.sh snapshot()) go to jq as files, never as one argument.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Bug (#2609): the snapshot's last jq call passed its whole program as one argument. Linux refuses one argument over
# 131,072 bytes (Argument list too long), and the program grows with each part the snapshot shows, so one day every
# snapshot failed and the Board showed the last good one, an hour old. Here the program is padded past that limit (a
# long def added to PLAINSHUT, which the program puts in) and the snapshot must still be made. The same padded program
# given to jq as an argument fails as the snapshot did, so the pad is long enough to prove it.
t_snapargs() {
  local bin=$T/$CASE/bin main=$T/$CASE/main.jq out=$T/$CASE/snap.json real err pad
  setup "[$(issue 1 2026-01-01)]"; mkdir -p "$ST" "$bin"; real=$(type -P jq) || fail "no jq on PATH"
  # A jq on PATH keeps the regular file after -f that holds the pad (the snapshot's program; never a <(...) pipe,
  # which its read would empty), then runs the real jq.
  printf '%s\n' '#!/usr/bin/env bash' "main=$(printf '%q' "$main") real=$(printf '%q' "$real")" \
    'a=("$@"); for i in "${!a[@]}"; do [ "${a[i]}" != -f ] || [ ! -f "${a[i + 1]-}" ] || ! grep -q padsnap "${a[i + 1]}" || cp "${a[i + 1]}" "$main"; done
    exec "$real" "$@"' > "$bin/jq" && chmod +x "$bin/jq" || fail "the jq shim was not made"
  pad=$(printf '%*s' 140000 '' | tr ' ' x) && pad="def padsnap: \"$pad\";"
  # shellcheck source=/dev/null # the snapshot's libraries, by the list snapshot.sh names (SNAPLIBS)
  ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; . "$SRC/conveyor.sh" state-dir > /dev/null && eval "$(grep '^SNAPLIBS=' "$SRC/commands/snapshot.sh")" \
      && for l in $SNAPLIBS; do . "$HERE/lib/$l.sh" || exit 1; done && names || exit 1
    [ -n "$PLAINSHUT" ] || exit 7; PLAINSHUT+=$pad; PATH=$bin:$PATH snapshot ) < /dev/null > "$out" 2> "$T/$CASE/err" \
    || fail "the snapshot with its program padded past 128 KiB failed (exit $?): $(head -c 600 "$T/$CASE/err")"
  jq -e 'type == "object" and has("belt")' "$out" > /dev/null || fail "the padded snapshot printed no snapshot record: $(head -c 300 "$out")"
  [ -s "$main" ] && [ "$(wc -c < "$main")" -gt 131072 ] || fail "no jq program over 128 KiB holding the pad was read from a file: $(wc -c < "$main" 2>&1)"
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
