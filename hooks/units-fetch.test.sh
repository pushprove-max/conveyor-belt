#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# The /units fetch, hooks/units-fetch.sh, on fixture host files: it reads the machine's host file for every project
# on it, not only the plugin's own, and the lanes of the session's checkout from that checkout's record.
# Bugs: the fetch reads one project's paths or names (a project-specific worktrees folder, a default record named
# after one project), so /units is blank or wrong for any other project; a host file's records are read out of
# order, or each record's snapshot is asked of the wrong checkout; a session outside the host's records is read
# locally in place of over ssh; the lanes are looked for in a fixed folder in place of the host file's
# lanes.fast.worktree and lanes.research.worktree.
set -uo pipefail
DIR=$(cd "$(dirname "$0")" && pwd -P)
FETCH=$DIR/units-fetch.sh
# In TMPDIR, which the suite removes when the file ends or is stopped.
T=$(mktemp -d) || exit 1
# The ssh cases' cache folder, S: a socket folder is 45 characters at most (units-fetch.sh), and T's conveyor/ssh is
# longer under the suite's TMPDIR, so S is a short name at the top of TMPDIR. Where its conveyor/ssh is still too long
# (the suite's TMPDIR under /var/folders on macOS), S is a short link in /tmp to it, so that the ssh cases run there
# too: bug it catches: there the space and % cases passed on length alone, and the umask 000 case was left out.
SR=$(mktemp -d "${TMPDIR:-/tmp}/XXX") || exit 1
S=$SR
clean() { rm -rf "$T" "$SR"; [ "$S" = "$SR" ] || [ "$(readlink "$S")" != "$SR" ] || rm -f "$S"; }
trap clean EXIT
if [ $((${#S} + 13)) -gt 45 ]; then
  # A link a stopped run left at this name is replaced; a folder there is no link of this run's, so the file stops.
  S=/tmp/uf-$UID-$$; rm -f "$S"; ln -s "$SR" "$S" && [ "$(readlink "$S")" = "$SR" ] || exit 1
fi
fails=0 TAB=$'\t'
ok() { echo "ok [units-fetch]: $1"; }
bad() { echo "FAIL [units-fetch]: $1" >&2; fails=$((fails + 1)); }
same() { # <what> <want> <got>
  if [ "$2" = "$3" ]; then ok "$1"; else bad "$1"; diff <(printf '%s\n' "$2") <(printf '%s\n' "$3") >&2; fi
}

# The fixture units.test.tsx draws /units from: the text of its template, its \t and \n made characters.
WANT=$(printf '%b' "$(sed -n '/^export const TWO_PROJECTS = `/,/^`$/p' "$DIR/fixtures/units-two-projects.ts" | sed '1s/^[^`]*`//; $d')")
printf '%s\n' "$WANT" > "$T/two.txt"

# A machine: its home (with the host file under XDG_CONFIG_HOME), the Conveyor clone the host file's main names, whose
# stub engine prints, for `snapshot`, the fixture's line of the record CONVEYOR_MAIN names (by its folder's name), and
# fails for a record the fixture has no line of, and a checkout per project. Each case is a machine of its own.
machine() { # <case>
  M=$T/$1; H=$M/home
  mkdir -p "$H/.config/conveyor" "$M/clone/conveyor/lib" "$M/bakery" "$M/gadgetlab" "$M/bin"
  cp "$DIR/../conveyor/lib/portable.sh" "$M/clone/conveyor/lib/portable.sh" # the fetch's cut takes its PATH from it
  printf '%s\n' '#!/usr/bin/env bash' '[ "$1" = snapshot ] || exit 2' \
    "awk -F'\\t' -v r=\"\${CONVEYOR_MAIN##*/}\" '\$1 == r { sub(/^[^\\t]*\\t/, \"\"); print; f = 1 } END { exit !f }' '$T/two.txt'" > "$M/clone/conveyor/conveyor.sh"
}
hostfile() { jq -n "$@" > "$H/.config/conveyor/host.json"; }
fetch() { # <checkout> [<arg>]: the fetch's output, the home folder shown as /r/HOME; XC, when set, is the cache folder
  (cd "$1" && unset CONVEYOR_FOREMAN_DIR && HOME=$H XDG_CONFIG_HOME=$H/.config XDG_CACHE_HOME=${XC:-$H/.cache} PATH=$M/bin:$PATH bash "$FETCH" "${@:2}") | sed "s|$H|/r/HOME|g"
}

# D2: a host file with two projects, neither the plugin's own, read in the first one's checkout.
machine two
hostfile --arg c "$M/clone" --arg b "$M/bakery" --arg g "$M/gadgetlab" \
  '{host: "lab", ssh: "lab", main: $c, records: [{repo: "bakery", main: $b}, {repo: "gadgetlab", main: $g}]}'
# The fixture names no path, so the ownat line (the machine `act` runs on and the own record's main, which /units
# checks a feed's board against) is held apart. #2879 review F1, bug it catches: a record whose main is this
# checkout printed no ownat line, and /units gave its keys on a feed of any machine or main.
out=$(fetch "$M/bakery")
same 'two projects: their snapshots in the host file order, read here, as the fixture /units draws' "$WANT" "$(grep -v '^ownat' <<<"$out")"
# The checkout is a record, so `act` runs here: the ownat line names this machine (an empty target), not lab.
same 'two projects: the ownat line names this machine and bakery'"'"'s main' "$(printf 'ownat\t\t%s' "$M/bakery")" "$(grep '^ownat' <<<"$out")"
# Bug: the first record was taken for the session's own project, so a session in gadgetlab showed bakery's cards
# with no name and looked for its Fast lane's card among bakery's. The own project is the record whose main is here.
out=$(fetch "$M/gadgetlab")
same 'a session in the second project names that project its own' "$(sed '1s/\tbakery$/\tgadgetlab/' <<<"$WANT")" "$(grep -v '^ownat' <<<"$out")"
same 'a session in the second project: the ownat line names gadgetlab'"'"'s main' "$(printf 'ownat\t\t%s' "$M/gadgetlab")" "$(grep '^ownat' <<<"$out")"
# D1 (issue 1653): the snapshots are cut in one jq run for every record, so one record whose snapshot fails must print
# null in its place and leave the records after it whole. Bug it catches: a failed record dropped from the list, or
# its failure cutting the records after it.
mkdir -p "$M/ghost"
hostfile --arg c "$M/clone" --arg b "$M/bakery" --arg g "$M/gadgetlab" --arg x "$M/ghost" \
  '{host: "lab", ssh: "lab", main: $c, records: [{repo: "bakery", main: $b}, {repo: "ghost", main: $x}, {repo: "gadgetlab", main: $g}]}'
same "a failed snapshot between two: null in its place, the others whole (units-fetch.sh in $M/bakery, records bakery ghost gadgetlab)" \
  "$(sed -n '/^host/,$p' <<<"$WANT" | sed 1d | awk -v t="ghost${TAB}null" '1; NR == 1 { print t }')" "$(fetch "$M/bakery" | sed -n '/^host/,$p' | sed 1d)"

# No host file: the board says so, naming the paths looked at (XDG_CONFIG_HOME's, then the checkout's; bug: /units
# named ~/.config/conveyor/host.json whatever XDG_CONFIG_HOME was), and the lanes have no record to come from.
machine nofile
rm -f "$H/.config/conveyor/host.json"
same 'no host file: nofile with the paths looked at, and no record for the lanes' \
  "$(printf 'paths\t\t/r/HOME\t\nfast\tnorecord\nhost\t\tnofile\t0\t/r/HOME/xdg/conveyor/host.json\t%s' "$M/bakery/conveyor/host.json")" \
  "$(cd "$M/bakery" && HOME=$H XDG_CONFIG_HOME=$H/xdg PATH=$M/bin:$PATH bash "$FETCH" | sed "s|$H|/r/HOME|g")"

# A checkout that is no record of the host file (the owner's own machine): the snapshots come over ssh to the host
# file's target, here a stub that runs the command it is given.
machine ssh
printf '%s\n' '#!/usr/bin/env bash' 'while [ "$1" = -o ]; do shift 2; done' 'echo "$1" > "$(dirname "$0")/target"' 'bash -c "$2"' > "$M/bin/ssh"
chmod +x "$M/bin/ssh"
mkdir -p "$M/elsewhere"
hostfile --arg c "$M/clone" --arg b "$M/bakery" --arg g "$M/gadgetlab" \
  '{host: "lab", ssh: "owner@lab", main: $c, records: [{repo: "bakery", main: $b}, {repo: "gadgetlab", main: $g}]}'
got=$(fetch "$M/elsewhere")
same 'a checkout outside the records: the snapshots over ssh' "$(sed '1s/\tbakery$/\t/; s/^fast\tnone$/fast\tnorecord/; s/^host\tlab\tlocal\t0$/host\tlab\tssh\t0/' <<<"$WANT")" "$got"
same 'the ssh target is the host file'"'"'s' 'owner@lab' "$(cat "$M/bin/target" 2>/dev/null)"

# The same with an ssh target ssh cannot use: nothing is asked, and the board says the host file is not understood.
# (With no ssh target at all the host file sets up one machine: conveyor/tests/boardone.test.sh, t_boardonereaders.)
machine badssh
hostfile --arg c "$M/clone" --arg b "$M/bakery" '{host: "lab", ssh: "-oProxyCommand=x", main: $c, records: [{repo: "bakery", main: $b}]}'
mkdir -p "$M/elsewhere"
same 'an ssh target ssh cannot use: config' $'paths\t\t/r/HOME\t\nfast\tnorecord\nhost\tlab\tconfig\t0' "$(fetch "$M/elsewhere")"

# The lanes are the worktrees this checkout's record names (~/ is the home folder): the Fast lane's branch, its
# commits ahead of the pack's default branch (trunk here, not main) and its first subject; the Research lane's folder
# for its session logs.
machine lanes
AT=@
g() { git -C "$1" -c user.name=t -c user.email="t${AT}example.com" "${@:2}" >/dev/null 2>&1; }
mkdir -p "$M/bakery/.conveyor" && echo '{"defaultBranch": "trunk"}' > "$M/bakery/.conveyor/project.json"
g "$M/bakery" init -q -b trunk && g "$M/bakery" commit -q --allow-empty -m start \
  && g "$M/bakery" worktree add -q -b lane-12 "$H/lane" && g "$H/lane" commit -q --allow-empty -m 'Bread oven timer'
hostfile --arg c "$M/clone" --arg b "$M/bakery" \
  '{host: "lab", main: $c, records: [{repo: "bakery", main: $b, lanes: {fast: {worktree: "~/lane"}, research: {worktree: "~/research"}}}]}'
RH=/r/HOME
# `feed` with no feed file: no feed of this machine, so no map's record is named (#1667). The ownat line names one
# machine (no ssh target) and the record's main. #2879 review F1, bug it catches: a record whose main is this checkout
# printed no ownat line, so /units could not tell it from an older engine's fetch and gave its keys on any feed.
same 'the lanes from the host file' "$(printf 'paths\t%s/research\t%s\tbakery\nownat\t\t%s/bakery\nfast\tok\tlane-12\t1\t0\tBread oven timer\nforemandir\t%s/bakery/conveyor/state/foreman\nhost\t\tfeed\t0' "$RH" "$RH" "$M" "$M")" \
  "$(fetch "$M/bakery" feed)"

# The Foreman line (issue 47): read from the Foreman's folder in the project's state folder (conveyor.sh state-dir),
# here the checkout's own conveyor/state/foreman. A stand-in waiter, started by a path that ends as the real one's
# (versions/<commit>/conveyor/foreman/waiter.sh), holds waiter.lock, writes waiter.pid, runs its watchers as its
# children and then writes watchers.pid; with "<name>" that watcher is gone, with "hold" it starts none. Bugs: the Foreman's waiter or a watcher was gone, or the
# waiter ran on an old install, and nothing said so.
A=$(printf 'a%.0s' {1..40})
machine foreman
FD=$M/bakery/conveyor/state/foreman
mkdir -p "$FD" "$M/bakery/.conveyor" "$M/v/$A/conveyor/foreman"
echo "{\"plugin\": {\"commit\": \"$A\"}}" > "$M/bakery/.conveyor/project.json"
hostfile --arg c "$M/clone" --arg b "$M/bakery" '{host: "lab", ssh: "lab", main: $c, records: [{repo: "bakery", main: $b}]}'
# The stand-in and each stand-in watcher write a line to the FIFO $T/ready once ready (a watcher from its own command
# line, after the exec of its bash): waiter reads one line from each, so no case polls for them.
mkfifo "$T/ready"; exec 8<>"$T/ready"
printf '%s\n' '#!/usr/bin/env bash' 'exec 7>>"$1/waiter.lock"; flock -n 7 || exit 1' \
  'printf "%s %s %s %s\n" "$$" "$2" "$PPID" s1 > "$1/waiter.pid"' \
  "[ \"\${3:-}\" != hold ] || { sleep 60 & echo waiter >> $T/ready; wait; exit; }" \
  'for w in conveyor limit alerts idle; do [ "$w" = "${3:-}" ] && continue; bash "${0%/*}/watch-$w.sh" & done' \
  'printf "%s 1\n" 1 2 3 4 > "$1/watchers.pid"' "echo waiter >> $T/ready" 'wait' > "$M/v/$A/conveyor/foreman/waiter.sh"
for w in conveyor limit alerts idle; do printf '%s\n' "echo $w >> $T/ready" 'sleep 60' > "$M/v/$A/conveyor/foreman/watch-$w.sh"; done
echo 's1 2026-11-15T00:00:00Z' > "$FD/session"
# [<watcher gone> | hold]: starts the stand-in in a process group of its own, once its watchers run and it wrote
# watchers.pid (a line for each of the four, as the real waiter does after it started them all, one of them since
# gone), after waiter.pid and no watchers.down; hold: it wrote waiter.pid and starts no watcher.
waiter() {
  rm -f "$FD/waiter.pid" "$FD/watchers.pid" "$FD/watchers.down"; set -m; bash "$M/v/$A/conveyor/foreman/waiter.sh" "$FD" "$A" "$@" & WP=$!; set +m
  local n=$((5 - $#)); [ "${1:-}" != hold ] || n=1
  for _ in $(seq "$n"); do read -r -t 10 -u 8 || echo "the stand-in waiter or a watcher was not ready (the FIFO $T/ready)"; done
}
trap 'kill -- -"${WP:-0}" 2>/dev/null; clean' EXIT
foreman() { fetch "$M/bakery" feed | grep "^foreman$TAB" || echo 'no foreman line'; }
waiter
same 'D1: the role, a live waiter on the current install and its four watchers' \
  "$(printf 'foreman\ts1\t%s\t%s\ts1\t1\t%s\tconveyor:up limit:up alerts:up idle:up\tlistening' "$WP" "$A" "$A")" "$(foreman)"
# Mode `foreman` (the mod's once-a-second look at the role mark and waiter.pid, hooks/units.tsx foremanTick) prints the
# Foreman's folder and line alone, the same line the whole fetch prints. Bug it catches: a mode that reads the host
# or prints other lines, so a /clear took a whole fetch to show, or a line that differs from the fetch's.
same 'the foreman mode prints the Foreman folder and the same foreman line as the whole fetch, and nothing else' \
  "$(printf 'foremandir\t%s\n%s' "$FD" "$(foreman)")" "$(fetch "$M/bakery" foreman)"
same 'the whole fetch names the Foreman folder' "$(printf 'foremandir\t%s' "$FD")" "$(fetch "$M/bakery" feed | grep '^foremandir')"
kill -- -"$WP"; wait "$WP" 2>/dev/null
# Issue 215: and why it ended, from the last line of its log, written over a minute ago.
echo "2026-11-15T00:00:00Z $WP ended: the session's process 77 has ended" > "$FD/waiter.log"; touch -t 200001010000 "$FD/waiter.log"
same 'D3: a waiter.pid whose waiter has exited is no live waiter' \
  "$(printf 'foreman\ts1\t%s\t%s\ts1\t0\t%s\t\tdown: the session'"'"'s process 77 has ended' "$WP" "$A" "$A")" "$(foreman)"
waiter conveyor
# Issue 2714: watchers.pid is newer than waiter.pid here and names all four, and no watchers.down: the conveyor
# watcher is in the waiter's pause before it starts it again (waiter.sh, a held waiter after a wake). Bug it catches:
# /units said "watcher down: conveyor" at each such pause, every other minute while the Foreman worked.
same 'D1: a watcher not running under a live waiter that watchers.down does not name is starting' \
  "$(printf 'foreman\ts1\t%s\t%s\ts1\t1\t%s\tconveyor:starting limit:up alerts:up idle:up\tlistening' "$WP" "$A" "$A")" "$(foreman)"
# The waiter gave up on it (WATCHER DOWN) and named it in watchers.down. Bug it catches: a watcher that is really
# down shown as starting for good.
echo watch-conveyor.sh > "$FD/watchers.down"
same 'D1: a watcher not running that watchers.down names is down' \
  "$(printf 'foreman\ts1\t%s\t%s\ts1\t1\t%s\tconveyor:down limit:up alerts:up idle:up\tlistening' "$WP" "$A" "$A")" "$(foreman)"
# A waiter of an older engine (the project pinned to it) writes no session's process: "<pid> <commit> <session>".
# Bug: the session was read from a fourth field only, so /units lost it for that live waiter. watchers.pid is written
# again after, as that waiter also writes it after waiter.pid.
echo "$WP $A s1" > "$FD/waiter.pid"; touch "$FD/watchers.pid"
same 'the waiter.pid of an older engine still names its session' \
  "$(printf 'foreman\ts1\t%s\t%s\ts1\t1\t%s\tconveyor:down limit:up alerts:up idle:up\tlistening' "$WP" "$A" "$A")" "$(foreman)"
kill -- -"$WP"; wait "$WP" 2>/dev/null
# Issue 2703: a new waiter writes waiter.pid before it starts its watchers (waiter.sh), and /units reads the Foreman
# line at once when waiter.pid changes. Bug it catches: that read, in the gap, said "watcher down: conveyor" while
# the watchers were about to start. watchers.pid missing, then older than waiter.pid (a stale one): starting.
waiter hold
same 'D1: a live waiter with no watchers.pid that runs no watcher yet prints each watcher starting' \
  "$(printf 'foreman\ts1\t%s\t%s\ts1\t1\t%s\tconveyor:starting limit:starting alerts:starting idle:starting\tlistening' "$WP" "$A" "$A")" "$(foreman)"
# The stale one names all four, as a past waiter's did: only its age leaves them starting. Bug it catches (review
# F1): a fetch that counted an older watchers.pid's rows said all four were down while they were about to start.
printf '%s 1\n' 1 2 3 4 > "$FD/watchers.pid"; touch -t 200001010000 "$FD/watchers.pid"
same 'D1: a live waiter whose watchers.pid is older than its waiter.pid prints each watcher not running starting' \
  "$(printf 'foreman\ts1\t%s\t%s\ts1\t1\t%s\tconveyor:starting limit:starting alerts:starting idle:starting\tlistening' "$WP" "$A" "$A")" "$(foreman)"
# The waiter writes watchers.pid again after each watcher it starts: two of four started, newer than waiter.pid. Bug
# it catches (review E1): a read after the first start and before the last said the watchers still to start were down.
printf '%s 1\n' 1 2 > "$FD/watchers.pid"
same 'D1: a watchers.pid that names fewer watchers than the waiter starts leaves each one not running starting' \
  "$(printf 'foreman\ts1\t%s\t%s\ts1\t1\t%s\tconveyor:starting limit:starting alerts:starting idle:starting\tlistening' "$WP" "$A" "$A")" "$(foreman)"
# A held waiter that leaves conveyor out (CONVEYOR_FOREMAN_DOWN, named in watchers.down before waiter.pid). Bug it
# catches (review E2): that watcher, down until the next stop, was said to be starting before watchers.pid was written.
rm -f "$FD/watchers.pid"; echo watch-conveyor.sh > "$FD/watchers.down"
same 'D1: a watcher the waiter leaves out is down while the others start' \
  "$(printf 'foreman\ts1\t%s\t%s\ts1\t1\t%s\tconveyor:down limit:starting alerts:starting idle:starting\tlistening' "$WP" "$A" "$A")" "$(foreman)"
# Issue 2714: a stop takes over from this waiter: it wrote waiter.ending with this pid before its TERM, and the
# waiter stops its watchers before it ends (none runs here), with watchers.pid naming all four. Bug it catches: each
# watcher, and the one watchers.down names, read as down until the stop wrote its own waiter.pid.
printf '%s 1\n' 1 2 3 4 > "$FD/watchers.pid"; echo "$WP" > "$FD/waiter.ending"
same 'D2: waiter.ending naming the waiter of waiter.pid prints each watcher starting' \
  "$(printf 'foreman\ts1\t%s\t%s\ts1\t1\t%s\tconveyor:starting limit:starting alerts:starting idle:starting\tlistening' "$WP" "$A" "$A")" "$(foreman)"
# A stale mark, of a waiter an earlier stop ended. Bug it catches: a mark left behind kept a watcher the waiter gave
# up on shown as starting.
echo "$((WP + 1))" > "$FD/waiter.ending"
same 'a waiter.ending naming another waiter changes nothing' \
  "$(printf 'foreman\ts1\t%s\t%s\ts1\t1\t%s\tconveyor:down limit:starting alerts:starting idle:starting\tlistening' "$WP" "$A" "$A")" "$(foreman)"
rm -f "$FD/waiter.ending"
kill -- -"$WP"; wait "$WP" 2>/dev/null
# Issue 2694: the limit, alerts and idle watchers exec into their Python module, as the real ones do, so their command
# lines name only pylib.foreman.watch_<name>. Bug it catches: /units said those three were down while they ran.
# Each stand-in writes its line to the FIFO from inside Python, so after its exec: a child count also counts a watcher
# still in its watch-<name>.sh (the old matcher's up).
for w in limit alerts idle; do
  printf '%s\n' "exec python3 -S -c 'import sys, time; open(sys.argv[2], \"w\").write(\"up\\n\"); time.sleep(60)' pylib.foreman.watch_$w \"$T/ready\"" \
    > "$M/v/$A/conveyor/foreman/watch-$w.sh"
done
waiter
same 'watchers that run as their Python module are up' \
  "$(printf 'foreman\ts1\t%s\t%s\ts1\t1\t%s\tconveyor:up limit:up alerts:up idle:up\tlistening' "$WP" "$A" "$A")" "$(foreman)"
kill -- -"$WP"; wait "$WP" 2>/dev/null
waiter alerts
same 'a watcher that runs as its Python module and is gone is not up' \
  "$(printf 'foreman\ts1\t%s\t%s\ts1\t1\t%s\tconveyor:up limit:up alerts:starting idle:up\tlistening' "$WP" "$A" "$A")" "$(foreman)"
kill -- -"$WP"; wait "$WP" 2>/dev/null
exec 8<&-
# D4: no role mark and no launcher settings: no Foreman is expected, so no line (the other machines above have no
# Foreman folder at all, and their whole output has none).
: > "$FD/session"
same 'D4: a Foreman folder with no role and no setup prints no line' 'no foreman line' "$(foreman)"
# Bug it catches (R439): the folder was named only with a Foreman line, so a poll that found none left the mod with no
# folder to watch, and a claim made after it waited for the minute's poll.
same 'a Foreman folder with no role is still named, so the mod sees a claim made later' "$(printf 'foremandir\t%s' "$FD")" "$(fetch "$M/bakery" feed | grep '^foremandir')"
echo '{}' > "$FD/settings.json"
same 'a set-up Foreman whose role no session holds still prints its line' \
  "$(printf 'foreman\t\t%s\t%s\ts1\t0\t%s\t\tdown: the session'"'"'s process 77 has ended' "$WP" "$A" "$A")" "$(foreman)"
# Issue 139: the plugin problems the Foreman noted (stop.sh writes one "- " line each) are counted, with the file, so
# /units can say so; the file's heading is no problem. Bug it catches: a noted problem /units never showed.
printf '# Plugin problems\n\n- 2026-11-16T10:00:00Z · card #7 · a · evidence: -\n- 2026-11-16T11:00:00Z · card - · b · evidence: -\n' > "$FD/plugin-bugs.md"
same 'the plugin problems noted: how many, and the file' "$(printf 'pluginbugs\t2\t%s' "$FD/plugin-bugs.md")" "$(fetch "$M/bakery" feed | grep '^pluginbugs')"
# Bug (#2693 review F1): a note that already names its issue ("filed as #<n>", with or without a space after the comma)
# is not listed for the Foreman to file (context.py context_notes), but /units counted it until it was filed again.
printf '# Plugin problems\n\n- 2026-11-20T09:20:00Z · card - · running cards keep the old engine code,filed as #449 · evidence: -\n- 2026-11-12T09:05:00Z · card - · No built-in price for claude-new-8: it is not priced · evidence: -\n- 2026-11-12T09:10:00Z · card - · No built-in price for claude-new-7: it is not priced, filed as #21 · evidence: -\n' > "$FD/plugin-bugs.md"
same 'only the plugin problems with no issue are counted' "$(printf 'pluginbugs\t1\t%s' "$FD/plugin-bugs.md")" "$(fetch "$M/bakery" feed | grep '^pluginbugs')"
# Issue 176: while the test map is made, the progress the engine writes beside it (conveyor/lib/testmap.sh) is read;
# a checkout with no project settings (the machines above) prints no testmap line. Bug it catches: /units never
# showed a map's run, so a setup or refresh that ran for many minutes looked like nothing. With the feed fresh, the
# map is not read: the feed's snapshot carries it (#1651). Bug that catches: every minute's fetch ran `conveyor.sh
# testmap` for a map /units already had.
mkdir -p "$M/bakery/.conveyor" && echo '{}' > "$M/bakery/.conveyor/project.json"
echo "{\"pid\": $$, \"started\": 1700000000, \"done\": 3, \"of\": 8}" > "$M/bakery/.conveyor/test-map.run.json"
# The map's record is named with no feed too (#1651 review), by its main: /units keeps it for the feed that comes back
# between two fetches. Bug it catches: a fetch with no feed left /units with no map's record, and the next feed drew no map.
MAPRUN=$(printf 'testmap\t{"state":"running","done":3,"of":8,"started":1700000000}')
MAPREC=$(printf 'maprec\t%s/bakery\nmaphost\t' "$M")
same "the test map being made: its files run of how many, and its start, and its record (units-fetch.sh in $M/bakery)" \
  "$(printf '%s\n%s' "$MAPREC" "$MAPRUN")" "$(fetch "$M/bakery" | grep -E '^(testmap|maprec|maphost)')"
# The Board's feed file (units-feed.json, as .claude/scripts/dashboard_stream.py writes it): its machine (host, and its
# ssh target or local), one record, its repo, its main and whether its stream is live, its snapshot with a test map.
feedfile() { # <repo> <main> <live: true or false> [<host>, lab when not given] [<ssh target>, none (local) when not given]
  jq -n --arg r "$1" --arg m "$2" --argjson l "$3" --arg h "${4:-lab}" --arg s "${5:-}" '{host: $h, local: ($s == ""), ssh: (if $s == "" then null else $s end),
    stream: {live: $l}, records: [{repo: $r, main: $m, snap: {testMap: {state: "made", sources: 1, tests: 1, age: 0}}}]}' > "$T/feed.json"
}
# D2: the feed live, its record of this checkout (by its main) carries the map: the map is not read.
feedfile bakery "$M/bakery" true
same "with the feed live and its record of this checkout, no test map is read (units-fetch.sh feed $T/feed.json in $M/bakery)" \
  "$MAPREC" "$(fetch "$M/bakery" feed "$T/feed.json" | grep -E '^(testmap|maprec|maphost)')"
# The feed's record of this checkout by another path to the same folder is named as the feed names it: /units finds the
# record by that text. Bug it catches: the map was read again, or /units looked for a main the feed does not have.
ln -s "$M/bakery" "$M/bakery-link"
feedfile bakery "$M/bakery-link" true
same "the feed's main is another path to this checkout: the map's record is named by the feed's path (units-fetch.sh feed in $M/bakery)" \
  "$(printf 'maprec\t%s/bakery-link\nmaphost\t' "$M")" "$(fetch "$M/bakery" feed "$T/feed.json" | grep -E '^(testmap|maprec|maphost)')"
# The feed's record of the same name is another checkout's (the Board reads another host file that names bakery for
# it, #1651 review): the map is read. Bug it catches: /units showed the other checkout's map, found by name alone.
feedfile bakery "$M/gadgetlab" true
same "the feed's bakery is another checkout: the map is read (units-fetch.sh feed in $M/bakery, feed bakery on gadgetlab)" \
  "$(printf '%s\n%s' "$MAPREC" "$MAPRUN")" "$(fetch "$M/bakery" feed "$T/feed.json" | grep -E '^(testmap|maprec|maphost)')"
# A feed whose stream is down keeps its last snapshot, so its map can be old: the map is read (#1651 review). Bug it
# catches: /units kept showing a run's old progress after the map was made, while the Board's stream was down.
feedfile bakery "$M/bakery" false
same "the feed's stream is down: the map is read (units-fetch.sh feed in $M/bakery, stream not live)" \
  "$(printf '%s\n%s' "$MAPREC" "$MAPRUN")" "$(fetch "$M/bakery" feed "$T/feed.json" | grep -E '^(testmap|maprec|maphost)')"
# A host file with no records and no main (`{}`) puts its record "project" on whichever checkout reads it (#1651
# review). The Board in this same checkout: its feed's "project" is on this checkout, so the map is not read. The Board
# in another checkout: its "project" is that one, so the map is read. Bugs they catch: with the Board and the session in
# one checkout, every fetch read the map again; in a second checkout, /units showed the Board's checkout's map.
cp "$H/.config/conveyor/host.json" "$T/lanes-host.json"
hostfile '{}'
feedfile project "$M/bakery" true
same "host file {}, the Board in this checkout: no test map is read (units-fetch.sh feed in $M/bakery, feed project on bakery)" \
  "$MAPREC" "$(fetch "$M/bakery" feed "$T/feed.json" | grep -E '^(testmap|maprec|maphost)')"
feedfile project "$M/gadgetlab" true
same "host file {}, the Board in another checkout: the map is read (units-fetch.sh feed in $M/bakery, feed project on gadgetlab)" \
  "$(printf '%s\n%s' "$MAPREC" "$MAPRUN")" "$(fetch "$M/bakery" feed "$T/feed.json" | grep -E '^(testmap|maprec|maphost)')"
# No host file: no machine to hold the feed's to, so no map's record is named and the map is read (#1667). Bug it
# catches: /units took the map of a feed of any machine whose record was at this path.
rm -f "$H/.config/conveyor/host.json"
feedfile bakery "$M/bakery" true
same "no host file, the feed's bakery on this path: the map is read, no maprec (units-fetch.sh feed $T/feed.json in $M/bakery)" \
  "$MAPRUN" "$(fetch "$M/bakery" feed "$T/feed.json" | grep -E '^(testmap|maprec|maphost)')"
# A host file with a build machine (lab at owner@lab) that names this checkout as a record: the fetch reads the map
# here, not over ssh, so a feed of that build machine is of another machine: no map's record is named and the map is
# read here (#1667 review). Bug it catches: /units showed the build machine's map, where without the feed it showed
# this machine's.
hostfile --arg b "$M/bakery" '{host: "lab", ssh: "owner@lab", main: $b, records: [{repo: "bakery", main: $b}]}'
feedfile bakery "$M/bakery" true lab owner@lab
same "a record of a host file at owner@lab, the feed of lab at owner@lab: the map is read here, no maprec (units-fetch.sh feed $T/feed.json in $M/bakery)" \
  "$MAPRUN" "$(fetch "$M/bakery" feed "$T/feed.json" | grep -E '^(testmap|maprec|maphost)')"
# The same checkout's ownat line names this machine, where `act` runs, so /units gives no keys on lab's feed (review
# E1 of #2879's follow-up). Bug it catches: it named owner@lab, and lab's bakery got the keys and PUSH AND TESTS.
same "a record of a host file at owner@lab: the ownat line names this machine (units-fetch.sh feed $T/feed.json in $M/bakery)" \
  "$(printf 'ownat\t\t%s' "$M/bakery")" "$(fetch "$M/bakery" feed "$T/feed.json" | grep '^ownat')"
# Map mode, which /units runs from the plugin's own copy when the project's older engine prints maprec with no maphost
# (hooks/units.tsx mapOfOwn): the same map lines as feed mode, the feed held to its machine, and no engine or host
# line. Bug it catches: a project pinned to an older engine lost its map when its feed record matched this path.
same "map mode, the feed of lab at owner@lab: the map is read here, no maprec, no host line (units-fetch.sh map $T/feed.json in $M/bakery)" \
  "$MAPRUN" "$(fetch "$M/bakery" map "$T/feed.json" | grep -E '^(testmap|maprec|maphost|engine|host)')"
cp "$T/lanes-host.json" "$H/.config/conveyor/host.json"
# Issue 179: a project that follows main and runs an older commit on this machine than the newest its last take read
# gets doctor's line, feed or not. Bug it catches: a project stayed on an old engine for hours and /units said nothing.
mkdir -p "$M/bakery/.git" && jq '.plugin = {follow: "main"}' "$DIR/../conveyor/lib/test-pack.json" > "$M/bakery/.conveyor/project.json"
c1=$(printf '1%.0s' {1..40}) c2=$(printf '2%.0s' {1..40})
jq -n --arg c "$c1" --arg h "$c2" '{commit: $c, taken: [$c], head: {commit: $h, name: "main"}}' > "$M/bakery/.git/conveyor-engine.json"
same 'an old engine: the line that names it and the command that takes the newest commit' \
  "$(printf "engine\tConveyor runs an old engine here: commit 1111111, and the plugin's main is at 2222222 · last take that worked: none in the log · last failure: none in the log · to take it, run: cd %s && bash %s/conveyor.sh take" "$M/bakery" "$(cd "$DIR/../conveyor" && pwd -P)")" \
  "$(fetch "$M/bakery" feed | grep '^engine')"
# When Conveyor for this checkout runs on a build machine, the map is that machine's: asked in the snapshots' ssh
# command, of the record named as this checkout's folder, and printed before the host line, as parseFetch reads it;
# with the feed, it is not asked: the feed's snapshot carries it (#1651). Bug it catches: /units showed this machine's
# map, which no run on the build machine makes or refreshes, so it read "being made" or "not made yet" forever; or,
# with the Board's live feed fresh, each minute's fetch still asked the build machine for the map over ssh.
machine buildmap
printf '%s\n' '#!/usr/bin/env bash' 'while [ "$1" = -o ]; do shift 2; done' 'bash -c "$2"' > "$M/bin/ssh" && chmod +x "$M/bin/ssh"
# The stub engine's testmap names the checkout it was asked of; its snapshot is the fixture's, as above. Each command
# it is asked is written to engine.log, so a case can say whether the map was asked at all.
printf '%s\n' '#!/usr/bin/env bash' "echo \"\$1\" >> '$M/engine.log'" '[ "$1" != testmap ] || { echo "{\"state\":\"made\",\"of\":\"$CONVEYOR_MAIN\"}"; exit 0; }' \
  '[ "$1" = snapshot ] || exit 2' "awk -F'\\t' -v r=\"\${CONVEYOR_MAIN##*/}\" '\$1 == r { sub(/^[^\\t]*\\t/, \"\"); print }' '$T/two.txt'" > "$M/clone/conveyor/conveyor.sh"
mkdir -p "$M/dev/bakery/.conveyor" && echo '{}' > "$M/dev/bakery/.conveyor/project.json"
echo "{\"pid\": $$, \"started\": 1700000000, \"done\": 3, \"of\": 8}" > "$M/dev/bakery/.conveyor/test-map.run.json"
hostfile --arg c "$M/clone" --arg b "$M/bakery" --arg g "$M/gadgetlab" \
  '{host: "lab", ssh: "owner@lab", main: $c, records: [{repo: "gadgetlab", main: $g}, {repo: "bakery", main: $b}]}'
got=$(fetch "$M/dev/bakery")
same 'a build machine: its map, of the record named as this checkout, before the host line' \
  "$(printf 'testmap\t{"state":"made","of":"%s"}\nhost\tlab\tssh\t0' "$M/bakery")" "$(grep -E '^(testmap|host)' <<<"$got")"
same 'a build machine: every record still has its snapshot' 'gadgetlab bakery' "$(sed -n '/^host/,$p' <<<"$got" | sed 1d | cut -f1 | tr '\n' ' ' | sed 's/ $//')"
same "a build machine with no feed: the map is asked of its engine (units-fetch.sh in $M/dev/bakery)" 'testmap' "$(grep -x testmap "$M/engine.log")"
# Issue 2879: with a build machine no record's main is this checkout, so the record named as this checkout's folder is
# its own, as for the map: the paths line names it, with its lanes (its Research lane, and its Fast lane, a folder with
# a .git that git cannot read, so `fast unread`: read, where no lane would be `fast none`). Bug it catches: the fetch
# printed `fast norecord` and no own repo, and /units showed the own project as another's: no keys, no PUSH AND TESTS,
# FAST LANE not read; or the record's Fast lane was not taken with it.
mkdir -p "$M/fastlane/.git"
hostfile --arg c "$M/clone" --arg b "$M/bakery" --arg g "$M/gadgetlab" --arg f "$M/fastlane" \
  '{host: "lab", ssh: "owner@lab", main: $c, records: [{repo: "gadgetlab", main: $g},
    {repo: "bakery", main: $b, lanes: {fast: {worktree: $f}, research: {worktree: "~/research"}}}]}'
# The ownat line names the machine and main where that own holds, for /units to check each feed's board against
# (sources.ts boardOfFeed). Bug it catches: no ownat line, so a feed of another machine drew this checkout's keys.
same "a build machine, a record named bakery: the own repo is bakery at owner@lab, its lanes read (units-fetch.sh in $M/dev/bakery, host file lab at owner@lab)" \
  "$(printf 'paths\t/r/HOME/research\t/r/HOME\tbakery\nownat\towner@lab\t%s\nfast\tunread' "$M/bakery")" "$(fetch "$M/dev/bakery" | grep -E '^(paths|ownat|fast)')"
# #2879 review: a feed of another machine (owner@oven) does not make the fetch drop the record: its lanes are still
# read, and /units drops only the own on that feed's board. Bug it catches: the fetch printed `fast norecord` and FAST
# LANE said the host file has no record of this checkout, which it has.
feedfile bakery "$M/bakery" true oven owner@oven
same "a build machine with the feed of owner@oven: the record's lanes are read (units-fetch.sh feed in $M/dev/bakery, host file lab at owner@lab)" \
  "$(printf 'paths\t/r/HOME/research\t/r/HOME\tbakery\nownat\towner@lab\t%s\nfast\tunread' "$M/bakery")" "$(fetch "$M/dev/bakery" feed "$T/feed.json" | grep -E '^(paths|ownat|fast)')"
rm -f "$T/feed.json"
# A record whose main is this checkout wins over the name: here gadgetlab's main is $M/dev/bakery. Bug it catches: the
# record of the folder's name was taken over the record of this very checkout. Its ownat line names this machine (an
# empty target, as `act` runs here) and that record's main (#2879 review F1): with none, /units gave its keys on a
# feed of any machine; naming owner@lab gave them on lab's feed, whose actions this checkout does not send.
hostfile --arg c "$M/clone" --arg b "$M/bakery" --arg d "$M/dev/bakery" \
  '{host: "lab", ssh: "owner@lab", main: $c, records: [{repo: "bakery", main: $b}, {repo: "gadgetlab", main: $d}]}'
same "a build machine, a record named bakery and one whose main is this checkout: the own repo is that one's (units-fetch.sh in $M/dev/bakery)" \
  "$(printf 'paths\t\t/r/HOME\tgadgetlab\nownat\t\t%s\nfast\tnone' "$M/dev/bakery")" "$(fetch "$M/dev/bakery" | grep -E '^(paths|ownat|fast)')"
# No record of this folder's name: still norecord. Bug it catches: another record taken as this checkout's.
hostfile --arg c "$M/clone" --arg g "$M/gadgetlab" '{host: "lab", ssh: "owner@lab", main: $c, records: [{repo: "gadgetlab", main: $g}]}'
same "a build machine, no record named bakery: norecord and no own repo (units-fetch.sh in $M/dev/bakery)" \
  "$(printf 'paths\t\t/r/HOME\t\nfast\tnorecord')" "$(fetch "$M/dev/bakery" | grep -E '^(paths|fast)')"
hostfile --arg c "$M/clone" --arg b "$M/bakery" --arg g "$M/gadgetlab" \
  '{host: "lab", ssh: "owner@lab", main: $c, records: [{repo: "gadgetlab", main: $g}, {repo: "bakery", main: $b}]}'
rm -f "$M/engine.log"
# The feed's map is that of the record named as this checkout's folder, on the main the host file gives it, as the ssh
# map's is: no record's main is this checkout here, so the record of that name is its own. Bug it catches: /units
# showed no map on a build machine with the feed.
# D2 of #1667: the feed is of this session's build machine (owner@lab, as this host file names it), though the Board's
# host file names it oven: host names are not compared. Bug it catches (#1667 review): a feed of the same machine by
# another name was taken as another machine's, and each fetch asked the map over ssh.
feedfile bakery "$M/bakery" true oven owner@lab
same "a build machine with the feed: no map and no snapshots, the map's record the folder's (units-fetch.sh feed in $M/dev/bakery, host file lab at owner@lab, feed oven at owner@lab)" \
  "$(printf 'maprec\t%s/bakery\nmaphost\towner@lab\nhost\t\tfeed\t0' "$M")" "$(fetch "$M/dev/bakery" feed "$T/feed.json" | grep -E '^(testmap|maprec|maphost|host|gadgetlab|bakery)')"
same "a build machine with the feed: its engine is asked nothing (units-fetch.sh feed in $M/dev/bakery)" '' "$(cat "$M/engine.log" 2>/dev/null)"
# Map mode (hooks/units.tsx mapOfOwn) with the same feed, of the session's own build machine: the feed's record is
# named, maprec and maphost, and no map is asked. Bug it catches: map mode left out the maprec and maphost lines, so
# /units found no record of a project pinned to an older engine in the feed, and drew no map.
same "map mode, a build machine with the feed of oven at owner@lab: the map's record and host, no map asked (units-fetch.sh map $T/feed.json in $M/dev/bakery, host file lab at owner@lab)" \
  "$(printf 'maprec\t%s/bakery\nmaphost\towner@lab' "$M")" "$(fetch "$M/dev/bakery" map "$T/feed.json" | grep -E '^(testmap|maprec|maphost|engine|host)')"
same "map mode, a build machine with the feed: its engine is asked nothing (units-fetch.sh map in $M/dev/bakery)" '' "$(cat "$M/engine.log" 2>/dev/null)"
# The feed's bakery is on another main than this host file's: the map is asked of the build machine, as with no feed.
# Bug it catches: the fetch read no map, and /units showed another checkout's map, found by name alone.
feedfile bakery "$M/gadgetlab" true lab owner@lab
same "a build machine, the feed's bakery on another main: the map is asked over ssh (units-fetch.sh feed in $M/dev/bakery)" \
  "$(printf 'maprec\t%s/bakery\nmaphost\towner@lab\ntestmap\t{"state":"made","of":"%s/bakery"}' "$M" "$M")" "$(fetch "$M/dev/bakery" feed "$T/feed.json" | grep -E '^(testmap|maprec|maphost)')"
# #1667: the Board reads another build machine, whose bakery is at the same path as this host file's: by another host
# name (oven), or by the same host name at another ssh target (lab at owner@oven). The map is asked of this session's
# build machine, as with no feed, and no map's record is named. Bug it catches: /units showed the other machine's map,
# its record matched by path, or by path and host name, alone.
MAPSSH=$(printf 'testmap\t{"state":"made","of":"%s/bakery"}' "$M")
feedfile bakery "$M/bakery" true oven owner@oven
same "a build machine, the feed of oven at owner@oven with bakery at the same path: the map is asked over ssh (units-fetch.sh feed $T/feed.json in $M/dev/bakery, host file lab at owner@lab)" \
  "$MAPSSH" "$(fetch "$M/dev/bakery" feed "$T/feed.json" | grep -E '^(testmap|maprec|maphost)')"
feedfile bakery "$M/bakery" true lab owner@oven
same "a build machine, the feed of lab at owner@oven with bakery at the same path: the map is asked over ssh (units-fetch.sh feed $T/feed.json in $M/dev/bakery, host file lab at owner@lab)" \
  "$MAPSSH" "$(fetch "$M/dev/bakery" feed "$T/feed.json" | grep -E '^(testmap|maprec|maphost)')"
# A feed of an older Board names no ssh target and is not local: it does not say which machine it reads, so the map
# is asked over ssh (#1667 review). Bug it catches: a missing ssh target was taken as a match, and /units showed the
# map of that Board's machine.
jq -n --arg m "$M/bakery" '{host: "lab", local: false, stream: {live: true}, records: [{repo: "bakery", main: $m, snap: {testMap: {state: "made", sources: 1, tests: 1, age: 0}}}]}' > "$T/feed.json"
same "a build machine, the feed of an older Board with no ssh and bakery at the same path: the map is asked over ssh (units-fetch.sh feed $T/feed.json in $M/dev/bakery, host file lab at owner@lab)" \
  "$MAPSSH" "$(fetch "$M/dev/bakery" feed "$T/feed.json" | grep -E '^(testmap|maprec|maphost)')"
# Map mode (hooks/units.tsx mapOfOwn) with the Board at owner@oven and bakery at the same path: the map is the build
# machine's, asked over ssh (the testmap names the host file's main, $M/bakery, not this checkout), with no engine or
# host line. Bug it catches: map mode read no map, or this machine's, for a project pinned to an older engine.
feedfile bakery "$M/bakery" true oven owner@oven
same "map mode, a build machine, the feed of oven at owner@oven with bakery at the same path: the map is asked over ssh (units-fetch.sh map $T/feed.json in $M/dev/bakery, host file lab at owner@lab)" \
  "$MAPSSH" "$(fetch "$M/dev/bakery" map "$T/feed.json" | grep -E '^(testmap|maprec|maphost|engine|host)')"

# The short check (issue 1033): `stamp` prints one checksum a record, of its state folder's cards.jsonl, control.json
# and queue, in one command (one ssh command for every record); `fresh <repo>` asks that record for a snapshot built
# now. The stub engine names each checkout's state folder, and its snapshot is the kept one (health state "kept") unless
# --fresh, then the last line of cards.jsonl as its health. Bugs it catches: a card started showed only at the next minute's fetch, and then from a
# kept snapshot older than it; a check asked the host once a record, or moved for a record nothing changed in.
# The ssh stub logs each command it runs; a kept connection's -O check, which runs nothing on the host, finds none.
machine stamp
printf '%s\n' '#!/usr/bin/env bash' 'case $1 in' 'state-dir) echo "$CONVEYOR_MAIN/state" ;;' \
  'snapshot) if [ "${2-}" = --fresh ]; then tail -n 1 "$CONVEYOR_MAIN/state/cards.jsonl" | jq -c "{health: .}"; else echo "{\"health\":{\"state\":\"kept\"}}"; fi ;;' '*) exit 2 ;;' 'esac' > "$M/clone/conveyor/conveyor.sh"
printf '%s\n' '#!/usr/bin/env bash' 'while [ "$1" = -o ]; do shift 2; done' '[ "$1" != -O ] || exit 255' 'echo x >> "$(dirname "$0")/calls"' 'bash -c "$2"' > "$M/bin/ssh" && chmod +x "$M/bin/ssh"
mkdir -p "$M/bakery/state" "$M/gadgetlab/state" "$M/elsewhere"
echo '{"step":"landed"}' > "$M/bakery/state/cards.jsonl"
hostfile --arg c "$M/clone" --arg b "$M/bakery" --arg g "$M/gadgetlab" \
  '{host: "lab", ssh: "owner@lab", main: $c, records: [{repo: "bakery", main: $b}, {repo: "gadgetlab", main: $g}]}'
s1=$(fetch "$M/bakery" stamp)
same 'stamp: a stamps line, then a record line each, here' 'stamps local|bakery|gadgetlab' "$(cut -f1,2 <<<"$s1" | sed 's/\t[0-9].*//' | tr '\t\n' ' |' | sed 's/|$//')"
same 'stamp: nothing changed, the same checksums' "$s1" "$(fetch "$M/bakery" stamp)"
echo '{"step":"start","card":"c9"}' >> "$M/bakery/state/cards.jsonl"
s2=$(fetch "$M/bakery" stamp)
same 'stamp: a start line moves its record'"'"'s checksum, and only its' 'bakery' "$(diff <(echo "$s1") <(echo "$s2") | sed -n 's/^> \([^\t]*\)\t.*/\1/p')"
# A step only a live record writes (a proof run between recorded steps, a fix after a GO) moves the checksum too;
# the live record's other fields, rewritten all through a step, do not. bakery keeps its cards folder's name.
echo conveyor-cards-bakery > "$M/bakery/state/cards-folder"
mkdir -p "$M/conveyor-cards-bakery/mainrun"
echo '{"step":"review","at":"t1","last":"t1","turns":1}' > "$M/conveyor-cards-bakery/c9.live"
s2=$(fetch "$M/bakery" stamp)
echo '{"step":"review","at":"t1","last":"t2","turns":5}' > "$M/conveyor-cards-bakery/c9.live"
same 'stamp: a live record'"'"'s heartbeat moves no checksum' "$s2" "$(fetch "$M/bakery" stamp)"
echo '{"step":"fix","at":"t3","last":"t3","turns":0}' > "$M/conveyor-cards-bakery/c9.live"
s3=$(fetch "$M/bakery" stamp)
same 'stamp: a live record'"'"'s new step moves its record'"'"'s checksum' 'bakery' "$(diff <(echo "$s2") <(echo "$s3") | sed -n 's/^> \([^\t]*\)\t.*/\1/p')"
echo '{"at":"t4"}' > "$M/conveyor-cards-bakery/mainrun/c9.unfixed.live"
s4=$(fetch "$M/bakery" stamp)
same 'stamp: a proof run started moves its record'"'"'s checksum' 'bakery' "$(diff <(echo "$s3") <(echo "$s4") | sed -n 's/^> \([^\t]*\)\t.*/\1/p')"
s2=$s4
same 'stamp: over ssh, the same checksums in one call' "$(sed 's/^stamps\tlocal$/stamps\tssh/' <<<"$s2")|x" "$(fetch "$M/elsewhere" stamp)|$(cat "$M/bin/calls")"
got=$(fetch "$M/bakery" fresh bakery)
same 'fresh: the changed record'"'"'s snapshot holds the change, the other'"'"'s is the kept one' \
  "$(printf 'bakery\t{"health":{"step":"start","card":"c9"}}\ngadgetlab\t{"health":{"state":"kept"}}')" "$(sed -n '/^host/,$p' <<<"$got" | sed 1d)"

# Issue 1653: each record's state folder is kept with a key of what the engine reads to name it: the host file (its
# time and its file, a link followed) and the folder each checkout the host file names, and its conveyor/state, leads
# to. So a stamp while the key stays asks the engine for none (bug: every 5 s stamp started the engine once a record);
# a host file that names another state folder is read at the next stamp, here through a link to it whose own time does
# not change (bugs: a kept folder outlived the host file's change; the link's time was read, not its file's); a link
# that gives two checkouts one folder asks the engine again, which refuses it (bug: the kept folders went round that
# refusal). The stub engine names the folders as lib/paths.sh does: the stateDir is the host main's (its main, else
# its first record's), else its conveyor/state, and every other record's is its conveyor/state; it refuses two
# checkouts that lead to one folder, and counts each time it is asked in sdcalls. The host file's times are set in
# the past: one changed in this second keeps no folder.
cat > "$T/sdstub.sh" <<'EOF'
#!/usr/bin/env bash
[ "$1" = state-dir ] || exit 2
echo x >> "$XDG_CONFIG_HOME/sdcalls"
h=$XDG_CONFIG_HOME/conveyor/host.json hm=$(jq -r '.main // .records[0].main' "$h")
st() { if [ "$1" = "$hm" ]; then jq -r --arg d "$1/conveyor/state" '.stateDir // $d' "$h"; else echo "$1/conveyor/state"; fi; }
seen=' '
for m in $(jq -r '.main // empty, .records[].main' "$h" | sort -u); do p=$(cd "$(st "$m")" 2>/dev/null && pwd -P) || continue; case $seen in *" $p "*) exit 1 ;; esac; seen="$seen$p "; done
st "$CONVEYOR_MAIN"
EOF
sdcalls() { wc -l < "$H/.config/sdcalls" | tr -d ' '; }
machine stampcache
mkdir -p "$M/bakery/conveyor/lib" "$M/bakery/conveyor/state" "$M/gadgetlab/conveyor/state" "$M/moved"
cp "$T/sdstub.sh" "$M/bakery/conveyor/conveyor.sh"; cp "$DIR/../conveyor/lib/portable.sh" "$M/bakery/conveyor/lib/"
echo '{"step":"landed"}' > "$M/bakery/conveyor/state/cards.jsonl"; echo '{"step":"moved"}' > "$M/moved/cards.jsonl"
ln -s "$H/.config/conveyor/kept.json" "$H/.config/conveyor/host.json"
hostfile --arg b "$M/bakery" --arg g "$M/gadgetlab" '{host: "lab", ssh: "owner@lab", main: $b, records: [{repo: "bakery", main: $b}, {repo: "gadgetlab", main: $g}]}'
touch -t 202601010000 "$H/.config/conveyor/kept.json"; touch -h -t 202601010000 "$H/.config/conveyor/host.json"
s5=$(fetch "$M/bakery" stamp)
same "stamp: a second stamp with the host file unchanged reads the kept state folders (units-fetch.sh stamp in $M/bakery)" \
  "$s5|2" "$(fetch "$M/bakery" stamp)|$(sdcalls)"
hostfile --arg b "$M/bakery" --arg g "$M/gadgetlab" --arg s "$M/moved" \
  '{host: "lab", ssh: "owner@lab", main: $b, stateDir: $s, records: [{repo: "bakery", main: $b}, {repo: "gadgetlab", main: $g}]}'
touch -t 202601010001 "$H/.config/conveyor/kept.json"
same "stamp: the host file, behind a link, names another state folder for its main, bakery: the next stamp reads it (units-fetch.sh stamp in $M/bakery)" \
  "bakery|4" "$(diff <(echo "$s5") <(fetch "$M/bakery" stamp) | sed -n 's/^> \([^\t]*\)\t.*/\1/p')|$(sdcalls)"
rmdir "$M/gadgetlab/conveyor/state" && ln -s "$M/moved" "$M/gadgetlab/conveyor/state"
same "stamp: gadgetlab's conveyor/state made a link to bakery's stateDir, host file unchanged: the engine is asked again (units-fetch.sh stamp in $M/bakery)" \
  6 "$(fetch "$M/bakery" stamp > /dev/null; sdcalls)"
# The same, with a host main that is no record (bug: the kept folders were only the records', so a link that gave the
# host main's conveyor/state a record's folder went round the engine's refusal).
machine stamphm
mkdir -p "$M/clone/conveyor/state" "$M/bakery/conveyor/state" "$M/gadgetlab/conveyor/state"
cp "$T/sdstub.sh" "$M/clone/conveyor/conveyor.sh"
hostfile --arg c "$M/clone" --arg b "$M/bakery" --arg g "$M/gadgetlab" '{host: "lab", ssh: "owner@lab", main: $c, records: [{repo: "bakery", main: $b}, {repo: "gadgetlab", main: $g}]}'
touch -t 202601010000 "$H/.config/conveyor/host.json"
fetch "$M/bakery" stamp > /dev/null; fetch "$M/bakery" stamp > /dev/null; n=$(sdcalls)
rmdir "$M/clone/conveyor/state" && ln -s "$M/bakery/conveyor/state" "$M/clone/conveyor/state"
same "stamp: the host main's (no record's) conveyor/state made a link to bakery's, host file unchanged: the engine is asked again (units-fetch.sh stamp in $M/bakery)" \
  "2|4" "$n|$(fetch "$M/bakery" stamp > /dev/null; sdcalls)"
# On one machine (no ssh target), where the engine is this copy of Conveyor: its own state-dir is the reader whose
# refusal the kept folders must not go round. After two stamps, a change that only makes the engine refuse bakery's
# folder (a broken host file link under XDG_CONFIG_HOME, which it reads and fails on; a host main that was not there
# made, which then shares its stateDir with bakery) gives bakery's next stamp line another checksum, of no folder. Bugs:
# a broken link was taken as no host file, and a host main not there as the folder it would be, so the kept folder
# was read.
machine stamplocal
mkdir -p "$M/bakery/conveyor/state"; echo '{"step":"landed"}' > "$M/bakery/conveyor/state/cards.jsonl"
jq -n --arg b "$M/bakery" '{records: [{repo: "bakery", main: $b}]}' > "$M/bakery/conveyor/host.json"
s6=$(fetch "$M/bakery" stamp); fetch "$M/bakery" stamp > /dev/null
ln -s "$H/.config/conveyor/gone.json" "$H/.config/conveyor/host.json"
same "stamp: a broken host file link added, which the engine refuses: bakery's line changes (units-fetch.sh stamp in $M/bakery, host file $M/bakery/conveyor/host.json)" \
  bakery "$(diff <(echo "$s6") <(fetch "$M/bakery" stamp) | sed -n 's/^> \([^\t]*\)\t.*/\1/p')"
rm "$H/.config/conveyor/host.json"
hostfile --arg b "$M/bakery" --arg m "$M/hm" '{main: $m, stateDir: "\($b)/conveyor/state", records: [{repo: "bakery", main: $b}]}'
touch -t 202601010000 "$H/.config/conveyor/host.json"
s7=$(fetch "$M/bakery" stamp); fetch "$M/bakery" stamp > /dev/null
mkdir "$M/hm"
same "stamp: the host main $M/hm made, its stateDir bakery's folder, which the engine refuses: bakery's line changes (units-fetch.sh stamp in $M/bakery)" \
  bakery "$(diff <(echo "$s7") <(fetch "$M/bakery" stamp) | sed -n 's/^> \([^\t]*\)\t.*/\1/p')"

# Bug (issue 1287): a snapshot printed whole, with the Tests page's history (tests, testActions) and every declined line,
# grew past what the fetch could read in time, and past the cap, though the pane draws none of it. The stub engine prints
# a snapshot with a large tests part; the fetch prints only the parts the pane draws, the judge's declined lines cut to
# id, who and time, and open cut to its two lists. Bug: the cut dropped recordsNow, so
# /units read from the host counted the kept belt's rows against the cap, not loop.json's count now; of it the cut keeps
# building and waitingCount alone. Bug (issue 1679): the cut dropped waitingCount, so /units gave the old snapshot's
# waiting count beside the slots now. Bug (issue 1923): the cut dropped testSkip, so /units drew the Test column of a
# project with the rule Skip the Test step on. Bug (#1774): the cut dropped metrics, so /units read from the host drew no
# METRICS lines; of it the cut keeps rates.h24, rates.d7 and projection, and drops each window's costly (its prev's
# too) and the rates' heat, which the lines do not draw. Bug (#2045): the cut dropped stepSec and totals.perLanded, so
# /units and the Desktop view had no time in each step and no by model. Bug: the cut dropped pushedCards,
# so /units did not find the cards of the open landing pull request that its header counts (t_prrowscut, in the engine).
# Bug (#2004, review): the cut dropped control, so /units put a pinned follow-up card to build next after the others;
# of control the cut keeps order. Bug (#2011, review): the cut dropped control's mode and fullTest, so the pane's
# Actions tab offered no Pause, Resume, Stop now, Push landed or Run full test suite on a live snapshot; of fullTest
# the cut keeps command and running, not its last record line. Bug (#2148): the cut dropped release, so the Actions tab
# showed no Release notes <version> line (and Release without tests read no tag); of release the cut keeps tag and drafts.
machine cut
printf '%s\n' '#!/usr/bin/env bash' '[ "$1" = snapshot ] || exit 2' \
  "jq -nc '{recordsNewer: true, recordsNow: {building: 1, waitingCount: 3, running: 2, blocked: [], waiting: [], started: [{card: \"c2\"}]}, health: {state: \"ok\"}, belt: [], queue: {next: []}, cost: {today: 1}, snapshotAt: \"t\", tests: [range(0; 3000) | {file: \"f\\(.)\", log: (\"x\" * 1000)}], testActions: [range(0; 5)], declined: [{id: \"a\", by: \"judge\", time: \"t1\", why: \"long\"}, {id: \"b\", by: \"owner\", time: \"t2\"}], declinedRest: [], open: {umbrellas: [{issue: 1}], held: [], issues: [range(0; 50)]}, testSkip: true, metrics: {week: {cards: 9}, projection: {queued: 2}, rates: {heat: [range(0; 168)], h24: {hours: 24, costly: [{card: \"c1\"}], stepSec: {build: {p50: 1}}, totals: {blockRate: 0.5, perLanded: {byModel: [1]}}, prev: {cardsPerHour: 1, totals: {perLanded: {}}}}, d7: {hours: 168, costly: [], totals: {perLanded: null}}}}, pushedCards: [{card: \"c1\", pr: 7}], control: {mode: \"run\", start: \"top\", order: [\"c9-y\", 3]}, fullTest: {command: true, why: null, running: null, last: {log: (\"x\" * 1000)}}, release: {tag: \"v1.2.0\", count: 4, commits: [range(0; 3)], next: \"1.3.0\", drafts: [\"1.2.0\", \"1.3.0\"], written: [\"1.2.0\"]}}'" > "$M/clone/conveyor/conveyor.sh"
hostfile --arg c "$M/clone" --arg b "$M/bakery" '{host: "lab", ssh: "lab", main: $c, records: [{repo: "bakery", main: $b}]}'
got=$(fetch "$M/bakery" | sed -n '/^host/,$p' | sed 1d)
same 'the snapshot the host fallback prints holds only what the pane draws, whatever the Tests page holds' \
  'bakery	{"recordsNow":{"building":1,"waitingCount":3},"health":{"state":"ok"},"belt":[],"queue":{"next":[]},"cost":{"today":1},"snapshotAt":"t","declined":[{"id":"a","by":"judge","time":"t1"}],"declinedRest":[],"open":{"umbrellas":[{"issue":1}],"held":[]},"testSkip":true,"metrics":{"projection":{"queued":2},"rates":{"h24":{"hours":24,"stepSec":{"build":{"p50":1}},"totals":{"blockRate":0.5,"perLanded":{"byModel":[1]}},"prev":{"cardsPerHour":1,"totals":{"perLanded":{}}}},"d7":{"hours":168,"totals":{"perLanded":null}}}},"pushedCards":[{"card":"c1","pr":7}],"control":{"mode":"run","order":["c9-y",3]},"fullTest":{"command":true,"running":null},"release":{"tag":"v1.2.0","drafts":["1.2.0","1.3.0"]}}' "$got"
[ "${#got}" -lt 1000 ] && ok 'the cut snapshot is small' || bad "the cut snapshot is ${#got} characters"

# Bug (issue 1287, review): on a macOS build machine jq is Homebrew's, which an ssh command's PATH does not hold; the
# engine adds it to PATH itself (lib/portable.sh p_path), so the snapshot was made and the cut then failed, and the
# pane read null. The ssh stub runs the command on a PATH with no jq, on a host that says Darwin, whose Homebrew folder
# ($M/bin, by the brew stub's place) holds jq: the cut must take that folder from p_path.
# Bug (#2050, review): with the sh-accel jq builtin loaded (load.sh, which a shell's BASH_ENV can name), command -v jq
# prints jq, not jq's file, so the link pointed to itself and the cut had no jq. The suite's runner does not load the
# builtins, so the link is made in a subshell that sources load.sh (its build cached in T), where it loads (Linux, gcc,
# libjq); elsewhere the link is made without it.
machine darwin
mkdir -p "$M/rbin" "$M/elsewhere"
(export XDG_CACHE_HOME=$T/shaccel; . "$DIR/../conveyor/tools/sh-accel/load.sh"; [ "$(type -t jq)" = builtin ] || echo "note [units-fetch]: the jq builtin did not load here: the ssh cut's jq link is made without it"
  ln -s "$(type -P jq)" "$M/bin/jq"); ln -s "$(command -v dirname)" "$M/rbin/dirname"; ln -s "$(command -v env)" "$M/rbin/env"; ln -s "$(command -v bash)" "$M/rbin/bash"
printf '%s\n' '#!/bin/sh' 'echo Darwin' > "$M/rbin/uname"; printf '%s\n' '#!/bin/sh' 'exit 0' > "$M/rbin/brew"; chmod +x "$M/rbin/uname" "$M/rbin/brew"
printf '%s\n' '#!/usr/bin/env bash' "printf '%s\\n' '{\"health\":{\"state\":\"ok\"},\"tests\":[1,2]}'" > "$M/clone/conveyor/conveyor.sh"
printf '%s\n' '#!/usr/bin/env bash' 'while [ "$1" = -o ]; do shift 2; done' "PATH=$M/rbin $(command -v bash) -c \"\$2\"" > "$M/bin/ssh" && chmod +x "$M/bin/ssh"
hostfile --arg c "$M/clone" --arg b "$M/bakery" '{host: "lab", ssh: "lab", main: $c, records: [{repo: "bakery", main: $b}]}'
same 'over ssh with no jq on its PATH, the cut still takes the engine'"'"'s PATH and the snapshot is kept' \
  'bakery	{"health":{"state":"ok"}}' "$(fetch "$M/elsewhere" | sed -n '/^host/,$p' | sed 1d)"

# Issue 1653: over ssh, the stamp and the poll share one kept connection (ControlMaster=auto, ControlPersist=120, its
# socket in a folder only this user can open). Bugs it catches: every 5 s stamp and every poll logged in to the build
# machine again; a kept connection whose network went dead made each call wait out its time and fail; a kept
# connection outlived a change of the host its ssh alias resolves to. The ssh stub does what OpenSSH does by the
# ControlPath it is given, its %C the checksum of the host the target resolves to (the file resolved, else the
# target): -O check passes while a socket's ssh runs (live or hung); with no socket there, or a stale one (no ssh
# behind it), a call connects anew and, asked to keep the connection for 120 s, leaves a socket that says live; a live
# socket is reused; through a hung one a call waits, as through a kept ssh whose network is dead; -O exit takes the
# socket away. Each call's way is logged: new, reuse, probe (the `true` that tries a kept connection), hung or exit;
# the socket it was given is written to the file sock. Each host it resolves to is this run's (lab-<pid>), so a socket
# in the shared fallback folder is this run's own, and is taken away after. As OpenSSH does, it fails (255) for a ControlPath with a space (which splits the option) or a % that is not %C or %%.
machine mux
mkdir -p "$M/elsewhere"
cat > "$M/bin/ssh" <<'EOF'
#!/usr/bin/env bash
cp='' keep=0 op=''
while :; do case ${1-} in -o) case $2 in ControlPath=*) cp=${2#*=} ;; ControlMaster=auto|ControlPersist=120) keep=$((keep + 1)) ;; esac; shift 2 ;; -O) op=$2; shift 2 ;; *) break ;; esac; done
t=${cp//%%/} t=${t//%C/}; case $t in *[[:space:]]* | *%*) echo "ssh: bad ControlPath $cp" >&2; exit 255 ;; esac
l=${0%/*}/log r=$(cat "${0%/*}/resolved" 2>/dev/null || echo "$1"); r=$(cksum <<<"$r"); cp=${cp//%C/${r%% *}}
[ -z "$cp" ] || echo "$cp" > "${0%/*}/sock"
s=none; [ -z "$cp" ] || [ ! -e "$cp" ] || s=$(cat "$cp")
case $op in
  check) [ "$s" = live ] || [ "$s" = hung ]; exit ;;
  exit) echo exit >> "$l"; rm -f "$cp"; exit 0 ;;
esac
w=reuse; [ "$2" != true ] || w=probe
case $s in
  live) echo "$w" >> "$l" ;;
  hung) echo hung >> "$l"; exec sleep 30 ;;
  *) echo new >> "$l"; [ -z "$cp" ] || [ "$keep" != 2 ] || echo live > "$cp" ;;
esac
exec bash -c "$2"
EOF
chmod +x "$M/bin/ssh"
hostfile --arg c "$M/clone" --arg b "$M/bakery" --arg g "$M/gadgetlab" \
  '{host: "lab", ssh: "owner@lab", main: $c, records: [{repo: "bakery", main: $b}, {repo: "gadgetlab", main: $g}]}'
# The cache folder is S: where ssh can take it, the socket folder is its conveyor/ssh. Bug it catches: a socket folder
# ssh can take was passed over for the fallback.
XC=$S SD=$S/conveyor/ssh
echo "lab-$$" > "$M/bin/resolved"
s1=$(fetch "$M/elsewhere" stamp); s2=$(fetch "$M/elsewhere" stamp); got=$(fetch "$M/elsewhere")
same "over ssh: the second stamp and the poll go through the connection the first one kept (units-fetch.sh stamp, stamp, then a poll, in $M/elsewhere)" \
  'new probe reuse probe reuse' "$(paste -sd' ' "$M/bin/log")"
same 'over ssh: the stamps through the kept connection are the same' "$s1" "$s2"
same 'over ssh: the poll through the kept connection prints the snapshots as the fixture /units draws' \
  "$(sed '1s/\tbakery$/\t/; s/^fast\tnone$/fast\tnorecord/; s/^host\tlab\tlocal\t0$/host\tlab\tssh\t0/' <<<"$WANT")" "$got"
sk=$(cat "$M/bin/sock")
same "over ssh: the socket is in $SD, and that folder is this user's alone (units-fetch.sh stamp in $M/elsewhere)" \
  "$SD|drwx------" "${sk%/*}|$(ls -ld "$SD" | cut -c1-10)"
echo hung > "$sk"; : > "$M/bin/log"
same "over ssh: a kept connection that does not answer is stopped and the stamp asked on a new one (units-fetch.sh stamp in $M/elsewhere, socket hung)" \
  "$s1|hung exit new" "$(fetch "$M/elsewhere" stamp)|$(paste -sd' ' "$M/bin/log")"
echo stale > "$sk"; : > "$M/bin/log"
same "over ssh: a stale socket, no ssh behind it, gives a new connection (units-fetch.sh stamp in $M/elsewhere, socket stale)" \
  "$s1|new" "$(fetch "$M/elsewhere" stamp)|$(paste -sd' ' "$M/bin/log")"
echo "lab2-$$" > "$M/bin/resolved"; : > "$M/bin/log"
same "over ssh: the alias owner@lab now resolves to another host: a new connection, not the old host's (units-fetch.sh stamp in $M/elsewhere)" \
  "$s1|new" "$(fetch "$M/elsewhere" stamp)|$(paste -sd' ' "$M/bin/log")"
rm -f "$sk" "$(cat "$M/bin/sock")"
# A cache folder ssh cannot take as a socket folder (a space or a % in it, or too long a path) keeps the connection in
# /tmp/conveyor-ssh-<user id>. Bugs it catches: a space or a % failed every stamp and poll; a long cache folder kept no
# connection. Each input resolves to a host of its own, this run's, so its socket there is new and is taken away after.
# The space and the % are in place of S's last character, so that only the character keeps ssh from taking that
# folder; the fetch never makes such a folder.
n=0
for xc in "${S%?} " "${S%?}%" "$T/mux/a-cache-folder-too-long-for-a-socket-path"; do
  n=$((n + 1)); echo "lab-$$-$n" > "$M/bin/resolved"; : > "$M/bin/log"; r=$(cksum < "$M/bin/resolved"); r=/tmp/conveyor-ssh-$UID/${r%% *}
  same "over ssh, cache folder $xc: two stamps go through one connection kept in /tmp/conveyor-ssh-$UID (units-fetch.sh stamp, stamp in $M/elsewhere)" \
    "$s1|$s1|new probe reuse|live" "$(XC=$xc fetch "$M/elsewhere" stamp)|$(XC=$xc fetch "$M/elsewhere" stamp)|$(paste -sd' ' "$M/bin/log")|$(cat "$r" 2>/dev/null)"
  rm -f "$r"
done
# Under umask 000, the socket folder is open to this user alone as mkdir makes it (bug: it was made open to all users,
# and only closed by a chmod after). A mkdir in front of the real one logs the mode of the socket folder it makes.
cat > "$M/bin/mkdir" <<'EOF'
#!/usr/bin/env bash
PATH=${PATH//"${0%/*}:"/} mkdir "$@" || exit
for a; do :; done; case $a in */conveyor/ssh) ls -ld "$a" | cut -c1-10 >> "${0%/*}/mkdirs" ;; esac
EOF
# The cache folder is S again, its conveyor folder taken away so that the socket folder is new.
chmod +x "$M/bin/mkdir"; echo "lab-$$-umask" > "$M/bin/resolved"; rm -rf "$S/conveyor"
same "over ssh under umask 000, a new cache folder $S: mkdir makes its socket folder open to this user alone (units-fetch.sh stamp in $M/elsewhere)" \
  "$s1|drwx------" "$(umask 000; XC=$S fetch "$M/elsewhere" stamp)|$(cat "$M/bin/mkdirs" 2>/dev/null)"
rm -f "$M/bin/mkdir" "$(cat "$M/bin/sock")"

[ "$fails" = 0 ] || exit 1
