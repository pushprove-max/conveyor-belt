#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/keptsnap.sh"

# Command help used to list only the read form of auto reserved.
t_reservedhelp() {
  setup '[]'
  local out
  out=$(loop help auto 2>&1)
  [[ $out == *"auto "*" | reserved [add|remove <term>]"* ]] || fail "missing keyword edits in auto help: $out"
}

# Editing one keyword must not drop inherited protections or let duplicates consume the last slot.
t_reservededit() {
  setup '[]'
  local pack=$R/.conveyor/project.json before term bad
  before=$(loop auto reserved) || fail "could not read reserved topics"
  loop auto reserved add '  Café [1]  ' && loop auto reserved add 'CAFÉ [1]' || fail "add keyword"
  jq -e --argjson old "$before" '.auto.reserved == $old + ["Café [1]"]' "$pack" >/dev/null || fail "lost defaults or duplicated a keyword"
  loop auto reserved remove ' Café [1] ' && jq -e --argjson old "$before" '.auto.reserved == $old' "$pack" >/dev/null || fail "remove keyword"
  tune '.auto.reserved = [range(99) | tostring]'
  printf -v term '%080d' 1
  for bad in '  ' "$term!" $'line\nbreak' $'tab\t'; do
    if loop auto reserved add "$bad" 2>/dev/null; then fail "accepted invalid keyword: $bad"; fi
  done
  loop auto reserved add "$term" && loop auto reserved add "$term" || fail "valid keyword at the limit"
  if loop auto reserved add extra 2>/dev/null; then fail "accepted 101 keywords"; fi
  jq -e --arg term "$term" '.auto.reserved == ([range(99) | tostring] + [$term])' "$pack" >/dev/null || fail "wrong keywords at limit"
}

# Applying the Add limit to removal strands longer keywords already in the pack.
t_reservedremove() {
  setup '[]'
  local term
  printf -v term '%080d' 1
  tune --arg term "$term" '.auto.reserved = [$term, ($term + "!")]' || fail "seed stored keywords"
  loop auto reserved remove "$term!" || fail "could not remove stored 81-character keyword"
  jq -e --arg term "$term" '.auto.reserved == [$term]' "$R/.conveyor/project.json" >/dev/null \
    || fail "expected only the 80-character keyword to remain"
}

# A kept read must not repeat a first retry, bypass a guard or keep stale auto settings.
t_snaptriage() {
  setup '[]'
  local s today=2023-11-14
  local -x CONVEYOR_RULING_LOG=$ST/rulings.jsonl CONVEYOR_NOW=1700000000 TZ=UTC
  printf '%s\n' '{"card":"old","issue":5,"step":"blocked","reason":"the changed tests failed again"}' > "$ST/retried.jsonl"
  local long_reason pad
  printf -v pad '%*s' 2600 ''
  printf -v long_reason 'the changed tests failed again\r\n\t\033[31mFAIL\033[0m\n%s' "${pad// /x}"
  keptsnap "$(jq -cn --arg r "$long_reason" '{"needsYou":{"blocked":[
    {"issue":1,"reason":"stopped at the dollar limit of the card: it spent $20 of $20"},
    {"card":"c20261117T100000-r-0","issue":0,"part":{"n":1,"of":2},"onMain":true},
    {"issue":3,"reason":"the changed tests failed again after 2 rounds"},
    {"issue":5,"reason":"the changed tests failed again after 2 rounds"},
    {"card":"c20261117T100000-r-9","issue":9,"title":"Security check","onMain":true},
    {"issue":10,"reason":$r}],
    "engine":{"reason":"Check the engine"},"pipeline":[{"issue":6,"cost":"one test"}],
    "shutDeps":[{"issue":7,"dependency":8,"direct":true},{"issue":7,"dependency":9,"direct":false}],
    "asks":[{"card":"ask","question":"Which dark palette should the board use?"},
            {"card":"other","question":"Palette?","reason":"Choose a color scheme"},
            {"card":"half","question":"Dark palette for printed reports?"}]}}')"
  # These blocks predate the build. A new block replaces the kept row and its onMain fields.
  keptline c20261117T100000-r-0 0 blocked "$today"T00:00:00Z '{"result":"","reason":"review failed"}'
  keptline c20261117T100000-r-9 9 blocked "$today"T00:00:00Z '{"result":"","reason":"review failed"}'
  # The live read appends the push row from records, replacing any kept push row.
  keptpushfailure
  s=$(keptread) || fail "cannot read triage"
  jq -e '(.autopilot | .on == false and .scope == null and .handledToday == 0 and .recentRulings == [])
    and (.needsYou | (.blocked | map(.triage) |
      (.[0] | .guardrail == "Budget cap raise" and .safe == false and .recommended.action == "retry" and .recommended.args == [1,"--usd",30])
      and (.[1] | .safe and .alwaysRule.kind == "shut-on-main" and .recommended.action == "shut" and .recommended.args == ["c20261117T100000-r-0","--done"])
      and (.[2] | .recommended.action == "comment-retry" and .alwaysRule.kind == "first-test-retry")
      and (.[6] | .safe and .alwaysRule.kind == "push-retry" and .recommended.action == "push-now" and .alternatives[0].action == "merge-pr")
      and .[3].alwaysRule == null and .[3].recommended.action != "comment-retry"
      and .[4].safe == false and .[4].alwaysRule == null)
    # Bug it catches (#3790): long multiline first-test-failure reasons with CR/tab/ANSI exceeded control limits.
    and (.blocked[5].triage.recommended | .action == "comment-retry" and .args[0] == 10
      and (.args[1] | length == 2500 and contains("\n") and (test("[\r\t\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f]") | not)))
    and .engine.triage.safe == false and .pipeline[0].triage.safe == false
    and .shutDeps[1].triage.recommended.action == "review"
    and (.shutDeps[0].triage | .recommended.args == ["remove",7,8] and .alternatives[0].action == "release"))' <<<"$s" >/dev/null \
    || fail "wrong recommendations or defaults: $s"
  # A keyword match outside the last 20 rulings must still show, without authorizing a design choice.
  tune '.auto = {standing:["shut-on-main"],reserved:["palette"]}'
  mkdir -p "$ST/auto"
  # The profile still guards the onMain card after the pack drops security.
  printf '%s\n' '{"source":"profile","held":["Security check"]}' > "$ST/auto/rulings.jsonl"
  jq -cn --arg log "$ST/auto/$today-010000.md" --arg since "$today 01:00" '{scope:"full",$log,$since}' > "$ST/auto/mode.json"
  printf '## Decisions\n### 01:01 choice\n' > "$ST/auto/$today-010000.md"
  jq -cn 'range(1;23) | {source:"ask",utc:(1700000000+. | todate)} +
    (if . == 1 then {question:"Use a dark palette?",answer:"Dark"} else {question:"Start now?",answer:"Yes"} end)' > "$CONVEYOR_RULING_LOG"
  # Count the retry and the logged decision, but not the fix the owner requested.
  jq -cn '"asked-fix","push-retry" | {source:"standing",kind:.,answer:.,utc:"2023-11-14T23:00:00Z"}' >> "$CONVEYOR_RULING_LOG"
  s=$(keptread) || fail "cannot read live auto settings"
  # One keyword or just half the keywords used to replace the card's reason with an old answer.
  jq -e '(.needsYou.asks[0].triage | .safe == false and .guardrail == "Product design" and .ruling.answer == "Dark" and .recommended.why == "Dark")
    and (.needsYou.asks[1].triage | .ruling == null and .recommended.why == "Choose a color scheme")
    and (.needsYou.asks[2].triage | .ruling == null and .recommended.why == "Dark palette for printed reports?")
    and (.needsYou.blocked[4].triage | .guardrail == "Security check" and .safe == false and .alwaysRule == null)
    and (.autopilot | .on and .scope == "full" and .handledToday == 2 and .standing == ["shut-on-main"]
      and .reserved == ["palette"] and (.recentRulings | length == 20 and .[0].utc > .[19].utc))' <<<"$s" >/dev/null \
    || fail "missing precedent or stale auto summary: $s"
}
