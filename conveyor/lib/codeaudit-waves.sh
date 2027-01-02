# SPDX-License-Identifier: Apache-2.0
# Unified wave runner, explicit --fallback chain routing, per-model account resolution, and bounded 1B auto-split
# rescue for code audits (sourced by lib/codeaudit.sh).

# Newest rows come first. Keep their cause and evidence, but remember every judge for each pair.
# Older checkpoints recorded only refusedBy, which is null for non-refusals.
CA_MERGE_UNJUDGED='def merge_unjudged:
  group_by(.pairId) | map(.[0] + {tried: ([.[] |
    (.tried // (if (.refusedBy // "") != "" then [.refusedBy] else [] end))[]
  ] | unique)});'

# Merge one wave's parsed findings, cards, and skipped items into the running multi-wave result, deduplicating by
# pairId across waves. Reads both payloads via --slurpfile so large multi-wave runs never hit argv limits.
ca_merge() { # <merged json> <wave json> <wave number>
  jq -cn --slurpfile m <(printf '%s' "$1") --slurpfile w <(printf '%s' "$2") --argjson b "$3" "$CA_MERGE_UNJUDGED"'
    $m[0] as $acc | $w[0] as $cur
    | ($acc.findings | map({key: .pairId, value: true}) | from_entries) as $seen
    | [$cur.findings[] | select($seen[.pairId] == null)] as $newf
    | [$cur.findings[] | select($seen[.pairId] != null) | {line: 0, about: .pairId, why: "FINDING \(.pairId) duplicated an earlier wave (wave \($b))"}] as $dups
    | ($newf | map({key: .pairId, value: true}) | from_entries) as $keep
    | [$cur.cards[] | select($keep[.pairId])] as $newc
    | {findings: ($acc.findings + $newf), cards: ($acc.cards + $newc),
       skipped: ($acc.skipped + $cur.skipped + $dups),
       unjudged: (($cur.unjudged // []) + ($acc.unjudged // []) | merge_unjudged)}
    | INDEX((.findings[], (.skipped[] | select(.fingerprint))); .pairId) as $done
    | .unjudged |= map(select($done[.pairId] == null))'
}

# Build a subset dossier JSON containing only the requested pairIds (preserving candidate fields and sha).
ca_subset_dossier() { # <base dossier> <pairIds json array> <out file>
  local out
  out=$(jq -c --argjson want "$2" '
    ($want | map({key: ., value: true}) | from_entries) as $w
    | (.candidates | map(select(any(.pairIds[]?; $w[.] == true))
        | .pairIds |= map(select($w[.] == true))
        | if (.pairs | type) == "object" then .pairs |= with_entries(select($w[.key] == true)) else . end)) as $cs
    | . + {candidates: $cs, includedGroups: ($cs | length),
           expectedPairs: ([$cs[] | .pairIds[]?] | unique | length)}' "$1" 2>/dev/null) || return 1
  taput "$3" "$out"
}

# Build structured unjudged entries for pairIds from a dossier file.
ca_make_unjudged() { # <dossier file> <pairIds json array> <cause> <model spec>
  jq -c --argjson want "$2" --arg cause "$3" --arg by "$4" "$CA_PAIR_META"'
    ca_pair_meta(.) as $meta
    | [$want[] | . as $pid | {
        pairId: $pid,
        detector: ($meta[$pid].detector // null),
        location: ($meta[$pid].location // null),
        cause: $cause, tried: (if $by=="" then [] else [$by] end),
        refusedBy: (if $by == "" then null else $by end)
      } + (if ($meta[$pid].endpoints // null) != null then {endpoints: $meta[$pid].endpoints} else {} end)]' "$1" 2>/dev/null
}

# Keep existing unjudged entries for pairIds not yet sent to a rescue session.
ca_keep_unjudged() { # <prior unjudged json> <pairIds json array>
  jq -cn --slurpfile pu <(printf '%s' "$1") --argjson want "$2" '
    ($want | map({key: ., value: true}) | from_entries) as $w
    | [$pu[0][] | select($w[.pairId] == true)]' 2>/dev/null
}

# Resolve the account name for one CLI from the control record (claude -> .account, codex -> accountOrder.codex[0]).
ca_acct_for() { # <cli> <control json>
  case $1 in
    claude) ctlacct "$2" ;;
    codex)
      local k=''
      IFS= read -r k < <(codex_poolorder "$2" 2>/dev/null) || :
      cxacct_norm "${k#codex:}" 2>/dev/null || printf ''
      ;;
    *) printf '' ;;
  esac
}

# True when a failure cause switches all remaining waves to the next fallback model.
ca_is_switch_cause() {
  [[ $1 == rate_limited || $1 == quota_exceeded || $1 == login_failed || $1 == cli_error ]]
}

# True when a failure cause represents a refusal/filter eligible for bounded 1B auto-split.
ca_is_refusal_cause() {
  [[ $1 == refused || $1 == filtered ]]
}

# Count accepted decisions (kept findings + valid fingerprint-backed skips) in one parsed result JSON.
ca_decisions_count() { # <parsed json>
  jq -r '(.findings | length) + ([.skipped[] | select(.pairId and .fingerprint)] | length)' <<<"$1" 2>/dev/null || echo 0
}

# Run one model attempt for one dossier file. Sets caller locals:
# try_rc, try_cause, try_wres, try_err, try_dec, try_unjudged.
ca_wave_try() { # <record> <wt> <dossier> <atxt> <aev> <cli> <model> <effort> <rem> <header> <f> <sha> <area> <how> [<attempt id>]
  local r=$1 wt=$2 dpath=$3 atxt=$4 aev=$5 mcli=$6 mmodel=$7 meffort=$8 rem=$9 hdr=${10} f=${11} sha=${12} area=${13} how=${14} ta_aid=${15:-wave}
  local ca_guard=1 ca_submitting=1 attempt_t0=0
  local mspec="$mcli:$mmodel:$meffort" pids gone p ctl_json acct rc=0 tout=0 aerr=${atxt%.txt}.err rid=${id:-}
  [ -n "$rid" ] || rid=$(jq -r '.id | strings' <<<"$r" 2>/dev/null) || rid=''
  [ "$aerr" != "$atxt" ] || aerr="$atxt.err"
  try_rc=0 try_cause='' try_wres='{"findings":[],"cards":[],"skipped":[],"unjudged":[]}' try_err='' try_dec=0 try_unjudged='[]'
  if ! pids=$(jq -ce "$CA_DOSSIERPIDS" "$dpath") || ! gone=$(ca_gone "$pids"); then
    state=failed; why="Cannot read $dpath or the $CA_LABEL findings store."; return 1
  fi
  if [ "$retry_ids" != null ] && [ "$gone" != '{}' ]; then
    state=failed; why="A selected pair is now excluded. Refresh the audit."; return 1
  fi
  p=$(ca_prompt "$sha" "$area" "$gone" "$(cat "$dpath")")
  : > "$atxt"; : > "$aev"; : > "$aerr"
  printf '%s\n' "$hdr" >> "$f.txt"
  ctl_json=$(ctl 2>/dev/null) || ctl_json=null
  acct=$(ca_acct_for "$mcli" "$ctl_json")
  [ "$mcli" != claude ] || claudedyn
  attempt_t0=$EPOCHSECONDS
  CXACCT=$acct TAOF="$how" TARUN_ID="$rid" TAATTEMPT="$ta_aid" TAACTION="$how" tasess "$mcli" "$mmodel" "$meffort" "$acct" "$wt" "$p" "$f.txt" "$aev" "$aerr" "$rem" "$atxt"
  [ "$state" = done ] || return 1
  [ ! -s "$aev" ] || cat "$aev" >> "$f.events"
  [ ! -s "$aerr" ] || cat "$aerr" >> "$f.err"
  try_rc=$rc
  if [ -n "$stopped" ]; then
    return 0
  fi
  if [ "$rc" = 124 ] || { [ "$rc" = 137 ] && [ $((EPOCHSECONDS - attempt_t0)) -ge "$rem" ]; }; then
    tout=1
  fi
  try_cause=$(ta_classify_events "$mcli" "$aev" "$aerr" "$rc" "$tout")
  if [ "$try_cause" = timed_out ]; then
    if try_wres=$(ca_parse "$atxt" "$r" "$dpath" "$try_cause" "$mspec"); then
      if [ -n "$stopped" ]; then return 0; fi
      try_dec=$(ca_decisions_count "$try_wres")
      try_unjudged=$(jq -c '.unjudged // []' <<<"$try_wres" 2>/dev/null) || try_unjudged='[]'
      return 0
    fi
    if [ -n "$stopped" ]; then return 0; fi
  elif ca_is_switch_cause "$try_cause"; then
    try_err=$(cliwords "$(tail -n 12 "$aerr" 2>/dev/null)")
  elif ! try_wres=$(ca_parse "$atxt" "$r" "$dpath" "$try_cause" "$mspec"); then
    if [ -n "$stopped" ]; then return 0; fi
    try_cause=invalid_output
  else
    try_dec=$(ca_decisions_count "$try_wres")
    try_unjudged=$(jq -c '.unjudged // []' <<<"$try_wres" 2>/dev/null) || try_unjudged='[]'
    if [ -z "$try_cause" ] && [ "$(jq -r 'length' <<<"$try_unjudged")" -gt 0 ]; then
      try_cause=$(jq -r 'first(.[].cause) // "no_answer"' <<<"$try_unjudged")
    fi
    return 0
  fi
  if ! try_unjudged=$(ca_make_unjudged "$dpath" "$pids" "$try_cause" "$mspec") ||
     ! try_wres=$(jq -c '{findings:[],cards:[],skipped:[],unjudged:.}' <<<"$try_unjudged"); then
    state=failed; why="Cannot record the failed attempt by $mspec."; return 1
  fi
}

# Persist one attempt's accepted findings/skips and current combined unjudged list incrementally.
# Returns 0 on success, 3 if stopped, 1 on write failure (setting caller state/why).
ca_save_incremental() { # <record> <wave res> <merged> <cov> <extra unjudged json> <wave num> <advance 0|1>
  local r=$1 wres=$2 m=$3 extra_u=$5 wn=$6 adv=$7 wsave werr src
  werr=$(mktemp) || { state=failed; why="Cannot prepare the results of wave $wn."; return 1; }
  wsave=$(jq -cn --slurpfile w <(printf '%s' "$wres") --slurpfile m <(printf '%s' "$m") --slurpfile eu <(printf '%s' "$extra_u") "$CA_MERGE_UNJUDGED"'
    $w[0] + {unjudged: (($eu[0] + ($m[0].unjudged // [])) | merge_unjudged)}' 2>"$werr") || {
    state=failed; why="the results of $CA_LABEL audit wave $wn could not be prepared: $(cat "$werr" 2>/dev/null)"; rm -f "$werr"; return 1
  }
  rm -f "$werr"
  ca_progress "$m" || { state=failed; why="Cannot count decisions for wave $wn."; return 1; }
  if [ "$adv" = 1 ] && ! jq -e '.remainingGroups == 0 and .remainingPairs == 0' <<<"$cov" >/dev/null; then
    adv=0; ever_held=1
  fi
  ca_store "$r" "$wsave" "$cov" "$adv"; src=$?
  if [ "$src" = 3 ]; then state=stopped; return 3
  elif [ "$src" != 0 ]; then
    state=failed; why="the findings of $CA_LABEL audit wave $wn could not be kept in $TESTACTS/$CA_STORE"; return 1
  fi
  if [ "$adv" = 0 ]; then
    ca_publish || { state=failed; why="Cannot publish progress for wave $wn."; return 1; }
  fi
  return 0
}

# Bounded 1B auto-split rescue: when all configured models refuse/filter a multi-candidate batch (len > 1),
# run halving slices on the last model using the exact same ca_prompt() template (max 6 calls, inside $lim).
ca_split_rescue() { # <record> <wt> <cov> <bdir> <bpath> <wave i> <bcount> <pending_u json> <cli> <model> <effort>
  local r=$1 wt=$2 bdir=$4 bpath=$5 i=$6 bcount=$7 pend_u=$8 mcli=$9 mmodel=${10} meffort=${11}
  local mspec="$mcli:$mmodel:$meffort" max_calls=6 sc=0 queue=() cur cur_n mid left right rem sd stxt sev hdr next_u ulen kept_u=() rem_pids q prior_u=$pend_u pu
  local try_rc=0 try_cause='' try_wres='' try_err='' try_dec=0 try_unjudged='[]'
  mapfile -t rem_pids < <(jq -r '.[].pairId' <<<"$pend_u")
  [ ${#rem_pids[@]} -gt 1 ] || { wave_u=$pend_u; return 0; }
  mid=$(( (${#rem_pids[@]} + 1) / 2 ))
  left=$(jq -cn '$ARGS.positional' --args "${rem_pids[@]:0:$mid}")
  right=$(jq -cn '$ARGS.positional' --args "${rem_pids[@]:$mid}")
  queue=("$left" "$right")
  while [ ${#queue[@]} -gt 0 ]; do
    cur=${queue[0]}; queue=("${queue[@]:1}")
    cur_n=$(jq -r 'length' <<<"$cur")
    if [ -n "$stopped" ]; then
      pu=$(ca_keep_unjudged "$prior_u" "$cur") || { state=failed; why="Cannot preserve queued pairs for wave $i/$bcount."; break; }
      kept_u+=("$pu")
      for q in "${queue[@]}"; do
        pu=$(ca_keep_unjudged "$prior_u" "$q") || { state=failed; why="Cannot preserve queued pairs for wave $i/$bcount."; break 2; }
        kept_u+=("$pu")
      done
      state=stopped; break
    fi
    rem=$lim
    if [ "$sc" -ge "$max_calls" ]; then
      pu=$(ca_keep_unjudged "$prior_u" "$cur") || { state=failed; why="Cannot preserve queued pairs for wave $i/$bcount."; break; }
      kept_u+=("$pu")
      for q in "${queue[@]}"; do
        pu=$(ca_keep_unjudged "$prior_u" "$q") || { state=failed; why="Cannot preserve queued pairs for wave $i/$bcount."; break 2; }
        kept_u+=("$pu")
      done
      break
    fi
    sc=$((sc + 1))
    sd=$bdir/wave-$i.split-$sc.json stxt=$bdir/wave-$i.split-$sc.txt sev=$bdir/wave-$i.split-$sc.events
    if ! ca_subset_dossier "$bpath" "$cur" "$sd"; then
      kept_u+=("$(ca_make_unjudged "$bpath" "$cur" "invalid_output" "$mspec")")
      continue
    fi
    hdr=$(printf -- '\n--- %s audit wave %d/%d (split %d/%d on %s) ---' "$CA_LABEL" "$i" "$bcount" "$sc" "$max_calls" "$mspec")
    ca_wave_try "$r" "$wt" "$sd" "$stxt" "$sev" "$mcli" "$mmodel" "$meffort" "$rem" "$hdr" "$f" "$sha" "$area" "$how" "w${i}.split${sc}" || break
    if [ -n "$stopped" ]; then
      kept_u+=("$(ca_make_unjudged "$bpath" "$cur" "stopped" "$mspec")")
      for q in "${queue[@]}"; do
        pu=$(ca_keep_unjudged "$prior_u" "$q") || { state=failed; why="Cannot preserve queued pairs for wave $i/$bcount."; break 2; }
        kept_u+=("$pu")
      done
      state=stopped; break
    fi
    if [ "$try_cause" = timed_out ]; then
      total_decisions=$((total_decisions + try_dec))
      next_merged=$(ca_merge "$merged" "$try_wres" "$i") || { state=failed; why="the results of $CA_LABEL audit wave $i/$bcount could not be merged"; break; }
      merged=$next_merged
      if [ "$try_dec" -gt 0 ]; then
        ca_save_incremental "$r" "$try_wres" "$merged" "$cov" '[]' "$i/$bcount" 0 || break
      fi
      kept_u+=("$try_unjudged")
      for q in "${queue[@]}"; do
        pu=$(ca_keep_unjudged "$prior_u" "$q") || { state=failed; why="Cannot preserve queued pairs for wave $i/$bcount."; break 2; }
        kept_u+=("$pu")
      done
      state="timed out"; break
    fi
    if ca_is_switch_cause "$try_cause"; then
      last_cause=$try_cause last_err=$try_err
      kept_u+=("$try_unjudged")
      for q in "${queue[@]}"; do
        pu=$(ca_keep_unjudged "$prior_u" "$q") || { state=failed; why="Cannot preserve queued pairs for wave $i/$bcount."; break 2; }
        kept_u+=("$pu")
      done
      break
    fi
    total_decisions=$((total_decisions + try_dec))
    next_merged=$(ca_merge "$merged" "$try_wres" "$i") || { state=failed; why="the results of $CA_LABEL audit wave $i/$bcount could not be merged"; break; }
    if [ "$try_dec" -gt 0 ]; then
      ca_save_incremental "$r" "$try_wres" "$next_merged" "$cov" '[]' "$i/$bcount" 0 || break
    fi
    merged=$next_merged
    next_u=$try_unjudged
    ulen=$(jq -r 'length' <<<"$next_u")
    if [ "$ulen" = 0 ]; then
      continue
    elif [ "$ulen" -gt 1 ] && ca_is_refusal_cause "$try_cause" && [ "$sc" -lt "$max_calls" ]; then
      prior_u=$(jq -cn --slurpfile n <(printf '%s' "$next_u") --slurpfile p <(printf '%s' "$prior_u") "$CA_MERGE_UNJUDGED"'($n[0] + $p[0]) | merge_unjudged')
      mapfile -t rem_pids < <(jq -r '.[].pairId' <<<"$next_u")
      mid=$(( (${#rem_pids[@]} + 1) / 2 ))
      left=$(jq -cn '$ARGS.positional' --args "${rem_pids[@]:0:$mid}")
      right=$(jq -cn '$ARGS.positional' --args "${rem_pids[@]:$mid}")
      queue=("$left" "$right" "${queue[@]}")
    else
      kept_u+=("$next_u")
    fi
  done
  if [ ${#kept_u[@]} -eq 0 ]; then
    wave_u='[]'
  else
    wave_u=$(printf '%s\n' "${kept_u[@]}" | jq -cs "$CA_MERGE_UNJUDGED"'add // [] | merge_unjudged')
  fi
}

# Run 1-batch and N-batch $CA_LABEL judge sessions sequentially in one read-only worktree under one run ID,
# routing unjudged pairIds through explicit --fallback chains, switching remaining waves on rate/quota/login/cli errors,
# running bounded 1B auto-split rescue when all models refuse a multi-candidate batch, and persisting every attempt
# incrementally. Only a clean final wave with zero unjudged items across all waves may advance the watermark.
ca_waves() { # <the record> <worktree> <coverage json> <batches dir> <batch file>...
  local r=$1 wt=$2 cov=$3 bdir=$4; shift 4
  local id sha area cli model effort f lim=$TESTACTION_TIMEOUT state='done' why=null rem i=0 bcount=$# how
  local bf bpath dpath wtxt wev next_merged merged=$ca_checkpoint hv='{}' me=$BASHPID ssotwh=true
  local chain_cli=() chain_model=() chain_effort=() nmodels=0 start_mi=0 mi mcli mmodel meffort mspec
  local submitted='[]'
  local ever_held=0 total_decisions=0 last_cause='' last_err='' all_refused=1 pend_pids pend_n wave_u='[]' hdr wave_start=0
  local try_rc=0 try_cause='' try_wres='' try_err='' try_dec=0 try_unjudged='[]' adv=0 has_sk=0 k_found=0 trunc=false empty_wres='{"findings":[],"cards":[],"skipped":[],"unjudged":[]}'
  jqget "$r" id id action how commit sha area area cli cli model model effort effort || { tadrop "$wt"; return 1; }
  f=$TESTACTS/$id
  total_decisions=$(ca_decisions_count "$merged")
  [ "$(jq -r '(.skeptic | type) == "object"' <<<"$r" 2>/dev/null)" != true ] || has_sk=1
  trunc=$(jq -r '.truncated == true' <<<"$cov" 2>/dev/null) || trunc=true
  [ "$trunc" != true ] || ever_held=1
  if [ "$retry_ids" != null ]; then
    jqget "$(jq -ce '.retry' <<<"$r")" cli cli model model effort effort || return 1
    # Give a stopped retry its own checkpoint even if the first judge never answers.
    if ! ca_save_incremental "$r" "$empty_wres" "$merged" "$cov" '[]' retry 0; then
      ca_finish "$r" "$f" "$state" "$why" "$merged"
      tadrop "$wt"
      taqueue
      return
    fi
  fi
  chain_cli=("$cli"); chain_model=("$model"); chain_effort=("$effort")
  while IFS=$'\t' read -r mcli mmodel meffort; do
    [ -n "$mcli" ] || continue
    if [ "$retry_ids" != null ] && [ "$mcli:$mmodel:$meffort" = "$cli:$model:$effort" ]; then continue; fi
    chain_cli+=("$mcli"); chain_model+=("$mmodel"); chain_effort+=("$meffort")
  done < <(jq -r '.fallbacks // [] | .[] | [.cli, .model, .effort] | @tsv' <<<"$r" 2>/dev/null)
  nmodels=${#chain_cli[@]}
  for bf in "$@"; do
    i=$((i + 1))
    if [ -n "$stopped" ]; then state=stopped; break; fi
    r=$(jq -c --argjson b "$i" --argjson n "$bcount" --argjson cov "$cov" '. + {batch: $b, batches: $n, coverage:$cov}' <<<"$r")
    taput "$f.json" "$(jq -c --argjson p "$me" '. + {pid: $p}' <<<"$r")" \
      || { state=failed; why="the record of the $CA_LABEL audit could not be updated for wave $i/$bcount"; break; }
    bpath=$bdir/$bf
    pend_pids=$(jq -ce "$CA_DOSSIERPIDS" "$bpath") || { state=failed; why="Cannot read $bpath."; break; }
    if [ "$total_decisions" -gt 0 ] || [ "$retry_ids" != null ]; then
      local pending
      pending=$(jq -c --argjson ids "$retry_ids" --slurpfile m <(printf '%s' "$merged") --slurpfile held "$exfile" '
        map(select(. as $id | $ids == null or ($ids | index($id))))
        - $held[0] - [$m[0].findings[].pairId, ($m[0].skipped[] | select(.fingerprint) | .pairId)]' <<<"$pend_pids") \
        || { state=failed; why="Cannot read accepted decisions."; break; }
      if [ "$pending" = '[]' ]; then continue; fi
      if [ "$pending" != "$pend_pids" ]; then
        ca_subset_dossier "$bpath" "$pending" "$bdir/wave-$i.pending.json" || { state=failed; why="Cannot prepare wave $i."; break; }
        bpath=$bdir/wave-$i.pending.json pend_pids=$pending
      fi
    fi
    all_refused=1
    wave_u='[]'
    wave_start=$start_mi
    for ((mi = start_mi; mi < nmodels; mi++)); do
      if [ -n "$stopped" ]; then state=stopped; break 2; fi
      rem=$lim
      mcli=${chain_cli[$mi]} mmodel=${chain_model[$mi]} meffort=${chain_effort[$mi]}
      mspec="$mcli:$mmodel:$meffort"
      if [ "$mi" -eq "$wave_start" ]; then
        dpath=$bpath wtxt=$bdir/wave-$i.txt wev=$bdir/wave-$i.events
        if [ "$i" -eq 1 ]; then
          hdr="--- $CA_LABEL audit wave $i/$bcount ---"
        else
          hdr=$'\n'"--- $CA_LABEL audit wave $i/$bcount ---"
        fi
      else
        dpath=$bdir/wave-$i.fb-$mi.json wtxt=$bdir/wave-$i.fb-$mi.txt wev=$bdir/wave-$i.fb-$mi.events
        ca_subset_dossier "$bpath" "$pend_pids" "$dpath" || { state=failed; why="the fallback dossier for wave $i/$bcount could not be written"; break 2; }
        hdr=$'\n'"--- $CA_LABEL audit wave $i/$bcount (fallback $mspec) ---"
      fi
      ca_wave_try "$r" "$wt" "$dpath" "$wtxt" "$wev" "$mcli" "$mmodel" "$meffort" "$rem" "$hdr" "$f" "$sha" "$area" "$how" "w${i}.$([ "$mi" -eq "$wave_start" ] && echo "m${mi}" || echo "fb${mi}")" || break 2
      if [ -n "$stopped" ]; then state=stopped; break 2; fi
      if [ "$try_cause" = timed_out ]; then
        next_merged=$(ca_merge "$merged" "$try_wres" "$i") \
          || { state=failed; why="the results of $CA_LABEL audit wave $i/$bcount could not be merged"; break 2; }
        merged=$next_merged
        total_decisions=$((total_decisions + try_dec))
        wave_u=$try_unjudged
        ca_save_incremental "$r" "$try_wres" "$merged" "$cov" '[]' "$i/$bcount" 0 || break 2
        state="timed out"; break 2
      fi
      next_merged=$(ca_merge "$merged" "$try_wres" "$i") \
        || { state=failed; why="the results of $CA_LABEL audit wave $i/$bcount could not be merged"; break 2; }
      merged=$next_merged
      wave_u=$try_unjudged
      if ca_is_switch_cause "$try_cause"; then
        all_refused=0 last_cause=$try_cause last_err=$try_err
        if [ $((mi + 1)) -lt "$nmodels" ]; then
          start_mi=$((mi + 1))
          printf 'Switching remaining waves to %s:%s:%s (%s).\n' "${chain_cli[$start_mi]}" "${chain_model[$start_mi]}" "${chain_effort[$start_mi]}" "$try_cause" >> "$f.txt"
          continue
        fi
        break
      fi
      total_decisions=$((total_decisions + try_dec))
      ca_is_refusal_cause "$try_cause" || all_refused=0
      if [ -n "$try_cause" ]; then last_cause=$try_cause; fi
      pend_n=$(jq -r 'length' <<<"$wave_u")
      if [ "$pend_n" = 0 ]; then
        all_refused=0
        break
      fi
      # Persist accepted work immediately before any fallback retry.
      ca_save_incremental "$r" "$try_wres" "$merged" "$cov" "$wave_u" "$i/$bcount" 0 || break 2
      pend_pids=$(jq -c '[.[].pairId]' <<<"$wave_u")
    done
    [ "$state" = done ] || break
    pend_n=$(jq -r 'length' <<<"$wave_u")
    if [ "$pend_n" -gt 1 ] && [ "$all_refused" = 1 ]; then
      last_mi=$((nmodels - 1))
      ca_split_rescue "$r" "$wt" "$cov" "$bdir" "$bpath" "$i" "$bcount" "$wave_u" \
        "${chain_cli[$last_mi]}" "${chain_model[$last_mi]}" "${chain_effort[$last_mi]}"
      if [ "$state" != done ]; then
        if [ "$state" = "timed out" ]; then
          next_merged=$(jq -c --slurpfile wu <(printf '%s' "$wave_u") "$CA_MERGE_UNJUDGED"'
            .unjudged = (($wu[0] + (.unjudged // [])) | merge_unjudged)' <<<"$merged") \
            && { merged=$next_merged; ca_save_incremental "$r" "$empty_wres" "$merged" "$cov" '[]' "$i/$bcount" 0 || break; }
        fi
        break
      fi
      pend_n=$(jq -r 'length' <<<"$wave_u")
    fi
    if [ "$pend_n" -gt 0 ]; then
      ever_held=1
    fi
    next_merged=$(jq -c --slurpfile wu <(printf '%s' "$wave_u") "$CA_MERGE_UNJUDGED"'
      .unjudged = (($wu[0] + (.unjudged // [])) | merge_unjudged)' <<<"$merged") \
      || { state=failed; why="the unjudged items of $CA_LABEL audit wave $i/$bcount could not be merged"; break; }
    merged=$next_merged
    ca_save_incremental "$r" "${try_wres:-$empty_wres}" "$merged" "$cov" '[]' "$i/$bcount" 0 || break
    if ca_is_switch_cause "$try_cause"; then
      state=failed; why="No judge remains for wave $i/$bcount ($try_cause)${last_err:+: $last_err}"; break
    fi
  done
  [ -z "$stopped" ] || state=stopped
  if [ "$state" = done ] && [ "$total_decisions" -eq 0 ]; then
    state=failed
    why="wave $i/$bcount gave no valid decisions (${last_cause:-no_answer})${last_err:+: $last_err}"
  fi
  if [ "$retry_ids" != null ] && jq -e '.remainingPairs > 0' <<<"$cov" >/dev/null; then ever_held=1; fi
  if [ "$state" = done ] && [ "$ever_held" = 1 ]; then
    state=failed
    why=$(jq -r '.incompleteReason // .truncationReason // "Some pairs have no valid decision. Select unresolved pairs to retry or use Continue for all remaining pairs."' <<<"$cov")
  fi
  if [ "$state" = done ] && [ "$has_sk" = 1 ]; then
    k_found=$(jq -r '.findings | length' <<<"$merged" 2>/dev/null || echo 0)
    if [ "$k_found" -gt 0 ]; then
      ca_skeptic_waves
      [ -z "$stopped" ] || state=stopped
    fi
  fi
  if [ "$state" = done ]; then
    if [ "$has_sk" = 1 ]; then empty_wres=$(jq -c '.skipped = []' <<<"$merged"); fi
    ca_save_incremental "$r" "$empty_wres" "$merged" "$cov" '[]' "final" 1 || :
    if [ "$state" = done ] && [ "$ever_held" = 1 ]; then state=failed; why="Some groups still need a decision."; fi
  fi
  [ "$state" = done ] || ssotwh=true
  hv=$(jq -c --argjson cov "$cov" --argjson wh "$ssotwh" --slurpfile log <(printf '%s' "$attempts") '
    .cards |= (to_entries | map(.value + {n: (.key + 1)}))
    | . + {coverage: $cov, attempts:$log[0], modelSkipped: false, watermarkHeld: $wh}' <<<"$merged")
  ca_finish "$r" "$f" "$state" "$why" "$hv"
  tadrop "$wt"
  taqueue
}
