# SPDX-License-Identifier: Apache-2.0
# The host's load now, for `conveyor.sh perf --json`: its CPU, forks, memory, disk and heat readings (p_hostlook and
# p_hoststate, lib/portable.sh) and the processes that use it most, by card and step and then those no card owns
# (busy_work, lib/busy.sh). Each reading is read from the system: no model is asked and no database is read. A reading
# that the system does not give (no heat sensor in a VM, no iowait or forks on macOS) is left out. Sourced, never run.

# The look of the readings, in seconds: the rates are of this time, and so are the busy processes' CPU on Linux (macOS
# gives ps's recent average of each process, busy_table).
PERF_LOOK=1

# The host's readings (p_hostlook's and p_hoststate's lines on stdin) as one JSON object: cpu {user, sys, iowait} (percent
# of all CPU time), forksPerSec, ramGB, swapGB and tmpfsGB {used, total}, disk {readMBps, writeMBps, freePct (of the
# cards folder's disk)}, thermal {cpuC, throttled, speedLimitPct}. A line whose values are not all numbers (or true or
# false) is left out, and so is each key with no reading, and an object left with none.
perf_hostjson() { # < lines
  jq -Rn '[inputs | split(" ") | .[0] as $k | .[1:] as $v
      | [$v[] | if . == "true" then true elif . == "false" then false else (tonumber? // empty) end] as $n
      | select($k != "" and ($n | length) > 0 and ($n | length) == ($v | length)) | {key: $k, value: $n}] | from_entries
    | . as $r
    | def gb: . / 1048576 * 100 | round / 100;
      def pair: if length == 2 and all(.[]; type == "number") then {used: (.[0] | gb), total: (.[1] | gb)} else null end;
      def one: if length == 1 then .[0] else null end;
      def num: one | if type == "number" then . else null end;
      def kept: with_entries(select(.value != null)) | if . == {} then null else . end;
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
  jq -cn --argjson h "${h:-null}" --argjson t "$t" --arg os "$os" --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --argjson look "$PERF_LOOK" \
    '{time: $at, os: $os, lookSec: $look} + ($h // {}) + (if $t then {top: $t} else {} end)'
}
