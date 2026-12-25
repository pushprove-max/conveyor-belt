# SPDX-License-Identifier: Apache-2.0
# The same-file check's one model call and its waits on cards with no GitHub issue (sourced by lib/pick.sh, whose
# overlap() runs them): overlapcall() judges the queued issues and cards, ovlhistory() supplies bounded recently landed
# and verified already-done work, ovlparse() separates NONE/DEPENDS admission from semantic OUTCOME
# verdicts, ovllog() appends pick-time outcome records to OVLLOG, tcovl() writes or takes out a card's `Depends on:`
# line, and ovlended() takes out each such line whose card or issue ended without landing, or that names the entry's own
# parent.

# The call's time limit in seconds, max finished-work entries sent in the prompt, and the prompt before the cards.
OVERLAP_TIMEOUT=90
OVERLAP_HISTORY=20
OVERLAP='Queued issues are about to be built while other cards are being built (the cards on the belt). Two cards that
change the same lines of a file clash when the second one lands. Decide, for each queued issue in order, whether it
must wait for one of the cards on the belt or for a queued issue listed before it. The queued cards with no GitHub
issue, and the cards on the belt with no GitHub issue, are named by their card id (c<date>T<time>-<project>-0): a
queued card may wait only for a card on the belt. For DEPENDS, a queued issue may name only an issue number.
Answer DEPENDS only when the queued issue or card and that card or issue clearly change the same part of the same
file: both name the same function, the same test file or the same panel, for example. Sharing an area, a folder, or a
file many changes touch such as README.md is not enough. When in doubt, leave the issue or card out.
First, write one DEPENDS line for each queued issue or card that must wait:
#<the queued issue> DEPENDS #<the number of the card'"'"'s issue, or of a queued issue before it>: <the file both change>
<the queued card'"'"'s id> DEPENDS <#the number of the card'"'"'s issue, or the card id of the card on the belt>: <the file both change>
When no queued issue or card must wait, write this single line instead:
NONE
Then write one OUTCOME line for each queued issue or card. A complete match on the belt makes it wait.
Only a card on the belt or a finished card
with a landed commit can cover the same outcome. Queued work never counts, even when listed earlier.
A split part is a piece of its parent. Never credit its parent under any name, or credit an issue with its own
parts. A sibling counts only if it is on the belt or has a landed commit.
#<the queued issue> OUTCOME none: <brief reason>
#<the queued issue> OUTCOME <marginal|large|complete> BY <#N or card id or entry id>: <brief evidence>
<the queued card'"'"'s id> OUTCOME none: <brief reason>
<the queued card'"'"'s id> OUTCOME <marginal|large|complete> BY <#N or card id or entry id>: <brief evidence>
Write nothing else.'

# Parent references for this batch and a bounded history of landed and verified already-done cards, excluding:
# - split umbrellas (splitroot, jq/metrics.jq), blocked cards, and non-landed/non-verified closures (SHUT, OWNSHUT,
#   ENGSHUT, MOVEDOUT, Won't fix:, Replaced:, or any unknown closed reason);
# - any card whose logical issue or entry is currently queued or on the belt (retries of the same logical work).
# Deduplicates multiple finished cards for the same logical issue/entry/card keeping newest [time, card], and caps at
# OVERLAP_HISTORY entries ordered newest first by [time, card].
ovlhistory() { # <live card records> <q json> <belt json> <qc json> <bc json> <open issues>
  local tsv='' end='' all=${1:-} entries=/dev/null
  if [ -f "$TACARDS" ]; then entries=$TACARDS; fi
  if declare -F landedall >/dev/null; then
    tsv=$(landedall 2>/dev/null) || { echo "conveyor: overlap history could not read landed.tsv" >&2; tsv=''; }
  fi
  if declare -F endedrecs >/dev/null; then
    end=$(endedrecs 2>/dev/null) || { echo "conveyor: overlap history could not read ended.jsonl" >&2; end=''; }
  fi
  {
    [ -z "$tsv" ] || jq -cR 'split("\t") | select(length >= 2 and (.[1] | test("^[0-9]+$")))
      | {card: .[0], issue: (.[1] | tonumber), step: "landed", result: "ok", sha: (.[2] // ""), time: (.[3] // "")}' <<<"$tsv" 2>/dev/null || :
    [ -z "$end" ] || printf '%s\n' "$end"
    [ -z "$all" ] || printf '%s\n' "$all"
  } | jq -Rc 'fromjson? | objects' | jq -cs \
    --argjson q "${2:-[]}" --argjson b "${3:-[]}" --argjson qc "${4:-[]}" --argjson bc "${5:-[]}" \
    --argjson max "$OVERLAP_HISTORY" --slurpfile issues <(printf '%s\n' "$6") --slurpfile entries "$entries" \
    --arg fu "$FOLLOWUP" "$CARDEND$CARDKIND"'
    ($q + $b) as $iss_now
    | ($qc + ([$bc[]? | .entry | strings])) as $ent_now
    | ([$bc[]? | .card | strings]) as $card_now
    | (reduce (.[] | select(.step == "split")) as $s ({};
        reduce (($s.split.filed[]? | "#\(.)"), $s.split.cards[]?) as $id (.; .[$id] = "#\($s.issue)"))
      | reduce $issues[0][] as $i (.;
          if $i.umbrella then .["#\($i.number)"] = "#\($i.umbrella)"
          elif ($i | cardorigin($fu)) == "split-slice" then
            .["#\($i.number)"] = ($i.body | split("\n")[0] | slicenote | "#\(.p)")
          else . end
          | reduce ($i.parts[]?.number | numbers) as $n (.; .["#\($n)"] = "#\($i.number)"))
      | reduce ($entries[].cards[] | select(.parent and cardorigin($fu) == "split-slice")) as $e (.;
          reduce ($e.id, $e.card, $e.was[]? | strings) as $id (.; .[$id] = "#\($e.parent)"))) as $parents
    | map(select((.card | type) == "string"))
    | group_by(.card)
    | map(
        sort_by(.time // "")
        | . as $lines
        | ($lines | cardend) as $end
        | select($end != null)
        | ([$lines[] | select(.step == "picked") | .title | strings] | first // "") as $title
        | ([$lines[] | select(.step == "picked") | .entry | strings] | first // null) as $entry
        | (($end.issue // $lines[0].issue // 0) | if type == "number" then . else 0 end) as $issue
        | ($end.reason // "") as $reason
        | ($lines | map(select(.step != "closed")) | last | (. != null and .step == "split" and .result == "split")) as $umbrella
        | (if ($end.step == "landed" and (($end.result // "ok") == "ok")) then
             (if $end.done == "main" then "already-done" else "landed" end)
           elif ($end.step == "closed" and (($end.result // "ok") == "ok") and ($umbrella | not)
                 and (($reason | startswith("ALREADY-DONE: "))
                      or ($reason | startswith("Main is no longer red for "))
                      or ($reason | startswith("Not needed: ")))) then
             "already-done"
           else null end) as $kind
        | select($kind != null)
        | select(($issue == 0 or ($issue | IN($iss_now[]) | not))
                 and ($entry == null or ($entry | IN($ent_now[]) | not))
                 and ($lines[0].card | IN($card_now[]) | not))
        | {card: $lines[0].card, issue: $issue, entry: $entry, kind: $kind,
           time: ($end.time // ""), sha: ($end.sha // ""), title: ($title[0:200]),
           reason: ($reason[0:200]),
           _k: (if $issue != 0 then "i:\($issue)" elif $entry != null then "e:\($entry)" else "c:\($lines[0].card)" end)}
      )
    | group_by(._k) | map(max_by([.time, .card]) | del(._k))
    | sort_by([.time, .card]) | reverse | .[0:$max] as $history
    | (reduce ($bc[], $history[]) as $c ($parents;
        (.["#\($c.issue)"] // .[$c.entry // ""] // .[$c.card]) as $parent
        | if $parent then .[$c.card] = $parent else . end))
    | (($q + $b + [$history[].issue] | map("#\(.)")) + $qc + $card_now + [$history[] | .card, .entry | strings]) as $ids
    | {history: $history, parents: with_entries(select(.key | IN($ids[])))}'
}

# Builds the prompt sent by overlapcall(), keeping existing section headings intact and appending recently finished work
# only when non-empty.
ovlprompt() { # <q> <b> <open issues> <qc> <bc> <hist> <parents>
  printf '%s\n\n' "$OVERLAP"
  jq -r --argjson q "$1" --argjson b "$2" --argjson qc "$4" --argjson bc "$5" --argjson hist "$6" --argjson parents "$7" \
    --slurpfile r <(jq -c '.cards | arrays' "${TACARDS:-/dev/null}" 2>/dev/null || echo '[]') '
    def name: if $parents[.] then "\(.) (part of \($parents[.]))" else . end;
    def showc($id): "\($id | name) \(.title // "")\n\((.body // "")[0:4000])\n";
    def show: showc("#\(.number)");
    def showh: (.card | name) + (if .issue != 0 then " #\(.issue)" elif .entry != null then " \(.entry)" else "" end)
      + " (\(.kind)\(if .time != "" then " " + .time else "" end)\(if .sha != "" then ", sha " + .sha[0:12] else "" end)): \(.title)"
      + (if .kind == "already-done" and .reason != "" then " — \(.reason)" else "" end);
    . as $is | ($r[0] // []) as $r |
    "# The queued issues\n" + ([$q[] as $n | $is[] | select(.number == $n)] | map(show) | join("\n"))
    + (if $qc == [] then "" else "\n# The queued cards with no GitHub issue\n" + ([$qc[] as $e | first($r[] | objects | select(.id == $e)) | showc($e)] | join("\n")) end)
    + "\n# The cards on the belt\n" + (map(select(.number | IN($b[]))) | map(show) | join("\n"))
    + ([$bc[] | . as $c | (first($r[] | objects | select(.card == $c.card or (.id == $c.entry and $c.entry != null))) // {}) | .title = (.title // $c.title) | showc($c.card)] | if . == [] then "" else "\n" + join("\n") end)
    + (if $hist == [] then "" else "\n# Recently finished work\n" + ($hist | map(showh) | join("\n")) + "\n" end)' <<<"$3"
}

# Strictly parses <answer file> into admission (NONE/DEPENDS) and semantic OUTCOME verdicts.
# Lines whose second token is OUTCOME are validated separately so a malformed outcome line is refused (naming line and
# text) without breaking admission control. Any other unrecognized line still fails admission as before.
ovlparse() { # <answer file> <q> <b> <qc> <bc> <hist> <parents>
  local f=$1
  jq -Rsc --argjson b "$3" --argjson q "$2" --argjson qc "$4" --argjson bc "$5" --argjson hist "$6" --argjson parents "$7" '
    def num: if test("^#[0-9]+$") then .[1:] | tonumber else null end;
    def trim: gsub("^[[:space:]`*]+|[[:space:]`*]+$"; "");
    ($bc | map(.card)) as $bcards
    | (reduce (($b[] | "#\(.)"), $bcards[]) as $id ({}; .[$id] = $id)
       | reduce ($hist[] | select(.kind == "landed" and (.sha | type == "string" and test("^[0-9a-fA-F]+$")))) as $h (.;
           (if $h.issue != 0 then "#\($h.issue)" else $h.card end) as $id
           | .[$id] = $id | .[$h.card] = $id
           | if $h.entry then .[$h.entry] = $id else . end)) as $refs
    | split("\n") | to_entries | map({n: (.key + 1), raw: (.value | trim)}) | map(select(.raw != "")) as $rows
    | ($rows | map(select(.raw | test("^[^[:space:]:]+ OUTCOME([[:space:]:]|$)")))) as $orows
    | ($rows | map(select(.raw | test("^[^[:space:]:]+ OUTCOME([[:space:]:]|$)") | not))) as $arows
    | ($arows | map(.raw)) as $l
    | (if $l == ["NONE"] then {admission: "NONE", depends: [], out: "NONE"}
       else
         ([$l[] | capture("^(?<q>[^[:space:]:]+) DEPENDS (?<n>[^[:space:]:]+):[[:space:]]*(?<f>[^[:space:]][^\t]{0,198})$")] // null) as $c
         | if $c != null and $l != [] and ($c | length) == ($l | length) and ($c | map(.q) | unique | length) == ($c | length)
              and all($c[]; (.n | num) as $y | (.q | num) as $x
                | if $x != null then ($q | index([$x])) as $i | $y != null and $i != null and (($y | IN($b[])) or (($q | index([$y])) as $j | $j != null and $j < $i))
                  else (.q | IN($qc[])) and (($y != null and ($y | IN($b[]))) or (.n | IN($bcards[]))) end)
           then ($c | sort_by((.q | num) as $x | if $x == null then [1, 0] else [0, ($q | index([$x]))] end)) as $s
             | {admission: "DEPENDS",
                depends: ($s | map({q: ((.q | num) // .q), n: ((.n | num) // .n), file: .f})),
                out: ($s | map(if (.q | num) != null then "\(.q | num)\t\(.n | num)\t\(.f)" else "c:\(.q)\t\(.n | ltrimstr("#"))\t\(.f)" end) | join("\n"))}
           else {admission: null, depends: [], out: ""} end
       end) as $adm
    | def validref($t; $ref):
        $refs[$ref] as $id
        | $id != null and $id != $t and $parents[$id] != $t and $parents[$t] != $id;
    ($orows | map(
      . as $row
      | ([.raw | capture("^(?<t>[^[:space:]:]+)[[:space:]]+OUTCOME[[:space:]]+none(?:[[:space:]]*:[[:space:]]*(?<e>.*))?$")] | first) as $m0
      | ([.raw | capture("^(?<t>[^[:space:]:]+)[[:space:]]+OUTCOME[[:space:]]+(?<v>marginal|large|complete)[[:space:]]+BY[[:space:]]+(?<r>[^[:space:]:]+)(?:[[:space:]]*:[[:space:]]*(?<e>.*))?$")] | first) as $m1
      | if $m0 != null then
          ($m0.t | num) as $tx | (if $tx != null then "issue" else "card" end) as $tk
          | if ($tk == "issue" and ($tx | IN($q[]))) or ($tk == "card" and ($m0.t | IN($qc[])))
            then {ok: true, n: $row.n, raw: $row.raw, item: {target: $m0.t, targetKind: $tk, verdict: "none", ref: null, evidence: (($m0.e // "") | gsub("^[[:space:]]+|[[:space:]]+$"; "") | .[0:200])}}
            else {ok: false, n: $row.n, raw: $row.raw, reason: "unknown target \($m0.t)"} end
        elif $m1 != null then
          ($m1.t | num) as $tx | (if $tx != null then "issue" else "card" end) as $tk
          | if (($tk == "issue" and ($tx | IN($q[]))) or ($tk == "card" and ($m1.t | IN($qc[])))) | not
            then {ok: false, n: $row.n, raw: $row.raw, reason: "unknown target \($m1.t)"}
            elif validref((if $tk == "issue" then "#\($tx)" else $m1.t end); $m1.r) | not
            then {ok: false, n: $row.n, raw: $row.raw, reason: "invalid covering ref \($m1.r)"}
            else {ok: true, n: $row.n, raw: $row.raw, item: {target: (if $tk == "issue" then "#\($tx)" else $m1.t end), targetKind: $tk, verdict: $m1.v, ref: $m1.r, evidence: (($m1.e // "") | gsub("^[[:space:]]+|[[:space:]]+$"; "") | .[0:200])}} end
        else {ok: false, n: $row.n, raw: $row.raw, reason: "malformed OUTCOME line"} end)) as $parsed
    | ($parsed | map(select(.ok) | .item.target) | group_by(.) | map(select(length > 1) | .[0]) | INDEX(.)) as $dups
    | ($parsed | map(if .ok and $dups[.item.target] != null then {ok: false, n, raw, reason: "duplicate target \(.item.target)"} else . end)) as $final
    | ($final | map(select(.ok) | .item)) as $items
    | ($items | map(select(.verdict == "complete" and (.ref | IN($bcards[], ($b[] | "#\(.)")))))) as $covers
    | $adm + {
        covers: $covers,
        verdicts: $items,
        refused: ((if $adm.admission == null then
          if $arows == [] then [{line: 1, text: "", reason: "missing NONE or DEPENDS"}]
          else $arows | map({line: .n, text: .raw[0:300], reason: "invalid NONE or DEPENDS"}) end
          else [] end) + ($final | map(select(.ok | not) | {line: .n, text: (.raw[0:300]), reason})))
      }' < "$f"
}

# A DEPENDS wait can outlast the belt that was judged. Keep the covering card
# with the note so both picks can check it even when the empty belt skips a check.
declare -gA OVL_TOLD=()
ovlnote() { # <#issue or entry id>
  local card note lines
  if [ -n "${NOWONLY:-}" ] || [ -z "$1" ] || [ -z "${OVL_TOLD[$1]-}" ]; then echo null; return; fi
  read -r card note <<<"${OVL_TOLD[$1]}"
  if [ "$card" = - ]; then printf '%s\n' "$note"; return; fi # already landed when judged
  lines=$(stdb ask card "$card") || return 1
  if [ -z "$lines" ]; then
    # Archived landings stay in the landed list. A retried block does not.
    landedall | jq -Rsc --arg c "$card" --argjson note "$note" '
      if any(split("\n")[]; startswith($c + "\t")) then $note else null end'
  else
    jq -cs --argjson note "$note" 'if any(.step == "landed") or all(.step != "blocked" and .step != "closed")
      then $note else null end' <<<"$lines"
  fi
}
ovltell() { # <active cards> [waiting targets...]
  local target note notes active=$1
  shift
  notes=$(jq -r --argjson active "$active" '
    INDEX($active[]; if .issue == 0 then .card else "#\(.issue)" end) as $belt
    | .verdicts |= map(if .verdict | IN("large","marginal") then .did = "told"
      elif .target | IN($ARGS.positional[]) then .did = "waits" else . end)
    | tojson, (.verdicts[] | select(.did == "told") |
      "\(.target) \($belt[.ref].card // "-") " + ({overlap: "Do not repeat the work covered by \(.ref) (\(.verdict) overlap): \(.evidence)"} | tojson))' \
    --args "$@" <<<"${OVLARGS[5]}") || return 1
  {
    IFS= read -r 'OVLARGS[5]'
    while read -r target note; do OVL_TOLD[$target]=$note; done
  } <<<"$notes"
}

# Appends one overlap outcome line to OVLLOG (lib/paths.sh). Warns on stderr on failure
# without affecting admission control.
ovllog() { # <q> <b> <qc> <bc> <hist> <parsed json> <latencyMs> <sec> <rc> <use json> <error>
  local log=$OVLLOG row
  row=$(jq -cn \
    --arg time "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    --argjson q "$1" --argjson b "$2" --argjson qc "$3" --argjson bc "$4" --argjson hist "$5" \
    --argjson p "$6" --argjson ms "$7" --argjson sec "$8" --argjson rc "$9" \
    --argjson use "${10:-null}" --arg err "${11:-}" '
    ($use // {}) as $u |
    {
      time: $time,
      queued: $q,
      queuedCards: $qc,
      belt: $b,
      beltCards: ($bc | map(.card)),
      history: ($hist | map(.card)),
      admission: $p.admission,
      depends: $p.depends,
      verdicts: ($p.verdicts | map(.did //= "started")),
      refused: $p.refused,
      latencyMs: $ms,
      sec: $sec,
      rc: $rc,
      model: ($u.model // null),
      effort: ($u.effort // null),
      cli: ($u.cli // null),
      tokens: ($u.tokens // null),
      usage: ($u.usage // null),
      unread: ($u.unread // null),
      error: (if $err == "" then null else $err end)
    }' 2>/dev/null) || { echo "conveyor: overlap outcome log entry could not be formatted" >&2; return 0; }
  local logdir=${log%/*}
  { { [ "$logdir" = "$log" ] || mkdir -p "$logdir"; } && printf '%s\n' "$row" >> "$log"; } 2>/dev/null \
    || echo "conveyor: overlap outcome log $log could not be written" >&2
}

# One same-file judgement of every queued issue and queued card with no GitHub issue (overlap()): prints NONE, or one
# "<issue>\t<N>\t<file>" line for each issue that waits, N a card's issue on the belt or a queued issue before it, and
# one "c:<entry id>\t<N, or a card id>\t<file>" line for each such card that waits, on a card on the belt; else why not and fails.
# With the eighth argument, leave the answer and log fields for overlap() to log after applying the waits.
overlapcall() { # <the queued issues, a JSON array in queue order> <the belt's issues, a JSON array> <open issues json> <the control record> [<the queued cards' entry ids, a JSON array>] [<the belt's cards with no GitHub issue: {card, title, entry} list>] [<ovlhistory result>]
  local p d rc s a parsed qc=${5:-[]} bc=${6:-[]} hist='[]' parents='{}' t0 t1 us ms sec agent='' model='' use='null' err=''
  if [ "$#" -ge 7 ]; then
    jqget "$7" history hist parents parents || { OVLANS="the overlap history could not be read"; return 1; }
  fi
  p=$(ovlprompt "$1" "$2" "$3" "$qc" "$bc" "$hist" "$parents") \
    || { OVLANS="the issues could not be read"; return 1; }
  d=$(mktemp -d) || { OVLANS="no scratch folder"; return 1; }
  t0=${EPOCHREALTIME/[.,]/}
  if [ -n "${CONVEYOR_OVERLAP_CMD:-}" ]; then
    (cd "$d" && exec timeout --kill-after=10 "$OVERLAP_TIMEOUT" bash -c "$CONVEYOR_OVERLAP_CMD" <<<"$p" > "$d/answer" 2>/dev/null 8>&- 9>&-); rc=$?
    use='{"cli":"stub","effort":"low"}'
  else
    s=$(seat "${ASKSEAT:-builder}" "$4" 2>/dev/null) && jqget "$s" agent agent model model || { agent='' model=''; }
    s=$(askmodel "$d" "$OVERLAP_TIMEOUT" low "$4" "$p"); rc=$?
    [ ! -s "$d/model" ] || model=$(head -n 1 "$d/model")
    t1=${EPOCHREALTIME/[.,]/}; us=$((t1 - t0)); [ "$us" -ge 0 ] || us=0; ms=$(((us + 500) / 1000)); sec="$((ms / 1000)).$(printf '%03d' $((ms % 1000)))"
    [ -z "$agent" ] || use=$(askuse "$agent" "$d" "$model" low "$sec")
    [ -z "$s" ] || err=$s
  fi
  if [ -z "${t1:-}" ]; then
    t1=${EPOCHREALTIME/[.,]/}; us=$((t1 - t0)); [ "$us" -ge 0 ] || us=0; ms=$(((us + 500) / 1000)); sec="$((ms / 1000)).$(printf '%03d' $((ms % 1000)))"
  fi
  if [ "$rc" != 0 ] && [ ! -s "$d/answer" ]; then
    parsed='{"admission":null,"depends":[],"verdicts":[],"refused":[]}'
  elif ! parsed=$(ovlparse "$d/answer" "$1" "$2" "$qc" "$bc" "$hist" "$parents"); then
    err="${err:+$err. }Could not read the overlap answer"
    parsed='{"admission":null,"depends":[],"out":"","verdicts":[],"refused":[{"line":1,"text":"","reason":"unreadable answer"}]}'
  fi
  rm -rf "$d"
  jq -r '.refused[]? | "conveyor: overlap outcome line \(.line) refused (\(.reason)): \(.text)"' <<<"$parsed" >&2
  a=$(jq -r 'if .admission == null then ""
    elif .covers == [] then .out
    else (.covers[] | "cover\t\(.target)\t\(.ref)"), (if .out != "NONE" then .out else empty end) end' <<<"$parsed")
  if [ -z "$err" ] && [ "$rc" != 0 ]; then
    err="exit $rc; 124 is the ${OVERLAP_TIMEOUT}s timeout"
  elif [ -z "$err" ] && [ -z "$a" ]; then
    err="the answer was not NONE or DEPENDS lines, each of a queued issue on a card on the belt or an issue queued before it, or of a queued card on a card on the belt"
  fi
  OVLANS=${err:-$a}
  OVLARGS=("$1" "$2" "$qc" "$bc" "$hist" "$parsed" "$ms" "$sec" "$rc" "$use" "$err")
  if [ "$#" -lt 8 ] || [ -n "$err" ]; then ovllog "${OVLARGS[@]}"; fi
  [ "$#" -ge 8 ] || printf '%s\n' "$OVLANS"
  [ -z "$err" ]
}
. "${BASH_SOURCE[0]%/*}/ovlwait.sh" || return 1

# The same-file check's own wait in the record of the cards with no GitHub issue (TACARDS): add puts the line
# `Depends on: <card id>` (or `Depends on: #N` for an issue number) at the end of the body of the entry <entry id> and
# the card id or number in its ovlDeps; drop takes out that line and that item, only one ovlDeps lists. A line the body
# has already is not added or listed, so a drop never takes out a line the check did not write. Nor is the entry's
# own parent (its `parent`: a split part's umbrella, which waits for its parts): both would wait with no end. testpick()
# (lib/testaction.sh) waits on the line. One writer at a time, as tcadd() is. Fails when the record cannot be locked,
# read or written, or has no entry <entry id>.
tcovl() { # add|drop <entry id> <card id, or issue number>
  local lock rec
  { exec {lock}>>"$TACARDS.lock"; } 2>/dev/null && flock "$lock" || return 1
  rec=$(jq -ce '.cards | arrays' "$TACARDS" 2>/dev/null) &&
    TCOVLWAIT=$(jq -er --arg e "$2" --arg d "$3" '.[] | select(.id == $e) |
      if (.parent | tostring) == $d then "" else "waits" end' <<<"$rec") || { exec {lock}>&-; return 1; }
  if [ "$1" = add ] && [ -z "$TCOVLWAIT" ]; then exec {lock}>&-; return 0; fi
  jq -c --arg o "$1" --arg e "$2" --arg d "$3" '($d | if test("^[0-9]+$") then tonumber else . end) as $v | ("Depends on: " + if ($v | type) == "number" then "#\($v)" else $v end) as $l
    | {cards: map(if .id != $e then . else (.body // "" | split("\n")) as $b | (.ovlDeps // [] | arrays) as $w
      | if $o == "add" then (if ($b | index([$l])) != null then . else .body = ((.body // "") + "\n" + $l) | .ovlDeps = ($w + [$v] | unique) end)
        elif ($w | index([$v])) == null then .
        else .body = ($b | map(select(. != $l)) | join("\n")) | .ovlDeps = ($w - [$v]) | if .ovlDeps == [] then del(.ovlDeps) else . end end end)}' <<<"$rec" > "$TACARDS.new" \
    && mv -f "$TACARDS.new" "$TACARDS" || { rm -f "$TACARDS.new"; exec {lock}>&-; return 1; }
  exec {lock}>&-
}
# The waits the same-file check put on cards with no GitHub issue (overlap(), lib/pick.sh: each entry's ovlDeps) whose
# card or issue ended without landing go: a card id whose lines have a blocked or closed line and no landed one; an
# issue no longer open, or whose newest card has such lines; the entry's own parent (tcovl() no longer adds it, but a
# record can hold one from before). The lines of the retried cards are read too: a retry
# (`conveyor.sh retry`) moves a blocked card's lines there. Else the card would wait on it with no end. A line that
# cannot be taken out, or a retried file that cannot be read, is said in the log, and the next turn tries again.
ovlended() { # <open issues json>
  local e x r
  [ -s "${TACARDS:-}" ] && jq -e 'any(.cards[]?; (.ovlDeps // []) != [])' "$TACARDS" >/dev/null 2>&1 || return 0
  r=$(recordask ovlended <<<"[$(<"$TACARDS"),$1]") || return 1
  while IFS=$'\t' read -r e x; do
    [ -z "$e" ] || tcovl drop "$e" "$x" || echo "conveyor: the same-file check's Depends on: line for $x could not be taken out of card $e; it waits on it" >&2
  done <<<"$r"
}
