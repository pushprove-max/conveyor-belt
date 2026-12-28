#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases of a self-heals cleanup batch of area:engine: middle push bases in contractrange() (lib/contract.sh),
# no-issue Optimize card IDs in Bash testspart() (lib/testfiles.sh), and splitmade(), growopen() (lib/slices.sh),
# splitlost() and growshut() (lib/splithelpers.sh) sharing SLICENOTE (lib/splithelpers.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug it catches (self-heals h76004e31851e): contractrange() (lib/contract.sh:58) checks each push base from main's
# reflog between the starting base and <base>. With two earlier unreviewed solo landings (c1, c2) on main, a third
# landing c3 that passes from both end bases (c0 and c2) must still be refused when the middle push base (c1) fails.
t_contractmiddlebase() {
  setup '[]'
  local c0 c1 c2 c3 ck=$T/$CASE/checker.sh
  c0=$(git -C "$R" rev-parse main)
  echo solo1 > "$R/solo1.txt" && git -C "$R" add solo1.txt && git -C "$R" commit -qm 'solo 1' && c1=$(git -C "$R" rev-parse main) \
    && echo solo2 > "$R/solo2.txt" && git -C "$R" add solo2.txt && git -C "$R" commit -qm 'solo 2' && c2=$(git -C "$R" rev-parse main) \
    && c3=$(git -C "$R" commit-tree "$c2^{tree}" -p "$c2" -m 'third') || fail "the three commits could not be made"
  cat > "$ck" <<EOF
#!/usr/bin/env bash
case \${1:-} in
  --base-only) echo "\${3:-$c0}" ;;
  --class-range) echo code ;;
  --contract-range)
    echo "\$2" >> "$T/$CASE/checked"
    if [ "\${REFUSE_MIDDLE:-0}" = 1 ] && [ "\$2" = "$c1" ]; then
      echo "BLOCKED: middle push base $c1 refused"
      exit 2
    fi ;;
esac
EOF
  chmod +x "$ck" || fail "the checker script could not be written"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'contracthook() { echo "'"$ck"'"; }
    REFUSE_MIDDLE=1 contractrange "$R" "'"$c2"'" "'"$c3"'"; printf "refuse_rc=%s out=%s\n" "$?" "$CONTRACT_OUT"
    : > "'"$T/$CASE/checked"'"
    REFUSE_MIDDLE=0 contractrange "$R" "'"$c2"'" "'"$c3"'"; printf "pass_rc=%s\n" "$?"'
  grep -qx "refuse_rc=2 out=BLOCKED: middle push base $c1 refused" "$T/$CASE/run.out" \
    || fail "contractrange() did not refuse the middle push base $c1 when end bases $c0 and $c2 passed: $(cat "$T/$CASE/run.out")"
  grep -qx 'pass_rc=0' "$T/$CASE/run.out" \
    && [ "$(sort -u "$T/$CASE/checked")" = "$(printf '%s\n' "$c0" "$c1" "$c2" | sort -u)" ] \
    || fail "contractrange() did not check all three push bases ($c0, $c1, $c2): $(cat "$T/$CASE/checked" "$T/$CASE/run.out")"
}

# Bug it catches (self-heals h4d26756f1916): Bash testspart() (lib/testfiles.sh) must emit id on no-issue Optimize
# entries from $TACARDS (issue: null) and omit id on issue-backed Optimize entries from $TAFILED.
t_testspartoptid() {
  setup '[]'
  mkdir -p "$R/t" "$ST/testactions" \
    && printf '#!/usr/bin/env bash\nt_one() { :; }\n' > "$R/t/a.test.sh" \
    && git -C "$R" add t/a.test.sh && git -C "$R" commit -qm 'add test' \
    && jq -cn '{cards: [{file: "t/a.test.sh", time: "2026-11-09T00:00:00Z", card: null, id: "opt-id-1"}]}' > "$ST/testactions/cards.json" \
    && jq -cn '{event: "filed", file: "t/a.test.sh", issue: 7, time: "2026-11-08T00:00:00Z"}' > "$ST/testactions/filed.jsonl" \
    || fail "the test file and Optimize fixtures could not be written"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in '. "$HERE/lib/setup.sh" || exit 9
    testspart 2026-11-03 | jq -c '\''first(.files[] | select(.file == "t/a.test.sh") | .optimize) | map({issue, card, name, id, hasId: has("id")})'\'''
  [ "$RC" = 0 ] \
    && [ "$(cat "$T/$CASE/run.out")" = '[{"issue":null,"card":null,"name":"No issue","id":"opt-id-1","hasId":true},{"issue":7,"card":null,"name":null,"id":null,"hasId":false}]' ] \
    || fail "Bash testspart() did not include id on the no-issue Optimize entry and omit it on the issue-backed entry (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches (self-heals h135b99276016): splitmade() and growopen() (lib/slices.sh), and splitlost() and growshut()
# (lib/splithelpers.sh) share SLICENOTE (lib/splithelpers.sh) with sliceby() and splitnote: splitmade() matches only split slices of the
# card and parent; splitlost() matches split and grown slices of the card, parent and place (not other places or #70);
# growopen() parses slice position even when the owner cut the card name and rejects 0; growshut() marks a closed slice
# with its card name cut as unsure for its own parent alone.
t_slicenoteshared() {
  setup '[]'
  mkdir -p "$ST/testactions" \
    && jq -cn '{card:"c1-7",issue:7,step:"start",time:"2026-11-01T00:00:00Z",result:"ok",plan:{split:{slices:[{title:"s1"},{title:"s2"},{title:"s3"}]}}},
      {card:"cG-7",issue:7,step:"start",time:"2026-11-02T00:00:00Z",result:"ok",replaces:[],slices:[{files:["a.sh"]},{files:["b.sh"]}]}' >> "$ST/cards.jsonl" \
    && jq -cn '{cards: [
    {id: "p1", body: "Follow-up of #7: slice 2 of 3. Conveyor card c1-7 split #7 under the rule Split large issues.\nDo 2."},
    {id: "p2", body: "Follow-up of #7: slice 1 of 3. Conveyor card cOTHER split #7 under the rule Split large issues."},
    {id: "p3", body: "Follow-up of #7: slice 1 of 3. Conveyor card c1-7 moved this part out of its change for #7."},
    {id: "p4", body: "Follow-up of #7: slice 1 of 3. Conveyor card c1-7 split #8 under the rule Split large issues."},
    {id: "p5", body: "# Plan\nFollow-up of #7: slice 1 of 3. Conveyor card c1-7 split #7 under the rule Split large issues."}
  ]}' > "$ST/testactions/cards.json" \
    && jq -cn '[
    {number: 11, state: "OPEN", authorAssociation: "OWNER", labels: [], body: "Follow-up of #7: slice 1 of 2. Conveyor card c1-7 split #7 under the rule Split large issues."},
    {number: 12, state: "OPEN", authorAssociation: "OWNER", labels: [], body: "Follow-up of #7: slice 1 of 2. Conveyor card c1-7 moved this part out of its change for #7, which grew."},
    {number: 13, state: "OPEN", authorAssociation: "OWNER", labels: [], body: "Follow-up of #7: slice 2 of 2. Conveyor card c1-7 split #7 under the rule Split large issues."},
    {number: 14, state: "OPEN", authorAssociation: "OWNER", labels: [], body: "Follow-up of #7: slice 1 of 2. Conveyor card c1-7 split #70 under the rule Split large issues."},
    {number: 15, state: "OPEN", authorAssociation: "OWNER", labels: [], body: "Follow-up of #7: slice 2 of 2. Conveyor card cG-7 moved this part out of its change for #7, which grew."},
    {number: 16, state: "OPEN", authorAssociation: "OWNER", labels: [], body: "Follow-up of #7: slice 2 of 3\n\n## The files of that change this slice builds again\n- c.sh"},
    {number: 17, state: "OPEN", authorAssociation: "OWNER", labels: [], body: "Follow-up of #7: slice 0 of 3\n\n## The files of that change this slice builds again\n- d.sh"},
    {number: 18, state: "CLOSED", createdAt: "2026-11-01T00:00:00Z", authorAssociation: "OWNER", labels: [], body: "Follow-up of #7: slice 1 of 2"},
    {number: 19, state: "CLOSED", createdAt: "2026-11-01T00:00:00Z", authorAssociation: "OWNER", labels: [], body: "Follow-up of #8: slice 1 of 2"}
  ]' > "$STUB/issues.json" || fail "the slice-note fixtures could not be written"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'm=$(splitmade c1-7 7 splitcards) || exit 1
    l=$(splitlost c1-7 7 1 | tr "\n" ",") || exit 2
    g=$(growopen 7) || exit 3
    s=$(growshut 7 "$g" '\''[{"n":10,"cards":[{"card":"cG-7","plan":[{"files":["a.sh"]}]}]}]'\'') || exit 4
    printf "made=%s\nlost=%s\ngrow=%s\nshut=%s\n" "$m" "${l%,}" "$(jq -c '\''map({n, by, at, files})'\'' <<<"$g")" "$s"'
  [ "$RC" = 0 ] \
    && grep -qx 'made=\["p5","p1"\]' "$T/$CASE/run.out" \
    && grep -qx 'lost=11,12' "$T/$CASE/run.out" \
    && grep -qx 'grow=\[{"n":12,"by":"c1-7","at":\[1,2\],"files":\[\]},{"n":15,"by":"cG-7","at":\[2,2\],"files":\["b.sh"\]},{"n":16,"by":null,"at":\[2,3\],"files":\["c.sh"\]},{"n":17,"by":null,"at":null,"files":\["d.sh"\]}\]' "$T/$CASE/run.out" \
    && grep -qx 'shut={"shut":{},"unsure":{"cG-7":\[18\]}}' "$T/$CASE/run.out" \
    || fail "SLICENOTE readers did not match expected slices (exit $RC): $(cat "$T/$CASE/run.out")"
}
