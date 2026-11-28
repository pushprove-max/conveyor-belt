#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# watch-alerts.sh [--once | --fresh] -- the Foreman's alerts watcher, run by waiter.sh. Once a minute it reads the Board's data
# file (data.js, `window.DASH = {...};`), which the host file names as foreman.board, runs the Board's alert rules over
# its usage limit and Metrics steps and the open decisions of the Foreman's own projects, and on any active alert not
# seen yet puts one wake in pending, one line per alert, and exits. An alert's id is <key>-<since epoch>: the key,
# without that stamp, is in alerts-seen.txt from its wake until it is no longer active, so one condition wakes once
# while it lasts, and again when it clears and comes back.
# With no data file named, or none readable yet, it still alerts on those decisions.
# For tests: --once (one poll: exit 0 with a wake put, 1 with nothing new).
set -u
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh" || exit 1
SEEN=$FD/alerts-seen.txt
mkdir -p "$FD" && touch "$SEEN" || exit 1
# rules <limit> <decisions> [<steps>]: the Board's alert rules (dashboard_alerts.jq) over them; each active alert {key,
# line}. steps: the Board's Metrics steps (every card's steps of the last 25 h), which the cache-write alert names the
# card step of each session that wrote cache by; each is a part of its own, read from a file (a busy day's steps can
# be over the size of one command argument).
rules() {
  local out
  out=$(jq -cn --slurpfile parts <(printf '%s\n' "{\"limit\": $1, \"needsMax\": {\"decisions\": $2}}"
        [ -z "${3:-}" ] || jq -c '{metrics: {steps: .}}' <<<"$3") --argjson srcs '[]' \
      --argjson preva '[{}]' --argjson now "$(date +%s)" -f "$FHERE/../../.claude/scripts/dashboard_alerts.jq" 2>/dev/null) \
    || return 1
  # Cut at 1000 characters: a cache-write alert naming its five card steps runs past 600.
  jq -c '.alerts // [] | .[] | objects | select(.id | strings)
    | {key: (.id | sub("-[0-9]{9,}$"; "")), line: (.text // .id | tostring | gsub("\\s+"; " ") | .[0:1000])}' <<<"$out" 2>/dev/null
}
# decisions: the owner's open decisions of the Foreman's own projects, one JSON array: {id, askedAt, question} each,
# {read: <repo>} for a project whose ledger was read, and {unread: <repo>} for one whose ledger does not read.
decisions() {
  local repo main d
  # The owner's open decisions are each project's, so they are read from the ledger of each of the Foreman's own
  # records (lib.sh mine; .claude/metrics/decisions.jsonl in its checkout, lib.sh ledger), each named for its project, never from
  # the Board's Needs panel, which shows the one ledger of the Board's checkout whichever Foreman reads it.
  mine | while IFS=$'\t' read -r repo main; do
    if main=$(ledger "$repo" "$main") && d=$(jq -cs --arg r "$repo" 'group_by(.id) | map(last) | .[] | select(.answeredAt == null)
        | {id: "\($r)-\(.id)", askedAt, question: "\($r): \(.question)"}' "$main/.claude/metrics/decisions.jsonl" 2>/dev/null); then
      [ -z "$d" ] || printf '%s\n' "$d"; jq -cn --arg r "$repo" '{read: $r}'
    else jq -cn --arg r "$repo" '{unread: $r}'; fi
  done | jq -cs .
}
# fresh (--fresh): run by lib.sh pending_fresh before a stop relays the pending wakes. Each question line of a wake
# whose decision is no longer open in its project's ledger is taken out: the owner answered it while the wake waited
# for the turn to end (a picker left open over an hour). A wake with no line left is removed. A line of a project whose
# ledger was not read (it does not read, or the records do not) is kept. Prints the number of wakes removed whole.
QLINE='Alert: Question waiting on the owner over 1 h: '
fresh() {
  local f decs live read t n=0
  grep -qsF -- "$QLINE" "$PENDING"/*.wake || { echo 0; return 0; }
  decs=$(decisions) && live=$(rules null "$(jq -c 'map(select(has("id")))' <<<"$decs")") \
    && live=$(jq -Rsc 'split("\n")' < <(jq -r '"Alert: \(.line)"' <<<"$live")) \
    && read=$(jq -c 'map(.read | strings)' <<<"$decs") || { echo 0; return 1; }
  for f in "$PENDING"/*.wake; do
    [ -f "$f" ] && grep -qF -- "$QLINE" "$f" || continue
    t=$(jq -Rrs --arg p "$QLINE" --argjson live "$live" --argjson read "$read" 'rtrimstr("\n") | split("\n")
      | map(select((startswith($p) | not) or IN($live[]) or (.[($p | length):] as $l | all($read[]; . as $r | $l | startswith("\($r): ") | not))))
      | join("\n")' "$f") || continue
    if [ -z "$t" ]; then rm -f "$f" && n=$((n + 1)); elif [ "$t" != "$(cat "$f")" ]; then printf '%s\n' "$t" > "$f.tmp" && mv -f "$f.tmp" "$f"; fi
  done
  echo "$n"
}
poll() { # 0 when a wake was put in pending
  local data lim steps board decs all new
  # data.js is {updatedAt, panels}, with no alerts of its own: the Board's rules run here over the 7-day limit of its
  # Health panel (the account's, the same for every Foreman) and its Metrics steps. The object alone is read: what is
  # before its first { (window.DASH =) and after its last } (;) is not JSON.
  lim='' steps=''
  if data=$(jq -er '.foreman.board | strings' "$HOSTF" 2>/dev/null); then
    [[ $data != "~/"* ]] || data=$HOME/${data#"~/"}
    if data=$(cat "$data" 2>/dev/null); then
      data=${data#"${data%%\{*}"}; data=${data%"${data##*\}}"}
      lim=$(jq -c '.panels.health.data.limit | objects' <<<"$data" 2>/dev/null) || lim=
      steps=$(jq -c '.panels.metrics.data.steps | arrays' <<<"$data" 2>/dev/null) || steps=
    fi
  fi
  # With no Board named, none that reads, or a limit its rules cannot read, the limit is unknown: its alerts seen stay
  # seen (every key but a question's), so a Board that reads again does not wake one still active.
  [ -n "$lim" ] && board=$(rules "$lim" '[]' "$steps") || board=$(grep -v '^question-' "$SEEN" | jq -Rc '{key: .}')
  # The owner's open decisions (decisions). A ledger that does not read is passed over here (the live summary names
  # it), and its project's questions seen stay seen (question-<repo>-*), so a ledger that reads again does not wake one
  # already reported. They run apart from the limit, so no Board holds them up.
  decs=$(decisions) || return 1
  kept=$(jq -c --rawfile seen "$SEEN" '($seen | split("\n")) as $s | .[] | .unread | strings | . as $r
    | $s[] | select(startswith("question-\($r)-")) | {key: .}' <<<"$decs") || return 1
  all=$(rules null "$(jq -c 'map(select(has("id")))' <<<"$decs")") || return 1
  all=$(printf '%s\n' "$board" "$kept" "$all" | sed '/^$/d')
  new=$(jq -c --rawfile seen "$SEEN" '($seen | split("\n")) as $s | select(.key | IN($s[]) | not)' <<<"$all") \
    || return 1
  [ -z "$new" ] || jq -r '"Alert: \(.line)"' <<<"$new" | pending_put || return 1
  # Only the alerts active now stay seen: one that clears and comes back wakes again.
  jq -r .key <<<"$all" | sort -u > "$SEEN.tmp" && mv "$SEEN.tmp" "$SEEN" || return 1
  [ -n "$new" ]
}
[ "${1:-}" != --fresh ] || { fresh; exit; }
while :; do
  poll && exit 0
  [ "${1:-}" != --once ] || exit 1
  sleep 60
done
