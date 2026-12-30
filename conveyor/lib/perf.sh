# SPDX-License-Identifier: Apache-2.0
# The host's load now, for `conveyor.sh perf --json`: its CPU, forks, memory, disk and heat readings (p_hostlook and
# p_hoststate, lib/portable.sh) and the processes that use it most, by card and step and then those no card owns
# (busy_work, lib/busy.sh); and `conveyor.sh perf --sample`, which keeps the same readings, with no processes, in a
# capped ring of samples with tuning markers (perf_sample). Each reading is read from the system: no model is asked and no database is read. A reading
# that the system does not give (no heat sensor in a VM, no iowait or forks on macOS) is left out. And `conveyor.sh perf
# --range <range> --json` (perf_rangejson), which adds the readings of a range from the records that Conveyor and the AI
# CLIs already keep: the ring's trend, the AI CLIs' sessions and the pipeline's card steps, test slots and
# hooks. No model is asked for those either. Sourced, never run.

# The look of the readings, in seconds: the rates are of this time, and so are the busy processes' CPU on Linux (macOS
# gives ps's recent average of each process, busy_table).
PERF_LOOK=1
# The jq definitions the readers below share: kept (an object with its null keys left out, null when none is left) and,
# from jq/metrics.jq, med (the median of numbers, null of none), and from jq/tryfold.jq, addby (two readBands added
# band by band).
PERF_KEPT='def kept: with_entries(select(.value != null)) | if . == {} then null else . end;'
PERF_DEFS=$(<"${BASH_SOURCE[0]%/*}/../jq/metrics.jq")$'\n'$(<"${BASH_SOURCE[0]%/*}/../jq/tryfold.jq")$'\n'$PERF_KEPT

# The host's readings (p_hostlook's and p_hoststate's lines on stdin) as one JSON object: cpu {user, sys, iowait} (percent
# of all CPU time), forksPerSec, ramGB, swapGB and tmpfsGB {used, total}, disk {readMBps, writeMBps, freePct (of the
# cards folder's disk)}, thermal {cpuC, throttled, speedLimitPct}. A line whose values are not all numbers (or true or
# false) is left out, and so is each key with no reading, and an object left with none.
perf_hostjson() { # < lines
  jq -Rn "$PERF_KEPT"'[inputs | split(" ") | .[0] as $k | .[1:] as $v
      | [$v[] | if . == "true" then true elif . == "false" then false else (tonumber? // empty) end] as $n
      | select($k != "" and ($n | length) > 0 and ($n | length) == ($v | length)) | {key: $k, value: $n}] | from_entries
    | . as $r
    | def gb: . / 1048576 * 100 | round / 100;
      def pair: if length == 2 and all(.[]; type == "number") then {used: (.[0] | gb), total: (.[1] | gb)} else null end;
      def one: if length == 1 then .[0] else null end;
      def num: one | if type == "number" then . else null end;
    {cpu: ({user: ($r.cpu_user // [] | num), sys: ($r.cpu_sys // [] | num), iowait: ($r.cpu_iowait // [] | num)} | kept),
     forksPerSec: ($r.forks // [] | num),
     ramGB: ($r.ram // [] | pair), swapGB: ($r.swap // [] | pair), tmpfsGB: ($r.tmpfs // [] | pair),
     disk: ({readMBps: ($r.disk_read // [] | num), writeMBps: ($r.disk_write // [] | num), freePct: ($r.free // [] | num)} | kept),
     thermal: (($r.speedlimit // [] | num) as $l
       | {cpuC: ($r.temp // [] | num),
          throttled: ($r.throttled // [] | one | if type == "boolean" then . elif $l then $l < 100 else null end),
          speedLimitPct: $l} | kept)}
    | kept // {}'
}

# conveyor.sh perf --json: the host's readings over a look of PERF_LOOK seconds (perf_hostjson), with when they were
# read (time), the system (os) and the look (lookSec), and top: the busy processes, by card and step (groups) and those
# no card owns (other), as busy_work --json gives them, their CPU of the same look on Linux and ps's recent average on
# macOS (busy_table). The two looks run at once. When the processes cannot be read, top is left out.
perf_json() {
  local fd h t os=Linux
  exec {fd}< <({ p_hostlook "$PERF_LOOK"; p_hoststate "$CARDS"; } | perf_hostjson)
  t=$(busy_table "$PERF_LOOK" | busy_work --json 2>/dev/null) && jq -e 'type == "object"' <<<"$t" > /dev/null 2>&1 || t=null
  h=$(cat <&"$fd"); exec {fd}<&-
  p_darwin && os=macOS
  # The readings go to jq as files, not arguments: Linux refuses one argument over 128 KiB, and top keeps each busy
  # process's command line whole (busy_table).
  jq -cn --slurpfile h <(printf '%s\n' "${h:-null}") --slurpfile t <(printf '%s\n' "$t") --arg os "$os" \
    --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --argjson look "$PERF_LOOK" \
    '{time: $at, os: $os, lookSec: $look} + ($h[0] // {}) + (if $t[0] then {top: $t[0]} else {} end)'
}

# The ring of 1-minute samples (`conveyor.sh perf --sample`), a JSONL file in the state folder: a sample that leaves it
# over PERF_RINGMAX bytes is first trimmed to its newest PERF_RINGKEEP bytes of whole lines. That holds 7 days of
# 1-minute samples (10080) at up to 200 bytes a line, with room for tuning markers: a Linux sample with every reading,
# 6 figures of forks and of disk MB a second and 4 of GB, is 195 bytes.
PERF_RINGMAX=2097152
PERF_RINGKEEP=2040000

# One sample's line of the ring, from perf_hostjson's object on stdin, at <epoch seconds>: {t, usr, sys, iow (CPU
# percent), fork (forks a second), ram, ramT, swap, swapT, tmp, tmpT (GB used and total of RAM, swap and a tmpfs /tmp),
# rd, wr (disk MB a second), free (percent of the disk free), temp (CPU degrees C), thr (throttled), lim (macOS's CPU
# speed limit, percent)}, each number below 100 to one decimal place and each other one whole, each reading that the
# object lacks left out. PERF_ROUND is that rounding (r: a value that is not a number is kept as it is), which the
# trend's means (perf_trend) take too.
PERF_ROUND='def r: if type != "number" then . elif fabs >= 100 then round else . * 10 | round / 10 end;'
perf_sampleline() { # <epoch seconds> < perf_hostjson's object
  jq -c --argjson t "$1" "$PERF_ROUND"'
    {usr: .cpu.user, sys: .cpu.sys, iow: .cpu.iowait, fork: .forksPerSec, ram: .ramGB.used, ramT: .ramGB.total,
     swap: .swapGB.used, swapT: .swapGB.total, tmp: .tmpfsGB.used, tmpT: .tmpfsGB.total, rd: .disk.readMBps,
     wr: .disk.writeMBps, free: .disk.freePct, temp: .thermal.cpuC, thr: .thermal.throttled, lim: .thermal.speedLimitPct}
    | {t: $t} + with_entries(select(.value != null) | .value |= r)'
}

# The host's tuning now: the rows of the Linux setting checks of `conveyor.sh tuning` (tn_settings, lib/tuning.sh), read
# under P_HOSTROOT as the p_host* readings are. A row changes when a setting that `tuning` checks changes. macOS has no
# such checks, and gives nothing.
perf_tuning() {
  p_darwin && return 0
  local TN_ROWS=()
  TNR=$P_HOSTROOT TN='' tn_settings
  printf '%s\n' "${TN_ROWS[@]}"
}

# Adds <line>... to the ring <file>. When they would take it over PERF_RINGMAX bytes, the ring is first trimmed to its
# newest whole lines within PERF_RINGKEEP bytes, each a JSON object with a number t (a cut line, or one that is not a
# sample or a marker, is dropped), and the lines go after them. The trim writes the new ring beside it and renames it
# over the ring, so a reader sees the old ring or the new one, never a part. When the trim fails (no room on the disk),
# the ring is left as it was and the lines are not added, so it never goes over PERF_RINGMAX. Called under the ring's
# lock (perf_sample).
perf_ringadd() { # <file> <line>...
  local f=$1 s add LC_ALL=C; shift
  add=$(printf '%s\n' "$@")
  s=$(p_stat "$f") || s=0
  [ $((${s%% *} + ${#add} + 1)) -gt "$PERF_RINGMAX" ] || { printf '%s\n' "$add" >> "$f"; return; }
  { tail -c "$PERF_RINGKEEP" "$f" | jq -cR 'fromjson? | select(type == "object" and (.t | type) == "number")' \
    && printf '%s\n' "$add"; } > "$f.trim" && mv -f "$f.trim" "$f" && return 0
  rm -f "$f.trim"; echo "conveyor: perf: the samples in $f could not be trimmed: the new sample was not kept" >&2; return 1
}

# conveyor.sh perf --sample: one sample of the host over a look of PERF_LOOK seconds (perf_sampleline), appended to the
# ring <file> (perf_ringadd). When the host's tuning (perf_tuning) is not the one that <file>.tuning kept at the last
# sample, a tuning marker {t, tuning: <its checksum>} goes in first, and that file then keeps the new one; the first
# sample, with none kept, writes no marker, and neither does macOS, whose tuning reads as nothing. The marker and the ring are written under a lock on <file>.lock, not on the
# ring, which a trim replaces: a second sample at the same time waits, and its line lands in the new ring.
perf_sample() { # <file>
  local f=$1 t=$EPOCHSECONDS h l k was='' m=()
  h=$({ p_hostlook "$PERF_LOOK"; p_hoststate "$CARDS"; } | perf_hostjson) && l=$(perf_sampleline "$t" <<<"${h:-"{}"}") \
    && [ -n "$l" ] || { echo "conveyor: perf: no sample of the host could be made" >&2; return 1; }
  k=$(perf_tuning | cksum) && k=${k%% *} && mkdir -p "$(dirname "$f")" || return 1
  ( flock -w 30 9 || { echo "conveyor: perf: $f.lock was held for 30 seconds" >&2; exit 1; }
    [ ! -r "$f.tuning" ] || { IFS= read -r was < "$f.tuning" || :; was=${was:-none}; }
    [ -z "$was" ] || [ "$was" = "$k" ] || m=("$(jq -cn --argjson t "$t" --arg k "$k" '{t: $t, tuning: $k}')")
    perf_ringadd "$f" "${m[@]}" "$l" || exit 1
    [ "$was" = "$k" ] || { printf '%s\n' "$k" > "$f.tuning.new" && mv -f "$f.tuning.new" "$f.tuning"; }
  ) 9>>"$f.lock"
}

# The ranges of `conveyor.sh perf --range <range> --json`, one a line: <range> <its seconds> <the step of its trend, in
# seconds>.
PERF_RANGES='5m 300 60
1h 3600 60
24h 86400 900
7d 604800 3600'

# "<seconds> <trend step>" of <range>, a range of PERF_RANGES. Any other fails, and the error names the ranges.
perf_range() { # <range>
  local r s k all=''
  while read -r r s k; do [ "$r" != "$1" ] || { echo "$s $k"; return 0; }; all+=${all:+, }$r; done <<<"$PERF_RANGES"
  echo "conveyor: perf: the range '$1' is not one of $all" >&2; return 2
}

# Pressure can start before the trend window. Use raw readings through the latest sample, even for 5m.
PERF_PRESSURE='
  def perf_pressure($now):
    [ .[] | select(has("tuning") | not) ] | sort_by(.t) | reverse
    | .[0] as $last
    | if $last.t < $now - 300 then null else
        [label $stop | range(length) as $i
          | if $i > 0 and .[$i-1].t - .[$i].t > 180 then break $stop else .[$i] end
          | if ([.ramT, .ram, .swap] | all(type == "number")) and .ramT > 0
               and .ram / .ramT >= 0.9 and .swap >= 0.25
            then .t else break $stop end]
        | if length == 0 or $last.t - .[-1] < 600 then null else
            ($last.t - .[-1]) as $span
            | {memory: {level: (if $span >= 3600 then "critical" else "warning" end),
                since: .[-1], durationSec: $span, samples: length,
                ramPct: ($last.ram / $last.ramT * 100 | r), swapGB: $last.swap}}
          end
      end;'

# The ring <file> gives pressure now and the trend from <since> to <now> (seconds since 1970). The trend has stepSec
# (<step>), points (one for each step of <step> seconds that has a sample, oldest first: {t (the start of the step), n
# (its samples)} and the mean of each reading of its samples, with perf_sampleline's keys and rounding; thr is true when
# one of its samples was throttled) and tuning (the tuning markers of the time, {t, tuning}). A line that is not a
# sample or a marker with a number t is left out, and so is a reading that is not a number (thr: not true or false). A
# ring that is not there gives no points.
perf_trend() { # <file> <since> <now> <step>
  { cat -- "$1" 2>/dev/null || :; } | jq -cRn --argjson s "$2" --argjson e "$3" --argjson k "$4" "$PERF_ROUND$PERF_PRESSURE$PERF_KEPT"'
    [inputs | fromjson? | objects | select((.t | type) == "number" and .t <= $e)]
    | perf_pressure($e) as $pressure
    | map(select(.t >= $s)) as $l
    | {pressure: $pressure, trend: {stepSec: $k,
     points: ([$l[] | select(has("tuning") | not)] | group_by(.t / $k | floor)
       | map(((.[0].t / $k | floor) * $k) as $t | {t: $t, n: length}
         + ([.[] | to_entries[] | select(.key != "t")] | group_by(.key)
           | map({key: .[0].key, value: (map(.value) | if all(type == "boolean") then any
               else map(numbers) | if length == 0 then null else add / length | r end end)})
           | map(select(.value != null)) | from_entries))),
     tuning: [$l[] | select(.tuning | type == "string") | {t, tuning}]}} | kept'
}

# One session's readings, as one JSON line, from its output: a Claude stream-json (its first line Claude's init), a
# Codex `exec --json` stream (its first line thread.started), read with the session file Codex keeps of it (<x>.session
# beside a kept <x>.events, reviewkeep() of lib/reviewkeep.sh, else rollout() of lib/claudelast.sh) and with what it wrote to
# stderr (<x>.err beside <x>.out or <x>.events, <x>.err.first beside <x>.events.first), an Antigravity stream-json
# output (its first line init, step_update or result), or an OpenCode `--format json` output (its first line
# step_start, step_finish, tool_use, text or error). Keep event times in seconds
# since 1970 so a later range can cut the same reading at a different start. An event with
# no time of its own (Claude's timestamp, or written_at) has that of the last one before it that has one, and a Codex
# stream's events have none, and its session file does not hold a retry. A Codex retry counts only when the time it
# cannot be before is <since> or later: the session file's n-th earliest time that one of the model's items completed,
# when the stream completed n before the retry (the file holds each item that the stream completes, and may hold more,
# so its n-th is never later; a call completes when its output, of the same call_id, comes; the error items that are
# Codex's notices, as its hook warning, are not the model's), else the session file's start. A session with no session file to date it by
# (codexreview() removes a passed review's) gives no Codex retries. {cli, card (the output's name up to its first dot), kind (review for an events file,
# else out), at (<mtime>: the time perf_series puts the session in), ttft, retries, refused, peak, compactions, speed (Antigravity and OpenCode only)}:
# - ttft: the seconds from each request to the first event of its answer, as the session's own file times them.
#   Claude: from the session's start (its init's written_at: the request on stdin) or the last tool result (a user
#   event) to the next assistant event, of the main session only (a subagent's events name their parent_tool_use_id).
#   Codex: from its turn start, or the last item it was sent, to the next item of the model (a reasoning, an assistant
#   message or a call). Empty for Antigravity and OpenCode.
# - retries: {"429", "529"}, the tries that the model API refused with that status and that the CLI made again in the
#   session: Claude's api_retry events, and Codex's error events, each with the status that apistatus (APISTATUS,
#   lib/session.sh) reads in it and with an event after it that is not turn.failed (the last refusal is not tried again).
#   Null for Antigravity and OpenCode.
# - refused: "429" or "529" when the session ended on that refusal, as apitries() (lib/session.sh) reads it with
#   APIERROR: its output's last error, else, for Codex, its stderr's; for Codex never once its turn completed, nor when
#   its last error has an event after it that is not turn.failed (a retry, above). Null otherwise. perf_ai counts it as a retry only when another try of the card's same kind follows.
# - peak: the most context tokens that one request sent (Claude: an answer's input, cache reads and cache writes;
#   Codex: the input of a token count's last request; Antigravity: agydone | agyuse | .input + .read; OpenCode: a
#   step_finish's input plus cache reads and writes), null with none.
# - compactions: the context compactions that the CLI made on its own: Claude's compact_boundary events with trigger
#   auto, and Codex's compacted lines (null when its session file is not found): cpclaude and cpcodex (CPDEFS,
#   lib/claudelast.sh). Null for Antigravity and OpenCode.
# - speed: [at, output tokens, seconds] pairs for Antigravity (DONE step_update with duration_seconds > 0 and
#   output_tokens) and OpenCode (step_start to step_finish with no tool_use between, both timestamps set, output plus
#   reasoning tokens).
PERF_CUT='def within: .[] | select(.[0] >= $since);
  def ttfts: reduce .[] as $e ({q: null, out: []}; if $e.k == "q" then .q = $e.t
    elif .q != null and $e.t >= .q then .out += [$e.t - .q] | .q = null else . end) | .out;
  def codes: map(tostring) | {"429": map(select(. == "429")) | length, "529": map(select(. == "529")) | length};
  .ttft |= ([within | {k: .[1], t: .[2]}] | ttfts)
  | if .retries == null then . else .retries |= ([within | .[1]] | codes) end
  | .peak |= ([within | .[1]] | max)
  | if .compactions == null then . else .compactions |= (map(select(. >= $since)) | length) end
  | if .speed == null then . else .speed |= [within | [.[1], .[2]]] end'
PERF_STREAM='def n: numbers // 0;
  def carry: (reduce .[] as $e ({t: null, out: []}; ((($e.timestamp // $e.written_at) | ts) // .t) as $t
      | .t = $t | .out += [$e + {_at: $t}]) | .out) as $o
    | ([$o[]._at | numbers][0] // $mt) as $f | $o | map(._at //= $f);
  [inputs | fromjson? | objects] as $all
  | def tried($i): any($all[$i + 1:][]; .type != "turn.failed");
  ([range(0; $all | length) as $i | select($all[$i].type | IN("error", "turn.failed")) | $i] | last) as $le
  | {cli: $cli, card: $card, kind: $kind, at: $mt,
     refused: (if ($end | IN("429", "529")) and ($cli == "claude" or $le == null or (tried($le) | not)) then $end else null end)} + if $cli == "claude"
    then ($all | carry) as $in | [$in[] | select(.parent_tool_use_id == null)] as $main
    | {ttft: [$main[] | (if .type == "user" or (.type == "system" and .subtype == "init") then "q" elif .type == "assistant" then "a" else empty end) as $k
         | (.timestamp // .written_at | ts) as $t | [._at, $k, $t]],
       retries: [$in[] | select(.type == "system" and .subtype == "api_retry") | [._at, .error_status]],
       peak: [$main[] | select(.type == "assistant") | ._at as $t | .message.usage? | objects
         | [$t, ((.input_tokens | n) + (.cache_read_input_tokens | n) + (.cache_creation_input_tokens | n))]],
       compactions: [$in[] | select(cpclaude and .compact_metadata.trigger? == "auto") | ._at]}
    elif $cli == "antigravity" then
      {ttft: [], retries: null,
       speed: [$all[] | . as $e | agydone | ($e.step_update.duration_seconds) as $d
         | select(($d | type) == "number" and $d > 0 and (.output_tokens | type) == "number" and .output_tokens >= 0)
         | [$mt, .output_tokens, $d]],
       peak: [$all[] | agydone | select((.input_tokens | type) == "number")
         | agyuse | [$mt, (.input + .read)]],
       compactions: null}
    elif $cli == "opencode" then
      (reduce $all[] as $e ({start: null, tool: false, speed: []};
        if $e.type == "step_start" then .start = (if ($e.timestamp | type) == "number" then $e.timestamp else null end) | .tool = false
        elif $e.type == "tool_use" then .tool = true
        elif $e.type == "step_finish" then
          (if (.tool | not) and .start != null and ($e.timestamp | type) == "number" and $e.timestamp > .start
             and ($e.part?.tokens?.output? | type) == "number" and $e.part.tokens.output >= 0
           then .speed += [[$mt, ($e.part.tokens.output + (($e.part.tokens.reasoning? | numbers) // 0)), (($e.timestamp - .start) / 1000)]]
           else . end) | .start = null | .tool = false
        else . end) | .speed) as $sp
      | {ttft: [], retries: null, speed: $sp,
         peak: [$all[] | select(.type == "step_finish") | .part?.tokens? | objects | select((.input | type) == "number")
           | [$mt, (.input + ((.cache.read? | numbers) // 0) + ((.cache.write? | numbers) // 0))]],
         compactions: null}
    else [$roll | split("\n")[] | fromjson? | objects | ((.timestamp | ts) // null) as $t | select($t != null) | . + {_at: $t}] as $r
    | def said: (.type == "message" and .role == "assistant") or .type == "reasoning" or (.type | tostring | endswith("_call"));
    [$r[] | select(.type == "response_item" and (.payload | type) == "object") | {t: ._at, p: .payload}] as $items
    | ([$items[] | select(.p.type | tostring | endswith("_call_output")) | select(.p.call_id? | strings)
        | {key: .p.call_id, value: .t}] | from_entries) as $out
    | [$items[] | select(.p | said) | (.p.call_id? | strings | $out[.]) // .t] | sort as $said
    | {ttft: [$r[] | (if .type == "event_msg" and .payload.type? == "task_started" then "q"
           elif .type == "response_item" and (.payload | type) == "object" then (if .payload | said then "a" else "q" end)
           else empty end) as $k | [._at, $k, ._at]],
       retries: [if ($r[0]._at // null) == null then empty else range(0; $all | length) as $i | $all[$i]
         | select((.type == "error" or .type == "turn.failed") and tried($i))
         | ([$all[:$i][] | select(.type == "item.completed" and .item.type? != "error")] | length) as $c
         | (if $c == 0 then null else $said[$c - 1] end // $r[0]._at) as $t
         | (.message // .error.message?) | strings | apistatus(true) | [$t, .] end],
       peak: [$r[] | select(.type == "event_msg" and .payload.type? == "token_count") | ._at as $t | .payload.info?.last_token_usage?.input_tokens? | numbers | [$t, .]],
       compactions: (if $found then [$r[] | select(cpcodex) | ._at] else null end)}
    end'
# The stderr file of a session output <file>, or /dev/null with none: <x>.err beside <x>.out or <x>.events, <x>.err.first
# beside <x>.events.first, and the copy that outfirst() (lib/records.sh) makes of a Codex try's stderr, <x>.outerr.first
# beside <x>.out.first (-2 and on alike), which outkeep() keeps as <x>.<step>.outerr beside <x>.<step>.out.
perf_streamerr() { # <file>
  local e
  case ${1##*/} in *.events.first*) e=${1%.events.first*}.err.first${1##*.events.first} ;; *.events) e=${1%.events}.err ;;
    *.out.first*) e=${1%.out.first*}.outerr.first${1##*.out.first} ;; *.out) e=${1%.out}.outerr; [ -f "$e" ] || e=${1%.out}.err ;; *) e='' ;; esac
  [ -f "$e" ] && printf '%s\n' "$e" || echo /dev/null
}
perf_streamread() { # <file> <mtime>
  local cli r='' found=false e b=${1##*/} kind=out cx=false end
  e=$(perf_streamerr "$1"); case $b in *.events.first* | *.events) kind=review ;; esac
  # An empty output is a Codex try that the API refused before its stream began, which said so on stderr alone: read
  # only when it is known to be Codex's (<file>.codex beside it: session1()'s <worktree>.out.codex, reviewkeep()'s for a
  # Codex review, lib/review.sh; or the copy of its stderr that outfirst() makes for Codex alone) and has that stderr.
  if [ ! -s "$1" ]; then { [ -e "$1.codex" ] || [[ ${e##*/} == *.outerr* ]]; } && [ "$e" != /dev/null ] && cli=codex || return 0
  else
    cli=$(head -n 1 -- "$1" 2>/dev/null | jq -r '
      if .type == "system" and .subtype == "init" then "claude"
      elif .type == "thread.started" then "codex"
      elif (.event | type) == "string" and (.event | IN("init", "step_update", "result"))
        and ((.init | type) == "object" or (.step_update | type) == "object" or (.result | type) == "object" or (.conversation_id | type) == "string") then "antigravity"
      elif (.type | type) == "string" and (.type | IN("step_start", "step_finish", "tool_use", "text", "error"))
        and ((.sessionID | type) == "string" or (.part | type) == "object" or (.error | type) == "object") then "opencode"
      else empty end' 2>/dev/null) \
      && [ -n "$cli" ] || return 0
  fi
  if [ "$cli" = codex ]; then
    cx=true r=${1%.events}.session; { [ "$kind" = review ] && [ "$r" != "$1" ] && [ -f "$r" ]; } || r=$(rollout "$1"); [ -z "$r" ] || found=true
  fi
  end=''
  if [ "$cli" = claude ] || [ "$cli" = codex ]; then
    # The refusal the session ended on, read as apitries() reads it; a Codex session whose turn completed ended on none.
    end=$(jq -rRn --argjson codex "$cx" --rawfile e "$e" "$APIERROR" "$1" 2>/dev/null)
    [ -n "$end" ] || [ $cx = false ] || end=$(jq -rRn --argjson codex true --rawfile e "$e" "$APIERROR" "$e" 2>/dev/null)
    [ $cx = false ] || ! grep -q '"turn.completed"' "$1" || end=''
  fi
  jq -cRn --arg cli "$cli" --arg card "${b%%.*}" --arg kind "$kind" --arg end "${end%%$'\n'*}" --rawfile roll "${r:-/dev/null}" \
    --argjson found "$found" --argjson mt "$2" "$AGYUSE$APISTATUS$CPDEFS$ISOTS$PERF_STREAM" < "$1"
}
# perf_streamread's line of each session output last written at <since> (seconds since 1970) or later, oldest first:
# in the cards folder (<card>.out and <card>.events, and the tries before them that a step run again keeps beside them,
# <card>.out.first* and <card>.events.first*) and in the kept folder of each card ($ST/kept/<card>: the outputs that
# block() and outkeep() keep, lib/records.sh, with the earlier tries block() moves there, <card>.out.first*, the reviews
# that reviewkeep() keeps and the first tries that leftkeep() moves there). An output that is a copy of another (outkeep()
# copies <card>.out, reviewkeep() a failed review's events) counts once, as the kept copy, which has the session file
# and the stderr kept with it, whichever of the two was written last. Empty outputs are never taken for copies: two refused tries can be alike.
perf_streams() { # <since> <scratch folder> <now>
  local m f k meta line running keep
  local -a cache=(python3 -S -c "$PYMOD" pylib.perfstreams "$ST/perf-streams")
  local -x PYTHONPATH=$HERE
  keep=$(perf_range 7d) && running=$(busy_pids "$2/recs") || return 1
  # Preserve the kept-first glob order across hits and misses. Only misses reach cksum and the session reader.
  printf '%s\0' "$ST"/kept/c*/c*.out "$ST"/kept/c*/c*.out.first* "$ST"/kept/c*/c*.events "$ST"/kept/c*/c*.events.first* \
    "$CARDS"/c*.out "$CARDS"/c*.out.first* "$CARDS"/c*.events "$CARDS"/c*.events.first* \
    | "${cache[@]}" "$2/hits" "$1" "$(( $3 - ${keep% *} ))" "$CARDS" "$running" \
    | while IFS= read -r -d '' meta && IFS= read -r -d '' m && IFS= read -r -d '' f; do
        k=''
        if [ -s "$f" ]; then k=$(cksum < "$f") || return 1; fi
        line=$(perf_streamread "$f" "$m") || return 1
        printf '%s\t%s\t%s\n' "$meta" "$k" "${line:-null}"
      done | "${cache[@]}" > "$2/new" || return 1
  jq -cs --argjson since "$1" 'sort_by(.[0]) | unique_by(if .[1] == "" then .[0] else .[1] end)
    | sort_by(.[2].at, .[0]) | .[][2] | objects | '"$PERF_CUT" "$2/hits" "$2/new"
}

# A session line names its CLI. Only older lines need the token count to tell Claude from Codex.
PERF_DEFS+=$'\n''def perfcli: if (.usage | type) != "object" or (.tokens | type) != "object" then null
  elif .cli != null then .cli
  else [(.tokens.claude | numbers) // 0, (.tokens.codex | numbers) // 0] as [$a, $o]
    | if $a == 0 and $o == 0 then null elif $o > $a then "codex" else "claude" end end;
  def r1: . * 10 | round / 10;
  def slotwait: if .step == "test" and .carriedSec != true then (.slotWait | numbers) // (.wait | numbers)
    elif .step == "lint" then .slotWait | numbers else empty end;'

# The AI CLIs' readings, of the card records on stdin from <since> (a UTC time, as the records write it) on and of the
# session readings in the file <streams> (perf_streams' lines), as one JSON object {claude, codex, opencode, antigravity}, each {sessions (the
# session outputs read), ttftSec (the median of their ttft), outputTokPerSec, retries {"429", "529"} (theirs, and each
# refused session that another try of the card's same kind follows: the next line of <streams> of that card and kind,
# as they are oldest first), cacheHitPct,
# peakContextTokens (the median of their peaks), autoCompactions}. Claude's and Codex's outputTokPerSec are of the session
# steps' lines: their output tokens over their time with the model (Claude: the API time of their stats, apiSec, of a
# line with no apiLessSec, a try with no API time whose tokens it may hold, tryfold.jq addapi();
# Codex, which gives none: the step's seconds). Antigravity's and OpenCode's outputTokPerSec come only from request
# tokens and durations in their session files (never from step seconds). cacheHitPct is each CLI's cache reads as a
# share of all its input tokens. Claude's
# readBands and requestsP50 are of the build, fix and judge lines, by step: the three bands of their stats.readBands
# ({n, read} each) summed, and the median of their stats.requests. Codex's firstCachedPct is the median of cached over
# input of the cacheFirst of its review and judge lines. A line written before these fields has none and is left
# out of them. A reading
# with nothing to read from is left out, and so is a CLI with none. The jq def perfai is that reading, of the records
# given as its input array and of the session readings $ss, which perfretried has given their retries to: perf_series
# takes it for each step of a range too, of the sessions all marked first, as a retry can be in a later step.
PERF_DEFS+=$'\n''def perfretried: [.[] | objects | select(.cli | IN("claude", "codex", "opencode", "antigravity"))] as $ss
    | [range(0; $ss | length) as $i | $ss[$i] | . as $x
      | if (.cli | IN("claude", "codex")) and (.refused | IN("429", "529")) and any($ss[$i + 1:][]; .card == $x.card and .kind == $x.kind)
        then .refused as $c | .retries[$c] = ((.retries[$c] | numbers) // 0) + 1 else . end];
  def perfai($ss):
    def n: numbers // 0;
    [.[] | {c: perfcli, u: .usage, sec, api: ((.stats | objects | if ((.apiLessSec | numbers) // 0) > 0 then null else .apiSec end) // null)} | select(.c != null)] as $l
    | ([$l | group_by(.c)[] | {key: .[0].c, value: (
        # Never estimate Antigravity or OpenCode speed from step length (.sec).
        [.[] | select(.c | IN("claude", "codex")) | {o: (.u.output | n), t: ((if .c == "claude" then .api else .sec end | numbers) // 0)} | select(.t > 0)] as $tp
        | {outputTokPerSec: (if $tp == [] then null else ($tp | map(.o) | add) / ($tp | map(.t) | add) | r1 end),
           cacheHitPct: ((map(.u.read | n) | add) as $rd | (map((.u.input | n) + (.u.write | n) + (.u.read | n)) | add) as $a
             | if $a > 0 then $rd / $a * 100 | r1 else null end)})}] | from_entries) as $rec0
    | [.[] | objects | select(perfcli == "claude" and (.step | IN("build", "fix", "judge")) and (.stats | type) == "object")] as $cs
    | ([$cs[] | select((.stats.readBands | type) == "object")] | group_by(.step)
      | map({key: .[0].step, value: (reduce .[].stats.readBands as $rb ({}; addby(.; $rb)))}) | from_entries | kept) as $bands
    | ([$cs[] | select(.stats.requests | type == "number")] | group_by(.step) | map({key: .[0].step, value: (map(.stats.requests) | med)}) | from_entries | kept) as $rq
    | ([.[] | objects | select(perfcli == "codex") | .cacheFirst | objects | select((.input | type) == "number" and .input > 0 and (.cached | type) == "number")
        | .cached / .input * 100] | med | if . == null then null else r1 end) as $fc
    | ($rec0 + {claude: (($rec0.claude // {}) + {readBands: $bands, requestsP50: $rq}), codex: (($rec0.codex // {}) + {firstCachedPct: $fc})}) as $rec
    | ($ss
      | group_by(.cli) | map({key: .[0].cli, value: {
        sessions: length,
        ttftSec: ([.[].ttft | arrays | .[] | numbers] | med | if . == null then null else . * 100 | round / 100 end),
        retries: (if .[0].cli | IN("claude", "codex") then {"429": (map(.retries."429"? | n) | add), "529": (map(.retries."529"? | n) | add)} else null end),
        peakContextTokens: (map(.peak | numbers) | med | if . == null then null else round end),
        autoCompactions: (map(.compactions | numbers) | if length == 0 then null else add end),
        speed: ([.[].speed | arrays | .[] | select(type == "array" and length == 2 and (.[0] | type) == "number" and (.[1] | type) == "number" and .[1] > 0)]
          | if length == 0 then null else (map(.[0]) | add) / (map(.[1]) | add) | r1 end)}}) | from_entries) as $st
    | [("claude", "codex", "opencode", "antigravity") as $k
      | (($st[$k] // {}) | (if .speed != null then . + {outputTokPerSec: .speed} else . end) | del(.speed)) as $sv
      | {key: $k, value: ($sv + (($rec[$k] // {}) | kept // {}) | kept)}] | from_entries | kept // {};'
perf_ai() { # <since> <streams> < card records
  jq -cRn --arg since "$1" --slurpfile s "$2" "$PERF_DEFS"'
    [inputs | fromjson? | objects | select((.time | type) == "string" and .time >= $since)] | perfai($s | perfretried)'
}

# One reading for the summary and chart. As with perf_streams, keep the
# longest range even when the page asks only for the last five minutes.
perf_hooks() { # <since> <now> <step>
  local keep
  keep=$(perf_range 7d) || return 1
  PYTHONPATH=$HERE python3 -S -c "$PYMOD" pylib.perfhooks "$ST/perf-hooks" \
    "$1" "$2" "$3" "${keep% *}" "${CONVEYOR_HOOK_FIRE_LOG:-}"
}

# The pipeline's readings, as one JSON object: of the card records on stdin from <since> (as perf_ai's) on, of <sample>
# (the loop's newest sample, sample() in lib/records.sh, or null), <slots> ({active, max}: the test-slot pool now, or
# null) and <hook ms> (perf_hooks'). activeCards and cardCap: the sample's slots and cap. testSlots: <slots>.
# slotWaitSec: the median of the test and lint lines' wait for a slot (slotWait, else a test line's wait, as
# jq/rows.jq reads it). testFileSec: the mean of the clock seconds of each test file that the test lines timed (their
# clocks) in a run of the range: a file a line carried from a run before the range is left out (startlines, HISTFROM
# of lib/testfiles.sh). hookMs: <hook ms>. wallSec, the seconds that went to:
# aiWait (the session steps' time with the model: a Claude line's apiSec, else its seconds), hooksTools (the rest of a
# Claude session's seconds that has an apiSec: its tools and hooks, less the seconds of its tries with no API time,
# stats.apiLessSec, which go to neither; Codex gives no API time, so a Codex session's seconds all count as AI wait), tests (the
# test lines' seconds less their slot and records waits), gitWorktree (the worktree and deps lines, each from the card's line
# before it, and the pushes' seconds: a push that carried several cards wrote the same head on each one's pushed line,
# and counts once, as jq/metrics.jq counts it) and slotLockWait (test and lint waits for a slot and the waits of the
# step lines, less the judge's, which is a session, the slot's, which line() of lib/records.sh writes from a test
# line's own wait, counted already, and pushgate's, which is a pre-push check run). A reading with nothing to read from is left out.
perf_pipe() { # <since> <sample> <slots> <hook ms> < card records
  jq -cRn --arg since "$1" --argjson smp "$2" --argjson slots "$3" --argjson hook "$4" "$PERF_DEFS$HISTFROM"'
    def n: numbers // 0;
    def ep: fromdate? // null;
    def sum: add // 0 | round;
    [inputs | fromjson? | objects | select((.time | type) == "string" and (.card | type) == "string")] as $all
    | [$all[] | select(.time >= $since)] as $in
    | ($in | map({key: .card, value: true}) | from_entries) as $cs
    | [$in[] | select(.step == "test")] as $tests
    | ([$in[] | slotwait] | sort) as $waits
    | ([$all[] | select($cs[.card])] | group_by(.card)
      | [.[] | . as $g | range(1; length) as $i | $g[$i] as $c | select(($c.step | IN("worktree", "deps")) and $c.time >= $since)
         | [($c.time | ep), ($g[$i - 1].time | ep)] | select(all(type == "number")) | .[0] - .[1] | select(. >= 0)]) as $gaps
    | [$in[] | {c: perfcli, sec: (.sec | n), api: ((.stats | objects | .apiSec | numbers) // null), less: ((.stats | objects | .apiLessSec | numbers) // 0)} | select(.c != null)] as $ss
    | {activeCards: (($smp | objects | .slots | numbers) // null), cardCap: (($smp | objects | .cap | numbers) // null),
       testSlots: $slots,
       slotWaitSec: ($waits | med | if . == null then null else r1 end),
       testFileSec: ([$all[] | select(.step == "test")] | startlines($since) | [.[].clocks | objects | .[] | numbers]
         | if length == 0 then null else add / length | r1 end),
       hookMs: ($hook | numbers // null),
       wallSec: {aiWait: ([$ss[] | if .c == "claude" and .api != null then .api else .sec end] | sum),
         hooksTools: ([$ss[] | select(.c == "claude" and .api != null) | [.sec - .api - .less, 0] | max] | sum),
         tests: ([$tests[] | [(.sec | n) - (slotwait // 0) - ([.waits | arrays | .[] | objects | select(.name == "records") | .sec | n] | add // 0), 0] | max] | sum),
         gitWorktree: ($gaps + ([$in[] | select(.step == "pushed")] | group_by(.head // .time) | map(.[0].sec | n)) | sum),
         slotLockWait: ([($in[] | .waits | arrays | .[] | objects | select(.name | IN("judge", "slot", "pushgate") | not) | .sec | n), $waits[]] | sum)}}
    + ($waits | if length == 0 then {} else
        {slotWaitCount: length, slotWaitPosCount: (map(select(. > 0)) | length),
         slotWaitP95Sec: (.[(length * 95 / 100 | ceil) - 1] | r1),
         slotWaitP99Sec: (.[(length * 99 / 100 | ceil) - 1] | r1),
         slotWaitMaxSec: (.[-1] | r1)} end)
    | kept // {}'
}

# The AI and the pipeline readings of each step of a range (perf_ai and perf_pipe give one of the whole range), as one
# JSON object {stepSec (<step>), points}: one point for each step of <step> seconds from <since> to <now> (seconds since
# 1970) that has a reading, oldest first, {t (the start of the step, as perf_trend's points), ai (perfai of the card
# records on stdin whose time is in the step and of the session readings of the file <streams>, perf_streams' lines,
# whose at is in it, each refused one that a try in any later step follows with its retry), pipeline {hookMs (the median ms_body of the hooks' rows of the step, perf_hooks, to one decimal
# place), slotWaitSec (the median wait for a slot of the step's test and lint lines, as perf_pipe's)}}. A line with no time in
# the range is left out, and so is a reading with nothing to read from, and a step left with none.
perf_series() { # <since> <now> <step> <streams> <hooks> < card records
  jq -cRn --argjson s "$1" --argjson e "$2" --argjson k "$3" --slurpfile st "$4" --slurpfile h "$5" "$PERF_DEFS"'
    def at: (. / $k | floor) * $k;
    def inrange: type == "number" and . >= $s and . <= $e;
    def m1: med | if . == null then null else r1 end;
    def by(f): reduce .[] as $x ({}; .[$x | f | at | tostring] += [$x]);
    ([inputs | fromjson? | objects | (.time | strings | fromdate?) as $t | select($t | inrange) | . + {_t: $t}] | by(._t)) as $rec
    | ([$st | perfretried | .[] | select(.at | inrange)] | by(.at)) as $ses
    | $h[0].points as $hk
    | {stepSec: $k, points: [[$rec, $ses, $hk | keys[] | tonumber] | unique[] as $t | ($t | tostring) as $i
      | {t: $t, ai: (($rec[$i] // []) | perfai($ses[$i] // [])),
         pipeline: ({hookMs: (($hk[$i] | numbers | r1) // null), slotWaitSec: ([($rec[$i] // [])[] | slotwait] | m1)} | kept // {})}
      | select(.ai != {} or .pipeline != {})]}'
}

# The fix rounds by session, of the card records on stdin from <since> (a UTC time, as the records write it) on: each
# review fix and test fix line (step fix) that names the session it ran in, fixSession (session1(), lib/session.sh:
# resume, fresh, or lost when a resume was wanted and no session was found), as one JSON object {<that value>: {rounds,
# usdP50, aiSecP50}}: the count of rounds, the median dollars of the priced ones at list price (the Board's pricer,
# dashboard_limit.py cards, with the pack's prices, as stepswork() of lib/records.sh prices a step; null when none is
# priced) and the median seconds with the model (a Claude line's apiSec, else its seconds, as perf_pipe's aiWait).
# Prints nothing when the range has no such line.
perf_fixrounds() { # <since> < card records
  local l p
  l=$(jq -cRn --arg since "$1" '[inputs | fromjson? | objects | select(.step == "fix" and (.time | type) == "string" and .time >= $since
    and (.fixSession | IN("resume", "fresh", "lost")))]') || return 1
  [ "$l" != '[]' ] || return 0
  p=$(perf_priced "$l")
  jq -c "$PERF_DEFS$PERF_STEPDEFS"'
    group_by(.fixSession) | map({key: .[0].fixSession, value: {rounds: length, usdP50: usdmed, aiSecP50: aisecmed}}) | from_entries' <<<"$p"
}
# The JSON array of step lines <lines>, each with usd, its price at list price (the Board's pricer, dashboard_limit.py
# cards, with the pack's prices, as stepswork() of lib/records.sh prices a step), or <lines> as they are when the
# pricer fails, each then unpriced.
perf_priced() { # <lines>
  local pp p
  packget prices pp 2>/dev/null && [ -n "$pp" ] || pp='{}'
  p=$(jq -c --argjson p "$pp" '{cards: map({steps: [.]}), prices: $p}' <<<"$1" | python3 "$CODE/../.claude/scripts/dashboard_limit.py" cards 2>/dev/null \
    | jq -ce '[.cards[] | .steps[0] + {usd}] | select(length > 0)' 2>/dev/null) || p=$1
  printf '%s\n' "$p"
}
# The jq defs of a group of priced step lines (perf_priced) that perf_fixrounds and perf_buildprompts share: usdmed,
# the median dollars of the priced ones (null when none is priced), and aisecmed, the median seconds with the model (a
# Claude line's apiSec, else its seconds, as perf_pipe's aiWait).
PERF_STEPDEFS='
  def aisec: ((.stats | objects | .apiSec | numbers) // null) as $a | if perfcli == "claude" and $a != null then $a else (.sec | numbers) // null end;
  def usdmed: [.[].usd | numbers] | med | if . == null then null else . * 100 | round / 100 end;
  def aisecmed: [.[] | aisec | numbers] | med | if . == null then null else r1 end;'
# The builds by prompt, of the card records on stdin: each build line from <since> (a UTC time) on that names the rule
# Build prompt it started with, buildPrompt (session1() and stopped(), lib/session.sh: full or lean), as one JSON object {<that
# value>: {builds, usdP50, aiSecP50, turnsP50, firstNoGo, lintFix}}: the count of build lines, their median dollars and
# seconds with the model (as perf_fixrounds'), their median turns (stats.turns), and of the cards of those lines the
# share whose first review after that card's first such build is NO-GO (of the cards with such a review; null with
# none) and the share with a lint fix round (a fix line of the card whose reason the lint gate names, `lint: `; lintgate(),
# lib/lint.sh), each from 0 to 1. A value with no build line is left out; prints nothing when none is left.
perf_buildprompts() { # <since> < card records
  local r l k
  # One read of the records (no argument holds them all: Linux's limit of one argument is 128 KiB): the build lines in
  # range, then {<value>: {<card>: {nogo, lint}}}, the first review after the card's first build of that value and
  # whether a lint fix round ran.
  r=$(jq -cRn --arg since "$1" '[inputs | fromjson? | objects | select((.time | type) == "string" and (.card | type) == "string")]
    | [.[] | select(.step == "build" and .time >= $since and (.buildPrompt | IN("full", "lean")))] as $l
    | ([$l[] | {key: (.buildPrompt + " " + .card), value: .time}] | group_by(.key) | map({key: .[0].key, value: (map(.value) | min)}) | from_entries) as $first
    | (map(select(.step == "review" or .step == "fix")) | group_by(.card) | map({key: .[0].card, value: .}) | from_entries) as $rf
    | $l, ($first | to_entries | map((.key | split(" ")) as [$b, $c] | .value as $t
        | {b: $b, c: $c, v: {nogo: ([$rf[$c][]? | select(.step == "review" and .time >= $t)] | sort_by(.time) | first | if . == null then null else .result == "NO-GO" end),
          lint: any($rf[$c][]?; .step == "fix" and (.reason | type == "string" and startswith("lint: ")))}})
        | group_by(.b) | map({key: .[0].b, value: (map({key: .c, value: .v}) | from_entries)}) | from_entries)') || return 1
  { read -r l; read -r k; } <<<"$r"
  [ "$l" != '[]' ] || return 0
  jq -c --argjson k "$k" "$PERF_DEFS$PERF_STEPDEFS"'
    group_by(.buildPrompt) | map(. as $g | [$k[$g[0].buildPrompt][]] as $cs
      | {key: $g[0].buildPrompt, value: {builds: ($g | length), usdP50: ($g | usdmed), aiSecP50: ($g | aisecmed),
          turnsP50: ([$g[] | .stats | objects | .turns | numbers] | med),
          firstNoGo: ([$cs[] | select(.nogo != null)] | share(.nogo)), lintFix: ($cs | share(.lint))}})
    | from_entries' <<<"$(perf_priced "$l")"
}
# conveyor.sh perf --range <range> --json: perf_json's object, with range, since (the UTC time the range starts at),
# ai (perf_ai), pipeline (perf_pipe), pressure and trend (perf_trend of the ring <ring>), series (perf_series, in
# the trend's steps), fixRoundsBySession (perf_fixrounds, left out when the range has no fix round that names its
# session) and buildsByPrompt (perf_buildprompts, left out when the range has no build that names its Build prompt).
# Pressure can start before since. The other range readings cover the time from since to now. The
# card records are recs()' (buildsByPrompt's also the retried lines, olds(): a stopped build's lines are moved there,
# turnended(), lib/run.sh), the sample the loop's newest (stdb ask samples) when it is of the range, and the test slots
# the pool's (slot_pool and slot_used, lib/slots.sh), null when it cannot be read.
perf_rangejson() { # <range> <ring>
  local rs now since iso d smp slots hook streams hooks job failed=''
  local -A jobs=()
  rs=$(perf_range "$1") || return 2
  now=$EPOCHSECONDS; since=$((now - ${rs% *})); iso=$(jq -rn --argjson s "$since" '$s | todate') || return 1
  d=$(mktemp -d) || return 1
  perf_hooks "$since" "$now" "${rs#* }" > "$d/hooks" &
  hooks=$!
  perf_trend "$2" "$since" "$now" "${rs#* }" > "$d/trend" &
  jobs[trend]=$!
  # Ask once and write straight to files. Keep recs' unknown-line filter and respect a supplied records copy.
  if pickhist_live; then
    stdb ask -o "$d/cards" lines cards -- -o "$d/olds" lines retried -- -o "$d/samples" samples \
      && skipunknown < "$d/cards" > "$d/recs"
  else
    recs > "$d/recs" && olds > "$d/olds" && stdb ask -o "$d/samples" samples
  fi || {
    wait "$hooks" "${jobs[trend]}"
    rm -rf "$d"
    echo "conveyor: perf: could not read the card records, retried lines or samples" >&2
    return 1
  }
  perf_streams "$since" "$d" "$now" > "$d/streams" &
  streams=$!
  READ="$d/recs" perf_json > "$d/host" &
  jobs[host]=$!
  { cat -- "$d/olds" && echo && cat -- "$d/recs"; } | perf_buildprompts "$iso" > "$d/prompts" &
  jobs[prompts]=$!
  perf_fixrounds "$iso" < "$d/recs" > "$d/fixes" &
  jobs[fixes]=$!
  smp=$(tail -n 1 "$d/samples" | jq -c --arg s "$iso" 'select((.time | type) == "string" and .time >= $s)') || failed='last sample'
  slots=$(slot_pool > /dev/null 2>&1 && printf '{"active":%d,"max":%d}' "$(slot_used)" "$SLOT_N") || slots=null
  if wait "$hooks" && hook=$(jq -c "$PERF_DEFS"'.median | if . == null then null else r1 end' "$d/hooks"); then
    perf_pipe "$iso" "${smp:-null}" "$slots" "$hook" < "$d/recs" > "$d/pipe" &
    jobs[pipeline]=$!
  else failed='hook log'; fi
  if wait "$streams"; then
    perf_ai "$iso" "$d/streams" < "$d/recs" > "$d/ai" &
    jobs[ai]=$!
    if [ -z "$failed" ]; then
      perf_series "$since" "$now" "${rs#* }" "$d/streams" "$d/hooks" < "$d/recs" > "$d/series" &
      jobs[series]=$!
    fi
  else failed=sessions; fi
  # Reap every reader before removing the shared files, even on failure.
  for job in "${!jobs[@]}"; do wait "${jobs[$job]}" || failed+="${failed:+, }$job"; done
  if [ -n "$failed" ]; then
    echo "conveyor: perf: could not read $failed for $1" >&2
    rm -rf "$d"
    return 1
  fi
  jq -c --arg r "$1" --arg s "$iso" --slurpfile ai "$d/ai" --slurpfile p "$d/pipe" --slurpfile t "$d/trend" \
    --slurpfile se "$d/series" --slurpfile fx "$d/fixes" --slurpfile bp "$d/prompts" \
    '. + $t[0] + {range: $r, since: $s, ai: $ai[0], pipeline: $p[0], series: $se[0]}
      + (if $fx == [] then {} else {fixRoundsBySession: $fx[0]} end)
      + (if $bp == [] then {} else {buildsByPrompt: $bp[0]} end)' "$d/host" || { rm -rf "$d"; return 1; }
  rm -rf "$d"
}
