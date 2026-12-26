# SPDX-License-Identifier: Apache-2.0
# The attempts record of an issue (#1820): what each earlier attempt at it tried and how that ended, so a fix round, a
# Test-step fix, a retried card (with or without --fresh) and a follow-up card do not try the same approach again.
# It is <state>/attempts/<key>.jsonl, the key the issue number, or the card id for a card with no GitHub issue
# (attemptkey()); for the first card of a main-red commit, also the files of the cards given back after it
# (attemptkeys()). One line an attempt end, written by attempt() alone, at three places: the end of a review fix round
# (cardfix(), lib/card.sh: kind fix), each failed Test step (cardfailed(), lib/cardland.sh: kind testfix) and a block
# (block(), lib/push.sh: kind block); `retry --fresh` adds a line naming the folder its kept work went to (retry(),
# lib/issues.sh: kind fresh). Lines are never edited; the files go when a card of the key lands (landgone(): after
# its follow-ups are filed, when it files them). Read by attempts() (fixprompt(), lib/card.sh, testfixprompt(), lib/cardtestfix.sh;
# cardopen(), lib/card.sh, the build brief of a card with no GitHub issue too) and fuattempts() (a follow-up's body, followups(), lib/followups.sh).

# The fields of a line, each cut to its limit: card, round, kind, approach (the session's reply: the fixer's FIXBACK
# note, 600 characters), outcome (the review's verdict, the test result or the block reason, 400), findings (5 at most,
# each its E-id and the judge's reason, 300), tests (the failing case names and the end of the output, 2000) and diff
# (the path of the round's diff).
ATTEMPTCUT='{card: (.card // "" | tostring), round: (.round // 0), kind: (.kind // "" | tostring),
  approach: (.approach // "" | tostring | .[0:600]), outcome: (.outcome // "" | tostring | .[0:400]),
  findings: [(.findings // [])[:5][] | {id: (.id // "" | tostring), reason: (.reason // "" | tostring | .[0:300])}],
  tests: (.tests // "" | tostring | .[0:2000]), diff: (.diff // "" | tostring)}'
# The lines that open and close the section attempts() prints: attemptsin() finds an older copy of it in a brief by them.
ATTHEAD='# Earlier attempts at this issue'
ATTEND='# End of the earlier attempts'
ATTMAX=4000 # the characters attempts() prints at most, its two marker lines too

# The key of <card> of <issue number>: the issue number; for a card with no GitHub issue, the first of the cards it was
# given back from (testcardwas(), lib/testaction.sh: `retry <card id>` gives it back as a new card; for a main-red fix
# card, its commit's entry's was, redpick(), lib/mainred.sh), else the card itself, so a card given back reads and adds
# to the record of the cards before it.
attemptkey() { # <issue number> <card>
  local w
  [ "${1:-0}" = 0 ] || { printf '%s' "$1"; return 0; }
  w=$(testcardwas "$2" 2>/dev/null | head -n 1)
  [ -n "$w" ] || [ -z "$2" ] || w=$(jq -r --arg c "$2" 'first(.reds[]? | select(.card == $c)) | (.was // [])[0] // empty | strings' "${MAINRED:-}" 2>/dev/null)
  printf '%s' "${w:-$2}"
}
# The file of <key>; fails for a key that is not one issue number or card id (a path, or empty).
attemptfile() { # <key>
  [[ $1 =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || return 1
  printf '%s/attempts/%s.jsonl' "$ST" "$1"
}
# Adds one line to the record of <key>. A line that cannot be written is said on stderr: the card goes on without it.
attempt() { # <key> <entry json>
  local f l
  f=$(attemptfile "$1") || { echo "conveyor: attempts: '$1' is no issue number or card id; nothing recorded" >&2; return 1; }
  l=$(jq -c "$ATTEMPTCUT" <<<"$2" 2>/dev/null) && [ -n "$l" ] && mkdir -p "${f%/*}" && printf '%s\n' "$l" >> "$f" \
    || { echo "conveyor: attempts: the entry of $1 could not be written to $f" >&2; return 1; }
}
# The keys the record of <key> is under, one a line, first to last: <key>, then, when it is the first card of a main-red
# commit's was, the later cards in it. A card given back before the engine kept was wrote its block, and
# `retry --fresh` its line, under its own id (attemptkey() gave it no was then); redpick() (lib/mainred.sh) adds it to
# was later, from the retried table, so its lines stay in its own file.
attemptkeys() { # <key>
  printf '%s\n' "$1"
  jq -r --arg k "$1" 'first(.reds[]? | select((.was // [])[0] == $k)) | .was[1:][] | strings | select(. != $k)' "${MAINRED:-}" 2>/dev/null
}
# The lines of the record of <key>, from the files of all its keys, oldest first. Of several files, the lines go by
# their card's place in attemptkeys() (a card not in it, the latest, last), each file's order kept: a later card
# writes under the first key, after the lines of the cards between. Nothing when there are none.
attemptlines() { # <key>
  local f k r='' ks
  ks=$(attemptkeys "$1")
  while IFS= read -r k; do f=$(attemptfile "$k") && [ -s "$f" ] && r+=$(cat "$f")$'\n'; done <<<"$ks"
  [ -n "$r" ] || return 0
  [ "$ks" != "$1" ] || { printf '%s' "$r"; return 0; }
  jq -Rrs --arg ks "$ks" '($ks | split("\n")) as $o | [split("\n")[] | fromjson? | objects]
    | sort_by(.card as $c | ($o | index([$c])) // ($o | length))[] | tojson' <<<"$r"
}
attemptsgone() { # <key>
  local k f; while IFS= read -r k; do f=$(attemptfile "$k") && rm -f "$f"; done < <(attemptkeys "$1")
}
# The end of the record of <card> of <issue number> once it has landed: in landone() (lib/claim.sh), or for a card
# whose landed line has filing, after landfile() (lib/cardland.sh) filed its follow-ups, which fuattempts() reads it for.
landgone() { attemptsgone "$(attemptkey "$1" "$2")"; } # <issue number> <card>
# Where the diff a line names (<worktree>.rounds/<round>.diff) is now: there, in its card's kept folder after a block
# (block(), lib/push.sh), or in a folder under kept-dropped after `retry --fresh` (retry(), lib/issues.sh). Nothing
# when it is gone.
attemptdiff() { # <path>
  local c r m
  r=${1##*/}; c=${1%/*}; c=${c##*/}; c=${c%.rounds}
  for m in "$1" "$ST/kept/$c/$c.rounds/$r" "$ST"/kept-dropped/*/"$c/$c.rounds/$r"; do [ ! -f "$m" ] || { printf '%s' "$m"; return 0; }; done
}
# The last 3 lines of the record of <key>, newest first, as a brief section, at most ATTMAX characters in all, its last
# line ATTEND. Each entry gets an even share of the room, and a share a short entry leaves goes to the longer ones, so
# a long entry is cut and never hides another. A diff is named where it is now (attemptdiff()), or not when it is gone;
# the cut takes its room from the text before that Diff line, so a cut entry still names its diff.
# Nothing when the record has none.
attempts() { # <key>
  local p m='{}' r
  r=$(attemptlines "$1") && [ -n "$r" ] || return 0
  while IFS= read -r p; do
    m=$(jq -c --arg p "$p" --arg q "$(attemptdiff "$p")" '.[$p] = $q' <<<"$m") || return 0
  done < <(jq -Rrs '[split("\n")[] | fromjson? | objects][-3:][] | .diff | select(. != "")' <<<"$r" 2>/dev/null)
  jq -Rrs --arg h "$ATTHEAD" --arg e "$ATTEND" --argjson max "$ATTMAX" --argjson m "$m" '[split("\n")[] | fromjson? | objects] as $a | select($a != [])
    | ($a[-3:] | reverse | map({b: ("\n## \(.kind) \(if .kind == "fix" or .kind == "testfix" then "round \(.round) " else "" end)of card \(.card)"
        + (if .outcome != "" then "\nOutcome: \(.outcome)" else "" end)
        + (if .approach != "" then "\nApproach: \(.approach)" else "" end)
        + (if .findings != [] then "\nFindings:" + (.findings | map("\n- \(.id): \(.reason)") | join("")) else "" end)
        + (if .tests != "" then "\nTests:\n\(.tests)" else "" end)),
        d: (($m[.diff] // "") as $q | if $q != "" then "\nDiff: \($q)" else "" end)})) as $l
    | "\($h)\nThe latest \($l | length) of the \($a | length) attempts the engine recorded for this issue, newest first: what each tried and how it ended. Do not try an approach again that did not hold: take another one.\n" as $top
    | ($l | to_entries | sort_by(.value.b + .value.d | length)) as $s
    | (reduce range(0; $s | length) as $i ({b: ($max - ($top | length) - ($e | length) - ($l | length)), o: {}};
        ((.b / (($s | length) - $i)) | floor) as $c | $s[$i].value as $v
        | ($v.b[0:([$c - ($v.d | length), 0] | max)] + $v.d)[0:$c] as $t | .o[$s[$i].key | tostring] = $t | .b -= ($t | length))).o as $o
    | $top + ([range(0; $l | length) | $o[tostring]] | join("\n")) + "\n" + $e' <<<"$r" 2>/dev/null
}
# <prompt> with the section attempts() printed when it was made (in the brief: cardopen()) taken out, and that of <key>
# now after it. A section with no ATTEND line after its heading (cut short) is kept.
attemptsin() { # <prompt> <key>
  local a; a=$(attempts "$2")
  attemptsout "$1"
  [ -z "$a" ] || printf '\n%s' "$a"
}
# <prompt> with each section attempts() printed taken out, as attemptsin() takes it out (fixwarm(), lib/claudelast.sh).
attemptsout() { # <prompt>
  printf '%s' "$1" | awk -v h="$ATTHEAD" -v e="$ATTEND" '!s && $0 == h { s = 1; b = $0; next }
    s { b = b "\n" $0; if ($0 == e) { s = 0; b = "" }; next } { print } END { if (s) print b }'
}
# The entry of fix round <round> of <card>, which review <pass> (its verdict <verdict>) sent to it, written when its
# session ends, before the checks after it (checked(), lib/donewhen.sh) can block the card: its session's reply
# (<approach>), the findings that round was told (<numbered() lines>, lib/donewhen.sh), each with the reason the judge
# gave in <review line> when it accepted it (as rounded() keeps it) or else its line, and the path its diff goes to.
fixattempt() { # <key> <card> <worktree> <round> <pass> <verdict> <approach> <numbered() lines> [<review line>]
  local fs
  # The review line goes in by file, as in rounded(): a long one passes Linux's 128 KiB limit for one argument.
  fs=$(jq -cs --slurpfile rv <(printf '%s\n' "${9:-null}") '$rv[0] as $v | map(. as $f
    | {id, reason: ([$v.judge.accepted[]? | objects | select(.finding == $f.line and .reason != null and .cost != null) | .reason] | first // $f.line)})' <<<"$8" 2>/dev/null) || fs='[]'
  attempt "$1" "$(jq -cn --arg c "$2" --argjson r "$4" --arg a "$7" --arg o "review $5 said $6" --argjson f "${fs:-[]}" --arg d "$3.rounds/$4.diff" \
    '{card: $c, round: $r, kind: "fix", approach: $a, outcome: $o, findings: $f, diff: $d}')"
}
# The failing cases of <failures json> (testfails(), lib/testrun.sh, or null), one a line: `<file>: <case>`, or
# `<file>` alone for a failed file that names no case. Each caller cuts or cleans the lines as it needs
# (attemptstests(), tfixbefore() in lib/failat.sh).
failcaselines() { # [<failures json>]
  jq -r '.files | arrays | .[] | objects | (.file // "" | tostring) as $f | select($f != "")
    | if (.cases | arrays // []) == [] then $f else .cases[] | objects | "\($f): \(.name // "" | tostring)" end' <<<"${1:-null}" 2>/dev/null
}
# The failing cases of <worktree>'s last test run (<failures json> of testfails(), or null), one a line, then the last
# 40 lines of its output (<worktree>.test), together within the 2000 characters of a line's tests.
attemptstests() { # <worktree> [<failures json>]
  local n t m
  n=$(failcaselines "${2:-null}" | sed 's/^/- /') || n=''; n=${n:0:500}
  t=$(tail -n 40 "$1.test" 2>/dev/null | tr -d '\000')
  [ -z "$n" ] || n+=$'\n'
  m=$((2000 - ${#n})); [ ${#t} -le $m ] || t=${t: -m}
  printf '%s%s' "$n" "$t"
}
# The entry of the failed Test step <round> of <card> (its count of them: the fix round it goes to, or, after the
# last fix round, the failure that blocks it): the reply of the session whose change failed, the run's exit and its
# failures.
testattempt() { # <key> <card> <worktree> <round> <exit> [<failures json>]
  attempt "$1" "$(jq -cn --arg c "$2" --argjson r "$4" --arg a "$(lastreply "$3.out")" --arg o "the changed tests failed (exit $5)" --arg t "$(attemptstests "$3" "${6:-null}")" \
    '{card: $c, round: $r, kind: "testfix", approach: $a, outcome: $o, tests: $t}')"
}
# The signature of a failed Test-step run of <worktree> (#2936), one JSON line: the worktree's commit (base), main's
# commit, the staged tree (as tfixseen() reads it, lib/failat.sh) and its failures (<failures json> of testfails()): each
# file's name, fail, output and cases (name, line, expected, actual), and notRun, with the worktree's path, a case's
# time (`(12ms)`) and a Python unittest run's time (`Ran 3 tests in 0.003s` reads `Ran 3 tests`) taken out. No signature (fails) for a run whose failures it does not fully read: no failed file, a file
# with no name, or a failure of the host or of time (host, timeout, stopped, ownLimit), which a run again may not repeat.
testsig() { # <worktree> [<failures json>]
  local b m tr f
  f=$(jq -c --arg w "$1/" 'select(type == "object" and (.host // []) == [] and .timeout == null and (.stopped // []) == [] and (.ownLimit // []) == [])
    | {files: [.files | arrays | .[] | objects | {file: (.file // ""), fail: (.fail // ""), output: (.output // ""),
        cases: [(.cases | arrays // [])[] | objects | {name, line, expected, actual}]}], notRun: (.notRun // [])}
    | select(.files != [] and all(.files[]; .file | type == "string" and . != ""))
    | walk(if type == "string" then split($w) | join("") | gsub("\\s*\\(\\s*[0-9]+(\\.[0-9]+)?\\s*m?s\\)"; "") | gsub("(?<r>\\bRan [0-9]+ tests?) in [0-9]+(\\.[0-9]+)?s\\b"; "\(.r)") else . end)' <<<"${2:-null}" 2>/dev/null) && [ -n "$f" ] || return 1
  b=$(git -C "$1" rev-parse -q --verify 'HEAD^{commit}' 2>/dev/null) && m=$(git rev-parse -q --verify "refs/heads/$BRANCH^{commit}" 2>/dev/null) \
    && cardgit "$1" add -A && tr=$(cardgit "$1" write-tree) && [ -n "$tr" ] || return 1
  jq -cn --arg b "$b" --arg m "$m" --arg t "$tr" --argjson f "$f" '{base: $b, main: $m, tree: $t, fails: $f}'
}
# Keeps the signature of the failed run of <worktree> that goes to a test-fix round (cardfailed(), lib/cardland.sh) in
# <worktree>.testsigs, one a line. Fails, keeping nothing, when the run has none (testsig()).
testsigkeep() { # <worktree> [<failures json>]
  local s; s=$(testsig "$1" "${2:-}") && printf '%s\n' "$s" >> "$1.testsigs"
}
# Whether the failed run of <worktree> repeats a run kept before a test-fix round of the card: its signature (testsig())
# is a line of <worktree>.testsigs, and no verdict of it (<verdicts json>, mainred.sh verdicts()) is flaky. Read by
# testroute() (lib/mainred.sh): a new base, a moved main, a new staged tree or other failures go to the fix round.
testsigseen() { # <worktree> [<failures json>] [<verdicts json>]
  local s
  [ -s "$1.testsigs" ] && ! jq -e 'any(.verdicts[]?; .verdict == "flaky")' <<<"${3:-null}" >/dev/null 2>&1 && s=$(testsig "$1" "${2:-}") || return 1
  jq -en --argjson s "$s" 'any(inputs; . == $s)' "$1.testsigs" >/dev/null 2>&1
}
# Prints the block reason's words for such a run (cardfailed(), hiddenfailed()), after "the changed tests failed again "
# (or "a hidden test failed again "), naming the fix rounds ($1) when positive. Kept on one line (rerunkept.test.sh).
testrepeatwhy() { printf '%s%s' 'the same way as before an earlier test-fix round: on the same base commit and main, with the same staged tree and the same failing cases and output, so another round would see the same failure' "$([[ ${1:-} =~ ^[1-9][0-9]*$ ]] && printf ', after %s fix round%s' "$1" "$([ "$1" = 1 ] || echo s)" || :)"; }
# The entry of a block of <card>, before its evidence moves: the reason's first line, the last session's reply and the
# last test run's failing cases (testfails(), lib/testrun.sh, which reads them from <worktree>.testlog) and the end of
# its output, when there are any; its round the fix sessions it ran (card()'s fixed, 0 outside it).
blockattempt() { # <key> <card> <worktree> <reason>
  local tf=null
  [ ! -s "$3.test" ] || tf=$(testfails "$3.test" 1 2>/dev/null) || tf=null
  attempt "$1" "$(jq -cn --arg c "$2" --argjson r "${fixed:-0}" --arg a "$(lastreply "$3.out")" --arg o "${4%%$'\n'*}" --arg t "$(attemptstests "$3" "${tf:-null}")" \
    '{card: $c, round: $r, kind: "block", approach: $a, outcome: $o, tests: $t}')"
}
# The line `retry --fresh` adds (kind fresh): the record stays, and names where the kept work of each of <cards> (one a
# line) went in <folder> (under the state folder's kept-dropped), so the next card reads both.
freshattempt() { # <key> <folder> <cards>
  local c w=''
  while IFS= read -r c; do [ -n "$c" ] && { [ -e "$2/$c" ] || [ -e "$2/$c.review" ]; } && w+=${w:+, }${2#"$ST"/}/$c; done <<<"$3"
  [ -n "$w" ] || return 0
  attempt "$1" "$(jq -cn --arg c "$(tail -n 1 <<<"$3")" --arg o "retry --fresh moved the kept work to $w; this record stays" \
    '{card: $c, kind: "fresh", outcome: $o}')"
}
# The line a follow-up's body gets for the record of its parent <card> (of <issue json>): how many fix rounds it holds
# and the last approach, led by a newline; in a public repository (<mode>, privmode()), masked as the finding is
# (privmask(), lib/issues.sh), or left out when the check cannot be made. Nothing when the record has no line.
fuattempts() { # <card> <issue json> <parent as the body names it> <privacy mode>
  local r l
  r=$(attemptlines "$(attemptkey "$(jq -r '.number // 0' <<<"$2" 2>/dev/null)" "$1")") && [ -n "$r" ] || return 0
  l=$(jq -Rrs --arg p "$3" '[split("\n")[] | fromjson? | objects] | select(. != [])
    | "Earlier attempts: \(map(select(.kind == "fix")) | length) fix rounds on \($p); last approach: \(map(.approach | select(. != "")) | last // "none recorded" | gsub("\\s+"; " "))"' <<<"$r" 2>/dev/null) && [ -n "$l" ] || return 0
  [ "$4" != public ] || l=$(privmask "$l") || return 0
  printf '\n%s' "$l"
}
