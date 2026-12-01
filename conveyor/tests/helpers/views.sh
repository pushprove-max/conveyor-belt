# SPDX-License-Identifier: Apache-2.0
# Case helpers from views.test.sh that other case files use too: each file that uses one sources this file.
# shellcheck disable=SC2154 # these helpers read names that the case calling them sets

# Each snapshot case of views.test.sh starts from these records and issues: one after another, its 20 snapshots were
# one 9 s case.
snapshotstart() {
  export TZ=UTC; setup '[]'; S=$ST; mkdir -p "$S"; d=$(date -u +%F)
  seatset model claude-sonnet-5-5; seatset reviewer gpt-6.1-sol
  pushed=$(git -C "$R" rev-parse HEAD); echo x > "$R/n.txt"; git -C "$R" add -A; git -C "$R" commit -qm next; ahead=$(git -C "$R" rev-parse HEAD)
  # One card per call: its steps in order, a minute apart from <day>T00:00. A session is $2 at list price, a review $1.
  B='{"tokens":{"claude":1000000,"codex":0},"usage":{"input":1000000,"write":0,"write1h":0,"read":0,"output":0},"model":"claude-sonnet-5-5"}'
  V='{"tokens":{"claude":0,"codex":500000},"usage":{"input":500000,"read":0,"output":0},"visible":"no","model":"gpt-6.1-sol"}'
  card() { # <issue> <day> <step[:result[:extra json]]>...: one jq for the card's lines, not one a line
    local n=$1 day=$2 m=0 a step res x; shift 2
    for a; do
      IFS=: read -r step res x <<<"$a"
      case $step in picked) x="{\"title\":\"T$n\"}" ;; build|fix) x=${x:-$B} ;; review) x=${x:-$V} ;; test) x='{"sec":60,"usage":{"input":0,"write":0,"write1h":0,"read":0,"output":0}}' ;; esac
      printf '%s\t%sT00:%02d:00Z\t%s\t%s\n' "$step" "$day" "$m" "${res:-ok}" "${x:-{\}}"; m=$((m + 1))
    done | jq -cR --arg c "c$n" --argjson i "$n" 'split("\t") as [$s, $t, $r, $x]
      | {card:$c,issue:$i,step:$s,time:$t,tokens:{claude:0,codex:0},result:$r,sha:"",reason:""} * ($x | fromjson)' >> "$S/cards.jsonl"
  }
  card 1 "$d" picked
  card 2 "$d" picked worktree brief
  card 3 "$d" picked worktree brief build
  card 4 "$d" picked worktree brief build review:NO-GO
  card 5 "$d" picked worktree brief build review:GO
  card 6 "$d" picked worktree brief build review:GO test:pass
  card 7 "$d" picked worktree brief build 'review:GO:{"tokens":{"claude":0,"codex":500000},"usage":{"input":500000,"read":0,"output":0},"visible":"yes: a new button","model":"gpt-6.1-sol"}' \
    'blocked:blocked:{"reason":"visible to customers or staff: needs Dana'"'"'s yes: a new button [this could not be posted on the issue]"}'
  card 8 "$d" picked worktree brief build 'blocked:blocked:{"reason":"review 1: no answer"}'
  card 9 "$d" picked worktree brief build review:GO test:pass "landed:ok:{\"sha\":\"$pushed\",\"product\":false}"
  card 10 "$d" picked worktree brief build review:NO-GO fix review:NO-GO fix review:NO-GO test:pass "landed:ok:{\"sha\":\"$ahead\",\"product\":true,\"leftover\":true,\"followups\":[100101,100102]}"
  card 11 "$(date -u -d '3 days ago' +%F)" picked worktree brief build review:NO-GO fix review:GO test:pass 'landed:ok:{"sha":"abc","product":false}'
  card 12 "$(date -u -d '10 days ago' +%F)" picked worktree brief build review:GO test:pass 'landed:ok:{"sha":"abd","product":false}'
  card 13 "$d" picked worktree brief build review:GO 'closed:ok:{"reason":"ALREADY-DONE: a.txt"}'
  # Card 12 was made by land-branch: its picked line names the branch.
  jq -c 'if .card == "c12" and .step == "picked" then .branch = "fast-12" else . end' "$S/cards.jsonl" > "$STUB/c" && mv "$STUB/c" "$S/cards.jsonl"
  # The open issues: 8 has a card; 22 and 23 are held by the control record (their backlog and dormant labels hold
  # nothing); 24 is a follow-up given its label by hand; 12 more qualify.
  # 25, 26 and 27 are labelled awaiting-deploy: in neither next nor held, though 26 is backlog and 27 a
  # follow-up. GitHub says when 25 got the label (the later of two times) and says nothing of 26 and 27.
  loop control hold 22 23 >/dev/null
  { issue 8 2026-01-01 backlog; issue 20 2026-02-02 P1; issue 21 2026-02-01 P2; issue 22 2026-01-01 backlog P0; issue 23 2026-01-01 backlog dormant
    issue 24 2026-03-01 conveyor-followup backlog; issue 27 2026-01-01 conveyor-followup awaiting-deploy P0; issue 26 2026-01-01 awaiting-deploy backlog P0; issue 25 2026-01-01 awaiting-deploy
    for i in 30 31 32 33 34 35 36 37 38 39; do issue $i 2026-04-$i; done; } | jq -cs . > "$STUB/issues.json"
  echo '{"data":{"repository":{"issues":{"nodes":[{"number":25,"timelineItems":{"nodes":[{"createdAt":"2026-11-02T00:00:00Z","label":{"name":"awaiting-deploy"}},
    {"createdAt":"2026-11-05T00:00:00Z","label":{"name":"awaiting-deploy"}},{"createdAt":"2026-11-07T00:00:00Z","label":{"name":"P1"}}]}},{"number":26,"timelineItems":{"nodes":[]}}]}}}}' > "$STUB/labelled"
  q() { jq -c "$1" <<<"$out"; }
}
