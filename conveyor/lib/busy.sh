# SPDX-License-Identifier: Apache-2.0
# Why is this machine busy: the processes running now, each given to the card that owns it (`conveyor.sh why`,
# `conveyor.sh work`, the Board's Work now view). Sourced, never run.
# A card owns a process when the process, or the nearest process above it, works in the card's folder under the cards
# folder of any project of the host file's records (its worktree, or a folder beside it named after it, as a review's
# <card>.rv, or a main run's mainrun/<card>, mainrun/<card>.speed and the like): a test runner's worker that works in
# /tmp is the card's through its parents. An open card also owns its own engine process (the pid its worktree record
# names, while it runs and started then), which works in the project's main folder, and so what that process starts
# there. A worktree removed under a process still names it (Linux reads it as
# "<folder> (deleted)"). An open card's process is in its card's live step. The card is open while its records name no end (landed, closed, blocked) and the loop
# that made its worktree runs (as health's gone); else it is closed, and what it still runs is left over.
. "${BASH_SOURCE[0]%/*}/claudelast.sh" || return 1 # rollout(): a Codex card's session file (busy_context)

# The busy line: a process that used at least this share of one core (in percent) over the look is busy.
BUSY_MIN=5

# Every process now, one a line, tab-separated: pid, parent, CPU (percent of one core over the last <seconds>, - with
# none), folder it works in, command, RAM (its resident memory in MB, - with none) and disk I/O (the MB a second it read
# and wrote between its two I/O reads, which take in the <seconds>, - with none). Linux reads /proc twice, <seconds>
# apart (a process's I/O only when /proc lets this user read it: its own, or all as root); macOS asks ps (its %CPU,
# a recent average, whatever <seconds>, and its RSS; it gives no disk I/O of a process). Both read the folders all at
# once (p_cwds, lib/portable.sh); Linux reads the commands with p_procs.
busy_table() { # <seconds>
  local a b hz pg ia='' ib='' t0 t1 t2 t3 iolook=0
  if [ -r /proc/self/stat ]; then
    hz=$(getconf CLK_TCK 2>/dev/null) && [ "${hz:-0}" -gt 0 ] || hz=100
    pg=$(getconf PAGESIZE 2>/dev/null) && [ "${pg:-0}" -gt 0 ] || pg=4096
    # The I/O scans are outside the two CPU reads, so the CPU's time is the look's alone, as it is divided by. The I/O
    # read between the two scans spans the CPU reads and the look too, so it is divided by the time from the middle of
    # the first scan to the middle of the second (microseconds, EPOCHREALTIME without its point), not by the look.
    a=''; [ "$1" = 0 ] || { t0=${EPOCHREALTIME//[!0-9]/}; ia=$(grep -sH -E '^(read|write)_bytes:' /proc/[0-9]*/io); t1=${EPOCHREALTIME//[!0-9]/}
      a=$(cat /proc/[0-9]*/stat 2>/dev/null); sleep "$1"; }
    b=$(cat /proc/[0-9]*/stat 2>/dev/null)
    [ "$1" = 0 ] || { t2=${EPOCHREALTIME//[!0-9]/}; ib=$(grep -sH -E '^(read|write)_bytes:' /proc/[0-9]*/io); t3=${EPOCHREALTIME//[!0-9]/}
      iolook=$(((t2 + t3 - t0 - t1) / 2)); }
    { echo @a; [ -z "$a" ] || printf '%s\n' "$a"
      echo @b; printf '%s\n' "$b"
      echo @ia; [ -z "$ia" ] || printf '%s\n' "$ia"
      echo @ib; [ -z "$ib" ] || printf '%s\n' "$ib"
      echo @d; p_cwds
      echo @p; p_procs
    } | awk -v look="$1" -v iolook="$iolook" -v hz="$hz" -v pg="$pg" '
      /^@/ { s = $0; next }
      s == "@a" || s == "@b" { p = $1; r = $0; i = index(r, " ("); j = length(r); while (j > 0 && substr(r, j, 1) != ")") j--
        c = substr(r, i + 2, j - i - 2); n = split(substr(r, j + 2), f, " ")
        if (s == "@a") { t1[p] = f[12] + f[13]; next }
        t2[p] = f[12] + f[13]; pp[p] = f[2]; cmd[p] = c; rss[p] = f[22]; next }
      s == "@ia" || s == "@ib" { split($0, q, ":"); p = q[1]; sub(/^\/proc\//, "", p); sub(/\/io$/, "", p)
        if (s == "@ia") io1[p] += q[3]; else io2[p] += q[3]; next }
      s == "@d" { i = index($0, "\t"); cwd[substr($0, 1, i - 1)] = substr($0, i + 1); next }
      s == "@p" { p = $1; r = $0; sub(/^ *[0-9]+ +[0-9]+ /, "", r); if (r != "") cmd[p] = r }
      END { for (p in t2) { u = "-"; if (look > 0 && (p in t1)) u = sprintf("%.1f", (t2[p] - t1[p]) * 100 / hz / look)
        m = (rss[p] ~ /^[0-9]+$/) ? sprintf("%.1f", rss[p] * pg / 1048576) : "-"
        o = (iolook > 0 && (p in io1) && (p in io2) && io2[p] >= io1[p]) ? sprintf("%.1f", (io2[p] - io1[p]) / 1048576 / (iolook / 1000000)) : "-"
        x = cmd[p]; gsub(/\t/, " ", x); y = cwd[p]; gsub(/\t/, " ", y); printf "%s\t%s\t%s\t%s\t%s\t%s\t%s\n", p, pp[p], u, y, x, m, o } }'
    return 0
  fi
  { echo @d; p_cwds
    echo @p; LC_ALL=C ps -A -o pid= -o ppid= -o pcpu= -o rss= -o args= 2>/dev/null
  } | awk '
    /^@/ { s = $0; next }
    s == "@d" { i = index($0, "\t"); cwd[substr($0, 1, i - 1)] = substr($0, i + 1); next }
    s == "@p" { r = $0; sub(/^ *[0-9]+ +[0-9]+ +[0-9.]+ +[0-9]+ ?/, "", r); gsub(/\t/, " ", r); y = cwd[$1]; gsub(/\t/, " ", y)
      printf "%s\t%s\t%s\t%s\t%s\t%.1f\t-\n", $1, $2, $3, y, r, $4 / 1024 }'
}

# The processes of the table on stdin (busy_table's lines) as one JSON array, each {pid, ppid, cpu (null with no look),
# ramMB and ioMBps (null with none), command, parents (the pids above it, nearest first), card (its owner's id, else
# null), project (its owner's repo, else null)}, read with the projects <records> (busy_recs: [{repo, cards, pids}]).
# The processes of this command (the shell <self> and all under it) are left out.
busy_procs() { # <records> <self>
  jq -Rn --argjson rs "$1" --argjson me "$2" '
    [inputs | split("\t") | select(length >= 5 and (.[0] | test("^[0-9]+$")))
      | {pid: (.[0] | tonumber), ppid: (.[1] | tonumber? // 0), cpu: (.[2] | tonumber? // null), cwd: .[3],
         command: .[4], ramMB: (.[5] | tonumber? // null), ioMBps: (.[6] | tonumber? // null)}] as $all
    | ($all | map({key: (.pid | tostring), value: .}) | from_entries) as $by
    | def up: [limit(64; recurse($by[(.ppid | tostring)] // empty; .pid > 1)) | .pid] | .[1:];
      def card: (.pid | tostring) as $p | (.cwd as $w | first($rs[] | .cards as $c | select($w | startswith($c + "/")) | .repo as $r | $w[($c | length) + 1:]
        | split("/") | (if .[0] == "mainrun" then .[1] // "" else .[0] end) | sub(" \\(deleted\\)$"; "") | split(".")[0]
        | select(test("^c[0-9]{8}T[0-9]{6}-([A-Za-z0-9-]*-)?[0-9]+$")) | {card: ., project: $r}))
        // first($rs[] | .repo as $r | (.pids // {})[$p] // empty | {card: ., project: $r});
    [$all[] | . + {parents: up} | select(.pid != $me and (.parents | index($me) | not))
      | ([.] + [.parents[] | $by[tostring] // empty]) as $line
      | (first($line[] | card) // {card: null, project: null}) as $o
      | {pid, ppid, cpu, ramMB, ioMBps, command, parents, card: $o.card, project: $o.project}]'
}

# The cards <ids...> of the project whose cards folder is <cards> and card records <records file>, as one JSON object
# by id: {issue (null for a main-red fix card, issue 0), step (an open card's step from its record or live file, as On
# the Belt derives it; null for a closed one), closed, context (an open card's, busy_context; null for a closed one)}.
# A card the records do not name is closed.
busy_cards() { # <cards> <records file> <id>...
  local id e p t k has_u bs bf rs u lv stepdefs o='{}' s x c=$1 rd=$2 row
  shift 2
  [ $# -gt 0 ] || { echo '{}'; return 0; }
  stepdefs=$(sed -n '/^def stepname:/p; /^def lateststart:/,/;$/p' "${BASH_SOURCE[0]%/*}/../jq/rows.jq")
  while IFS= read -r row; do
    IFS=$'\x1f' read -r id e p t k has_u bs bf rs u <<<"$row"
    s=null x=null
    if [ "$e" = false ] && [ -n "$p" ] && p_alive "$p" "$t"; then
      if [ "$bf" = false ] && [ -n "$bs" ]; then
        s=$bs
      else
        lv=$(jq -r "$stepdefs"'.step | stepname // empty' "$c/$id.live" 2>/dev/null)
        s=${lv:-${bs:-$rs}}
      fi
      [ -n "$s" ] && s=$(jq -cn --arg s "$s" '$s') || s=null
      x=$(busy_context "$c" "$id")
      e=false
    else
      e=true
    fi
    o=$(jq -c --arg k "$id" --argjson s "$s" --argjson e "$e" --argjson x "$x" --arg ik "$k" --argjson hu "$has_u" --arg iu "$u" '
      ($k | capture("-(?<n>[0-9]+)$").n | tonumber | if . == 0 then null else . end) as $n
      | .[$k] = {issue: $n, step: $s, closed: $e, context: $x}
        + (if $ik != "" then {issueKey: $ik} elif $n != null then {issueKey: "#\($n)"} else {} end)
        + (if $hu then {issueUrl: (if $iu != "" then $iu else null end)} else {} end)' <<<"$o")
  done < <(jq -rn "$stepdefs"'
      def stepline: lateststart // (map(select(.step | IN("brief", "build", "decision", "fix", "rebase", "review", "test", "picked"))) | last);
      def stepof($l): if $l == null then null elif $l.step == "start" then $l.of | stepname elif $l.step == "picked" then "brief" elif $l.step == "brief" then "build" elif $l.step == "decision" then "decision" elif $l.step | IN("build", "fix", "rebase") then "review"
        elif $l.step == "test" then (if $l.result == "fail" then "fix" elif $l.result == "held" then "tests" elif $l.before == "review" then "review" else "landing" end)
        elif $l.result == "GO" then "tests" elif $l.result == "NO-GO" then "fix" else "review" end;
      $ARGS.positional as $ids
      | reduce (inputs | objects | select((.card | type) == "string" and (.card as $c | $ids | index($c)))) as $r ({};
          .[$r.card] |= ((. // {ended: false, hasUrl: false, log: []}) | if ($r.step | IN("landed", "closed", "blocked")) then .ended = true else . end
            | if ($r.step == "start" or ($r.step | IN("decision", "brief", "rebase", "picked", "blocked")) or ($r.step | stepname)) then .log += [$r] else . end
            | if $r.step == "worktree" and ($r.pid | type) == "number" then .pid = $r.pid | .started = ($r.started // "") else . end
            | if ($r.key | type) == "string" and $r.key != "" then .key = $r.key else . end
            | if ($r | has("url")) then .hasUrl = true | .url = (if ($r.url | type) == "string" then $r.url else "" end) else . end))
      | . as $k | $ids[]
      | (if $k[.] then $k[.].log | lateststart else null end) as $b
      | (if $k[.] then $k[.].log | stepline | stepof(.) else null end) as $rs
      | [., (if $k[.] then $k[.].ended else true end), ($k[.].pid // ""), ($k[.].started // ""), ($k[.].key // ""), ($k[.].hasUrl // false), ($b.of | stepname // ""), (if $b then $b.finished else "" end), ($rs // ""), ($k[.].url // "")]
      | map(tostring) | join("\u001f")' --args "$@" < "$rd" 2>/dev/null)
  echo "$o"
}

# The context of card <id>'s newest session output in the cards folder <cards> (<id>.out, <id>.events or a review's
# <id>.<name>.events), as one JSON object {tokens, cacheHitPct (the cached tokens' share of them, to one decimal
# place)}: of a Claude output, its main session's last answer (its input, cache read and cache write tokens, as
# claudelast() reads ctx, lib/claudelast.sh); of a Codex output, the last request of the session file Codex keeps of it
# (rollout(): its input tokens, of which cached_input_tokens are cached). null when it has none.
busy_context() { # <cards> <id>
  local f cli u='' roll
  f=$({ p_mtimes "$1/$2.out" "$1/$2.events" "$1/$2".*.events || :; } | sort -n | tail -n 1); f=${f#* }
  [ -n "$f" ] && [ -f "$f" ] || { echo null; return 0; }
  cli=$(head -n 1 -- "$f" 2>/dev/null | jq -r 'if .type == "system" and .subtype == "init" then "claude" elif .type == "thread.started" then "codex" else empty end' 2>/dev/null)
  case $cli in
    claude) u=$(PYTHONPATH="$HERE" python3 -S -c 'import sys
if sys.path[:1] == [""]: del sys.path[0]
import json
from pylib.dispatch import backwards

with open(sys.argv[1], "rb") as events:
    for line in backwards(events):
        if b"\"assistant\"" not in line or b"\"usage\"" not in line:
            continue
        try:
            row = json.loads(line)
        except ValueError:
            continue  # The last event can still be in flight.
        if not isinstance(row, dict) or row.get("type") != "assistant" or row.get("parent_tool_use_id") is not None:
            continue
        message = row.get("message")
        if isinstance(message, dict) and isinstance(message.get("usage"), dict):
            print(json.dumps(message["usage"]))
            break
' "$f" | jq -c "{t: ($CLCTXOF), r: .cache_read_input_tokens}") ;;
    codex) roll=$(rollout "$f") && [ -n "$roll" ] && u=$({ grep '"token_count"' "$roll" || :; } | tail -n 1 \
        | jq -c '.payload.info.last_token_usage | {t: (.input_tokens | numbers), r: ((.cached_input_tokens | numbers) // 0)}' 2>/dev/null) ;;
  esac
  jq -cn --argjson u "${u:-null}" 'if $u == null then null else {tokens: $u.t, cacheHitPct: (if $u.t > 0 then $u.r / $u.t * 1000 | round / 10 else null end)} end' 2>/dev/null || echo null
}

# The engine processes of the open cards of <records file> (a card's last worktree record's pid, while its records name
# no end and that pid runs and started when the record says), as one JSON object {"<pid>": "<card>"}.
busy_pids() { # <records file>
  local id p t o='{}'
  while IFS=$'\t' read -r id p t; do
    p_alive "$p" "$t" || continue
    o=$(jq -c --arg k "$p" --arg c "$id" '.[$k] = $c' <<<"$o")
  done < <(jq -rn 'reduce (inputs | objects | select((.card | type) == "string")) as $r ({};
      .[$r.card] |= ((. // {}) | if ($r.step | IN("landed", "closed", "blocked")) then .ended = true else . end
        | if $r.step == "worktree" and ($r.pid | type) == "number" then .pid = $r.pid | .started = ($r.started // "") else . end))
    | to_entries[] | select(.value.ended != true and .value.pid != null) | [.key, .value.pid, .value.started] | @tsv' 2>/dev/null < "$1")
  echo "$o"
}

# The projects of the host file's records (projects(), lib/machine.sh), this one first, as one JSON array of {repo,
# cards (its cards folder, as the kernel names it), read (its card records), pids (busy_pids), engine (busy_engine)}. Another record's folders are those its
# own commands use (its `conveyor.sh state-dir`, and the cards folder's name kept there); a record whose cards folder
# was never made has no cards, and is left out.
busy_recs() {
  local me o r m e st k c
  me=$(cd "$MAIN" 2>/dev/null && pwd -P) || me=$MAIN
  c=$(cd "$CARDS" 2>/dev/null && pwd -P) || c=$CARDS
  o=$(jq -cn --arg r "$REPO" --arg c "$c" --arg d "$READ" --argjson p "$(busy_pids "$READ")" --argjson e "$(busy_engine "$SAYS")" '[{repo: $r, cards: $c, read: $d, pids: $p, engine: $e}]')
  while IFS=$'\t' read -r r m e; do
    [ "$(cd "$m" 2>/dev/null && pwd -P)" != "$me" ] || continue
    st=$(env -u CONVEYOR_CARDS CONVEYOR_MAIN="$m" bash "$HERE/conveyor.sh" state-dir 2>/dev/null) && k=$(keptcards "$st/cards-folder") \
      && c=$(cd "$(dirname "$m")/$k" 2>/dev/null && pwd -P) || continue
    o=$(jq -c --arg r "$r" --arg c "$c" --arg d "$st/cards.jsonl" --argjson p "$(busy_pids "$st/cards.jsonl")" --argjson e "$(busy_engine "$st/loop.json")" '. + [{repo: $r, cards: $c, read: $d, pids: $p, engine: $e}]' <<<"$o")
  done < <(projects)
  echo "$o"
}

# The pid of the loop (`run` or `serve`, the project's engine) that <loop.json> names, while it runs; else null.
busy_engine() { # <loop.json>
  local p t
  IFS=$'\t' read -r p t < <(jq -r '[.pid, .started] | @tsv' "$1" 2>/dev/null) && [[ $p =~ ^[0-9]+$ ]] && p_alive "$p" "$t" && echo "$p" || echo null
}

# The processes of the table on stdin (busy_procs) with their card's facts laid in: step (an open card's live step;
# none for a closed card's or no card's), issue, closed (null for a process no card owns), context (an open card's,
# busy_cards; null for others), stopped (true when a stop
# signal holds it, state T: p_stoppedpids), engine (the repo whose loop it is, busy_recs's engine, else null). Its project is busy_procs's: the repo of the record whose cards folder holds the card. This command's processes are
# those under its own shell ($$).
busy_read() {
  local p c='{}' recs r i ids
  recs=$(busy_recs) || return 1
  p=$(busy_procs "$recs" "$$") || return 1
  for ((i = 0; i < $(jq length <<<"$recs"); i++)); do
    r=$(jq -c ".[$i]" <<<"$recs")
    mapfile -t ids < <(jq -r --arg r "$(jq -r .repo <<<"$r")" '[.[] | select(.project == $r) | .card] | unique[]' <<<"$p")
    c=$(jq -c --argjson n "$(busy_cards "$(jq -r .cards <<<"$r")" "$(jq -r .read <<<"$r")" "${ids[@]}")" '. + $n' <<<"$c") || return 1
  done
  jq -c --argjson c "$c" --argjson rs "$recs" --argjson t "$(p_stoppedpids | jq -Rcs 'split("\n") | map(select(. != ""))')" 'map(. as $p | ($c[$p.card // ""] // null) as $k
    | . + {issue: $k.issue, closed: $k.closed, step: (if $k == null or $k.closed then null else $k.step end), context: $k.context, stopped: (.pid | tostring | IN($t[])),
        engine: first($rs[] | select(.engine == $p.pid) | .repo) // null}
      + (if ($k | type) == "object" and ($k | has("issueKey")) then {issueKey: $k.issueKey} else {} end)
      + (if ($k | type) == "object" and ($k | has("issueUrl")) then {issueUrl: $k.issueUrl} else {} end))' <<<"$p"
}

# conveyor.sh why <pid | name> [--json], of the table on stdin (busy_table 0): the process <pid>, or every process
# whose program is <name>, with its parents, and the card, step and project it is of, or that no card owns it; a
# closed card's process with the command that stops what that card left; a stopped one (state T) with the command
# that resumes it. Exit 1 when no process is so.
busy_why() { # <pid | name> [--json]
  local all m
  all=$(busy_read) || return 1
  m=$(jq -c --arg w "$1" '. as $all | ($all | map({key: (.pid | tostring), value: .}) | from_entries) as $by
    | [.[] | select(if ($w | test("^[0-9]+$")) then .pid == ($w | tonumber) else (.command | split(" ")[0] | split("/")[-1]) == $w end)]
    | map(.card as $k | . + {parents: [.parents[] | {pid: ., command: ($by[tostring].command // "")}],
        stop: (if .closed == true then "kill \([$all[] | select(.card == $k) | .pid] | sort | map(tostring) | join(" "))" else null end)} | del(.cpu, .ramMB, .ioMBps, .context))' <<<"$all") || return 1
  [ "$m" != '[]' ] || { echo "conveyor: no process is $1" >&2; return 1; }
  [ "${2:-}" != --json ] || { echo "$m"; return 0; }
  jq -r '.[] | "\(.pid) \(.command[:120])",
    "  parents: \(if .parents == [] then "none" else [.parents[] | "\(.pid) \(.command | split(" ")[0] | split("/")[-1])"] | join(" < ") end)",
    "  " + (if .card == null then "no card owns it"
      else "card \(.card)" + (if .issue then " (issue #\(.issue))" else "" end) + " of project \(.project)"
        + (if .closed then ", which is closed: it is left over; stop what the card left with: \(.stop)"
           else ", in its \(.step // "unknown") step" end) end),
    (if .stopped then "  stopped (state T): `kill -CONT \(.pid)` resumes it" else empty end)' <<<"$m"
}

# conveyor.sh work [--json], of the table on stdin (busy_table 1: a look of a second): the busy processes (BUSY_MIN),
# by card and step, the heaviest CPU first (each group by its processes' sum), and then the busy processes no card
# owns. A closed card's group is left over, and names the command that stops every process of the card. A card's
# process held by a stop signal (state T) uses no CPU, yet is listed with its card, named as stopped with the command
# that resumes it: nothing of the card moves until then. So is a stopped engine (a project's `run` or `serve`, which no
# card owns), with those no card owns. With --json, each process has its ramMB and ioMBps (busy_table's, null with
# none), and each group the sums of its processes' (null when none has one) and its card's context (busy_context).
busy_work() { # [--json]
  local all w
  all=$(busy_read) || return 1
  w=$(jq -c --argjson min "$BUSY_MIN" 'def total(f): map(f | numbers) | if length == 0 then null else add * 10 | round / 10 end;
    . as $all | map(select((.cpu != null and .cpu >= $min) or (.stopped and (.card or .engine))) | .cpu //= 0 | del(.parents)) as $b
    | {groups: ([$b[] | select(.card)] | group_by([.card, .step]) | map({card: .[0].card, issue: .[0].issue, project: .[0].project,
        step: .[0].step, closed: .[0].closed, cpu: (map(.cpu) | add * 10 | round / 10),
        ramMB: total(.ramMB), ioMBps: total(.ioMBps), context: .[0].context,
        stop: (.[0].card as $k | if .[0].closed then "kill \([$all[] | select(.card == $k) | .pid] | sort | map(tostring) | join(" "))" else null end),
        processes: (sort_by(-.cpu) | map({pid, cpu, ramMB, ioMBps, command, stopped}))}
        + (if (.[0] | has("issueKey")) then {issueKey: .[0].issueKey} else {} end)
        + (if (.[0] | has("issueUrl")) then {issueUrl: .[0].issueUrl} else {} end)) | sort_by(-.cpu)),
       other: ([$b[] | select(.card == null) | {pid, cpu, ramMB, ioMBps, command, stopped, engine}] | sort_by(-.cpu))}' <<<"$all") || return 1
  [ "${1:-}" != --json ] || { echo "$w"; return 0; }
  jq -r --argjson min "$BUSY_MIN" '"conveyor: busy now (\($min)% of one core or more over the last second), heaviest first",
    (.groups[] | "card \(.card)" + (if .issue then " (issue #\(.issue))" else "" end) + " of \(.project), "
        + (if .closed then "closed: left over" else "\(.step // "unknown") step" end) + ": \(.cpu)%",
      (.processes[] | "  \(.cpu)%  \(.pid)  \(.command[:120])", (if .stopped then "    stopped (state T): `kill -CONT \(.pid)` resumes it" else empty end)),
      (if .stop then "  stop them: \(.stop)" else empty end)),
    (if .other != [] then "no card owns:", (.other[] | "  \(.cpu)%  \(.pid)  \(.command[:120])",
      (if .stopped then "    " + (if .engine then "the engine of \(.engine) is stopped" else "stopped" end) + " (state T): `kill -CONT \(.pid)` resumes it" else empty end)) else empty end),
    (if .groups == [] and .other == [] then "nothing is busy" else empty end)' <<<"$w"
}
