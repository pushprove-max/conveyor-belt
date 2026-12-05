#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# hooks/units-fetch.sh file <repo> <card> <label> <path>: the /units pane's press on a link under a card that needs you.
# Here (this checkout is a record of the host file) it prints the file's own path; with a build machine it copies the
# last 2 MB of the file over ssh to <cache folder>/conveyor/units/<card>/<its name> and prints the copy's path. A log
# named alone is in the record's cards folder. Bugs it catches: the file read on the wrong machine or from the wrong
# folder; a whole large log copied; a failed copy that leaves a file to open, or gives no reason; a path out of the
# checkout read; a copy that other users of this computer can read; a blocked card's log kept in a state folder
# outside the checkout not found.
set -uo pipefail
# The usual umask, under which a file made with no care is readable by every user.
umask 022
DIR=$(cd "$(dirname "$0")" && pwd -P)
FETCH=$DIR/units-fetch.sh
T=$(mktemp -d) || exit 1
trap 'rm -rf "$T"' EXIT
fails=0
same() { # <what> <want> <got>
  if [ "$2" = "$3" ]; then echo "ok [units-fetch-file]: $1"; else echo "FAIL [units-fetch-file]: $1" >&2; fails=$((fails + 1)); diff <(printf '%s\n' "$2") <(printf '%s\n' "$3") >&2; fi
}
# The machine: the host file names the build machine lab, its main the clone, and one record, bakery; a checkout
# outside its records (other) asks over ssh. The clone's stub engine answers state-dir with a state folder whose
# cards-folder names conveyor-cards-b, so a log named alone is in $M/conveyor-cards-b.
M=$T/m H=$M/home
mkdir -p "$H/.config/conveyor" "$M/clone/conveyor/lib" "$M/bakery/conveyor/tests" "$M/other" "$M/bin" "$M/state" "$M/conveyor-cards-b"
ln -s "$DIR/../conveyor/lib/portable.sh" "$M/clone/conveyor/lib/portable.sh"
jq -n --arg c "$M/clone" --arg b "$M/bakery" '{host: "lab", ssh: "lab", main: $c, records: [{repo: "bakery", main: $b}]}' > "$H/.config/conveyor/host.json"
printf '%s\n' '#!/usr/bin/env bash' "[ \"\$1\" = state-dir ] && echo '$M/state'" > "$M/clone/conveyor/conveyor.sh"
echo conveyor-cards-b > "$M/state/cards-folder"
echo 'ok 1' > "$M/bakery/conveyor/tests/deps.test.sh"
# A log of 3 MB: its last 2 MB start at the line marked END-2MB.
{ head -c 1048576 /dev/zero | tr '\0' a; printf 'END-2MB'; head -c $((2097152 - 7)) /dev/zero | tr '\0' b; } > "$M/conveyor-cards-b/c7.test"
# stub: the build machine's ssh (no ssh server in a test): its options skipped, no kept connection (-O fails), the
# target noted, and the command run by sh, as a login shell that is not bash would; lab-down makes it unreachable.
printf '%s\n' '#!/usr/bin/env bash' 'while [ "$1" = -o ]; do shift 2; done' '[ "$1" != -O ] || exit 255' \
  '[ ! -e "$(dirname "$0")/lab-down" ] || exit 255' 'echo "$1" >> "$(dirname "$0")/targets"' 'sh -c "$2"' > "$M/bin/ssh" && chmod +x "$M/bin/ssh"
file() { # <checkout> <arg>...: the fetch's file, its stdout, then ERR and its stderr, then its exit status
  local o e r
  o=$(cd "$1" && HOME=$H XDG_CONFIG_HOME=$H/.config XDG_CACHE_HOME=$H/.cache PATH=$M/bin:$PATH bash "$FETCH" file "${@:2}" 2> "$T/err"); r=$?
  e=$(cat "$T/err"); printf '%s\nERR %s\nexit %s' "$o" "$e" "$r"
}
COPY=$H/.cache/conveyor/units/c7

same 'a record of the host file: the test file opens as it is, from its main, with no copy and no ssh' \
  "$(printf '%s\nERR \nexit 0' "$M/bakery/conveyor/tests/deps.test.sh")" "$(file "$M/bakery" bakery c7 test conveyor/tests/deps.test.sh)"
same 'a log named alone is in the cards folder the state folder names' \
  "$(printf '%s\nERR \nexit 0' "$M/conveyor-cards-b/c7.test")" "$(file "$M/bakery" bakery c7 log c7.test)"
same 'nothing went over ssh or to the cache for a record here' 'no' "$([ -e "$M/bin/targets" ] || [ -e "$COPY" ] && echo yes || echo no)"

same 'with a build machine: the log is copied to the cache folder and the copy is printed' \
  "$(printf '%s\nERR \nexit 0' "$COPY/c7.test")" "$(file "$M/other" bakery c7 log c7.test)"
same 'the copy is the last 2 MB of the log, over ssh to the host file target' '2097152 END-2MB lab' \
  "$(wc -c < "$COPY/c7.test" | tr -d ' ') $(head -c 7 "$COPY/c7.test") $(cat "$M/bin/targets")"
same 'the copy and its folder are readable by this user only, under umask 022' '-rw------- drwx------' \
  "$(ls -ld "$COPY/c7.test" | cut -c 1-10) $(ls -ld "$COPY" | cut -c 1-10)"

r=$(file "$M/other" bakery c7 finding conveyor/lib/gone.sh)
same 'a file that is not on the host: exit 3 with the reason, and no copy left to open' \
  "$(printf '\nERR no such file there\nexit 3') c7.test" "$r $(cd "$COPY" && echo *)"
touch "$M/bin/lab-down"
same 'a host that does not answer: the reason names it' \
  "$(printf '\nERR lab did not answer\nexit 255')" "$(file "$M/other" bakery c7 test conveyor/tests/deps.test.sh)"
rm -f "$M/bin/lab-down"

: > "$M/bin/targets"
same 'a path out of the checkout is refused, and nothing is asked of the host' \
  "$(printf '\nERR not a path in the checkout: ../secret\nexit 2') 0" "$(file "$M/other" bakery c7 test ../secret) $(wc -l < "$M/bin/targets" | tr -d ' ')"
same 'a repo the host file has no record of is refused' \
  "$(printf '\nERR the host file has no record shop\nexit 1')" "$(file "$M/other" shop c7 test conveyor/tests/deps.test.sh)"

# A live feed's card names where its snapshot was read. Bug it catches: a card of another machine's feed, or of the
# same machine with the record on another main, read from the host file's machine and main (another card's file).
same 'a feed card read at the host file machine and main is copied (a trailing / on its main is the same main)' \
  "$(printf '%s\nERR \nexit 0' "$COPY/c7.test")" "$(file "$M/other" bakery c7 log c7.test lab "$M/bakery/")"
: > "$M/bin/targets"
same 'a feed card of another machine is refused, and nothing is asked of the host' \
  "$(printf '\nERR the card was read at oven in %s, and the host file reads bakery at lab in %s\nexit 1' "$M/bakery" "$M/bakery") 0" \
  "$(file "$M/other" bakery c7 log c7.test oven "$M/bakery") $(wc -l < "$M/bin/targets" | tr -d ' ')"
same 'a feed card of the same machine on another main is refused' \
  "$(printf '\nERR the card was read at lab in /r/other, and the host file reads bakery at lab in %s\nexit 1' "$M/bakery")" \
  "$(file "$M/other" bakery c7 log c7.test lab /r/other)"
same 'a feed card of this computer is refused when the host file reads its snapshots over ssh' \
  "$(printf '\nERR the card was read at this computer in %s, and the host file reads bakery at lab in %s\nexit 1' "$M/bakery" "$M/bakery")" \
  "$(file "$M/other" bakery c7 log c7.test '' "$M/bakery")"
same 'a feed card of this computer, in a record here, opens as it is' \
  "$(printf '%s\nERR \nexit 0' "$M/bakery/conveyor/tests/deps.test.sh")" "$(file "$M/bakery" bakery c7 test conveyor/tests/deps.test.sh '' "$M/bakery")"
same 'five arguments are refused' \
  "$(printf '\nERR usage: units-fetch.sh file <repo> <card> <label> <path> [<ssh target> <main>]\nexit 2')" "$(file "$M/other" bakery c7 log c7.test lab)"

# A blocked card's log kept in the state folder $M/state, outside the checkout, as the snapshot names it: from the
# cards folder (steplog() of conveyor/pylib/snapshot/livefiles.py).
mkdir -p "$M/state/kept/c7" && echo 'kept log' > "$M/state/kept/c7/c7.out"
same 'a log kept away opens from the cards folder here, and is copied from the build machine' \
  "$(printf '%s\nERR \nexit 0' "$M/conveyor-cards-b/../state/kept/c7/c7.out") $(printf '%s\nERR \nexit 0' "$COPY/c7.out") kept log" \
  "$(file "$M/bakery" bakery c7 log ../state/kept/c7/c7.out) $(file "$M/other" bakery c7 log ../state/kept/c7/c7.out) $(cat "$COPY/c7.out")"
# Bug it catches: a log kept in a state folder inside the cards folder was named state/kept/c7/c7.out and looked up in
# the checkout ('no such file there'); steplog() now names it through the cards folder, and that path opens here.
mkdir -p "$M/conveyor-cards-b/state/kept/c7" && echo 'kept inside' > "$M/conveyor-cards-b/state/kept/c7/c7.out"
same 'a log kept in a state folder inside the cards folder opens from the cards folder' \
  "$(printf '%s\nERR \nexit 0' "$M/conveyor-cards-b/../conveyor-cards-b/state/kept/c7/c7.out")" \
  "$(file "$M/bakery" bakery c7 log ../conveyor-cards-b/state/kept/c7/c7.out)"
same 'a path out of the checkout of any other shape is refused: another card, a .. after a folder, not a log' \
  "$(printf '\nERR not a path in the checkout: %s\nexit 2' ../state/kept/c8/c8.out ../state/kept/../kept/c7/c7.out ../state/kept/c7/c7.out)" \
  "$(file "$M/bakery" bakery c7 log ../state/kept/c8/c8.out)$(file "$M/bakery" bakery c7 log ../state/kept/../kept/c7/c7.out)$(file "$M/bakery" bakery c7 test ../state/kept/c7/c7.out)"

# The Before and After pictures of a card waiting for a yes (label shot), in kept/<card>/shots/ of the state folder.
# Bugs it catches: a picture looked up in the checkout, not copied to the cache folder from a build machine, a name of
# another shape (a path, a JPEG) read, or a picture over 2 MiB copied that the pane cannot draw.
SHOT=$(printf 'a%.0s' {1..40}).png BIG=$(printf 'b%.0s' {1..40}).png
mkdir -p "$M/state/kept/c7/shots" && printf 'png bytes' > "$M/state/kept/c7/shots/$SHOT"
head -c 2097153 /dev/zero > "$M/state/kept/c7/shots/$BIG"
same 'a screenshot is found in the state folder here, and copied to the cache folder from a build machine' \
  "$(printf '%s\nERR \nexit 0' "$M/state/kept/c7/shots/$SHOT") $(printf '%s\nERR \nexit 0' "$COPY/$SHOT") png bytes" \
  "$(file "$M/bakery" bakery c7 shot "$SHOT") $(file "$M/other" bakery c7 shot "$SHOT") $(cat "$COPY/$SHOT")"
same 'a screenshot over 2 MiB is refused with the reason, and no copy is left' \
  "$(printf '\nERR the screenshot is over 2 MiB\nexit 3') no" "$(file "$M/other" bakery c7 shot "$BIG") $([ -e "$COPY/$BIG" ] && echo yes || echo no)"
same 'a screenshot name that is not a kept PNG is refused' \
  "$(printf '\nERR not a kept PNG screenshot name: %s\nexit 2' "shots/$SHOT" "${SHOT%.png}.jpg")" \
  "$(file "$M/bakery" bakery c7 shot "shots/$SHOT")$(file "$M/bakery" bakery c7 shot "${SHOT%.png}.jpg")"

[ "$fails" = 0 ] || { echo "units-fetch-file: $fails failed" >&2; exit 1; }
echo "units-fetch-file: all passed"
