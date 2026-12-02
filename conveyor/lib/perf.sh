# SPDX-License-Identifier: Apache-2.0
# The host's load now, for `conveyor.sh perf --json`: its CPU, forks, memory, disk and heat readings (p_hostlook and
# p_hoststate, lib/portable.sh) and the processes that use it most, by card and step and then those no card owns
# (busy_work, lib/busy.sh); and `conveyor.sh perf --sample`, which keeps the same readings, with no processes, in a
# capped ring of samples with tuning markers (perf_sample). Each reading is read from the system: no model is asked and no database is read. A reading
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
# object lacks left out.
perf_sampleline() { # <epoch seconds> < perf_hostjson's object
  jq -c --argjson t "$1" 'def r: if type != "number" then . elif fabs >= 100 then round else . * 10 | round / 10 end;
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
