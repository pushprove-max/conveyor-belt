# SPDX-License-Identifier: Apache-2.0
# Case helpers from mainredreplaced.test.sh that other case files use too: each file that uses one sources this file.
. "$(dirname "${BASH_SOURCE[0]}")/mainredproof.sh"

# redsetup's fixture, both cases failing on main unless <ok.txt on main> names one, its entry's fix card cfix, and
# cfix's worktree on main. Each <entry> ({sha, cases, card}) goes into the main-red record, before cfix's entry when its
# sha is `old`, else after it; each <card line> ({card, step}) into the card records.
replfix() { # <entries json array> <card lines json array> [<ok.txt on main>]
  redsetup "${3:-}"
  jq -c --argjson e "$1" '.reds[0].card = "cfix" | .reds = [$e[] | select(.sha == "old")] + .reds + [$e[] | select(.sha != "old")]' \
    "$ST/mainred.json" > "$STUB/red.new" && mv "$STUB/red.new" "$ST/mainred.json" \
    && jq -c '.[] | {issue: 0, time: "2026-01-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""} + .' <<<"$2" >> "$ST/cards.jsonl" \
    && git -C "$R" worktree add -q --detach "$T/$CASE/cards/cfix" HEAD || fail "the fixture could not be made"
}
