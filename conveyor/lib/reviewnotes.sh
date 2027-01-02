# SPDX-License-Identifier: Apache-2.0
# Review prose filtering (reviewnotes()) and guarded P3-only judge skipping (p3onlyskip()), sourced by lib/review.sh.

# Strip reviewer-written engine prefixes. Keep plain openings, explicit non-findings and unambiguous empty-GO
# summaries as NOTE: lines in the record, without swallowing missing-verification, caveat or NO-GO prose.
reviewnotes() { # <review file>
  jq -rRn --arg nf "$NOTFINDING" '
    def spoof: "^[[:space:]]*((DECLINED|MINOR|OUTSIDE|SELFHEALS|NOTE):[[:space:]]*)+";
    def summary:
      test("^No \\[P0\\]-\\[P3\\] findings( on D[1-9][0-9]*)?\\.$") or
      test("^The note that (D[0-9]+) cites no test file is not a defect: \\1 is about a check command, not a test case\\.$");
    def emptygo:
      gsub("^[[:space:]]+|[[:space:]]+$"; "")
      | test("^(?:(?:I|We) (?:found|saw|detected|identified) no (?:review )?(?:defects|issues|findings|bugs|problems|errors|regressions)(?: or (?:defects|issues|findings|bugs|problems|errors|regressions))?|No (?:review )?(?:defects|issues|findings|bugs|problems|errors|regressions)(?: or (?:defects|issues|findings|bugs|problems|errors|regressions))?(?: (?:were )?(?:found|detected|identified|present|observed|reported))?|There (?:are|were) no (?:review )?(?:defects|issues|findings|bugs|problems|errors|regressions)(?: or (?:defects|issues|findings|bugs|problems|errors|regressions))?(?: (?:found|detected|identified|present|observed|reported))?|Nothing (?:found|to fix|to report)|The (?:staged )?(?:change|diff|patch) has no (?:review )?(?:defects|issues|findings|bugs|problems|errors|regressions)(?: or (?:defects|issues|findings|bugs|problems|errors|regressions))?)(?: in (?:this|the) (?:staged )?(?:change|diff|patch|code|review))?\\.?$"; "i");
    [inputs | {s: test(spoof), t: sub(spoof; "")}] as $l
    | ($l | length > 0 and (map(.t | select(test("^VERDICT:")) | sub("[ \t]+$"; "")) | length > 0 and all(. == "VERDICT: GO")) and (.[-1].t | sub("[ \t]+$"; "") == "VERDICT: GO")) as $isgo
    | ($l | map(.t | select(test($nf) | not)) | all(test("\\[P[0-3]\\]|^[[:space:]]*LIMIT CONFLICT:") | not)) as $nofind
    | ($l | map(.t | test("^[[:space:]]*\\[P[0-3]\\]")) | index(true)) as $first
    | range(0; $l | length) as $i | $l[$i]
    | if (.s | not) and ((.t | summary)
          or ((($isgo and $nofind and (.t | emptygo)) or ($first != null and $i < $first))
              and (.t | test($nf) | not)
              and (.t | test("\\[P[0-3]\\]|\\[E[0-9]+\\]|[A-Za-z0-9_./-]+:[0-9]+|Proof:") | not)
              and (.t | test("^[[:space:]]*(LIMIT CONFLICT|EARLIER):") | not)))
      then "NOTE: " + (.t | sub("^[[:space:]]+"; ""))
      else .t end' "$1" > "$1.new" && mv -f "$1.new" "$1" || { rm -f "$1.new"; return 1; }
}

# Whether freshreview() may skip calling judged() on a P3-only review (exit 0) and let minor() convert the [P3] lines
# to MINOR:. True only when rules.p3fix is false, the judge is on (not false for P0/P1), verdict() is not none, every
# surviving finding is [P3], no active DONE-WHEN hold is missing, and no finding carries a judgeAlways tag, a routing
# category tag from LISTKINDS (plus docs), or a docs/ or README citation that judged() may route to a list.
p3onlyskip() { # <review file> [p3fix value] [active Done-when JSON array]
  local rv=$1 p3=${2-} active=${3:-[]} ja
  [ -n "$p3" ] || p3=$(ctl | jq -r '.rules.p3fix' 2>/dev/null) || return 1
  [ "$p3" = false ] || return 1
  ja=$(judgeon "$rv") || return 1
  [ "$ja" != false ] || return 1
  [ "$(verdict "$rv")" != none ] || return 1
  counts "$rv" | jq -e '.P0 == 0 and .P1 == 0 and .P2 == 0 and .P3 > 0' >/dev/null || return 1
  [ -z "$(reviewmissing "$rv" "$active" before)" ] || return 1
  grep -Ev "$NOTFINDING" "$rv" | jq -Rse --argjson always "$ja" --argjson lk "$LISTKINDS" "$RX"'
    def norm: ascii_downcase | gsub("[[:space:]-]+"; "-");
    ($lk | map(norm) + ["docs"]) as $route
    | def routed($l):
        ($l | gsub("\\s*\\[E[0-9]+\\]"; "")) as $clean
        | any($always[]; . as $k | $clean | test("^\\[P[0-3]\\]\\[" + ($k | rx) + "\\]"; "i"))
          or ($l | test("^(\\[[^\\]]*\\][[:space:]]*)*\\[(?:" + ($route | join("|") | gsub("-"; "[ -]?")) + ")\\]"; "i"))
          or ($l | test("(^|[[:space:](\\[`\"'"'"'\\]])((?:[A-Za-z0-9_.-]+/)*docs/[A-Za-z0-9_./-]+|(?:[A-Za-z0-9_.-]+/)*README(?:\\.md)?):[0-9]+"; "i"));
    split("\n") | map(gsub("^[[:space:]]+|[[:space:]]+$"; "") | select(length > 0)) | length > 0 and all(routed(.) | not)' >/dev/null
}
