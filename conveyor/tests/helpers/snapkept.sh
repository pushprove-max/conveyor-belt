# SPDX-License-Identifier: Apache-2.0
# Case helpers of snapkept.test.sh and snapfeed.test.sh, kept apart so each case file stays at 600 lines or fewer: the
# fixture of every case and the stubs and waits their cases share.
# shellcheck disable=SC2154 # these helpers read names that the case calling them sets

# A line of the records: <card> <issue> <step> <result> <minute of 2026-11-17T10> [extra json]. Its repo is
# snapkept_old, which no summary keeps, so a program that reads the line itself can be told from one that reads a
# summary. Every case file is sourced into one shell (conveyor.test.sh), so the helpers carry the file's name.
snapkept_line() {
  jq -cn --arg c "$1" --argjson i "$2" --arg s "$3" --arg r "$4" --arg t "2026-11-17T10:$5:00Z" --argjson x "${6:-{\}}" \
    '{card: $c, issue: $i, step: $s, time: $t, tokens: {claude: 1, codex: 0}, result: $r, sha: "", reason: "", repo: "snapkept_old"} * $x'
}
# Two issues with cards (one landed with a follow-up, one at its review with a finding the judge declined), a
# retried card and a main-red card, then one snapshot built and kept: the fixture of every case.
snapkept_setup() {
  setup "[$(issue 1 2026-11-01),$(issue 2 2026-11-02),$(issue 3 2026-11-03)]"; mkdir -p "$ST" "$T/$CASE/bin" "$T/$CASE/tmp"
  {
    snapkept_line c1 1 picked ok 00 '{"title": "one"}'
    snapkept_line c1 1 landed ok 01 '{"sha": "abc", "product": false, "followups": [3]}'
    snapkept_line c2 2 picked ok 02 '{"title": "two"}'
    snapkept_line c2 2 review NO-GO 03 '{"judge": {"accepted": [{"n": 1, "finding": "P1 kept"}], "declined": [{"n": 2, "finding": "P2 not so"}]}}'
    snapkept_line c3 0 picked ok 04 '{"mainRed": "abcdef0123456789", "title": "red"}'
  } > "$ST/cards.jsonl"
  { snapkept_line c0 2 picked ok 00 '{"title": "two"}'; snapkept_line c0 2 blocked blocked 01 '{"reason": "brief: failed"}'; } > "$ST/retried.jsonl"
  echo '{"by": "judge", "card": "c2", "issue": 2, "finding": "P2 not so", "time": "2026-11-17T10:05:00Z"}' > "$ST/declined.jsonl"
  loop snapshot --fresh > /dev/null || fail "the first snapshot exited non-zero"
  [ -s "$ST/snapshot.json" ] || fail "the first snapshot was not kept: $(ls "$ST")"
}
# Every input of the kept snapshot dated in 2000, and the kept snapshot itself <s> seconds old: none changed since.
# Its build-start file (snapshot.json.at) is dated the same, as a build that ended leaves it (snapkept_building).
# GitHub's answers (snapgh/at) too: asked after the kept snapshot's build began, they are taken for a build to come.
# Its build counted each card's lines of the records as they are now (snapshot.json.records, snapkeep): a line a case
# wrote into them before this is one the kept snapshot holds.
snapkept_quiet() { # <s>
  local t; printf -v t '%(%Y%m%d%H%M.%S)T' $(($(date +%s) - $1))
  touch -c -t 200001010000 "$ST/cards.jsonl" "$ST/retried.jsonl" "$ST/control.json" "$ST/snapgh/at" && mkdir -p "$T/$CASE/cards" && touch -t 200001010000 "$T/$CASE/cards" \
    && touch -t "$t" "$ST/snapshot.json" "$ST/snapshot.json.at" \
    && jq -r .card "$ST/cards.jsonl" | sort | uniq -c | awk '{ print $1 "\t" $2 }' > "$ST/snapshot.json.records" || fail "the fixture's times could not be set"
}
# A new record line, of a card no earlier line names.
snapkept_new() { snapkept_line c9 3 picked ok 06 '{"title": "three", "repo": "new"}' >> "$ST/cards.jsonl"; }
# A python3 on PATH that runs <shell> before the real one when it runs pylib.cardruns (once a build).
snapkept_py() { # <shell>
  printf '#!/usr/bin/env bash\n[[ $* != *pylib.cardruns* ]] || { %s; }\nexec %q "$@"\n' "$1" "$(command -v python3)" > "$T/$CASE/bin/python3" && chmod +x "$T/$CASE/bin/python3"
}
# A jq on PATH that counts the record lines from before the new one (snapkept_old) in each file and pipe it is given
# and in its stdin when that is a pipe or a file (each read once into a copy it reads instead), and notes each run
# that read one in <log>: how many, and its first arguments.
snapkept_jq() { # <log>
  cat > "$T/$CASE/bin/jq" <<EOF || fail "the shim could not be written"
#!/usr/bin/env bash
n=0 args=()
for a in "\$@"; do
  if [ -p "\$a" ] || { [ -f "\$a" ] && [[ \$a != *.jq ]]; }; then c=\$(mktemp '$T/$CASE/tmp/a.XXXXXX'); cat -- "\$a" > "\$c"; n=\$((n + \$(grep -c snapkept_old "\$c"))); a=\$c; fi
  args+=("\$a")
done
if [ -p /dev/stdin ] || [ -f /dev/stdin ]; then s=\$(mktemp '$T/$CASE/tmp/s.XXXXXX'); cat > "\$s"; n=\$((n + \$(grep -c snapkept_old "\$s"))); exec < "\$s"; fi
[ "\$n" = 0 ] || echo "\$n \${args[*]:0:3}" | cut -c1-200 >> '$1'
exec $(type -P jq) "\${args[@]}"
EOF
  chmod +x "$T/$CASE/bin/jq"
}
# The writers a reader starts in the background, waited for with no poll: a reader run with `7> $T/$CASE/<name>.pipe`
# hands that write end to its writer (which keeps each descriptor of the reader but LOGFD and 8), and snapkept_ended
# <name> reads the pipe to its end of file, which comes once every process that held it ended. snapkept_pipe <name>
# makes the pipe and keeps its read end open, so a reader's open of it does not block.
declare -gA SNAPKEPT_END=()
snapkept_pipe() { # <name>
  local p=$T/$CASE/$1.pipe rw r
  rm -f "$p" && mkfifo "$p" && exec {rw}<> "$p" && exec {r}< "$p" && exec {rw}>&- || fail "the pipe $p could not be opened"
  SNAPKEPT_END[$1]=$r
}
snapkept_ended() { # <name>
  local r=${SNAPKEPT_END[$1]} rc
  timeout "${WAIT_CEILING:-120}" cat <&"$r" > /dev/null; rc=$?; exec {r}<&-
  [ "$rc" = 0 ] || fail "a writer given the pipe $1 had not ended after ${WAIT_CEILING:-120} s (exit $rc)"
}
# Shell text for a stub: its first run signals <event>_held and waits until the case signals <event>_go (ev_signal), 60 s
# at most; a later run goes on at once. Each pipe is opened read-write, so neither open waits for the other side.
snapkept_hold() { # <event>
  local evp h g; ev_pipe "$1_held" && h=$evp && ev_pipe "$1_go" && g=$evp || fail "the pipes of $1 could not be made"
  printf "! mkdir '%s' 2> /dev/null || { exec 3<> '%s' 4<> '%s'; echo held >&3; read -r -t 60 -u 4 _; }" "$T/$CASE/$1.first" "$h" "$g"
}
