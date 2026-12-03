#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the pattern scan (lib/patternscan.sh): `testaction pattern-scan [<flag> <value>]...` checks each flag
# before anything starts, runs one session on the dossier of tools/commitaudit.py, keeps the PATTERN lines and CARD
# blocks its text gives in its record and its patterns in $TESTACTS/patterns.json; `testaction pattern-scan stop <id>`
# stops a scan alone; `pattern-scan file <id>` files its cards and `pattern-scan dismiss` sets a pattern dismissed; a
# scan measures the landed patterns since their landing. The model's text is a stub's (no real call).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testaction.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/wait.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Bugs caught: a flag that does not read let through, so a session starts on a range the owner did not ask for (a
# --diff that git would take as an option, a --since of 0 or 10,000 days or of a branch (by name, by ref, or named as
# hex), an --area outside the repository, a --model
# of a CLI the test actions do not run read-only or an effort it does not take; an empty value of any flag, which
# started a scan of the whole history, and an empty value given first, which let the same flag through twice), or a
# refused ask that still made a record. And the edges each flag takes refused. Each call is `testaction pattern-scan`
# as the command makes it (testaction()), with no Tests seat set: a flag is refused before any seat is read, an ask
# with no --model is refused for the seat, and one with --model needs no seat (it was refused for the missing seat).
t_psflags() {
  setup '[]'; local out
  mkdir -p "$R/tests" && echo 'echo ok' > "$R/tests/x.test.sh" && git -C "$R" add tests && git -C "$R" commit -qm 'a test file' || fail "the test file could not be committed"
  # A tag, and a branch named as hex (a SHA is looked up among the objects, never the refs).
  git -C "$R" tag v1 HEAD~1 && git -C "$R" branch abcdef0123 HEAD || fail "the tag and branch could not be made"
  # Each refused ask: exit 2, and no record. Each ask that reads: past every check, to the record's folder, which
  # cannot be made here (/dev/null/x: exit 1), so no session starts. Each refusal's why is on a "why:" line.
  fx_in '. "$SRC/lib/testdebug.sh" && . "$SRC/lib/patternscan.sh" || exit 9
    h=$(git -C "$MAIN" rev-parse HEAD)
    for a in "--diff -x" "--diff a;b" "--diff nosuch..HEAD" "--diff HEAD...HEAD" "--diff HEAD.." "--since 0d" "--since 3651d" "--since 10000d" \
      "--since nosuch" "--since -x" "--since main" "--since refs/heads/main" "--since abcdef0123" \
      "--area ../x" "--area nosuch" "--area /etc" "--area -x" "--model bogus:m:high" "--model claude:m:ultra" \
      "--model claude-m-high" "--diffs some" "--since all --diff HEAD" "--since all --since 1d" "--since" "--nope x"; do
      read -ra w <<<"$a"; testaction pattern-scan "${w[@]}" 2>&1 > /dev/null | sed "s/^/why: /"; echo "${PIPESTATUS[0]} $a"
    done
    for a in --since --area --diff --diffs --model; do testaction pattern-scan "$a" "" 2>&1 > /dev/null | sed "s/^/why: /"; echo "${PIPESTATUS[0]} $a empty"; done
    testaction pattern-scan --diff "" --diff HEAD 2>&1 > /dev/null | sed "s/^/why: /"; echo "${PIPESTATUS[0]} --diff empty, then again"
    echo "records $(ls "$TESTACTS" 2>/dev/null | grep -c .)"
    TESTACTS=/dev/null/x
    testaction pattern-scan --since all 2>&1 > /dev/null | sed "s/^/why: /"; echo "${PIPESTATUS[0]} no seat"
    testaction pattern-scan --model claude:m-other:low > /dev/null 2>&1; echo "$? no seat, --model"
    control tests claude m-tests high > /dev/null || echo "control tests was refused"
    for a in "--since 1d" "--since 3650d" "--since all" "--since $h" "--since ${h:0:10}" "--since v1" "--diff $h" "--diff $h..$h" "--area tests" "--area tests/" "--diffs none" "--model claude:m-other:low" ""; do
      read -ra w <<<"$a"; testaction pattern-scan "${w[@]}" > /dev/null 2>&1; echo "$? ${a:-no flag}"
    done
    # The record as the ask writes it, with no session (taask() prints it): each name a full SHA.
    TESTACTS='"'$T/$CASE/acts'"'; taask() { jq -c "[.since, .diffSpec, .commit]" "$TESTACTS/$1.json"; }
    for a in "--since v1" "--since ${h:0:10}" "--diff HEAD~1..HEAD" "--diff HEAD"; do read -ra w <<<"$a"; echo "pin $(testaction pattern-scan "${w[@]}" 2>&1)"; done'
  out=$(cat "$T/$CASE/run.out")
  [ "$(grep -c '^2 ' <<<"$out")" = 32 ] && grep -qx 'records 0' <<<"$out" \
    || fail "a pattern scan flag that does not read was not refused with exit 2 (a branch taken as --since), or a refused ask made a record: $out"
  grep -qx '2 no seat' <<<"$out" && grep -qF 'no Tests seat is set' <<<"$out" && grep -qx '1 no seat, --model' <<<"$out" \
    || fail "a scan with no Tests seat and no --model was not refused for the seat, or one with --model was: $out"
  [ "$(grep -c '^1 ' <<<"$out")" = 14 ] || fail "a pattern scan flag at an edge it takes was refused (exit 1 is past the checks): $out"
  # Bug caught: a tag, a short SHA or a --diff name kept as given, so a scan that waits in the queue reads where the
  # name points when it starts, not at the ask.
  local h h0; h=$(git -C "$R" rev-parse HEAD) h0=$(git -C "$R" rev-parse HEAD~1)
  [ "$(grep '^pin ' <<<"$out")" = "pin [\"$h0\",null,\"$h\"]
pin [\"$h\",null,\"$h\"]
pin [null,\"$h0..$h\",\"$h\"]
pin [null,\"$h\",\"$h\"]" ] || fail "an ask did not keep --since or --diff as the full SHA each names: $(grep '^pin ' <<<"$out")"
  grep -qF -- '--since <N>d takes N from 1 to 3650, not "0d"' <<<"$out" && grep -qF 'a pattern scan runs on claude, codex, opencode or antigravity, not bogus' <<<"$out" \
    && [ "$(grep -c -- '^why: conveyor: --[a-z]* has no value' <<<"$out")" = 6 ] || fail "a refusal does not say why: $out"
}

# The text of a scan: 8 patterns (each of the 6 tiers, and two of card-core.md, one in other case) and 6 bad ones;
# one card a tier, each kept; and one card of each kind psparse() refuses. Each refused line is kept in PSWANT as
# "<line> <why>", by its place in the text as it is made. The range is $PSA, $PSB and $PSC; $PSD1 and $PSD2 share
# their first 8 characters.
PSA=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa PSB=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb PSC=cccccccccccccccccccccccccccccccccccccccc
PSD1=dddddddd1ddddddddddddddddddddddddddddddd PSD2=dddddddd2ddddddddddddddddddddddddddddddd
PSWHY='PATTERN does not read as PATTERN: <id> | <tier> | <severity> | <target> | <signature> | <per week> | <summary>'
pstext() { # <text file>: writes it, and PSWANT
  local a=() l H=/home # the home path is put together here, so this file holds none itself
  add() { l=$((${#a[@]} + 1)); a+=("$@"); }
  PSWANT=()
  add 'The patterns:' \
    'PATTERN: lint-fsync | LINT | P1 | .conveyor/lint-traps.sh | raw-fsync | 0.5 | raw fsync calls come back' \
    '- PATTERN: `area-lock` | AREA-RULE | P2 | conveyor/lib/claim.sh | lock-race | 1 | a lock read before it is held' \
    'PATTERN: brief-quote | BRIEF-HINT | P2 | conveyor/lib/prompts.sh | none | 2 | paths not quoted' \
    'PATTERN: inv-atomic | TEST-INVARIANT | P1 | conveyor/tests/records.test.sh | none | 0.25 | a record written in place' \
    'PATTERN: refactor-jq | REFACTOR | P3 | conveyor/lib/records.sh | none | 1.5 | one jq filter copied' \
    'PATTERN: audit-rule | RULE-AUDIT | P2 | conveyor/rules/ste80.md | none | 3 | a rule no card follows' \
    'PATTERN: core-add | BRIEF-HINT | P2 | conveyor/rules/card-core.md | none | 1 | a rule to add to the core' \
    'PATTERN: core-case | BRIEF-HINT | P2 | conveyor/rules/CARD-CORE.md | none | 1 | the core in other case'
  add 'PATTERN: bad-tier | NOPE | P1 | a.sh | none | 1 | x'; PSWANT+=("$l PATTERN bad-tier has the tier NOPE, not one of LINT, AREA-RULE, BRIEF-HINT, TEST-INVARIANT, REFACTOR, RULE-AUDIT")
  add 'PATTERN: short | LINT | P1 | a.sh'; PSWANT+=("$l $PSWHY")
  add 'PATTERN: sig-typo | LINT | P1 | a.sh | raw-fsyn | 1 | x'; PSWANT+=("$l PATTERN sig-typo has the signature raw-fsyn, which no diff signature of the dossier gives")
  add 'PATTERN: lint-fsync | LINT | P1 | a.sh | none | 1 | x'; PSWANT+=("$l a second PATTERN lint-fsync")
  add 'PATTERN: up-path | LINT | P1 | ../a.sh | none | 1 | x'; PSWANT+=("$l PATTERN up-path has the target ../a.sh, not a path in the repository")
  # The core rules by a second spelling (its card was kept at the cap), and a field too many (kept, summary and all).
  add 'PATTERN: core-slash | BRIEF-HINT | P2 | conveyor//rules/card-core.md | none | 1 | x'; PSWANT+=("$l PATTERN core-slash has the target conveyor//rules/card-core.md, not a path in the repository")
  add 'PATTERN: extra | LINT | P2 | conveyor/lib/claim.sh | none | 1 | missing lock | extra field'; PSWANT+=("$l $PSWHY")
  for p in lint-fsync area-lock brief-quote inv-atomic refactor-jq audit-rule; do
    add "CARD: Stop $p" "FOR: $p" "PROOF: ${PSA:0:7}, ${PSB:0:12}" "Make $p hold." '' '## Done when' "- $p holds" 'END CARD'
  done
  add 'CARD: Open' 'FOR: lint-fsync' "PROOF: $PSA $PSB" 'x'; PSWANT+=("$l CARD 7 has no END CARD line")
  add 'CARD: No Done when' 'FOR: lint-fsync' "PROOF: $PSA, $PSB" 'no section' 'END CARD'; PSWANT+=("$l CARD 8 has no ## Done when section with an item")
  add 'CARD: Ask a person' 'FOR: lint-fsync' "PROOF: $PSA, $PSB" 'Ask someone@example.com.' '## Done when' '- asked' 'END CARD'; PSWANT+=("$l CARD 9 names a person, an email, a link or a handle")
  add 'CARD: One proof' 'FOR: lint-fsync'; add "PROOF: $PSA"; PSWANT+=("$l CARD 10 cites 1 commit of the scanned range in PROOF, fewer than 2"); add 'x' '## Done when' '- x' 'END CARD'
  add 'CARD: Out of range' 'FOR: lint-fsync'; add "PROOF: eeeeeee, ${PSD1:0:8}, $PSA"; PSWANT+=("$l CARD 11 cites 1 commit of the scanned range in PROOF, fewer than 2"); add 'x' '## Done when' '- x' 'END CARD'
  add 'CARD: Grow the core' 'FOR: core-add' "PROOF: $PSA, $PSC" 'Add a rule.' '## Done when' '- added' 'END CARD'; PSWANT+=("$l CARD 12 adds to conveyor/rules/card-core.md, which has 1600 words: 1600 or more")
  add 'CARD: No pattern' 'FOR: nope' "PROOF: $PSA, $PSC" 'x' '## Done when' '- x' 'END CARD'; PSWANT+=("$l CARD 13 is for the pattern nope, which no PATTERN line that was kept gives")
  add 'CARD: Bad proof' 'FOR: lint-fsync'; add 'PROOF: HEAD, HEAD~1'; PSWANT+=("$l CARD 14: PROOF is not commit SHAs or self-heal ids, comma-separated"); add 'x' '## Done when' '- x' 'END CARD'
  add 'END CARD'; PSWANT+=("$l END CARD is outside a CARD block")
  add 'CARD: Home path' 'FOR: lint-fsync' "PROOF: $PSA, $PSB" "Read $H/someone/project/config." '## Done when' '- read' 'END CARD'; PSWANT+=("$l CARD 15 holds a home path, which the privacy check refuses")
  add 'CARD: Grow the core again' 'FOR: core-case' "PROOF: $PSA, $PSC" 'Add a rule.' '## Done when' '- added' 'END CARD'; PSWANT+=("$l CARD 16 adds to conveyor/rules/card-core.md, which has 1600 words: 1600 or more")
  printf '%s\n' "${a[@]}" > "$1"
}
# The record, dossier and range of a scan <id> in $TESTACTS: <mode> and <diffSpec> of the record, <words> of card-core.md.
psfix() { # <id> <mode> <diffSpec or null> <words or null>
  jq -cn --arg id "$1" --arg m "$2" --argjson d "$3" '{id: $id, action: "pattern-scan", mode: $m, diffSpec: $d, area: null}' > "$TESTACTS/$1.json"
  jq -cn --argjson w "$4" '{headSha: null, defenses: {cardCoreWords: $w}, diffSignatures: [{id: "raw-fsync"}, {id: "lock-race"}]}' > "$TESTACTS/$1.facts"
  printf '%s\n' "$PSA" "$PSB" "$PSC" "$PSD1" "$PSD2" > "$TESTACTS/$1.shas"
}
# psparse() as tarun() calls it at a scan's end (psend()), in the engine as commands/testaction.sh loads it (its
# privacy check, privwords(), and pitfallnamed() read the host's terms and main's authors): for each "<text> <id>" of
# its arguments, the proposals in $T/$CASE/<id>.out, or a "failed" line in run.out. One engine for every call.
psread() { # <text file>:<id>...
  fx_in ". '$SRC/lib/patternscan.sh' || exit 9; TESTACTS='$TESTACTS'
    for x in $*; do psparse \"\${x%%:*}\" \"\$(cat \"\$TESTACTS/\${x#*:}.json\")\" > '$T/$CASE/'\"\${x#*:}.out\" || echo \"psparse \$x failed\"; done"
  [ ! -s "$T/$CASE/run.out" ] || fail "psparse failed: $(cat "$T/$CASE/run.out")"
}

# Bugs caught: a PATTERN or CARD of a tier lost, or its fields mixed; a card kept with no END CARD, no Done-when item
# (which gh_write() refuses to file), a person's email, a home path (which the privacy check refuses), too few commits
# of the range in PROOF (a SHA out of the range, or one prefix of two commits, counted), a FOR of no kept pattern, a
# PROOF that is no SHAs, or an addition to card-core.md at its 1600-word cap, by its path in any case; a pattern kept
# with a tier of none of the six, missing fields, a field too many, a second id, a path out of the repository or a
# second spelling of a path (//); any of these left out with no line or the wrong line in skipped. And a signature
# the dossier's diffSignatures does not give (raw-fsyn for raw-fsync) kept, so its landed pattern waited for ever for a
# rate no scan measures; or a signature after the dossier's first refused (area-lock's lock-race, its second entry).
t_psparse() {
  setup '[]'; local d=$T/$CASE TESTACTS=$T/$CASE/acts out want
  mkdir -p "$TESTACTS" || fail "no test actions' folder"
  pstext "$d/scan.txt"; : > "$d/empty.txt"
  psfix 0000000000a1 history null 1600; psfix 0000000000a2 history null 1599; psfix 0000000000a3 history null null
  echo '{"headSha": null, "defenses": {"cardCoreWords": null}}' > "$TESTACTS/0000000000a3.facts" # a3: a dossier with no diffSignatures
  psfix 0000000000a4 diff "\"$PSA\"" 1600; psfix 0000000000a5 diff "\"$PSA..$PSB\"" 1600
  # A range with no list (.shas gone) keeps no card: e1 is a1 with no list.
  psfix 0000000000e1 history null 1600; rm -f "$TESTACTS/0000000000e1.shas"; cp "$TESTACTS/0000000000a1.json" "$TESTACTS/0000000000e2.json"
  psread "$d/scan.txt:0000000000a1" "$d/scan.txt:0000000000a2" "$d/scan.txt:0000000000a3" "$d/scan.txt:0000000000a4" \
    "$d/scan.txt:0000000000a5" "$d/scan.txt:0000000000e1" "$d/empty.txt:0000000000e2"
  out=$(cat "$d/0000000000a1.out")
  [ "$(jq -c '[.patterns[] | [.id, .tier, .severity, .target, .signature, .baselinePerWeek]]' <<<"$out")" = '[["lint-fsync","LINT","P1",".conveyor/lint-traps.sh","raw-fsync",0.5],["area-lock","AREA-RULE","P2","conveyor/lib/claim.sh","lock-race",1],["brief-quote","BRIEF-HINT","P2","conveyor/lib/prompts.sh",null,2],["inv-atomic","TEST-INVARIANT","P1","conveyor/tests/records.test.sh",null,0.25],["refactor-jq","REFACTOR","P3","conveyor/lib/records.sh",null,1.5],["audit-rule","RULE-AUDIT","P2","conveyor/rules/ste80.md",null,3],["core-add","BRIEF-HINT","P2","conveyor/rules/card-core.md",null,1],["core-case","BRIEF-HINT","P2","conveyor/rules/CARD-CORE.md",null,1]]' ] \
    || fail "the patterns of $d/scan.txt are not its 8 that read, one of each tier, with their fields: $(jq -c .patterns <<<"$out")"
  [ "$(jq -r '[.cards[] | . as $c | [.n, .tier, .pattern, .proof == [$a, $b], .body == "Make \($c.pattern) hold.\n\n## Done when\n- \($c.pattern) holds"]] | map(tojson) | join(" ")' --arg a "$PSA" --arg b "$PSB" <<<"$out")" \
    = '[1,"LINT","lint-fsync",true,true] [2,"AREA-RULE","area-lock",true,true] [3,"BRIEF-HINT","brief-quote",true,true] [4,"TEST-INVARIANT","inv-atomic",true,true] [5,"REFACTOR","refactor-jq",true,true] [6,"RULE-AUDIT","audit-rule",true,true]' ] \
    || fail "the cards of $d/scan.txt are not its 6 of the 6 tiers, each with the whole SHAs of its PROOF and its text: $(jq -c .cards <<<"$out")"
  want=$(printf '%s\n' "${PSWANT[@]}" | sort -n)
  [ "$(jq -r '.skipped[] | "\(.line) \(.why)"' <<<"$out")" = "$want" ] \
    || fail "the skipped lines of $d/scan.txt are not each refused line with its line and why: $(jq -c .skipped <<<"$out"); want: $want"
  # The cap of card-core.md: at 1599 words a card that adds to it, by either spelling, is kept; with no count in the
  # dossier it is not.
  out=$(jq -c '[.cards[] | select(.pattern | startswith("core-")) | .n]' "$d/0000000000a2.out")
  [ "$out" = '[12,16]' ] || fail "a card that adds to card-core.md at 1599 words was not kept: $out"
  out=$(jq -r '.skipped[] | select(.why | startswith("CARD 12")) | .why' "$d/0000000000a3.out")
  [ "$out" = 'CARD 12 adds to conveyor/rules/card-core.md, which has an unknown number of words: 1600 or more' ] || fail "a card that adds to card-core.md was kept with no word count in the dossier: $out"
  out=$(jq -r '.skipped[] | select(.why | startswith("PATTERN lint-fsync")) | .why' "$d/0000000000a3.out")
  [ "$out" = 'PATTERN lint-fsync has the signature raw-fsync, which no diff signature of the dossier gives' ] || fail "a signature was kept from a dossier with no diffSignatures: $out"
  # A scan of one commit (--diff <sha>) takes 1 commit in PROOF; a range (--diff <base>..<head>) takes 2.
  out=$(jq -c '[.cards[] | .n]' "$d/0000000000a4.out")
  [ "$out" = '[1,2,3,4,5,6,10,11]' ] || fail "a scan of one commit did not keep the cards that cite 1 commit of it: $out"
  out=$(jq -c '[.cards[] | .n]' "$d/0000000000a5.out")
  [ "$out" = '[1,2,3,4,5,6]' ] || fail "a scan of a range kept a card that cites 1 commit of it: $out"
  # Odd data: an empty text gives nothing; a range with no list (.shas gone) keeps no card.
  [ "$(cat "$d/0000000000e2.out")" = '{"patterns":[],"cards":[],"skipped":[],"promoteHarm":[],"dropStale":[],"clusterBatches":[]}' ] || fail "the proposals of an empty text are not empty: $(cat "$d/0000000000e2.out")"
  out=$(jq -c '[(.cards | length), (.patterns | length)]' "$d/0000000000e1.out")
  [ "$out" = '[0,8]' ] || fail "a card was kept with no list of the range's commits to check its PROOF against: $out"
}

# Bugs caught: a scan that keeps more than 25 patterns or 15 cards, or that drops the ones over the limit with no line
# in skipped; a refused card counted toward the 15, so a good card after it is dropped.
t_pslimits() {
  setup '[]'; local d=$T/$CASE TESTACTS=$T/$CASE/acts out i
  mkdir -p "$TESTACTS" || fail "no test actions' folder"
  # Lines 1 to 27: the patterns; 28 to 34: card 1, refused (PROOF on line 30); from 35: cards 2 to 18, 7 lines each.
  { for i in $(seq 1 27); do echo "PATTERN: p$i | LINT | P2 | a.sh | none | 1 | pattern $i"; done
    printf '%s\n' 'CARD: Refused' 'FOR: p1' "PROOF: $PSA" 'x' '## Done when' '- x' 'END CARD'
    for i in $(seq 1 17); do printf '%s\n' "CARD: Card $i" "FOR: p$i" "PROOF: $PSA, $PSB" 'x' '## Done when' "- card $i" 'END CARD'; done; } > "$d/many.txt"
  psfix 0000000000b1 history null 0
  psread "$d/many.txt:0000000000b1"
  out=$(jq -c '[(.patterns | length), .patterns[-1].id, ([.cards[].n] | tostring), .skipped]' "$d/0000000000b1.out")
  [ "$out" = '[25,"p25","[2,3,4,5,6,7,8,9,10,11,12,13,14,15,16]",[{"line":26,"why":"PATTERN p26 is over the limit of 25 patterns a scan"},{"line":27,"why":"PATTERN p27 is over the limit of 25 patterns a scan"},{"line":30,"why":"CARD 1 cites 1 commit of the scanned range in PROOF, fewer than 2"},{"line":140,"why":"CARD 17 is over the limit of 15 cards a scan"},{"line":147,"why":"CARD 18 is over the limit of 15 cards a scan"}]]' ] \
    || fail "the scan of $d/many.txt does not keep the first 25 patterns and the first 15 cards that read, each other one named in skipped: $out"
}

# Bugs caught: --source not checked, not kept or not defaulted (a --diff scan that reads the self-heals unasked); a
# dossier made with no --state, so a scan reads no self-heal; a prompt with no escalation radar; a PROOF id or a
# PROMOTE-HARM, DROP-STALE or CLUSTER-BATCH line kept with an id the dossier does not give (an invented one), a bad
# severity or kind, or over 25 ids; a landed pattern's heal rates not measured on the files of the self-heals its cards
# cite (other files, and heals out of the weeks around its landing, counted), or not kept in the store; a landed list
# with a bad heal id taken; a scan that changes the self-heals lists. One scan: dossier, text, store (psfacts(), psparse(), psstore()).
t_psheals() {
  setup '[]'; local st=$ST/testactions d=$T/$CASE id=0000000000c1 l at f=conveyor/x.sh hf=h0000000000ff out sum
  mkdir -p "$st" || fail "no test actions' folder"
  l=$(git -C "$R" rev-parse HEAD) && git -C "$R" commit -q --allow-empty -m 'one more' && at=$(git -C "$R" log -1 --format=%ct "$l") || fail "main's commit"
  hl() { jq -cn --arg id "$1" --argjson t "$(($2 + at))" --arg e "$3" --arg f "$4" --argjson x "${6:-{\}}" '{id: $id, time: ($t | todate), area: "engine", finding: $f, effect: $e} + $x' >> "$ST/$5"; }
  # Landed at $at: before it h1 and the dropped h4 on $f; after it h2; h3 on another file; h5 ten days before.
  hl h000000000001 -3600 harm "[P1] $f:3 leaks a temp file" selfheals.jsonl; hl h000000000002 3600 self-heals "[P3] $f:4 a wrong comment" selfheals.jsonl
  hl h000000000003 -7200 self-heals "[P3] other/y.sh:1 a wrong comment" selfheals.jsonl; hl h000000000005 -864000 self-heals "[P3] $f:6 docs" selfheals.jsonl
  hl h000000000004 -1800 harm "[P2] $f:5 a lock race" healsdropped.jsonl '{"dropped": {"why": "harm"}}'
  sum=$(cat "$ST/selfheals.jsonl" "$ST/healsdropped.jsonl" | cksum)
  jq -cn --arg l "$l" '{watermarkSha: null, lastScanId: null, lastScanAt: null, patterns: [{id: "old-leak", status: "landed", landedSha: $l, signature: null, area: null, healIds: ["h000000000001"]}]}' > "$st/patterns.json"
  jq -cn --arg id "$id" --arg h "$(git -C "$R" rev-parse HEAD)" '{id: $id, action: "pattern-scan", mode: "history", since: "all", area: null, diffSpec: null, diffs: "none", commit: $h, source: "selfheals"}' > "$st/$id.json"
  { printf '%s\n' 'PATTERN: heal-leak | TEST-INVARIANT | P1 | conveyor/x.sh | none | 1 | temp files leak' 'CARD: Stop leaks' 'FOR: heal-leak' 'PROOF: h000000000001, H000000000002' 'Hold it.' '## Done when' '- held' 'END CARD'
    printf '%s\n' 'CARD: Invented' 'FOR: heal-leak' "PROOF: h000000000001, $hf" 'x' '## Done when' '- x' 'END CARD' 'PROMOTE-HARM: h000000000001 | P1 | a real harm' "PROMOTE-HARM: $hf | P1 | invented" \
      'PROMOTE-HARM: h000000000002 | P5 | x' 'DROP-STALE: h000000000003 | line-gone | the line is gone' 'DROP-STALE: h000000000003 | stale | x' \
      'CLUSTER-BATCH: leaks | multi | 3 | h000000000001, h000000000002 | temp files' "CLUSTER-BATCH: inv | engine | 2 | h000000000001, $hf | x"
    echo "CLUSTER-BATCH: big | multi | 26 | $(printf 'h000000000001,%.0s' {1..25})h000000000001 | x"; } > "$d/scan.txt"
  fx_in ". \"\$SRC/lib/patternscan.sh\" || exit 9; TALOCK=200 r=\$(cat '$st/$id.json'); psfacts $id || exit 3; printf '%s' \"\$p\" > '$d/prompt'
    psparse '$d/scan.txt' \"\$r\" > '$d/hv' && psstore \"\$r\" \"\$(cat '$d/hv')\" || exit 4"
  [ "$RC" = 0 ] || fail "the scan of the self-heals failed ($RC): $(cat "$T/$CASE/run.out" "$st/$id.err" 2>/dev/null)"
  [ "$(cat "$ST/selfheals.jsonl" "$ST/healsdropped.jsonl" | cksum)" = "$sum" ] || fail "the scan changed the self-heals lists"
  out=$(jq -c .selfHeals.escalationRadar "$st/$id.facts")
  [ "$(jq .count <<<"$out")" = 1 ] && grep -qF "selfHeals.escalationRadar): $out" "$d/prompt" && grep -qF 'PROMOTE-HARM: <self-heal id>' "$d/prompt" || fail "the prompt has no self-heal triage form or escalation radar: $out"
  [ "$(jq -c '[.promoteHarm, .dropStale, .clusterBatches, [.cards[].proof], [.patterns[].healIds]]' "$d/hv")" = '[[{"id":"h000000000001","severity":"P1","reason":"a real harm"}],[{"id":"h000000000003","kind":"line-gone","reason":"the line is gone"}],[{"id":"leaks","area":"multi","count":3,"ids":["h000000000001","h000000000002"],"cause":"temp files"}],[["h000000000001","h000000000002"]],[["h000000000001","h000000000002"]]]' ] \
    || fail "the self-heal triage lines or the PROOF self-heal ids of $d/scan.txt were not kept: $(cat "$d/hv")"
  [ "$(jq -r '.skipped[] | "\(.line) \(.why)"' "$d/hv")" = "11 CARD 2 cites \"$hf\" in PROOF, not a self-heal id that the dossier gives
17 PROMOTE-HARM cites \"$hf\", not a self-heal id that the dossier gives
18 PROMOTE-HARM h000000000002 has the severity P5, not P0 to P3
20 DROP-STALE h000000000003 has the kind stale, not missing-file, line-gone or duplicate
22 CLUSTER-BATCH inv cites \"$hf\", not a self-heal id that the dossier gives
23 CLUSTER-BATCH big has 26 self-heal ids, over the limit of 25" ] || fail "an invented self-heal id or a bad triage line was not skipped with its line: $(jq -c .skipped "$d/hv")"
  # 2 heals on $f in the week before landing (h1, the dropped h4) and 1 after (h2): not h3 (another file) nor h5.
  [ "$(jq -c 'def n: if type == "number" then . + 0 else . end; [.patterns[] | [.id, (.baselineHealsPerWeek | n), (.afterHealsPerWeek | n), .healIds]]' "$st/patterns.json")" = '[["old-leak",2,1,["h000000000001"]],["heal-leak",null,null,["h000000000001","h000000000002"]]]' ] \
    || fail "the store does not keep the heal rates of the landed pattern, or the healIds of the new one: $(cat "$st/patterns.json")"
  echo "[{\"id\": \"p\", \"landedSha\": \"$l\", \"signature\": null, \"area\": null, \"healIds\": [\"x1\"]}]" > "$d/landed"
  out=$(python3 "$SRC/tools/commitaudit.py" --repo "$R" --since all --diffs none --landed "$d/landed" --out "$d/x" 2>&1); [ $? = 1 ] && grep -qF "entry 1: healIds ['x1'] is not a list of self-heal ids" <<<"$out" || fail "commitaudit.py took a landed entry with a bad heal id: $out"
  fx_in '. "$SRC/lib/testdebug.sh" && . "$SRC/lib/patternscan.sh" || exit 9; control tests claude m-tests high > /dev/null; taask() { jq -r .source "$TESTACTS/$1.json"; }
    for a in "" "--diff HEAD" "--diff HEAD --source both" "--source selfheals" "--source commits" "--source all"; do read -ra w <<<"$a"; x=$(testaction pattern-scan "${w[@]}" 2>&1); echo "$? $x [$a]"; done'
  [ "$(cat "$T/$CASE/run.out")" = '0 both []
0 commits [--diff HEAD]
0 both [--diff HEAD --source both]
0 selfheals [--source selfheals]
0 commits [--source commits]
2 conveyor: --source is commits, selfheals or both, not "all"; no session started [--source all]' ] || fail "--source was not checked, kept or given its default: $(cat "$T/$CASE/run.out")"
}

# Bugs caught: a scan that does not run commitaudit.py's dossier, reads its range with no record of the commits for
# PROOF, does not keep its proposals in its record, or keeps its patterns nowhere; the runner's store read before the
# store's lock, so a status written while the scan ended (a pattern filed) is set back to proposed; a later scan with
# no --since that reads the whole history again in place of the commits after the watermark; a scan that waits in the
# queue while main moves on, whose dossier reads main as it is when it starts, not the commit of its ask that its
# read-only copy holds; a --model that is not used, or that changes the Tests seat for later scans. It runs the real
# session in the background, as a suite plan's, and waits for its record to end (wait_until): what is checked is the
# record, dossier, store and prompt the queued runner writes.
t_pssession() {
  tasetup; local id id2 out h hm h2 a b lock pid i sl=() st=$ST/testactions
  loop control tests claude m-tests high > /dev/null || fail "control tests was refused"
  h=$(git -C "$R" rev-parse HEAD) a=$(git -C "$R" rev-list --no-merges --max-count=1 HEAD) b=$(git -C "$R" rev-list --no-merges --skip=1 --max-count=1 HEAD)
  [ -n "$b" ] || fail "the fixture's main has fewer than 2 commits that are not merges"
  # Bug (self-heals list): the runner's record dropped the triage lines psparse() kept (promoteHarm, dropStale,
  # clusterBatches). One open P1 harm entry of the self-heals list, which the dossier gives, and a line of each kind on it.
  jq -cn --argjson t "$(git -C "$R" log -1 --format=%ct HEAD)" '{id: "h000000000001", time: ($t - 3600 | todate), area: "engine",
    finding: "[P1] conveyor/x.sh:3 leaks a temp file", effect: "harm"}' > "$ST/selfheals.jsonl" || fail "the self-heals list could not be written"
  printf '%s\n' 'PATTERN: lint-fsync | LINT | P1 | .conveyor/lint-traps.sh | none | 1 | raw fsync calls come back' \
    'CARD: Lint raw fsync' 'FOR: lint-fsync' "PROOF: ${a:0:10}, $b" 'Add a lint rule.' '## Done when' '- the lint fails a raw fsync' 'END CARD' \
    'PROMOTE-HARM: h000000000001 | P1 | a real harm' 'DROP-STALE: h000000000001 | line-gone | the line is gone' 'CLUSTER-BATCH: leaks | engine | 1 | h000000000001 | temp files' > "$STUB/ta-last"
  # The store holds the scan's pattern as proposed. The session waits on $STUB/ta-go (tasetup).
  mkdir -p "$st" && jq -cn '{watermarkSha: null, lastScanId: null, lastScanAt: null, patterns: [{id: "lint-fsync", status: "proposed"}]}' > "$st/patterns.json" || fail "the store could not be written"
  id=$(loop testaction pattern-scan --since all 2>&1) && [[ $id =~ ^[0-9a-f]{12}$ ]] || fail "testaction pattern-scan --since all did not start: $id"
  pid=$(tarec "$id" '.pid | numbers') && [ -n "$pid" ] || fail "the scan $id has no runner: $(cat "$st/$id.json")"
  # The store's lock held here, then the session let end: the runner's psstore() waits on the lock (a flock under the
  # runner), the store is changed as a filing changes it, and the lock let go. Polled (wait_until) for that flock: no
  # event marks the wait.
  { exec {lock}>>"$st/patterns.lock"; } && flock "$lock" || fail "the store's lock could not be held"
  : > "$STUB/ta-go"
  wait_until "ps -eo pid=,ppid=,comm= | awk -v r=$pid '{u[\$1] = \$2; c[\$1] = \$3} END {for (x in c) if (c[x] ~ /(^|\\/)flock\$/) {y = x; while ((y in u) && y != r && y > 1) y = u[y]; if (y == r) exit 0}; exit 1}'" "cat '$st/$id.err'" \
    || { exec {lock}>&-; fail "the scan's runner did not wait on the store's lock"; }
  jq -c '.patterns[0] += {status: "filed", filedIssue: 7}' "$st/patterns.json" > "$st/patterns.json.t" && mv "$st/patterns.json.t" "$st/patterns.json"
  exec {lock}>&-
  wait_until "[ \"\$(tarec $id .state)\" = done ]" "cat '$st/$id.json' '$st/$id.err'" || fail "the pattern scan $id did not end done"
  out=$(tarec "$id" '[.action, .file, .mode, .since, .area, .diffSpec, .diffs, .cli, .model, .effort, [.patterns[].id], [.cards[] | [.n, .tier, (.proof | length)]], .skipped, .source, .promoteHarm, .dropStale, .clusterBatches] | tojson')
  [ "$out" = '["pattern-scan",null,"history","all",null,null,"hotspots","claude","m-tests","high",["lint-fsync"],[[1,"LINT",2]],[],"both",[{"id":"h000000000001","severity":"P1","reason":"a real harm"}],[{"id":"h000000000001","kind":"line-gone","reason":"the line is gone"}],[{"id":"leaks","area":"engine","count":1,"ids":["h000000000001"],"cause":"temp files"}]]' ] \
    || fail "the record of the pattern scan $id does not hold its flags, the Tests seat and the proposals of its text, its triage lines too: $(cat "$st/$id.json")"
  # The session's tries (the stub's, helpers/testaction.sh): its file of an issue and its write in the copy of main both
  # failed. Bug caught: a scan started in a copy it may write, or with a gh that files.
  [ "$(cat "$STUB/ta-tries")" = $'gh 1\nwrite 1' ] || fail "the pattern scan $id filed an issue or wrote a file of its copy of main: $(cat "$STUB/ta-tries")"
  [ "$(jq -r .headSha "$st/$id.facts")" = "$h" ] && grep -qx "$b" "$st/$id.shas" || fail "the dossier or the range's commits of $id were not written: $(head -c 300 "$st/$id.facts")"
  grep -lF 'PATTERN: <id> | <tier>' "$STUB"/ta-prompt.* | xargs grep -qF '"headSha":"'"$h"'"' || fail "the session was not given the form of its answer and the dossier: $(cat "$STUB"/ta-prompt.*)"
  [ "$(jq -c --arg h "$h" --arg id "$id" '[.watermarkSha == $h, .lastScanId == $id, (.lastScanAt | strings | length > 0), [.patterns[] | [.id, .status, .filedIssue]]]' "$st/patterns.json")" = '[true,true,true,[["lint-fsync","filed",7]]]' ] \
    || fail "the scan $id that ended done did not keep its watermark and id in the store, or set back the status filed while it waited on the lock: $(cat "$st/patterns.json")"
  # A second scan, with no --since and a --model, asked after main moved on (hm) and queued behind 3 running actions
  # (sleep: each a running action's process, until the case kills it); a card lands (h2) before it starts. It reads
  # from the watermark (h) to the commit of its ask (hm), on the model given, and the seat stays.
  git -C "$R" commit -q --allow-empty -m 'main moves on' && hm=$(git -C "$R" rev-parse HEAD) || fail "main did not move on"
  for i in 1 2 3; do sleep 60 & sl+=($!); echo "{\"id\":\"f$i\",\"state\":\"running\",\"asked\":$i,\"pid\":$!}" > "$st/f$i.json"; done # sleep: a running action's process, until the case kills it
  id2=$(loop testaction pattern-scan --model claude:m-other:low 2>&1) && [[ $id2 =~ ^[0-9a-f]{12}$ ]] || { kill "${sl[@]}"; fail "testaction pattern-scan --model was not taken: $id2"; }
  git -C "$R" commit -q --allow-empty -m 'a card lands' && h2=$(git -C "$R" rev-parse HEAD) || { kill "${sl[@]}"; fail "main did not move on again"; }
  kill "${sl[@]}" 2>/dev/null; wait "${sl[@]}" 2>/dev/null; rm -f "$st"/f[123].json
  [ "$(tarec "$id2" '[.state, .since, .commit, .model, .effort] | tojson')" = "[\"queued\",\"$h\",\"$hm\",\"m-other\",\"low\"]" ] \
    || fail "the scan $id2 was not queued from the watermark at main's commit of its ask, on the model of --model: $(cat "$st/$id2.json")"
  # The queue starts it, as the end of a running action does (taqueue()).
  fx_in '. "$SRC/lib/patternscan.sh" || exit 9; taqueue'
  wait_until "[ \"\$(tarec $id2 .state)\" = done ]" "cat '$st/$id2.json' '$st/$id2.err'" || fail "the pattern scan $id2 did not end done"
  [ "$(jq -c '[.headSha, .range]' "$st/$id2.facts")" = "[\"$hm\",\"$h..$hm\"]" ] && [ "$(cat "$st/$id2.shas")" = "$hm" ] \
    || fail "the dossier of $id2 did not read from the watermark $h to the commit of its ask $hm (not $h2, which landed while it waited): $(jq -c '[.headSha, .range]' "$st/$id2.facts") $(cat "$st/$id2.shas")"
  [ "$(jq -c '.tests | [.model, .effort]' "$ST/control.json")" = '["m-tests","high"]' ] || fail "--model changed the Tests seat: $(jq -c .tests "$ST/control.json")"
  [ "$(cat "$STUB/ta-tries")" = $'gh 1\nwrite 1\ngh 1\nwrite 1' ] || fail "the pattern scan $id2 of --model filed an issue or wrote a file of its copy of main: $(cat "$STUB/ta-tries")"
  # The snapshot publishes the store with the scan that wrote it last (pssnap(), in tests.patternScan).
  out=$(loop snapshot --fresh | jq -c --arg h "$hm" '.tests.patternScan | [.latest.id, .watermarkSha == $h, .lastScanId]')
  [ "$out" = "[\"$id2\",true,\"$id2\"]" ] || fail "the snapshot's tests.patternScan is not the scan $id2 with the watermark $hm: $out"
}

# Bug caught: `testaction pattern-scan stop <id>` stopped an action that is no pattern scan (a judge, a suite plan), or
# did not stop a scan. A queued record each: the kind check comes before the stop.
t_psstop() {
  setup '[]'; local s=0123456789ab j=ba9876543210 p=00000000c0de out
  mkdir -p "$ST/testactions"
  printf '{"id":"%s","action":"pattern-scan","file":null,"state":"queued"}\n' "$s" > "$ST/testactions/$s.json"
  printf '{"id":"%s","action":"judge","file":"tests/x.test.sh","state":"queued"}\n' "$j" > "$ST/testactions/$j.json"
  printf '{"id":"%s","action":"suite-plan","file":null,"state":"queued"}\n' "$p" > "$ST/testactions/$p.json"
  for out in "$j" "$p" nosuch; do
    loop testaction pattern-scan stop "$out" > /dev/null 2>&1; [ $? = 2 ] || fail "testaction pattern-scan stop $out did not refuse an action that is no pattern scan"
  done
  [ "$(tarec "$j" .state)$(tarec "$p" .state)" = queuedqueued ] || fail "testaction pattern-scan stop stopped an action that is no pattern scan"
  out=$(loop testaction pattern-scan stop "$s" 2>&1) && [ "$(tarec "$s" .state)" = stopped ] || fail "testaction pattern-scan stop $s did not stop the scan: $out $(cat "$ST/testactions/$s.json")"
}

# Bugs caught: a dismissed or filed pattern set back to proposed by a later scan; the watermark moved by a scan of one
# area (whose other files' commits no scan read), moved back by a scan of an older head, or stuck on a commit that is
# gone; the watermark moved past commits no scan read by a scan of the last N days, of a range from a commit after it,
# or of a range from a commit when the store has no watermark (a first scan from a SHA); a store that does not read
# written over; a scan that ended another way writing the store. And the snapshot's projection: the scan that wrote the
# store last (d3, which started before e1 and ended after it), never a newer one, so its scan and the store's
# lastScanId are one scan's; no scan when lastScanId names one that did not end done.
t_psstore() {
  setup '[]'; local h1 h2 st=$ST/testactions
  h1=$(git -C "$R" rev-parse HEAD); git -C "$R" commit -q --allow-empty -m 'one more' || fail "main's commit"; h2=$(git -C "$R" rev-parse HEAD)
  mkdir -p "$st" || fail "no test actions' folder"
  export PSHV='{"patterns": [{"id": "p-new", "tier": "LINT", "severity": "P1", "summary": "new", "target": "a.sh", "signature": null, "baselinePerWeek": 1},
    {"id": "p-dis", "tier": "LINT", "severity": "P1", "summary": "again", "target": "a.sh", "signature": null, "baselinePerWeek": 1},
    {"id": "p-prop", "tier": "LINT", "severity": "P1", "summary": "again", "target": "a.sh", "signature": null, "baselinePerWeek": 1}], "cards": [], "skipped": []}'
  export PSREC='{"id": "0000000000d1", "action": "pattern-scan", "mode": "history", "area": null, "diffSpec": null}'
  # The dossiers' heads and ranges, as commitaudit.py writes them: d1 from h1 (the watermark) to h2; d2 all to h1; d3
  # all to h2; d4 the last day; d5 from h2, after the watermark h1.
  jq -cn --arg a "$h1" --arg b "$h2" '{headSha: $b, range: "\($a)..\($b)"}' > "$st/0000000000d1.facts"
  jq -cn --arg h "$h1" '{headSha: $h, range: "all"}' > "$st/0000000000d2.facts"; jq -cn --arg h "$h2" '{headSha: $h, range: "all"}' > "$st/0000000000d3.facts"
  jq -cn --arg h "$h2" '{headSha: $h, range: "last 1 days"}' > "$st/0000000000d4.facts"; jq -cn --arg h "$h2" '{headSha: $h, range: "\($h)..\($h)"}' > "$st/0000000000d5.facts"
  jq -cn --arg h "$h1" '{watermarkSha: $h, lastScanId: "000000000000", lastScanAt: "2026-01-01T00:00:00Z", patterns: [
    {id: "p-dis", status: "dismissed", dismissReason: "an accepted limit"}, {id: "p-prop", status: "proposed", summary: "old"}]}' > "$st/patterns.json"
  # A pattern filed before the scan ends. (The store read under its lock, while a filing writes it, is t_pssession's,
  # through the scan's runner.)
  jq -c '.patterns[1].status = "filed" | .patterns[1].filedIssue = 7' "$st/patterns.json" > "$st/patterns.json.t" && mv "$st/patterns.json.t" "$st/patterns.json"
  fx_in '. "$SRC/lib/patternscan.sh" && psstore "$PSREC" "$PSHV"'
  [ "$RC" = 0 ] || fail "psstore() failed: $(cat "$T/$CASE/run.out")"
  [ "$(jq -c --arg h "$h2" '[.watermarkSha == $h, .lastScanId, [.patterns[] | [.id, .status, .dismissReason, .filedIssue, .summary]]]' "$st/patterns.json")" \
    = '[true,"0000000000d1",[["p-dis","dismissed","an accepted limit",null,null],["p-prop","filed",null,7,"old"],["p-new","proposed",null,null,"new"]]]' ] \
    || fail "the store after a scan set a filed or dismissed pattern back, or lost the new pattern or the watermark: $(cat "$st/patterns.json")"
  # Only forward (d2 scanned the older head), only after a history scan of every file that read each commit after the
  # watermark; past a watermark that is no longer a commit only by a scan of all. A store that does not read is left. A
  # scan's end (psend()) writes the store only when it ended done.
  cat > "$T/$CASE/store.sh" <<'EOF'
rec() { jq -cn --arg id "$1" --argjson a "$2" --arg m "$3" '{id: $id, action: "pattern-scan", mode: $m, area: $a, diffSpec: null}'; }
wm() { jq -r .watermarkSha "$TESTACTS/patterns.json"; }
setwm() { jq -c --argjson w "$1" '.watermarkSha = $w' "$TESTACTS/patterns.json" > "$TESTACTS/w" && mv "$TESTACTS/w" "$TESTACTS/patterns.json"; }
psstore "$(rec 0000000000d2 null history)" "$PSHV"; echo "older $(wm)"
setwm "\"$PSH1\""; psstore "$(rec 0000000000d1 '"tests"' history)" "$PSHV"; echo "area $(wm)"
psstore "$(rec 0000000000d1 null diff)" "$PSHV"; echo "diff $(wm)"
psstore "$(rec 0000000000d4 null history)" "$PSHV"; echo "days $(wm)"
psstore "$(rec 0000000000d5 null history)" "$PSHV"; echo "after $(wm)"
setwm null; psstore "$(rec 0000000000d1 null history)" "$PSHV"; echo "none $(wm)"
setwm '"ffffffffffffffffffffffffffffffffffffffff"'; psstore "$(rec 0000000000d1 null history)" "$PSHV"; echo "gone $(wm)"
psstore "$(rec 0000000000d3 null history)" "$PSHV"; echo "gone, all $(wm)"
echo '[]' > "$TESTACTS/patterns.json"; psstore "$(rec 0000000000d1 null history)" "$PSHV"; echo "bad $? $(cat "$TESTACTS/patterns.json")"
out=$(psend /dev/null "$(rec 0000000000d1 null history)" done); echo "end done $? $out"
out=$(psend /dev/null "$(rec 0000000000d1 null history)" stopped); echo "end stopped $? $out $(cat "$TESTACTS/patterns.json")"
rm -f "$TESTACTS/patterns.json"; echo "snap none $(pssnap)"
# e1 ended done last, with one skipped line (a reader that drops skipped shows), its card 1 filed as #5 (the Board offers it again unless latest.filed says so; card 2's ref of no
# string shape is left out); e4 ended done before it, though its file is read after e1's; d3 wrote the store (psstore()) but
# its record does not say done yet, as between psend() and the runner's last write.
jq -cn '{id: "0000000000e1", action: "pattern-scan", state: "done", start: "2026-01-01T00:00:00Z", end: "2026-01-02T00:00:00Z", commit: "c1", patterns: [{id: "p"}], cards: [{n: 1}, {n: 2}], skipped: [{line: 3, why: "CARD 2 names no pattern"}], filed: {"1": "#5", "2": 7}}' > "$TESTACTS/0000000000e1.json"
jq -cn '{id: "0000000000e4", action: "pattern-scan", state: "done", start: "2025-06-01T00:00:00Z", end: "2025-06-02T00:00:00Z", commit: "c4"}' > "$TESTACTS/0000000000e4.json"
jq -cn '{id: "0000000000e2", action: "pattern-scan", state: "failed", start: "2099-01-01T00:00:00Z", end: "2099-01-02T00:00:00Z"}' > "$TESTACTS/0000000000e2.json"
jq -cn '{id: "0000000000e3", action: "suite-plan", state: "done", start: "2099-01-01T00:00:00Z", end: "2099-01-02T00:00:00Z"}' > "$TESTACTS/0000000000e3.json"
jq -cn '{id: "0000000000d3", action: "pattern-scan", state: "running", start: "2025-01-01T00:00:00Z", patterns: [{id: "q"}, {id: "r"}]}' > "$TESTACTS/0000000000d3.json"
psstore "$(rec 0000000000d3 null history)" "$PSHV"
# Two commits land on main after the watermark (h2): commitsSinceWatermark counts them.
git -C "$MAIN" commit -q --allow-empty -m 'after one' && git -C "$MAIN" commit -q --allow-empty -m 'after two' || exit 8
echo "snap $(pssnap | jq -c '[.running.id, .latest.id, .latest.commit, .latest.cards, .latest.skipped, (.latest.patterns | length), .watermarkSha == env.PSH2, .commitsSinceWatermark, .lastScanId, (.patterns | length), .latest.filed]')"
jq -c '.lastScanId = "0000000000e2" | .watermarkSha = "ffffffffffffffffffffffffffffffffffffffff"' "$TESTACTS/patterns.json" > "$TESTACTS/w" && mv "$TESTACTS/w" "$TESTACTS/patterns.json"
echo "snap failed $(pssnap | jq -c '[.latest.id, .lastScanId, .commitsSinceWatermark]')"
echo '{"patterns": [' > "$TESTACTS/patterns.json"; echo "snap bad $(pssnap | jq -c '.running |= .id | .latest |= .id')"
EOF
  export PSH1=$h1 PSH2=$h2
  fx_in ". \"\$SRC/lib/patternscan.sh\" && . '$T/$CASE/store.sh'"
  [ "$(cat "$T/$CASE/run.out")" = "older $h2
area $h1
diff $h1
days $h1
after $h1
none null
gone ffffffffffffffffffffffffffffffffffffffff
gone, all $h2
bad 1 []
end done 1 the patterns of the scan could not be kept in $st/patterns.json
end stopped 0 {\"patterns\":[],\"cards\":[],\"skipped\":[],\"promoteHarm\":[],\"dropStale\":[],\"clusterBatches\":[]} []
snap none {\"running\":null,\"latest\":null,\"watermarkSha\":null,\"commitsSinceWatermark\":null,\"lastScanId\":null,\"lastScanAt\":null,\"patterns\":[],\"tracked\":[]}
snap [\"0000000000d3\",\"0000000000e1\",\"c1\",[{\"n\":1},{\"n\":2}],[{\"line\":3,\"why\":\"CARD 2 names no pattern\"}],1,true,2,\"0000000000d3\",3,{\"1\":\"#5\"}]
snap failed [\"0000000000e1\",\"0000000000e2\",null]
snap bad {\"running\":\"0000000000d3\",\"latest\":\"0000000000e1\",\"watermarkSha\":null,\"commitsSinceWatermark\":null,\"lastScanId\":null,\"lastScanAt\":null,\"patterns\":null,\"tracked\":null}" ] \
    || fail "the watermark moved back, moved after a scan of one area, a range, the last days, from a later commit or with no watermark to start from, or stuck on a commit that is gone; a store that does not read was written over; a scan that did not end done wrote the store; or pssnap() is not the store with the scan running (d3) and the one that ended done last (e1, not the store's lastScanId d3 that is not done yet, nor e4 read after it) with its commit, cards and skipped, the commits on main since its watermark (null for one main does not hold), the empty store's keys with no store, or null keys for a store that does not read (with the running and latest scans still given): $(cat "$T/$CASE/run.out")"
}

# A pattern scan <id> that ended done, in $ST/testactions, with a card for each <pattern>:<tier> in that order (card n
# for the n-th), and the store with each pattern proposed. Pattern ids are lower-case, so each card's title is too.
psdone() { # <id> <pattern>:<tier>...
  local id=$1; shift
  mkdir -p "$ST/testactions" || fail "no test actions' folder"
  printf '%s\n' "$@" | jq -Rn --arg id "$id" '[inputs | split(":") | {id: .[0], tier: .[1]}] as $p
    | {id: $id, action: "pattern-scan", file: null, state: "done", area: null,
       patterns: [$p[] | . + {severity: "P2", summary: "s", target: "a.sh", signature: null, baselinePerWeek: 1}],
       cards: [$p | to_entries[] | {n: (.key + 1), title: "stop \(.value.id)", pattern: .value.id, tier: .value.tier, target: "a.sh", proof: [], body: "Stop it.\n\n## Done when\n- \(.value.id) stopped"}]}' \
    > "$ST/testactions/$id.json" || fail "the scan could not be written"
  jq -c '{watermarkSha: null, lastScanId: .id, lastScanAt: null, patterns: [.patterns[] | {id, status: "proposed", dismissReason: null, filedIssue: null}]}' \
    "$ST/testactions/$id.json" > "$ST/testactions/patterns.json" || fail "the store could not be written"
}
psstat() { jq -c '[.patterns[] | [.id, .status, .filedIssue, .dismissReason]]' "$ST/testactions/patterns.json"; }
# psdismissat <title> <id> <pattern> <reason>: gh's hook runs the real `pattern-scan dismiss` once, as its issue of that
# title is filed (under a timeout: a dismissal that waits for the filing would hang it); psdismissed <pattern>: it said
# so. Bug it catches (self-heals list): a hook that wrote the store itself passed though the real command refused it.
psdismissat() { printf 'if [[ " $* " == *%q* ]] && [ ! -e %q ]; then timeout %q env CONVEYOR_MAIN=%q CONVEYOR_CARDS=%q bash %q pattern-scan dismiss %q %q --why %q > %q 2>&1; echo $? > %q; fi\n' \
  " $1 " "$STUB/dismiss-rc" "$(loadlimit 30)" "$R" "$T/$CASE/cards" "$SRC/conveyor.sh" "$2" "$3" "$4" "$STUB/dismiss-out" "$STUB/dismiss-rc" > "$STUB/create-cmd" || fail "gh's hook could not be written"; }
psdismissed() { [ "$(cat "$STUB/dismiss-rc" 2>&1)" = 0 ] && [ "$(cat "$STUB/dismiss-out")" = "Pattern $1: dismissed" ] \
  || fail "pattern-scan dismiss of $1, run while a card was filed, did not end with \"Pattern $1: dismissed\" (exit $(cat "$STUB/dismiss-rc" 2>&1)): $(cat "$STUB/dismiss-out" 2>&1)"; }

# Bugs caught: `pattern-scan file <id> --cards 1` filed a card not chosen, or left its pattern proposed in the store,
# so a later scan proposes it again as new work; the cards filed in the order they were written, not in the order of
# their tiers (cheapest to hold first); a landed pattern set back to filed (its measure since landing lost); a card
# filed twice; a suite plan's command that filed a pattern scan's cards, or this one with an --edit of a card not
# chosen. A card of a dismissed pattern (p-dis) filed, or a dismissal made while a card is filed set back to filed (the
# owner's dismissal reversed, and the next scan proposes it again); an edited card that names a person's email filed
# (the edit skipped the scan's name check); the edit's title filed with the record's text. gh is the shared stub, which
# keeps each issue in $STUB/filed.
t_psfile() {
  tasetup; local id=0000000000f1 out n st=$ST/testactions
  psdone "$id" p-ref:REFACTOR p-lint:LINT p-inv:TEST-INVARIANT p-dis:AREA-RULE
  jq -c '.patterns[2].status = "landed" | .patterns[3] += {status: "dismissed", dismissReason: "kept"}' "$st/patterns.json" > "$T/$CASE.s" && mv "$T/$CASE.s" "$st/patterns.json"
  out=$(loop suite-plan file $id 2>&1); [ $? = 2 ] && grep -qF "no suite plan $id; nothing filed" <<<"$out" || fail "suite-plan file of a pattern scan was not refused: $out"
  out=$(loop pattern-scan file $id --cards 1,9 2>&1); [ $? = 2 ] && grep -qF 'the plan has no card 9; nothing filed' <<<"$out" || fail "pattern-scan file $id --cards 1,9 was not refused: $out"
  out=$(loop pattern-scan file $id --cards 1 --edit 2 'x' 'y' 2>&1); [ $? = 2 ] && grep -qF 'card 2 is edited but is not one to file' <<<"$out" \
    || fail "pattern-scan file $id --cards 1 with an --edit of card 2 was not refused: $out"
  out=$(loop pattern-scan file $id --cards 1,4 2>&1); [ $? = 2 ] && grep -qF 'card 4 is for the pattern p-dis, which the owner dismissed; nothing filed' <<<"$out" \
    || fail "pattern-scan file $id --cards 1,4 filed the card of the dismissed p-dis: $out"
  out=$(loop pattern-scan file $id --cards 1 --edit 1 'Ask' $'Ask someone@example.com.\n\n## Done when\n- asked' 2>&1); [ $? = 2 ] \
    && grep -qF "the edit of card 1 of the pattern scan $id names a person, an email, a link or a handle; nothing filed" <<<"$out" \
    || fail "pattern-scan file $id --edit 1 with an email in its text was not refused: $out"
  [ ! -s "$STUB/filed" ] || fail "a refused pattern-scan file filed an issue: $(cat "$STUB/filed")"
  out=$(loop pattern-scan file $id --cards 1 2>&1) || fail "pattern-scan file $id --cards 1 failed: $out"
  n=$(jq -r .number "$STUB/filed")
  [ "$(jq -sc 'map(.title)' "$STUB/filed")" = '["stop p-ref"]' ] && [ "$out" = "Card 1, wave 5: https://github.com/o/r/issues/$n" ] \
    || fail "pattern-scan file $id --cards 1 did not file card 1 alone, in the wave of its tier: $out $(cat "$STUB/filed")"
  [ "$(psstat)" = "[[\"p-ref\",\"filed\",$n,null],[\"p-lint\",\"proposed\",null,null],[\"p-inv\",\"landed\",null,null],[\"p-dis\",\"dismissed\",null,\"kept\"]]" ] \
    || fail "pattern-scan file $id --cards 1 did not set p-ref filed with its issue, or set another pattern: $(psstat)"
  # Cards 1 to 3, card 2 edited: 1 not filed again; 2 (LINT, wave 1) before 3 (TEST-INVARIANT, wave 4); p-inv stays
  # landed. The owner dismisses p-lint while its card is filed, after the command read the store: psdismiss()'s write,
  # under the store's lock, made by gh as it files card 2.
  psdismissat 'Lint it' "$id" p-lint 'dismissed while filed'
  out=$(loop pattern-scan file $id --cards 1,2,3 --edit 2 'Lint it' $'Lint.\n\n## Done when\n- linted' 2>&1) || fail "pattern-scan file $id failed: $out"
  psdismissed p-lint
  [ "$(jq -sc 'map(.title)' "$STUB/filed")" = '["stop p-ref","Lint it","stop p-inv"]' ] && [ "$(jq -sr '.[1].body' "$STUB/filed")" = $'Lint.\n\n## Done when\n- linted' ] \
    && [ "$(sed 's|https://.*/||' <<<"$out")" = $'Card 1: filed before as #'"$n"$'\nCard 2, wave 1: '"$((n + 1))"$'\nCard 3, wave 4: '"$((n + 2))" ] \
    || fail "pattern-scan file $id did not file cards 2 then 3 in the order of their tiers, the edit's title and text on card 2, with card 1 filed before: $out $(cat "$STUB/filed")"
  [ "$(psstat)" = "[[\"p-ref\",\"filed\",$n,null],[\"p-lint\",\"dismissed\",$((n + 1)),\"dismissed while filed\"],[\"p-inv\",\"landed\",$((n + 2)),null],[\"p-dis\",\"dismissed\",null,\"kept\"]]" ] \
    || fail "the store after pattern-scan file $id does not hold each filed pattern with its issue, p-inv landed, and p-lint dismissed as the owner set it while its card was filed: $(psstat)"
}

# Bugs caught: a later card filed for a pattern (from a later scan, before the first card landed) replaced the first
# card's link in the store, so when only the first card landed, psland() looked up only the newest issue and the pattern
# stayed filed, never measured; the link of a store written before filedIssues (filedIssue alone) dropped by the next
# filing; a link of filedIssues dropped by the filing after it.
t_psrefile() {
  tasetup; local st=$ST/testactions n l out s
  psdone 0000000000f4 p-a:LINT
  for s in f5 f8; do jq -c --arg s "0000000000$s" '.id = $s' "$st/0000000000f4.json" > "$st/0000000000$s.json" || fail "the scan $s could not be written"; done
  out=$(loop pattern-scan file 0000000000f4 2>&1) || fail "the first scan's card of p-a was not filed: $out"
  # The first card's link as a store written before filedIssues keeps it: filedIssue alone.
  jq -c 'del(.patterns[].filedIssues)' "$st/patterns.json" > "$T/$CASE.s" && mv "$T/$CASE.s" "$st/patterns.json" || fail "the store could not be written"
  out=$(loop pattern-scan file 0000000000f5 2>&1 && loop pattern-scan file 0000000000f8 2>&1) || fail "the later scans' cards of p-a were not filed: $out"
  n=$(jq -sr '.[0].number' "$STUB/filed"); l=$(git -C "$R" rev-parse HEAD)
  jq -cn --arg l "$l" --argjson n "$n" '{card: "c-first", issue: $n, step: "landed", result: "ok", sha: $l}' >> "$ST/cards.jsonl" # the first card alone lands
  fx_in '. "$SRC/lib/patternscan.sh" || exit 9; TESTACTS=$ST/testactions; psland'
  out=$(jq -c --arg l "$l" '[.patterns[] | [.id, .status, .landedSha == $l, .filedIssue, .filedIssues]]' "$st/patterns.json")
  [ "$out" = "[[\"p-a\",\"landed\",true,$((n + 2)),[$n,$((n + 1)),$((n + 2))]]]" ] \
    || fail "p-a, filed as #$n (filedIssue alone), then #$((n + 1)) and #$((n + 2)), was not set landed at $l when only #$n landed: $out $(cat "$T/$CASE/run.out")"
}

# Bug caught: the owner dismissed a pattern while `pattern-scan file` filed the card before its card, and the batch
# filed its card all the same (the dismissals were read once, before the first card).
t_psfilegone() {
  tasetup; local id=0000000000f6 st=$ST/testactions out n rc
  psdone "$id" p-a:LINT p-b:LINT
  psdismissat 'stop p-a' "$id" p-b 'dismissed mid-batch'
  out=$(loop pattern-scan file $id 2>&1); rc=$?; psdismissed p-b; [ $rc = 1 ] && grep -qF "card 2 of the pattern scan $id is for the pattern p-b, which the owner dismissed" <<<"$out" \
    || fail "pattern-scan file $id did not stop at card 2 of p-b, dismissed while card 1 was filed: $out"
  n=$(jq -sr '.[0].number' "$STUB/filed")
  [ "$(jq -sc 'map(.title)' "$STUB/filed")" = '["stop p-a"]' ] && [ "$(jq -c '.filed | keys' "$st/$id.json")" = '["1"]' ] \
    && [ "$(psstat)" = "[[\"p-a\",\"filed\",$n,null],[\"p-b\",\"dismissed\",null,\"dismissed mid-batch\"]]" ] \
    || fail "pattern-scan file $id filed the card of p-b after its dismissal, or lost card 1's link: $(cat "$STUB/filed") $(psstat)"
}

# Bugs caught: with rules.testissues off, `pattern-scan file` filed a GitHub issue, or did not queue its card on the
# Tests page as Pattern scan, keep the card's id in the scan's record (a run again files it twice), or set its pattern
# filed with that id (psland() then never finds its landing).
t_psfilecards() {
  tasetup; local id=0000000000f7 st=$ST/testactions out ref
  loop control rules testissues=off > /dev/null || fail "control rules testissues=off was refused"
  psdone "$id" p-a:LINT
  out=$(loop pattern-scan file $id 2>&1) || fail "pattern-scan file $id failed with rules.testissues off: $out"
  ref=$(jq -r '.cards[0].id' "$st/cards.json" 2>&1)
  [ ! -s "$STUB/filed" ] && [ "$out" = "Card 1, wave 1: card $ref queued with no GitHub issue" ] \
    && [ "$(jq -c '[.cards[] | [.title, .label]]' "$st/cards.json")" = '[["stop p-a","Pattern scan"]]' ] \
    && [ "$(jq -r '.filed["1"]' "$st/$id.json")" = "$ref" ] && [ "$(psstat)" = "[[\"p-a\",\"filed\",\"$ref\",null]]" ] \
    || fail "pattern-scan file $id with rules.testissues off did not queue card 1 as Pattern scan and keep its id $ref: $out $(cat "$STUB/filed" "$st/cards.json" 2>&1) $(psstat)"
}

# Bugs caught: `pattern-scan dismiss` let through a command of another shape, a reason that is blank or of two lines,
# or a pattern the scan does not have, or set it in the store; a dismissed pattern not kept with its reason, or lost
# when the store lacked it; a dismissed id not passed to commitaudit.py and the next scan's prompt, so the model
# proposes the accepted limit again; a proposed pattern named as dismissed.
t_psdismiss() {
  setup '[]'; local id=0000000000f2 a out before
  psdone "$id" p-a:LINT p-b:LINT p-c:LINT
  jq -c 'del(.patterns[1])' "$ST/testactions/patterns.json" > "$T/$CASE.s" && mv "$T/$CASE.s" "$ST/testactions/patterns.json" # p-b: not in the store
  before=$(psstat)
  for a in "dismiss $id p-a" "dismiss $id p-a --why" "dismiss $id p-a --because x" "dismiss $id P-A --why x" "dismiss 0000000000ff p-a --why x" "dismiss $id p-z --why x"; do
    read -ra w <<<"$a"; loop pattern-scan "${w[@]}" > /dev/null 2>&1; [ $? = 2 ] || fail "pattern-scan $a was not refused (exit 2)"
  done
  for a in ' ' $'two\nlines'; do loop pattern-scan dismiss $id p-a --why "$a" > /dev/null 2>&1; [ $? = 2 ] || fail "pattern-scan dismiss $id p-a with the reason \"$a\" was not refused"; done
  [ "$(psstat)" = "$before" ] || fail "a refused pattern-scan dismiss changed the store: $(psstat)"
  out=$(loop pattern-scan dismiss $id p-a --why 'an accepted limit' 2>&1) && [ "$out" = 'Pattern p-a: dismissed' ] || fail "pattern-scan dismiss $id p-a failed: $out"
  out=$(loop pattern-scan dismiss $id p-b --why 'not worth it' 2>&1) || fail "pattern-scan dismiss $id p-b failed: $out"
  [ "$(psstat)" = '[["p-a","dismissed",null,"an accepted limit"],["p-c","proposed",null,null],["p-b","dismissed",null,"not worth it"]]' ] \
    || fail "the store does not keep p-a and p-b (added from the scan) dismissed with their reasons, p-c proposed: $(psstat)"
  # The next scan's start (psfacts(), as tastart() calls it, with the queue's lock held): its dossier and prompt name
  # p-a and p-b, never p-c.
  fx_in '. "$SRC/lib/patternscan.sh" || exit 9; TESTACTS=$ST/testactions; exec {TALOCK}>>"$TESTACTS/queue.lock" || exit 9
    r=$(jq -cn --arg h "$(git -C "$MAIN" rev-parse HEAD)" "{id: \"0000000000f3\", since: \"all\", area: null, diffSpec: null, diffs: \"none\", commit: \$h}")
    psfacts 0000000000f3 || { cat "$TESTACTS/0000000000f3.json"; exit 1; }; jq -c .dismissed "$TESTACTS/0000000000f3.facts"; grep -F "dismissed these patterns" <<<"$p"'
  [ "$RC" = 0 ] && [ "$(sed -n 1p "$T/$CASE/run.out")" = '["p-a","p-b"]' ] && grep -qF 'do not propose them, or a card for them, again: p-a, p-b.' "$T/$CASE/run.out" \
    && ! grep -qF 'p-c' "$T/$CASE/run.out" || fail "the next scan's dossier and prompt do not name the dismissed p-a and p-b alone: $(cat "$T/$CASE/run.out")"
}

# Bugs caught: a filed pattern whose card landed (by its issue, or a Tests page card by the card it started as) never set
# landed with the landing's SHA, so no scan measures it; one whose card did not land set landed; an incremental scan
# (from the watermark) that left afterPerWeek of a landed pattern unset, counted only the commits after the watermark
# and not all since its landedSha, counted commits from before its landedSha or ones its signature does not match,
# measured a pattern with no signature by all bug commits (p-card: a delta of two different counts), kept such a rate
# from a scan before (p-old), or measured one whose landedSha is no commit, or
# did not move the watermark to the head it read; tarun() that does not keep the measure when the session ends done; a
# dismissed pattern that the model proposes again kept with its card, ready to file; the snapshot that did not show the
# deltas. And commitaudit.py's --landed and --dismissed readers, which take only the shapes they know and name the
# entry that is not one.
t_psafter() {
  tasetup; local l w h b id st=$ST/testactions out
  loop control tests claude m-tests high > /dev/null || fail "control tests was refused"
  # Main: an os.fsync before the landing (l); one after it, before the watermark (w); one after w (b); a fix with none.
  pscommit() { { [ -z "${2:-}" ] || { printf 'x = 1\nos.fsync(fd)\n' > "$R/$2" && git -C "$R" add "$2"; }; } && git -C "$R" commit -q --allow-empty -m "$1" || fail "main's commit $1"; }
  pscommit 'fix: before landing' before.py; pscommit 'the prevention lands'; l=$(git -C "$R" rev-parse HEAD)
  pscommit 'fix: after landing' after.py; pscommit 'scanned'; w=$(git -C "$R" rev-parse HEAD)
  pscommit 'fix: after the watermark' later.py; b=$(git -C "$R" rev-parse HEAD); pscommit 'fix: no fsync'; h=$(git -C "$R" rev-parse HEAD)
  mkdir -p "$st" || fail "no test actions' folder"
  # p-old: landed with no signature, its rate of all bug commits kept by a scan before the fix (3), a delta of -2.
  jq -cn --arg w "$w" --arg l "$l" '{watermarkSha: $w, lastScanId: null, lastScanAt: null, patterns: ([
    {id: "p-land", status: "filed", filedIssue: 7, signature: "raw-fsync", baselinePerWeek: 3},
    {id: "p-card", status: "filed", filedIssue: "t-1", signature: null, baselinePerWeek: 5},
    {id: "p-old", status: "landed", landedSha: $l, signature: null, baselinePerWeek: 5, afterPerWeek: 3},
    {id: "p-open", status: "filed", filedIssue: 8, signature: null, baselinePerWeek: 1},
    {id: "p-gone", status: "landed", landedSha: "ffffffffffffffffffffffffffffffffffffffff", signature: "raw-fsync", baselinePerWeek: 1},
    {id: "lint-fsync", status: "dismissed", dismissReason: "an accepted limit"}] | map({landedSha: null, area: null, afterPerWeek: null} + .))}' > "$st/patterns.json"
  # The landings: #7's card, and the Tests page card t-1 by the card it started as; #8's card was built, not landed.
  jq -cn --arg l "$l" '{card: "c7-7", issue: 7, step: "landed", result: "ok", sha: $l}, {card: "c-t1", issue: 0, step: "landed", result: "ok", sha: $l},
    {card: "c8-8", issue: 8, step: "built", result: "ok", sha: $l}' >> "$ST/cards.jsonl"
  echo '{"cards": [{"id": "t-1", "card": "c-t1"}]}' > "$st/cards.json"
  # The model proposes the dismissed lint-fsync again, with a card whose PROOF is of the range (b, h).
  printf '%s\n' 'PATTERN: lint-fsync | LINT | P1 | .conveyor/lint-traps.sh | raw-fsync | 1 | raw fsync calls come back' \
    'CARD: Lint raw fsync' 'FOR: lint-fsync' "PROOF: $b, $h" 'Add a lint rule.' '## Done when' '- the lint fails a raw fsync' 'END CARD' > "$STUB/ta-last"
  : > "$STUB/ta-go"
  id=$(loop testaction pattern-scan 2>&1) && [[ $id =~ ^[0-9a-f]{12}$ ]] || fail "testaction pattern-scan did not start: $id"
  # Polled (wait_until) for the real runner's end: what is checked is what tastart() and tarun() keep for a session
  # that ends done, which a direct call of psfacts() and psend() cannot show.
  wait_until "[ \"\$(tarec $id .state)\" = done ]" "cat '$st/$id.json' '$st/$id.err'" || fail "the pattern scan $id did not end done"
  [ "$(jq -r .range "$st/$id.facts")" = "$w..$h" ] || fail "the incremental scan did not read from the watermark $w to $h: $(jq -r .range "$st/$id.facts")"
  [ "$(tarec "$id" '[(.patterns | length), (.cards | length), [.skipped[].why]] | tojson')" = '[0,0,["PATTERN lint-fsync was dismissed by the owner","CARD 1 is for the pattern lint-fsync, which no PATTERN line that was kept gives"]]' ] \
    || fail "the scan $id kept the dismissed lint-fsync or its card: $(cat "$st/$id.json")"
  # Since l, in under a week: 2 commits add an os.fsync (p-land: 1 before w, 1 after it; the one before l is not
  # counted). p-card has no signature: it is landed, not measured (its 3 bug commits are not its count); p-old's old
  # rate is cleared. Rates by value: commitaudit.py may write 2 as 2.0.
  out=$(jq -c --arg h "$h" --arg l "$l" '[.watermarkSha == $h, [.patterns[] | [.id, .status, .landedSha == $l, (.afterPerWeek | if type == "number" then floor else . end)]]]' "$st/patterns.json")
  [ "$out" = '[true,[["p-land","landed",true,2],["p-card","landed",true,null],["p-old","landed",true,null],["p-open","filed",false,null],["p-gone","landed",false,null],["lint-fsync","dismissed",false,null]]]' ] \
    || fail "the incremental scan did not move the watermark to $h, set the landed cards' patterns landed at $l, or measure each since $l: $(cat "$st/patterns.json")"
  fx_in '. "$SRC/lib/patternscan.sh" || exit 9; TESTACTS=$ST/testactions; pssnap | jq -c "[.tracked[] | [.id, .delta]]"'
  [ "$(cat "$T/$CASE/run.out")" = '[["p-land",-1]]' ] || fail "pssnap() does not show the delta of p-land alone (p-card and p-old, not measured, have none): $(cat "$T/$CASE/run.out")"
  # The readers refuse a shape they do not know, naming it (one call each: the reader's check, not a scan).
  echo '[{"id": "p", "landedSha": "nope", "signature": null, "area": null}]' > "$T/$CASE/landed"
  out=$(python3 "$SRC/tools/commitaudit.py" --repo "$R" --since all --diffs none --landed "$T/$CASE/landed" --out "$T/$CASE/x" 2>&1); [ $? = 1 ] \
    && grep -qF "entry 1: landedSha 'nope' is not a full SHA" <<<"$out" || fail "commitaudit.py took a landed entry with no SHA: $out"
  out=$(python3 "$SRC/tools/commitaudit.py" --repo "$R" --since all --diffs none --dismissed 'p-a,-x' --out "$T/$CASE/x" 2>&1); [ $? = 1 ] \
    && grep -qF "dismissed id 2 '-x' is not a pattern id" <<<"$out" || fail "commitaudit.py took a dismissed id that is none: $out"
}
