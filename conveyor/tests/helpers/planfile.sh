# SPDX-License-Identifier: Apache-2.0
# Case helpers of planfile.test.sh, the filing of a plan, and of its sibling plan tests (pf_setup, pf_bodies,
# pf_batch, pf_plain, pf_round, pf_nowrite, pf_journal): each file that uses them sources this file.
# shellcheck disable=SC2034 # PFID and the PFB bodies are read by the case file that sources this file

# The setup of a filing case: a fresh main with no issue (setup), and a clean copy of the immutable baseline plan
# template PFID (plan.json at planRev 4, decision/plan, mockup/ui, decision/batch, round 1 with no finding, and
# plan.md, ui.html, b2, b3, batch.json), built once per test run through template() with real `loop plan artifact`
# and `prvmanifest()`. Neither live worktrees nor filing journals are shared or cached.
pf_setup() {
  setup '[]'
  PFID=0123456789ab
  pf_vars
  template planfile pf_make || fail "the planfile template could not be made"
  rm -rf "$ST/plans/$PFID" && mkdir -p "$ST/plans" && chmod 700 "$ST/plans" \
    && cp -a "$FIXTURE.planfile/plans/$PFID" "$ST/plans/$PFID" \
    && cp -a "$FIXTURE.planfile/case/." "$T/$CASE/" \
    || fail "the planfile template could not be copied"
}
# <folder>: builds the immutable baseline plan fixture once per test run into <folder>/plans and <folder>/case,
# using real `loop plan artifact` and `prvmanifest()`, then discards the temporary workspace.
pf_make() (
  T=${1%/*} CASE=${1##*/}/_build
  export XDG_CONFIG_HOME=$1/_build/config
  unset GH_REPO CONVEYOR_NOW
  setup '[]'
  PFID=0123456789ab
  mkdir -p "$ST/plans/$PFID" && jq -cn --arg id "$PFID" '{id: $id, planRev: 1, cli: "codex", model: "gpt-6.1-sol", effort: "low", planusd: 5,
    state: "done", run: 1, pid: null, pstart: null, created: "2026-12-01T00:00:00Z", updated: "2026-12-01T00:00:00Z", reason: null}' > "$ST/plans/$PFID/plan.json" \
    || fail "the plan could not be written"
  pf_bodies
  loop plan artifact "$PFID" decision plan "$T/$CASE/plan.md" > /dev/null \
    && loop plan artifact "$PFID" mockup ui "$T/$CASE/ui.html" > /dev/null \
    || fail "the plan's artifacts could not be stored"
  pf_batch "$PFB2" "$PFB3"
  mkdir -p "$1/plans" "$1/case" && chmod 700 "$1/plans" \
    && cp -a "$ST/plans/$PFID" "$1/plans/$PFID" && rm -rf "$1/plans/$PFID/lock" "$1/plans/$PFID/filing" \
    && cp -a "$T/$CASE/plan.md" "$T/$CASE/ui.html" "$T/$CASE/b2" "$T/$CASE/b3" "$T/$CASE/batch.json" "$1/case/" \
    && rm -rf "$1/_build" || fail "the planfile template could not be kept"
)
# Baseline issue bodies PFB1 (the umbrella), PFB2, PFB3 (a UI child of lines M1-5 of the mockup) and PFB3N.
pf_vars() {
  PFB1=$'## Cause\nThe plan needs one parent: Umbrella of the plan stepper.\n\nBenefit: one place to follow the plan.\n\n## Done when\n- Each child is a part of it.'
  PFB2=$'## Cause\nA batch is lost: Store the plan batch.\n\nBenefit: no batch is lost.\n\n## Done when\n- The batch is kept.'
  PFB3=$'## Cause\nNo start: Draw the start button.\n\nBenefit: a plan can start.\n\nMockup lines: M1-5\n\n## Controls\n- "Start": starts the plan, and the stepper shows its first step.\n\n## Data\n- the plan batch (M1-M5): written by part 2; read again: page load only\n\n## Done when\n- The button shows.\n- A test clicks "Start" and sees the first step.\n\n## Chain\n- the plan batch: conveyor.sh plan start -> the stepper shows the batch\'s first step.'
  # PFB3N: PFB3 with no `Mockup lines:` line, its Data bullet in the form of a body with no mockup (filing_data.py).
  PFB3N=${PFB3/$'Mockup lines: M1-5\n\n'/} PFB3N=${PFB3N/' (M1-M5)'/} PFB3N=${PFB3N/'; read again: page load only'/}
}
# A good plan and its batch: the plan $T/$CASE/plan.md (three items), the mockup $T/$CASE/ui.html (a button on line 3),
# and the bodies PFB1, PFB2, PFB3 and PFB3N.
pf_bodies() {
  printf '%s\n' '# Plan' 'Approved mockup: ui.html' '' '## Work items' '' '- Umbrella of the plan stepper.' '- Store the plan batch.' '- Draw the start button.' > "$T/$CASE/plan.md"
  printf '%s\n' '<html>' '<body>' '<button>Start</button>' '<p>a plan</p>' '</body></html>' > "$T/$CASE/ui.html"
  pf_vars
}
# <body 2> <body 3> [<jq filter>]: write b2, b3 and batch.json in $T/$CASE without touching the plan's stored state.
pf_batch_write() {
  # The bodies go to jq by file: one argument over 128 KiB (a long body) is refused by Linux.
  printf '%s' "$1" > "$T/$CASE/b2" && printf '%s' "$2" > "$T/$CASE/b3" || fail "the bodies could not be written"
  jq -nc --arg b1 "$PFB1" --rawfile b2 "$T/$CASE/b2" --rawfile b3 "$T/$CASE/b3" '{plan: "plan", mockup: "ui", issues: [{title: "Plan stepper", body: $b1},
    {title: "Plan batch store", body: $b2}, {title: "Start button", body: $b3}]} | '"${3:-.}" > "$T/$CASE/batch.json" \
    || fail "the batch could not be written"
}
# <body 2> <body 3> [<jq filter>]: the plan's batch, @1 with PFB1, given to the filter (each value it makes written, a
# line each), stored as its decision batch, then a review round of the plan as it is now (pf_round).
pf_batch() {
  pf_batch_write "$@"
  loop plan artifact "$PFID" decision batch "$T/$CASE/batch.json" > /dev/null || fail "the batch could not be stored"
  pf_round '[]'
}
# The decision plain: the plan's items with no mockup named, for a batch with no mockup (pf_batch's filter
# 'del(.mockup) | .plan = "plain"').
pf_plain() {
  printf '%s\n' '# Plan' '' '## Work items' '' '- Umbrella of the plan stepper.' '- Store the plan batch.' '- Draw the start button.' > "$T/$CASE/plain.md"
  loop plan artifact "$PFID" decision plain "$T/$CASE/plain.md" > /dev/null || fail "the plain plan could not be stored"
}
# <findings json>: review round 1 of the plan, done, of its planRev and artifacts now (its key from the engine's own
# prvmanifest()), with those findings.
pf_round() {
  local d=$ST/plans/$PFID m rc=0 err
  m=$( . "$SRC/lib/planreview.sh" && m=$(prvmanifest "$d/artifacts") && p_sha256 <<<"$m" ) 2> "$T/$CASE/pf-round.err" || rc=$?
  if [ "$rc" != 0 ] || ! [[ $m =~ ^[0-9a-f]{64}$ ]]; then
    err=$(cat "$T/$CASE/pf-round.err" 2>/dev/null); rm -f "$T/$CASE/pf-round.err"
    fail "the artifacts' manifest could not be read: $m $err"
  fi
  rm -f "$T/$CASE/pf-round.err"
  mkdir -p "$d/reviews/1" && chmod 700 "$d/reviews" "$d/reviews/1" \
    && jq -cn --slurpfile p "$d/plan.json" --arg m "$m" --argjson f "$1" \
      '{round: 1, key: {commitSha: "x", planRev: $p[0].planRev, artifactManifestSha: $m}, state: "done", pid: null, pstart: null, stale: false, staleWhy: null,
        reason: null, seats: [{seat: 1, role: "reviewer", status: "ok"}], consensus: {of: 1, ok: 1, failed: 0}, findings: $f}' \
      > "$d/reviews/1/round.json.$BASHPID" && chmod 600 "$d/reviews/1/round.json.$BASHPID" \
    && mv -f "$d/reviews/1/round.json.$BASHPID" "$d/reviews/1/round.json" \
    || { rm -f "$d/reviews/1/round.json.$BASHPID"; fail "the round could not be written"; }
}
# <why>: the case fails when anything was written to GitHub (an issue filed, a part attached) or a filing was kept.
pf_nowrite() {
  [ ! -e "$STUB/filed" ] && [ ! -e "$STUB/subs" ] && [ ! -e "$ST/plans/$PFID/filing" ] || fail "$1 wrote to GitHub or kept a filing: $(cat "$STUB/filed" "$STUB/subs" 2>/dev/null)"
}
pf_journal() { jq -c "$1" "$ST/plans/$PFID/filing/journal.json" 2>/dev/null; } # <jq filter>: of the filing journal
