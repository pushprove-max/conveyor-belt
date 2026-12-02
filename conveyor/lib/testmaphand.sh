# SPDX-License-Identifier: Apache-2.0
# The test map made or updated by hand (`conveyor.sh testmap build | update | stop`, the Board's Build and Update the test map),
# its record and lock as lib/testmap.sh gives them (mapbuildpath(), maplockpath()). Sourced by lib/testmap.sh.
# The ask: refused (exit 2, nothing started, saying why) with test.map off (and how to turn it on), a map the project
# keeps itself, a language with no coverage tool or the tool not installed (maptool()), a build already running or a
# whole run on main making the map. Else the runner starts (maprunbuild()), and the ask returns once its record is written.
# An update (mapask update) is a whole build, saying why, when the map must be built whole (mapwhole()); with no test
# file to run again (mapredo()) it writes the map in this process, on no test slot (mapbuild() update), and starts no
# runner.
mapask() { # [update]
  local m lang tool fd i k=build t rc
  packget test.map m || { echo "conveyor: the pack's test.map could not be read; nothing started" >&2; return 1; }
  [ "$m" != off ] || { echo "conveyor: the test map is off (the pack's test.map is \"off\"), so a card's tests are found by name. To turn it on, remove test.map from $PACK, then run setup with --test-map yes, or run this command again; nothing started" >&2; return 2; }
  [ -z "$m" ] || { echo "conveyor: the pack's test.map names a map the project keeps itself ($m): Conveyor does not make or update it; nothing started" >&2; return 2; }
  lang=$(maplang "$MAIN"); tool=$(maptool "$lang" "$MAIN") || { echo "conveyor: no test map can be made: $tool; a card's tests are found by name; nothing started" >&2; return 2; }
  { exec {fd}>>"$(maplockpath)"; } 2>/dev/null || { echo "conveyor: the test map's lock $(maplockpath) could not be made; nothing started" >&2; return 1; }
  flock -n "$fd" || { exec {fd}>&-; echo "conveyor: a build of the test map is running; nothing started" >&2; return 2; }
  [ "$(mapstate "$MAIN" | jq -r .state)" != running ] || { exec {fd}>&-; echo "conveyor: a whole run on main is making the test map; nothing started" >&2; return 2; }
  if [ "${1:-}" = update ]; then
    if t=$(mapwhole "$MAIN"); then echo "conveyor: the test map is built whole, not updated, as $t"
    elif t=$(mktemp -d) && mapredo "$MAIN" "$t" 2>/dev/null && [ -s "$t/run" ]; then k=update; rm -rf "$t"
    else rm -rf "$t"; mapbuild "$MAIN" update; rc=$?; exec {fd}>&-; return $rc; fi # nothing to run again, or the diff's error
  fi
  rm -f "$(mapbuildpath)"
  # The runner holds the lock (its copy of fd) and no other descriptor of this process's: the Board's ssh ends with this
  # process, not with it.
  ( trap - TERM; trap '' HUP; [ -z "${LOGFD:-}" ] || exec {LOGFD}>&-; maprunbuild "$tool" "$k" ) > /dev/null 2>&1 < /dev/null 8>&- &
  exec {fd}>&-
  for ((i = 0; i < 100; i++)); do [ ! -s "$(mapbuildpath)" ] || { echo "conveyor: the test map is being $([ "$k" = update ] && echo updated || echo built) with $tool"; return 0; }; sleep 0.1; done
  echo "conveyor: the $k of the test map did not start" >&2; return 1
}
# The runner of a build or an update by hand (<kind>: build, the default, or update): its record first (waiting, then
# running once it has a test slot), mapbuild() in a subshell pinned to the slot's core (slot_mine()) whose pid the run's
# progress names (MAPPID), and its record last, with how it ended. A TERM (mapquit()) ends the build with each process
# it started (taend(), lib/testaction.sh): its progress file goes, so the map there (or none) is shown as it was, and
# the record says stopped.
maprunbuild() { # <tool> [<kind>]
  local me=$BASHPID stopped='' bp rc=0 tmp st why=null k=${2:-build}
  trap 'stopped=1' TERM
  maprec -n --argjson p "$me" --arg t "$1" --arg k "$k" '{pid: $p, start: (now | floor), end: null, state: "waiting", reason: null, tool: $t, kind: $k}' || return 1
  if slot_pool && { [ -n "$SLOT_HOME" ] || until [ -n "$stopped" ] || slot_try || slot_wait; do :; done; } && [ -z "$stopped" ]; then
    maprec '.state = "running"' "$(mapbuildpath)"
    tmp=$(mktemp -d) || tmp=''
    ( [ -n "$SLOT_HOME" ] || slot_mine || exit 1; MAPPID=$BASHPID TMPDIR=${tmp:-${TMPDIR:-/tmp}} mapbuild "$MAIN" "${k#build}" ) > /dev/null 2> "${tmp:-/tmp}/err.$me" & bp=$!
    [ -n "$stopped" ] || { wait "$bp"; rc=$?; }
    if [ -n "$stopped" ]; then trap '' TERM; taend "$bp"; wait "$bp" 2>/dev/null; mapend; st=stopped why='"stopped by hand"'
    elif [ "$rc" = 0 ]; then st=made
    else st=failed; why=$(jq -c '.failed | strings' "$(mapprogpath)" 2>/dev/null | grep . || jq -Rc . < <(mapwhy "${tmp:-/tmp}/err.$me" || echo 'the build failed'))
    fi
    [ -n "$SLOT_HOME" ] || slot_free
    # mapbuild's folder is in $tmp (its TMPDIR): one it kept, as its files could not be moved, is kept with it.
    [ "$st" = failed ] && grep -q '^conveyor: the failed run.s files could not all be kept' "${tmp:-/tmp}/err.$me" 2>/dev/null \
      || rm -rf "${tmp:-/tmp}/err.$me" ${tmp:+"$tmp"}
  elif [ -n "$stopped" ]; then st=stopped why='"stopped by hand, before it had a test slot"'
  else st=failed why='"the machine'\''s test slots could not be read"'; fi
  maprec --arg s "$st" --argjson w "$why" '. + {end: (now | floor), state: $s, reason: $w} | del(.pid)' "$(mapbuildpath)"
}
# `testmap stop`: TERM to the running build's runner, again every 2 s while its record names it, for up to 40 s;
# prints how it ended. None running is refused (exit 2), and nothing is stopped.
mapquit() {
  local f p i
  f=$(mapbuildpath)
  p=$(jq -er '.pid | numbers' "$f" 2>/dev/null) && kill -0 "$p" 2>/dev/null || { echo "conveyor: no build of the test map is running; nothing stopped" >&2; return 2; }
  for ((i = 0; i < 400; i++)); do
    [ $((i % 20)) != 0 ] || kill -TERM "$p" 2>/dev/null
    jq -e 'has("pid")' "$f" > /dev/null 2>&1 || { echo "conveyor: the build of the test map is $(jq -r .state "$f" 2>/dev/null)"; return 0; }
    sleep 0.1
  done
  echo "conveyor: the build of the test map did not end within 40 s of its stop" >&2; return 1
}
# Why the made map of <dir> cannot be updated and must be built whole, on stdout (exit 0), else exit 1: there is no
# map (or it cannot be read), it was made under another test command than the pack's test.command, its commit is not
# in <dir>'s history (an ancestor of HEAD), or the project's language (maplang()) is not the map's.
mapwhole() { # <dir>
  local f cmd c l
  f=$(mappath); [ -s "$f" ] || { echo 'there is no map'; return 0; }
  jq -e 'objects' "$f" > /dev/null 2>&1 || { echo 'the map cannot be read'; return 0; }
  packget test.command cmd 2>/dev/null || { echo "the pack's test.command cannot be read"; return 0; }
  c=$(jq -r '.command // ""' "$f"); [ "$c" = "$cmd" ] || { echo "it was made under another test command ($c)"; return 0; }
  c=$(jq -r '.commit | strings' "$f"); [ -n "$c" ] && git -C "$1" merge-base --is-ancestor "$c" HEAD 2>/dev/null \
    || { echo "its commit (${c:-none}) is not in the history"; return 0; }
  c=$(jq -r '.language // ""' "$f"); l=$(maplang "$1"); [ "$c" = "$l" ] || { echo "it was made for ${c:-no language}, and the project's language is now ${l:-none the map knows}"; return 0; }
  return 1
}
# What an update of the made map of <dir> runs again, from D, `git diff --name-status -M <its commit>..<to>` (<to>:
# HEAD, or the commit the update writes, mapbuild()): in <folder>/run, one a line, each tracked test file (maptests())
# that D adds, changes or renames to, and each one the map's sources lists for a file that D changes, deletes or
# renames from (a test file of notMapped that D changes is one D changes). Go's coverage is a package's, of its test
# files together (mapcollect()): there each tracked test file of a package that holds one of those, or a test file D
# deletes or renames from, runs again. In <folder>/gone, each file that D deletes or renames from, which leaves the
# map. A line of D of a kind it does not know (only A, M, T, D and R<score> are) fails it (exit 1), naming the line.
mapredo() { # <dir> <folder> [<to>]
  local d=$1 o=$2 to=${3:-HEAD} f c s p q
  f=$(mappath); c=$(jq -r '.commit | strings' "$f") && [ -n "$c" ] || { echo "conveyor: the test map names no commit" >&2; return 1; }
  git -C "$d" -c core.quotePath=false diff --name-status -z -M "$c..$to" > "$o/diff" || { echo "conveyor: git diff $c..$to failed" >&2; return 1; }
  # Each line of D as `new<TAB><path>` (its tests run again), `old<TAB><path>` (the tests that cover it run again) or
  # `gone<TAB><path>` (that too, and it leaves the map).
  while IFS= read -r -d '' s; do
    case $s in
      A) IFS= read -r -d '' p; printf 'new\t%s\n' "$p" ;;
      M|T) IFS= read -r -d '' p; printf 'new\t%s\nold\t%s\n' "$p" "$p" ;;
      D) IFS= read -r -d '' p; printf 'gone\t%s\n' "$p" ;;
      R[0-9]*) IFS= read -r -d '' p; IFS= read -r -d '' q; printf 'gone\t%s\nnew\t%s\n' "$p" "$q" ;;
      *) IFS= read -r -d '' p; echo "conveyor: the line \"$s $p\" of git diff --name-status $c..$to is of a kind the update does not know" >&2; return 1 ;;
    esac
  done < "$o/diff" > "$o/changes" || return 1
  jq -r 'select(startswith("gone\t")) | ltrimstr("gone\t")' -R "$o/changes" > "$o/gone" || return 1
  jq -r --rawfile d "$o/changes" --rawfile ts <(maptests "$d" "$(jq -r '.language // ""' "$f")") '
    def ls: split("\n") | map(select(. != ""));
    def dir: if test("/") then sub("/[^/]*$"; "") else "." end;
    ($ts | ls | INDEX(.)) as $t | [$d | ls[] | split("\t") | select(length == 2)] as $d | .sources as $s | .language as $l
    | [($d[] | select(.[0] == "new") | .[1]), ($d[] | select(.[0] != "new") | $s[.[1]][]?)] | map(select($t[.])) as $r
    | if $l == "go" then
        ([$r[], ($d[] | select(.[0] == "gone") | .[1] | select(endswith("_test.go")))] | map(dir) | INDEX(.)) as $p
        | [$t | keys[] | select($p[dir])]
      else $r end | unique[]' "$f" > "$o/run"
}
