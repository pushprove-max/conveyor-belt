#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# hooks/units-fetch.sh act <repo> <action> [<arg>...]: the Pulse pane's press of a Board action runs the command
# control_cli.py prints for it on the host, the way the snapshots are asked: here when this checkout is a record of
# the host file, else over ssh. Exit 0 with the host's answer on stdout is done; any other exit is refused, with the
# reason on stderr. Bugs it catches: the action runs on the wrong machine or checkout; a refusal (by control_cli.py
# or by the host) reads as done, or comes with no reason; a command with quotes breaks in the host's sh. Its last
# cases check the fetch's cut of pushedCards and stamp's cache of state folders (below).
set -uo pipefail
DIR=$(cd "$(dirname "$0")" && pwd -P)
FETCH=$DIR/units-fetch.sh
DATA=${XDG_DATA_HOME:-$HOME/.local/share}
[ -x "$DATA/conveyor/board-venv/bin/python3" ] || { echo "FAIL [units-fetch-act]: the Board's virtualenv is not there: run conveyor.sh setup" >&2; exit 1; }
T=$(mktemp -d) || exit 1
trap 'rm -rf "$T"' EXIT
fails=0
# <case>, when given, is a one-word name for the case: its pass prints `ok <case>` and its failure `FAIL [<case>]`, the
# two lines the engine's test record reads one case by, so a run can show that this case passed.
same() { # <what> <want> <got> [<case>]
  local c=${4:-units-fetch-act}
  if [ "$2" = "$3" ]; then echo "ok [units-fetch-act]: $1"; [ -z "${4:-}" ] || echo "ok $4"
  else echo "FAIL [$c]: $1" >&2; fails=$((fails + 1)); diff <(printf '%s\n' "$2") <(printf '%s\n' "$3") >&2; fi
}
# The machine: the host file names the build machine lab, its main the clone, and one record, bakery; a checkout
# outside its records (other) asks over ssh. The clone's stub engine logs each call (its CONVEYOR_MAIN, then its
# arguments), answers health with issue 12's card c12 waiting for a yes (decline's gate takes the card's id), and refuses resume with two lines on stderr.
M=$T/m H=$M/home
mkdir -p "$H/.config/conveyor" "$M/clone/conveyor/lib" "$M/bakery" "$M/other" "$M/bin"
# The engine's portable.sh, as on a real build machine: approve and decline take its PATH (p_path) before their jq.
ln -s "$DIR/../conveyor/lib/portable.sh" "$M/clone/conveyor/lib/portable.sh"
jq -n --arg c "$M/clone" --arg b "$M/bakery" '{host: "lab", ssh: "lab", main: $c, records: [{repo: "bakery", main: $b}]}' > "$H/.config/conveyor/host.json"
printf '%s\n' '#!/usr/bin/env bash' "echo \"\${CONVEYOR_MAIN##*/} \$*\" >> '$M/log'" 'case $*:$2 in' \
  'health:*) echo "{\"waiting\": [{\"card\": \"c12\", \"issue\": 12}]}" ;;' 'control\ pause:*) echo "conveyor: paused" ;;' \
  'control\ resume:*) echo "conveyor: a warning" >&2; echo "conveyor: not paused; nothing changed" >&2; exit 3 ;;' 'esac' > "$M/clone/conveyor/conveyor.sh"
# The build machine's ssh: its options skipped, no kept connection (-O check fails), the target noted, and the
# command run by sh, as a login shell that is not bash would.
printf '%s\n' '#!/usr/bin/env bash' 'while [ "$1" = -o ]; do shift 2; done' '[ "$1" != -O ] || exit 255' \
  'echo "$1" >> "$(dirname "$0")/targets"' 'sh -c "$2"' > "$M/bin/ssh" && chmod +x "$M/bin/ssh"
act() { # <checkout> <arg>...: the fetch's act, its stdout, then ERR and its stderr, then its exit status
  local o e r
  o=$(cd "$1" && HOME=$H XDG_CONFIG_HOME=$H/.config XDG_CACHE_HOME=$H/.cache XDG_DATA_HOME=$DATA PATH=$M/bin:$PATH bash "$FETCH" act "${@:2}" 2> "$T/err"); r=$?
  e=$(cat "$T/err"); printf '%s\nERR %s\nexit %s' "$o" "$e" "$r"
}

same 'a record of the host file: the action runs here, in its record, and the host answer is the output' \
  "$(printf 'conveyor: paused\nERR \nexit 0')" "$(act "$M/bakery" bakery pause)"
# The Board's control command is the action, then `control` to read the record it left (control_script): the act sends
# the same, so the engine runs the action once and the read once.
same 'it ran the engine of the host file for the record bakery: the action once, then the read once' "$(printf 'bakery control pause\nbakery control')" "$(cat "$M/log")"
same 'a refusal by the host: its exit, and the last line of its stderr as the reason' \
  "$(printf '\nERR conveyor: not paused; nothing changed\nexit 3')" "$(act "$M/bakery" bakery resume)"
: > "$M/log"
r=$(act "$M/bakery" bakery retry x)
same 'a body the Board refuses: exit 2 and a reason, and nothing runs' 'exit 2 1 0' \
  "${r##*$'\n'} $(grep -c 'control_cli.py: the Board does not send retry x' <<<"$r") $(wc -l < "$M/log" | tr -d ' ')"
# decline's command has single and double quotes (its jq filter, its answer): sh on the build machine must run it whole.
same 'outside the records: over ssh to the host file target, quotes and all' \
  "$(printf 'conveyor: issue #12 is held; it is not built until it is released\nERR \nexit 0')" "$(act "$M/other" bakery decline 12)"
same 'over ssh: the build machine was asked, and its engine checked, retried and held issue 12' \
  "$(printf 'lab\n---\nbakery health\nbakery retry 12\nbakery control hold 12')" "$(cat "$M/bin/targets"; echo ---; cat "$M/log")"
# Bug caught: the act waited 200 s for every action, where the Board's server waits control_timeout() of it (pause
# 100 s, decline 190 s), here and over ssh. The timeout on PATH notes each wait it is given, then runs the real one.
printf '%s\n' '#!/usr/bin/env bash' "echo \"\$*\" >> '$M/waits'" "exec '$(command -v timeout)' \"\$@\"" > "$M/bin/timeout" && chmod +x "$M/bin/timeout"
act "$M/bakery" bakery pause > /dev/null
same 'pause here: the wait the server gives pause' '-k 2 100 bash' "$(grep -o '^-k 2 [0-9]* bash' "$M/waits")"
act "$M/other" bakery decline 12 > /dev/null
w=$(grep -o '^-k 2 [0-9]* ssh' "$M/waits" | cut -d' ' -f3)
# rssh takes the seconds its connect check used off the wait: at most a second or two here.
same "decline over ssh: the wait the server gives decline (got ${w:-none})" yes "$([ "${w:-0}" -ge 188 ] && [ "$w" -le 190 ] && echo yes)"
rm "$M/bin/timeout"
printf '%s\n' '#!/usr/bin/env bash' 'exit 255' > "$M/bin/ssh"
same 'a build machine that does not answer: said so, not done' "$(printf '\nERR lab did not answer\nexit 255')" "$(act "$M/other" bakery pause)"
# #2868 F2: a live feed's card names where its snapshot was read (--from). Bug it catches: a press on a card of the
# oven's feed (#12 waiting there too) approved #12 on lab, the host file's machine, as if it were lab's card.
printf '%s\n' '#!/usr/bin/env bash' 'while [ "$1" = -o ]; do shift 2; done' '[ "$1" != -O ] || exit 255' \
  'echo "$1" >> "$(dirname "$0")/targets"' 'sh -c "$2"' > "$M/bin/ssh"
: > "$M/log"; : > "$M/bin/targets"
same 'a feed card of another machine: refused with the reason, and nothing is asked of any host' \
  "$(printf '\nERR the row was read at oven in %s, and the host file reads bakery at lab in %s\nexit 1' "$M/bakery" "$M/bakery") 0 0" \
  "$(act "$M/other" --from oven "$M/bakery" bakery pause) $(wc -l < "$M/bin/targets" | tr -d ' ') $(wc -l < "$M/log" | tr -d ' ')"
same 'a feed card of the host file machine on another main: refused' \
  "$(printf '\nERR the row was read at lab in /r/other, and the host file reads bakery at lab in %s\nexit 1' "$M/bakery")" \
  "$(act "$M/other" --from lab /r/other bakery pause)"
same 'a feed card of the host file machine and main (a trailing / is the same main): sent there' \
  "$(printf 'conveyor: paused\nERR \nexit 0')" "$(act "$M/other" --from lab "$M/bakery/" bakery pause)"
: > "$M/bin/targets"
same '--from with no action is refused, and nothing is asked' \
  "$(printf '\nERR usage: units-fetch.sh act [--from <ssh target> <main>] <repo> <action> [<arg>...]\nexit 2') 0" \
  "$(act "$M/other" --from lab "$M/bakery" bakery) $(wc -l < "$M/bin/targets" | tr -d ' ')"
# The fetch with no live feed asks the host for each record's snapshot and cuts it there. Bug it catches: each
# pushedCards row kept its whole landed line (about 35 KB), so 130 cards of an open landing pull request sent over
# 4 MiB and Pulse refused the fetch as over its size cap. The pane counts those cards by card and pr alone
# (hooks/sources.ts prCardsOf). Bug it also catches: the 99 pushes of other pull requests (pr 11), which the pane never
# reads, were kept too; the card the open one carried from a closed one (old1, pr 9) stays.
printf '%s\n' '#!/usr/bin/env bash' \
  '[ "$1 $2" = "snapshot --live" ] || exit 1' \
  "jq -cn '{metrics: {steps: [{issue: 7}], cards: [1]}, health: {landingPr: {number: 12, merged: null, carried: [\"old1\"]}}, fullTest: {command: true, running: null, runs: [{failed: [1]}, {kind: \"full\", started: \"2026-01-01T00:00:00Z\", sha: \"bbb\", time: \"2026-01-01T00:05:00Z\", red: [\"x\"]}, {kind: \"release\", started: \"2026-01-01T00:00:00Z\", sha: \"\", time: \"2026-01-01T00:05:00Z\"}, {kind: \"release\", started: \"2026-01-01T00:00:00Z\", sha: \"aaa\", time: \"2026-01-01T00:05:00Z\", state: \"passed\", failed: 1, red: [\"y\"]}], other: 1}, pushedCards: ([range(130) | {card: \"c\(.)\", issue: ., pr: 12, landed: {line: (\"x\" * 35000)}}] + [range(99) | {card: \"u\(.)\", pr: 11}] + [{card: \"old1\", pr: 9}])}'" \
  > "$M/clone/conveyor/conveyor.sh"
fetched() { # <checkout>: the whole fetch there, with no live feed
  (cd "$1" && HOME=$H XDG_CONFIG_HOME=$H/.config XDG_CACHE_HOME=$H/.cache XDG_DATA_HOME=$DATA PATH=$M/bin:$PATH bash "$FETCH" 2>/dev/null)
}
got=$(fetched "$M/bakery")
snap=$(sed -n 's/^bakery\t//p' <<<"$got")
# Bug it catches: the fetch did not say where it asked each record's snapshot, so a second press in Pulse pushed the
# checkout the host file named by then, not the one the first press was for. What it names is what act --from takes.
far=$(fetched "$M/other" | grep '^recordat')
same 'a fetch with no live feed names where each snapshot was asked: here, then over ssh' \
  "$(printf 'recordat\tbakery\t\t%s\nrecordat\tbakery\tlab\t%s' "$M/bakery" "$M/bakery")" "$(grep '^recordat' <<<"$got"; printf '%s\n' "$far")" record-at
cp "$H/.config/conveyor/host.json" "$T/host.json"
jq --arg b "$M/moved" '.records[0].main = $b' "$T/host.json" > "$H/.config/conveyor/host.json"
same 'an act for the checkout the fetch named is refused once the host file names another one' \
  "$(printf '\nERR the row was read at lab in %s, and the host file reads bakery at lab in %s\nexit 1' "$M/bakery" "$M/moved")" \
  "$(act "$M/other" --from "$(cut -f3 <<<"$far")" "$(cut -f4 <<<"$far")" bakery push-now)" record-at-moved
cp "$T/host.json" "$H/.config/conveyor/host.json"
same 'a live fetch lost step rows or kept card history' '{"steps":[{"issue":7}]}' "$(jq -c '.metrics' <<<"$snap")" live-steps
same 'a fetch with no live feed: pushedCards keeps the open pull request rows, cut to card and pr, and stays small' \
  '131 c0 12 null null old1 small' \
  "$(jq -r '[(.pushedCards | length), .pushedCards[0].card, .pushedCards[0].pr, .pushedCards[0].landed, .pushedCards[0].issue, .pushedCards[-1].card] | map(tostring) | join(" ")' <<<"$snap" 2>&1) $([ "${#snap}" -lt 65536 ] && echo small || echo "big: ${#snap} bytes")" pushed-cards-cut
# Bug it catches: fullTest was cut to command and running, so Pulse took every engine for one that writes no
# suiteStarted (hooks/sources.ts suiteStarts), and Actions showed a release stopped before its tests started in place
# of the older full test result. Bug it also catches (E22): emptying fullTest.runs dropped release suite end times, so
# an older SSH host's passing suite stayed visible past 600s during release.after and restarted its 10m window on end.
same 'a fetch with no live feed keeps release run end times without failed files' '{"command":true,"running":null,"runs":[{"kind":"release","started":"2026-01-01T00:00:00Z","sha":"aaa","time":"2026-01-01T00:05:00Z"}]}' "$(jq -c '.fullTest' <<<"$snap" 2>&1)" full-test-runs-cut
# Map mode (hooks/units.tsx mapOfOwn) in a checkout named as the record bakery, served over ssh by lab, with lab's feed
# down. Bug it catches: the maprec and maphost lines came before the map read over ssh, so a read that gave no map
# printed them alone, and Pulse dropped the older fetch's map. A read that gives the map still prints all three.
mkdir -p "$M/far/bakery/.conveyor" && echo '{}' > "$M/far/bakery/.conveyor/project.json"
jq -n --arg b "$M/bakery" '{local: false, ssh: "lab", stream: {live: false}, records: [{repo: "bakery", main: $b, snap: {testMap: {state: "old"}}}]}' > "$T/feed.json"
mapf() { (cd "$M/far/bakery" && HOME=$H XDG_CONFIG_HOME=$H/.config XDG_CACHE_HOME=$H/.cache XDG_DATA_HOME=$DATA PATH=$M/bin:$PATH \
  bash "$FETCH" map "$T/feed.json" 2>/dev/null | cut -f1 | grep -E '^(maprec|maphost|testmap)$' | paste -sd' ' -); }
printf '%s\n' '#!/usr/bin/env bash' 'exit 1' > "$M/clone/conveyor/conveyor.sh"
same 'map mode whose map read over ssh gives no map: no maprec or maphost line' '' "$(mapf)" map-no-read-no-rec
printf '%s\n' '#!/usr/bin/env bash' 'echo "{\"state\": \"running\"}"' > "$M/clone/conveyor/conveyor.sh"
same 'map mode whose map read over ssh gives the map: maprec, maphost and testmap' 'maprec maphost testmap' "$(mapf)" map-read-rec
# Map mode with lab's feed live and carrying the map. Bug it catches: map mode then read no map and printed maprec and
# maphost alone, and Pulse kept the pinned engine's map, which that fetch may have read on another build machine.
jq -n --arg b "$M/bakery" '{local: false, ssh: "lab", stream: {live: true}, records: [{repo: "bakery", main: $b, clocked: true, snap: {testMap: {state: "old"}}}]}' > "$T/feed.json"
same 'map mode with a live feed that carries the map still reads the map: maprec, maphost and testmap' 'maprec maphost testmap' "$(mapf)" map-live-feed-reads
# Feed mode with two records when the other record failed (stream.live is false, bakery.live is true). Bug it catches
# (h9208cf3a21e2): units-fetch.sh checked only stream.live, so a failed snapshot for another project made feed mode poll
# testmap over ssh for bakery even though bakery's feed record was still live with its testMap.
feedf() { : > "$M/bin/targets"; (cd "$M/far/bakery" && HOME=$H XDG_CONFIG_HOME=$H/.config XDG_CACHE_HOME=$H/.cache XDG_DATA_HOME=$DATA PATH=$M/bin:$PATH \
  bash "$FETCH" feed "$T/feed.json" 2>/dev/null | cut -f1 | grep -E '^(maprec|maphost|testmap)$' | paste -sd' ' -); }
jq -n --arg b "$M/bakery" --arg o "$M/oven" '{local: false, ssh: "lab", stream: {live: false}, records: [{repo: "bakery", main: $b, live: true, clocked: true, snap: {testMap: {state: "made"}}}, {repo: "oven", main: $o, live: false, clocked: true, snap: {testMap: {state: "off"}}}]}' > "$T/feed.json"
same 'feed mode skips ssh testmap for a live record when another record fails' 'maprec maphost 0' "$(feedf) $(wc -l < "$M/bin/targets" | tr -d ' ')" feed-per-record-live
jq -n --arg b "$M/bakery" --arg o "$M/oven" '{local: false, ssh: "lab", stream: {live: false}, records: [{repo: "bakery", main: $b, live: false, clocked: true, snap: {testMap: {state: "made"}}}, {repo: "oven", main: $o, live: true, clocked: true, snap: {testMap: {state: "off"}}}]}' > "$T/feed.json"
same 'feed mode still polls ssh testmap when this checkout record itself is not live' 'maprec maphost testmap 1' "$(feedf) $(wc -l < "$M/bin/targets" | tr -d ' ')" feed-own-record-stale
# stamp keeps each record's state folder in its cache folder, so the next stamp asks the engine for none. Bug it
# catches: with only the checkout's conveyor/host.json (no host file under XDG_CONFIG_HOME), the cache key failed, no
# cache was kept, and every stamp ran `conveyor.sh state-dir` once for each record. The engine is this copy's (one
# machine), whose state-dir names <main>/conveyor/state with no host file.
S=$T/solo SH=$T/solohome
mkdir -p "$S/conveyor" "$SH"
jq -n --arg s "$S" '{records: [{repo: "solo", main: $s}]}' > "$S/conveyor/host.json"
sstamp() { (cd "$S" && HOME=$SH XDG_CONFIG_HOME=$SH/.config XDG_CACHE_HOME=$SH/.cache bash "$FETCH" stamp 2>&1); }
first=$(sstamp)
same 'stamp with only the checkout host file keeps the state folder it read' \
  "$(cd "$S" && pwd -P)/conveyor/state" "$(sed -n 2p "$SH"/.cache/conveyor/units-dirs-* 2>&1)" stamp-cache-checkout-host
# The next stamp reads the kept folder, not the engine: the kept one is pointed at another folder with a card line,
# and the stamp's checksum is that folder's. (A stamp that wrote the cache and never read it gave the first checksum.)
mkdir -p "$T/kept" && echo '{"card":"k"}' > "$T/kept/cards.jsonl"
sf=$(printf '%s\n' "$SH"/.cache/conveyor/units-dirs-*)
printf '%s\n%s' "$(head -n 1 "$sf")" "$T/kept" > "$sf.new" && mv -f "$sf.new" "$sf"
kept=$(sstamp)
same 'the next stamp reads the state folder it kept' 'differs' "$([ "$kept" != "$first" ] && echo differs || echo "same: $kept")" stamp-cache-read
# Bug it catches: with the config folder a link that leads nowhere, the engine refuses to name a state folder (it
# cannot tell that there is no host file), but stamp's key still read "no host file" and kept reading the old folder.
mkdir -p "$SH/.config" && ln -s "$T/nowhere" "$SH/.config/conveyor"
same 'with the config folder a link that leads nowhere, stamp no longer reads the folder it kept' \
  "$first" "$(sstamp)" stamp-cache-stale-config
# Bug it catches: the cache key called p_absent from the build machine's engine, and an engine older than this fetch
# has none: with only the checkout's conveyor/host.json, the key failed, no cache was kept, and every stamp ran
# `conveyor.sh state-dir` once for each record. The older engine's portable.sh is this copy's with p_absent's
# definition taken out; its stub engine logs each state-dir. The build machine is reached over the ssh stub above.
O=$T/old OH=$T/oldhome
mkdir -p "$O/conveyor/lib" "$OH" "$T/far2/conveyor" "$T/rec2"
sed '/^p_absent() {/,/^}/d' "$DIR/../conveyor/lib/portable.sh" > "$O/conveyor/lib/portable.sh"
printf '%s\n' '#!/usr/bin/env bash' "echo \"\$*\" >> '$O/log'" '[ "$1" != state-dir ] || echo "$CONVEYOR_MAIN/conveyor/state"' > "$O/conveyor/conveyor.sh"
jq -n --arg o "$O" --arg r "$T/rec2" '{host: "lab", ssh: "lab", main: $o, records: [{repo: "rec2", main: $r}]}' > "$T/far2/conveyor/host.json"
ostamp() { (cd "$T/far2" && HOME=$OH XDG_CONFIG_HOME=$OH/.config XDG_CACHE_HOME=$OH/.cache PATH=$M/bin:$PATH bash "$FETCH" stamp > /dev/null 2>&1); }
ostamp; ostamp
same 'with an engine that has no p_absent, the second stamp asks the engine for no state folder' \
  'state-dir' "$(cat "$O/log" 2>&1)" stamp-cache-old-engine
# Bug it catches (#4893): stamp only checked cards.jsonl, control.json, snapgh/issues and *.live, so changes in
# github-checks/*-job.json (including future drop-ins), *-setup.json, suite-actions-probe.json, or release/{run,prep}.json
# went unseen until the 1-minute poll. It must also ignore *-job.log and invoke state-dir zero extra times.
G=$T/ghjobs GH=$T/ghhome GC=$T/conveyor-cards-gh
mkdir -p "$G/conveyor/state/github-checks" "$GC/release" "$GH"
printf '%s\n' 'conveyor-cards-gh' > "$G/conveyor/state/cards-folder"
jq -n --arg g "$G" '{records: [{repo: "ghjobs", main: $g}]}' > "$G/conveyor/host.json"
gstamp() { (cd "$G" && HOME=$GH XDG_CONFIG_HOME=$GH/.config XDG_CACHE_HOME=$GH/.cache bash "$FETCH" stamp 2>&1); }
st_base=$(gstamp)
echo '{"state":"running"}' > "$G/conveyor/state/github-checks/setup-job.json"
st_job=$(gstamp)
same 'stamp changes when a *-job.json file appears' 'differs' "$([ "$st_job" != "$st_base" ] && echo differs || echo "same: $st_job")" stamp-gh-job-create
echo '{"state":"pending"}' > "$G/conveyor/state/github-checks/setup-job.json"
st_job2=$(gstamp)
same 'stamp changes on same-size rewrite of *-job.json' 'differs' "$([ "$st_job2" != "$st_job" ] && echo differs || echo "same: $st_job2")" stamp-gh-job-rewrite
echo 'noisy log line' > "$G/conveyor/state/github-checks/setup-job.log"
same 'stamp ignores *-job.log writes' "$st_job2" "$(gstamp)" stamp-gh-job-log-ignored
echo '{"id":"future"}' > "$G/conveyor/state/github-checks/future-job.json"
st_future=$(gstamp)
same 'stamp changes for a future drop-in *-job.json' 'differs' "$([ "$st_future" != "$st_job2" ] && echo differs || echo "same: $st_future")" stamp-gh-future-job
echo '{"runId":"99"}' > "$G/conveyor/state/github-checks/setup-setup.json"
st_setup=$(gstamp)
same 'stamp changes when a *-setup.json file appears' 'differs' "$([ "$st_setup" != "$st_future" ] && echo differs || echo "same: $st_setup")" stamp-gh-setup
echo '{"state":"pass"}' > "$G/conveyor/state/suite-actions-probe.json"
st_probe=$(gstamp)
same 'stamp changes when suite-actions-probe.json updates' 'differs' "$([ "$st_probe" != "$st_setup" ] && echo differs || echo "same: $st_probe")" stamp-gh-probe
echo '{"version":"1.2.3"}' > "$GC/release/prep.json"
st_prep=$(gstamp)
same 'stamp changes when release/prep.json updates' 'differs' "$([ "$st_prep" != "$st_probe" ] && echo differs || echo "same: $st_prep")" stamp-gh-prep
echo '{"version":"1.2.2"}' > "$GC/release/run.json"
st_run=$(gstamp)
same 'stamp changes when release/run.json updates' 'differs' "$([ "$st_run" != "$st_prep" ] && echo differs || echo "same: $st_run")" stamp-gh-run
rm -f "$GC/release/prep.json"
same 'stamp changes when release/prep.json is removed' 'differs' "$([ "$(gstamp)" != "$st_run" ] && echo differs || echo "same")" stamp-gh-prep-removed
# Verify warm cache invokes state-dir zero times and still detects state-dir probe updates when cards folder is absent.
O3=$T/eng3 OH3=$T/home3 R3=$T/rec3
mkdir -p "$O3/conveyor/lib" "$OH3" "$T/far3/conveyor" "$R3/conveyor/state/github-checks"
cp "$DIR/../conveyor/lib/portable.sh" "$O3/conveyor/lib/portable.sh"
printf '%s\n' '#!/usr/bin/env bash' "echo \"\$*\" >> '$O3/log'" '[ "$1" != state-dir ] || echo "$CONVEYOR_MAIN/conveyor/state"' > "$O3/conveyor/conveyor.sh"
jq -n --arg o "$O3" --arg r "$R3" '{host: "lab", ssh: "lab", main: $o, records: [{repo: "rec3", main: $r}]}' > "$T/far3/conveyor/host.json"
o3stamp() { (cd "$T/far3" && HOME=$OH3 XDG_CONFIG_HOME=$OH3/.config XDG_CACHE_HOME=$OH3/.cache PATH=$M/bin:$PATH bash "$FETCH" stamp 2>&1); }
s3a=$(o3stamp)
echo '{"state":"pass"}' > "$R3/conveyor/state/suite-actions-probe.json"
s3b=$(o3stamp)
same 'stamp with missing cards folder still detects probe change with zero extra state-dir calls' \
  "$(printf 'differs\nstate-dir')" "$([ "$s3b" != "$s3a" ] && echo differs || echo same; cat "$O3/log" 2>&1)" stamp-gh-no-cards-no-extra-engine
# Bug it catches (#4893 E1): rssh ran stamp directly in the remote login shell; on macOS zsh (default NOMATCH),
# an unmatched *-setup.json glob aborted stf before reading suite-actions-probe.json or release/{run,prep}.json.
mkdir -p "$T/zbin"
printf '%s\n' '#!/usr/bin/env bash' 'while [ "$1" = -o ]; do shift 2; done' '[ "$1" != -O ] || exit 255' \
  'bash -O failglob -c "$2"' > "$T/zbin/ssh" && chmod +x "$T/zbin/ssh"
zstamp() { (cd "$T/far3" && HOME=$OH3 XDG_CONFIG_HOME=$OH3/.config XDG_CACHE_HOME=$OH3/.cache PATH=$T/zbin:$PATH bash "$FETCH" stamp 2>&1); }
zs1=$(zstamp)
echo '{"state":"fail"}' > "$R3/conveyor/state/suite-actions-probe.json"
zs2=$(zstamp)
same 'stamp over a NOMATCH remote shell still detects probe updates without *-setup.json' \
  'differs' "$([ "$zs2" != "$zs1" ] && echo differs || echo "same: $zs2")" stamp-gh-ssh-nomatch
# capabilities: read-only declaration of supported modes. Bug it catches: capabilities missing a token, needing a host
# file, or accepting unexpected arguments instead of exiting 2.
cap_out=$(cd / && HOME=/dev/null XDG_CONFIG_HOME=/dev/null CONVEYOR_FOREMAN_DIR=/dev/null bash "$FETCH" capabilities 2>&1); cap_rc=$?
same 'capabilities reports act, --from, file, and stamp with no host file' \
  "$(printf 'capabilities\tact\t--from\tfile\tstamp\n0')" "$(printf '%s\n%s' "$cap_out" "$cap_rc")" capabilities-list
cap_err=$(cd "$T" && bash "$FETCH" capabilities extra 2>&1); cap_rc=$?
same 'capabilities refuses extra arguments' \
  "$(printf 'usage: units-fetch.sh capabilities\n2')" "$(printf '%s\n%s' "$cap_err" "$cap_rc")" capabilities-usage
# Bug it catches (E4): direct SSH snapshot fetch omitted repoUrl, so remote CI records with sha and empty url
# (and no landingPr) lost their commit checks link in Terminal Pulse.
R4=$T/rec4 R4H=$T/home4 R4E=$T/eng4 R4W=$T/ws4
mkdir -p "$R4/conveyor" "$R4H/.config/conveyor" "$R4E/conveyor" "$R4W"
ln -s "$DIR/../conveyor/lib" "$R4E/conveyor/lib"
ln -s "$DIR/../conveyor/schema" "$R4E/conveyor/schema"
ln -s "$DIR/../conveyor/jq" "$R4E/conveyor/jq"
ln -s "$DIR/../conveyor/pylib" "$R4E/conveyor/pylib"
git -C "$R4" init -q && git -C "$R4" remote add origin git@github.com:example/remote-app.git
cat > "$R4E/conveyor/conveyor.sh" <<'EOF'
#!/usr/bin/env bash
[ "$1" = snapshot ] || exit 0
echo '{"health":{"remoteCi":{"mode":"on","state":"unavailable","sha":"a3f9c21000000000000000000000000000000001","names":["ci"],"reason":"gh timeout","url":"","checks":[],"unpushed":0}},"needsYou":{"waiting":[],"blocked":[]},"belt":[],"landed":[],"queue":{"next":[]},"cost":{"today":0}}'
EOF
chmod +x "$R4E/conveyor/conveyor.sh"
R4G=$T/rec4g
mkdir -p "$R4G/.conveyor"
jq '.tracker = {type: "github", host: "git.corp.example"}' "$DIR/../.conveyor/project.json" > "$R4G/.conveyor/project.json"
git -C "$R4G" init -q && git -C "$R4G" remote add origin git@git.corp.example:team/ghes-app.git
jq -n --arg e "$R4E" --arg r "$R4" --arg g "$R4G" '{host: "lab", ssh: "lab", main: $e, records: [{repo: "r4", main: $r}, {repo: "r4g", main: $g}]}' > "$R4H/.config/conveyor/host.json"
r4_out=$(cd "$R4W" && env -u GH_HOST HOME=$R4H XDG_CONFIG_HOME=$R4H/.config XDG_CACHE_HOME=$R4H/.cache PATH=$M/bin:$PATH bash "$FETCH" 2>&1)
r4_url=$(awk -F'\t' '$1 == "r4" { print $2 }' <<<"$r4_out" | jq -r '.repoUrl // ""')
r4g_url=$(awk -F'\t' '$1 == "r4g" { print $2 }' <<<"$r4_out" | jq -r '.repoUrl // ""')
same 'direct SSH fetch sets repoUrl from origin for github.com and custom tracker.host' \
  "$(printf 'https://github.com/example/remote-app\nhttps://git.corp.example/team/ghes-app')" \
  "$(printf '%s\n%s' "$r4_url" "$r4g_url")" fetch-ssh-repourl
# Bug it catches (#4895 F1): direct SSH fetch gated ghparse on ghpackhost (which ignores GH_HOST) and sourced
# packread.sh unconditionally (blocking GH_HOST when no pack exists), losing commit links when only the build host
# sets GH_HOST; non-GitHub tracker.type packs must still not leak GH_HOST.
R4E_NOPACK=$T/rec4e R4E_PACK=$T/rec4ep R4E_GL=$T/rec4gl
mkdir -p "$R4E_NOPACK" "$R4E_PACK/.conveyor" "$R4E_GL/.conveyor" "$T/ghbin"
git -C "$R4E_NOPACK" init -q && git -C "$R4E_NOPACK" remote add origin git@git.corp.example:team/ghes-env.git
jq 'del(.tracker)' "$DIR/../.conveyor/project.json" > "$R4E_PACK/.conveyor/project.json"
git -C "$R4E_PACK" init -q && git -C "$R4E_PACK" remote add origin git@git.corp.example:team/ghes-pack.git
jq '.tracker = {type: "gitlab", host: "gitlab.example.com", repo: "team/gitlab-app"}' "$DIR/../.conveyor/project.json" > "$R4E_GL/.conveyor/project.json"
git -C "$R4E_GL" init -q && git -C "$R4E_GL" remote add origin git@git.corp.example:team/gitlab-app.git
printf '%s\n' '#!/usr/bin/env bash' 'while [ "$1" = -o ]; do shift 2; done' '[ "$1" != -O ] || exit 255' \
  'GH_HOST=git.corp.example sh -c "$2"' > "$T/ghbin/ssh" && chmod +x "$T/ghbin/ssh"
jq -n --arg e "$R4E" --arg n "$R4E_NOPACK" --arg p "$R4E_PACK" --arg l "$R4E_GL" \
  '{host: "lab", ssh: "lab", main: $e, records: [{repo: "r4e", main: $n}, {repo: "r4ep", main: $p}, {repo: "r4gl", main: $l}]}' > "$R4H/.config/conveyor/host.json"
r4e_out=$(cd "$R4W" && env -u GH_HOST HOME=$R4H XDG_CONFIG_HOME=$R4H/.config XDG_CACHE_HOME=$R4H/.cache PATH=$T/ghbin:$M/bin:$PATH bash "$FETCH" 2>&1)
r4e_url=$(awk -F'\t' '$1 == "r4e" { print $2 }' <<<"$r4e_out" | jq -r '.repoUrl // ""')
r4ep_url=$(awk -F'\t' '$1 == "r4ep" { print $2 }' <<<"$r4e_out" | jq -r '.repoUrl // ""')
r4gl_url=$(awk -F'\t' '$1 == "r4gl" { print $2 }' <<<"$r4e_out" | jq -r '.repoUrl // ""')
same 'direct SSH fetch uses build host GH_HOST when tracker.host is unset and ignores it for non-GitHub packs' \
  "$(printf 'https://git.corp.example/team/ghes-env\nhttps://git.corp.example/team/ghes-pack\n')" \
  "$(printf '%s\n%s\n%s' "$r4e_url" "$r4ep_url" "$r4gl_url")" fetch-ssh-repourl-gh-host
[ "$fails" = 0 ]
