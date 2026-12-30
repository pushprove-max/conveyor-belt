# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh heals fix [land <run id> | stop [<run id>]]` (docs/commands.md): the fix of the open comment and doc cleanups of the
# self-heals list (SELFHEALS) outside a card, in the background, as `heals check` runs (lib/healscheck.sh). Its runner
# holds the list's check lock (HEALSCHECKLOCK) for the whole run, so one fix or one check runs at a time for a project,
# and it alone writes the run's records, HEALSFIX and HEALSFIX's healsfix-<run id>.jsonl beside it, under that lock.
# The entries of a run (healsfixentries()): open (no batch card holds them), effect cleanup, a finding that names a file
# git lists at main's head (fileof(), lib/areas.sh) and holds one of HEALSFIXRE, case ignored; at most HEALSFIXMAX.
# The steps' models are healsmodel()'s (lib/healscheck.sh): `control heals fix.fixer|fix.judge|fix.second`, else the
# pack's heals.fix.fixer, judge and second, else the defaults of control-defaults.json; each session
# runs on its model's CLI (healsrun()), the fixer and the second model in their worktree
# with write, the judge read-only. A session that fails or gives no answer is started once more (healsfixask()).
# Step 1, fixer: one detached worktree a file at main's head, its entries in sessions of at most HEALSFIXGROUP, one
# after the other; HEALSFIXAT files at once, each session at most HEALSFIXLIMIT seconds. A verdict line an entry:
# FIXED, STALE or NOTCOMMENT. Step 2, no model, for each changed file: the proof that its code is unchanged
# (healsproof(), lib/healsproof.sh), no other file changed and the pack's size entries (healsfixsize()). The project
# checks run before each landing on current main. Step 3, judge: one read-only session an
# entry of a file that passed, given the finding and the file's diff, in a clean worktree at main's head; a file
# passes when each of its entries was FIXED and graded correct. A file that fails step 2 or 3 is put back whole, and each of its entries goes to step 4.
# Step 4, second: one session an entry, the entries of a file one after the other in its worktree; a FIXED change
# passes step 2 again or is put back, and its entry stays open. The passed files of step 3 and of step 4 then land as
# one commit each, on branches heals-fix/<run id>/judge and heals-fix/<run id>/second, through `conveyor.sh land-branch
# <branch> heals-fix` (landbranch(), lib/lane.sh: its lint, no review and no Test step). After that, under the list's
# lock, each entry of the run still open gets fix: {run, result, why}: fixed (its file landed) and stale (the second
# model answered STALE) leave the list as fixed. A failed landing keeps its branch. Files that did not
# merge or pass proof get one last second-model pass on main. A stop lands what passed so far.
# HEALSFIX: {id, repo, sha, started, ended, state: running | done | stopped | failed, pid and pidStarted while it runs,
# reason (failed), models: {fixer, judge, second}, efforts: {fixer, judge, second} (each step's effort, healsmodel()'s),
# steps: [{name: fixer | checks | judge | second, done, of, started, ended, sessionSec, checkSec}], usd,
# landing: [{step: judge | second | retry, changed, same, total, branch, landed, sha | nothing | reason}], counts: {judgeLanded, secondLanded, staleDropped,
# open}}. The run's file, a line an entry: {id, file, step, fixer, proof, judge, second (each {model, verdict or grade, why,
# usd} or null), result, why, nothing (true on an entry whose step had nothing to land, else absent), old, new (the changed lines of its file's change, before and after)}.
HEALSFIXMAX=600 HEALSFIXAT=12 HEALSFIXLIMIT=1500 HEALSFIXGROUP=10 # HEALSFIXRE and HEALSFIXEST: lib/control.sh
# jq, with $e the entries a session was asked about and $w the verdict words it may give, on the lines of its answer:
# {id, v (the word, upper case), why} for each entry of $e that one line `<id> <WORD>: <sentence>` answers; an entry
# with no line has none; one with two, or one whose sentence has no letter, has no verdict. As HEALSCHECKJQ (lib/healscheck.sh) reads, every
# line that names an entry and a word of $w counts toward "two", malformed or not. Unlike it, the word (after any
# closing `**`, `_` or backtick) ends at the colon the prompts ask for (`STALE probably gone` is no verdict), and a
# question mark or a colon before the sentence's first letter or digit, behind any spaces or marks (`STALE ? ...`,
# `STALE: **? ...**`, `STALE: ~~? ...~~`, an uncertain answer), is no verdict. An entry whose lines give no verdict
# gets {id, v: null, why}, the why naming its lines (healsverdicts() of jq/healsverdict.jq, whose line and group rules
# HEALSCHECKJQ shares).
HEALSFIXJQ=$(<"$CODE/jq/healsverdict.jq")'
  [$e[].id] as $ids | [inputs as $l | $l | healsline
    | capture("^(?<id>h[0-9A-Za-z-]{1,40})`?:?[[:space:]]+(?<v>[A-Za-z]+)\\b(?<rest>.*)$")
    | .v |= ascii_upcase | select((.id | IN($ids[])) and (.v | IN($w[]))) | .line = $l]
  | healsverdicts("^[*_`]*:[[:space:]]*(?![^[:alnum:]]*[?:])(?<why>[^[:space:]].*)$"; true)'

healsfix() { # [land <run id> | stop [<run id>]]
  case ${1:-}:$# in
    :0) healsfixstart ;;
    stop:1) healsfixstop ;;
    stop:2) [[ $2 =~ ^[0-9a-f]{12}$ ]] || { echo "usage: conveyor.sh heals fix stop [<run id: 12 hex digits>]" >&2; return 2; }
      healsfixstop "$2" ;;
    land:2) [[ $2 =~ ^[0-9a-f]{12}$ ]] || { echo "usage: conveyor.sh heals fix land <run id: 12 hex digits>" >&2; return 2; }
      healsfixstart "$2" ;;
    *) echo "usage: conveyor.sh heals fix [land <run id> | stop [<run id>]]" >&2; return 2 ;;
  esac
}
# Each step's {agent, model, effort} (healsmodel(), lib/healscheck.sh) in HFSTEP[fixer], [judge] and [second], its
# model in HFFIXER, HFJUDGE and HFSECOND, and the pack's heals.fix.estimate in HFEST (HEALSFIXEST when unset). HFATDEF
# is 1 when each step runs on its default model (the pack's heals.fix.<step>, else healsdefault's) at medium effort (or
# none), as the Board's healsAtDefault (parts/board-seats.js): HFEST prices only such a run. Refused
# (2), with healsmodel()'s reason, when a model has no resolvable CLI.
healsfixmodels() {
  local k s rc d
  declare -gA HFSTEP=()
  packget heals.fix.estimate HFEST 2>/dev/null || { echo "conveyor: the project pack could not be read; no fix started" >&2; return 1; }
  HFEST=${HFEST:-$HEALSFIXEST} HFATDEF=1
  for k in fixer judge second; do
    s=$(healsmodel "fix.$k"); rc=$?
    [ "$rc" = 0 ] || { echo "conveyor: the model of the fix's $k could not be worked out; no fix started" >&2; return "$rc"; }
    HFSTEP[$k]=$s
    packget "heals.fix.$k" d 2>/dev/null || d=
    [ -n "$d" ] || d=$(healsdefault "fix.$k" 2>/dev/null) || return 1
    jq -e --arg d "$d" '.model == $d and (.effort == "medium" or .effort == "" or .effort == null)' <<<"$s" > /dev/null || HFATDEF=0
  done
  HFFIXER=$(jq -r .model <<<"${HFSTEP[fixer]}") HFJUDGE=$(jq -r .model <<<"${HFSTEP[judge]}") HFSECOND=$(jq -r .model <<<"${HFSTEP[second]}")
  HFEFFORTS=$(jq -cn --argjson f "${HFSTEP[fixer]}" --argjson j "${HFSTEP[judge]}" --argjson s "${HFSTEP[second]}" '{fixer: $f.effort, judge: $j.effort, second: $s.effort}')
}
# The entries of a run against main's commit <sha>, a line each: {id, file, finding} (fixentries(), pylib/snapshot/heals.py).
healsfixentries() { # <sha>
  local m; m=$(areamap) || return 1
  PYTHONPATH=$CODE python3 -S -m pylib.snapshot.heals fixentries "$SELFHEALS" "$MAIN" "$1" "$m" "$HEALSFIXRE"
}
# Why a start is refused while the lock is held: the running fix (its record says running and its runner is alive), else a check.
healsfixbusy() {
  local r s
  if r=$(jq -ce 'objects | select(.state == "running")' "$HEALSFIX" 2>/dev/null) && p_alive "$(jq -r '.pid // 0' <<<"$r")" "$(jq -r '.pidStarted | strings' <<<"$r")"; then
    echo "conveyor: a self-heals fix is running, started $(jq -r '.started // "at a time not on record"' <<<"$r"); no fix started" >&2
  else
    s=$(jq -r '.started | strings' "$HEALSCHECK" 2>/dev/null)
    echo "conveyor: a self-heals check is running, started ${s:-at a time not on record}; no fix started" >&2
  fi
}
# Older run files have no step. Only a passed second edit or a judge-approved file contributed to a branch.
healsfixsaved() {
  local rows=${HEALSFIX%.json}-$id.jsonl s br tip files have='' r refs
  [ -s "$rows" ] && jq -c --slurpfile rows "$rows" '
    if (.id | test("^h[0-9A-Za-z-]{1,40}$")) and (.file | type=="string" and length>0 and (test("[\r\n]")|not))
    then . else error("invalid saved entry at line \(input_line_number)") end
    | if has("step") then .
      elif .second.proof.pass then .step="second"
      elif .second.verdict=="STALE" then .result="stale" | .why=.second.why
      elif (.file as $f | all($rows[] | select(.file==$f); .second==null and .judge.grade=="correct" and .proof.pass))
      then .step="judge" else . end' "$rows" > "$w/result" || return 1
  if [ -e "$HEALSFIX" ]; then
    # We hold the check lock. A running record here outlived its runner.
    r=$(jq -ce --arg id "$id" 'if .id!=$id then {} elif (.state | IN("done","failed","stopped","running")) then . else error("invalid fix state") end' "$HEALSFIX") || return 1
  else r='{}'; fi
  if [ "$r" = '{}' ]; then
    echo "conveyor: no summary for fix $id. Using its saved entries and branches. The total cost is unknown" >&2
    r=$(jq -cs --arg id "$id" --arg repo "$REPO" '{id:$id,repo:$repo,landing:[],steps:[],usd:null,
      models:{fixer:.[0].fixer.model,judge:.[0].judge.model,second:.[0].second.model}}' "$w/result") || return 1
  fi
  mkdir -p "$w/j" || return 1
  refs=$(git -C "$MAIN" for-each-ref --format='%(refname:strip=4)' "refs/heads/heals-fix/$id/") || return 1
  while IFS= read -r s; do
    [[ $s =~ ^(judge|second|retry[0-9]*)$ ]] || continue
    br=heals-fix/$id/$s
    tip=$(git -C "$MAIN" rev-parse --verify "refs/heads/$br^") || return 1
    files=$(jq -r --arg s "$s" 'select(.step==$s and .result=="open" and .changed!=true) | .file' "$w/result" | sort -u)
    [ -n "$files" ] || continue
    printf '%s\n' "$files" > "$w/$s.files" || return 1
    r=$(jq -c --arg sha "$tip" '.sha //= $sha' <<<"$r") || return 1
    have=1
  done <<<"$refs"
  [ -n "$have" ] || return 1
  jq -c --slurpfile es "$SELFHEALS" 'select(.changed!=true) as $e | $es[] | select(.id==$e.id and .batched==null) | {id,file:$e.file,finding}' "$w/result" > "$w/entries" || return 1
  jq -c --arg m "$HFSECOND" 'del(.reason,.pid,.pidStarted) | .state="running" | .ended=null | .models.second //= $m' <<<"$r"
}
# `heals fix`: the models, the lock, the entries and the record, then the runner in the background, holding the lock.
healsfixstart() {
  local fd sha w n id r i rc p saved=${1:-}
  healsfixmodels || return
  mkdir -p "${HEALSFIX%/*}" && { exec {fd}>>"$HEALSCHECKLOCK"; } 2>/dev/null \
    || { echo "conveyor: the lock of the self-heals list's check could not be opened; no fix started" >&2; return 1; }
  flock -n "$fd" || { healsfixbusy; exec {fd}>&-; return 2; }
  rc=1
  if ! sha=$(git -C "$MAIN" rev-parse -q --verify "refs/heads/$BRANCH^{commit}" 2>/dev/null); then echo "conveyor: $BRANCH has no commit to fix against; no fix started" >&2
  elif ! w=$(mktemp -d); then echo "conveyor: cannot create the fix folder" >&2
  elif [ -n "$saved" ]; then
    id=$saved
    if r=$(healsfixsaved) && taput "$HEALSFIX" "$r"; then
      healsfixlaunch
      echo "conveyor: started landing saved work of fix $id"
      return 0
    fi
    echo "conveyor: cannot land fix $id. Check its run file and kept branches" >&2
  elif ! healsfixentries "$sha" > "$w/entries"; then echo "conveyor: the self-heals list could not be read; no fix started" >&2
  elif n=$(($(wc -l < "$w/entries"))) && [ "$n" -gt "$HEALSFIXMAX" ]; then rc=2; echo "conveyor: $n comment or doc entries are open, over the $HEALSFIXMAX a run takes; no fix started" >&2
  elif [ "$n" = 0 ]; then rc=0; echo "conveyor: no comment or doc entry is open; no fix started"
  else
    id=$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n')
    r=$(jq -cn --arg id "$id" --arg repo "$REPO" --arg sha "$sha" --arg t "$(clock)" --argjson n "$n" --arg f "$HFFIXER" --arg j "$HFJUDGE" --arg s "$HFSECOND" --argjson e "$HFEFFORTS" \
      '{id: $id, repo: $repo, sha: $sha, started: $t, ended: null, state: "running", pid: null, models: {fixer: $f, judge: $j, second: $s}, efforts: $e,
        steps: [{name: "fixer", done: 0, of: $n}, {name: "checks", done: 0, of: 0}, {name: "judge", done: 0, of: 0}, {name: "second", done: 0, of: 0}],
        usd: 0, landing: [], counts: {judgeLanded: 0, secondLanded: 0, staleDropped: 0, open: 0}}') && taput "$HEALSFIX" "$r" && : > "${HEALSFIX%.json}-$id.jsonl" \
      || { rm -rf "$w"; exec {fd}>&-; echo "conveyor: the record of the self-heals fix could not be written; no fix started" >&2; return 1; }
    healsfixlaunch
    # The price at HFEST only when each step is at its default (HFATDEF): the Board has no estimate for another model.
    if [ "$HFATDEF" = 1 ]; then p=", at most \$$(jq -n --argjson n "$n" --argjson e "$HFEST" '$n * $e * 100 | round / 100')"
    else p=", no estimate for these models"; fi
    echo "conveyor: started fix $id of $n comment and doc entries of the self-heals list on $BRANCH ${sha:0:12}$p"
    return 0
  fi
  rm -rf "${w:-/nonexistent}"; exec {fd}>&-; return $rc
}
healsfixlaunch() {
  HFLOCK=$fd
  # Close the Board's ssh descriptors and keep the lock until the runner finishes.
  ( trap - TERM; trap '' HUP; exec {LOGFD}>&- && exec {LOGFD}>&2; healsfixrun "$w" "$r" ) > "$HEALSFIXLOG" 2>&1 < /dev/null 8>&- &
  exec {fd}>&-
  for ((i = 0; i < 100; i++)); do jq -e '.pid != null or .state != "running"' "$HEALSFIX" > /dev/null 2>&1 && break; sleep 0.1; done
}
# `heals fix stop [<run id>]`: TERM to the runner, then a wait (up to 900 s: it lands what passed) for its lock. None
# running, or with <run id> another run running: refused (exit 2).
healsfixstop() { # [<run id>]
  local r p fd
  r=$(jq -ce 'objects' "$HEALSFIX" 2>/dev/null) && [ "$(jq -r .state <<<"$r")" = running ] && p=$(jq -er '.pid | numbers' <<<"$r") \
    && p_alive "$p" "$(jq -r '.pidStarted | strings' <<<"$r")" || { echo "conveyor: no self-heals fix is running; nothing stopped" >&2; return 2; }
  [ -z "${1:-}" ] || [ "$(jq -r '.id | strings' <<<"$r")" = "$1" ] \
    || { echo "conveyor: the self-heals fix that runs is $(jq -r '.id | strings' <<<"$r"), not $1; nothing stopped" >&2; return 2; }
  kill -TERM "$p" 2>/dev/null
  { exec {fd}>>"$HEALSCHECKLOCK"; } 2>/dev/null && flock -w 900 "$fd" || { echo "conveyor: the self-heals fix did not end within 900 s of its stop" >&2; return 1; }
  exec {fd}>&-
  echo "conveyor: the self-heals fix started $(jq -r .started <<<"$r") is $(jq -r .state "$HEALSFIX" 2>/dev/null)"
}
# land-branch's check of `heals-fix` (commands/land-branch.sh): the branch is one the running fix made.
healsfixlandok() { # <branch>
  [[ $1 =~ ^heals-fix/([0-9a-f]{12})/(judge|second|retry[0-9]*|port-[0-9]+)$ ]] && jq -e --arg id "${BASH_REMATCH[1]}" '.id == $id and .state == "running"' "$HEALSFIX" > /dev/null 2>&1 \
    || { echo "conveyor: land-branch $1 heals-fix: only the running self-heals fix lands its own branch so; nothing landed" >&2; return 2; }
}
# The record (HFREC) changed by jq <args> and written.
healsfixset() { local r; r=$(jq -c "$@" <<<"$HFREC") && taput "$HEALSFIX" "$r" && HFREC=$r; } # [jq options] <filter>
# At a run's start, the kept branches of failed landings (healsfixland()) of all but the 2 newest runs, newest by the
# commit's author date (the run's end: a rebase of the branch keeps it, and changes the committer date), removed: with
# the run that starts, those of at most 3 runs stay. Only names of the run's form count.
healsfixprune() {
  git -C "$MAIN" for-each-ref --sort=-authordate --format='%(refname)' refs/heads/heals-fix/ \
    | awk -F/ 'NF == 5 && length($4) == 12 && $4 ~ /^[0-9a-f]+$/ {
        if ($5 ~ /^port-[0-9]+$/) print
        if ($5 ~ /^(judge|second|retry[0-9]*)$/) { if (!($4 in s)) s[$4] = ++n; if (s[$4] > 2) print }
      }' \
    | while IFS= read -r b; do git -C "$MAIN" update-ref -d "$b" 2>/dev/null; done
}
# The run, in the background (healsfixstart()), in folder <w>: its steps, its landing, its marks and its records' end.
healsfixrun() { # <w> <the record>
  local w=$1 rc=0 s me sha id
  HFSTOP='' HFWHY='' HFREC=$2 sha=$(jq -r .sha <<<"$2") id=$(jq -r .id <<<"$2")
  trap 'HFSTOP=1' TERM
  me=$BASHPID
  healsfixset --argjson p "$me" --arg s "$(p_started "$me")" '.pid = $p | .pidStarted = $s' || { rm -rf "$w"; return 1; }
  # shellcheck disable=SC2034 # read by healsrun() (lib/healscheck.sh): the account of each Claude session
  HCACCT=$(ctlacct "$(ctl 2>/dev/null)"); claudedyn
  if [ -n "$saved" ]; then
    for s in "$w/judge.files" "$w/second.files" "$w"/retry*.files; do
      [ -s "$s" ] || continue
      s=${s##*/}
      healsfixsend "${s%.files}" "$(<"$w/$s")" || rc=1
    done
  else
    healsfixprune
    # judgeok made empty first: a stop before step 3 leaves no file passed, and the steps after read it.
    mkdir -p "$w/j" && : > "$w/judgeok" && jq -r .file "$w/entries" | awk '!s[$0]++' > "$w/files" && git -C "$MAIN" worktree add -q --detach "$w/clean" "$sha" > /dev/null 2>&1 \
      || { HFWHY="the worktrees of the run could not be made"; rc=1; }
    if [ $rc = 0 ] && [ "$(jq -r .agent <<<"${HFSTEP[judge]}")" = antigravity ]; then
      HFWHY=$(agyready "$w/clean" readonly) || rc=1
    fi
    [ $rc != 0 ] || healsfixstep1 || rc=$?
    [ $rc = 1 ] || healsfixland || rc=1
  fi
  [ $rc = 1 ] || healsfixmark || rc=1
  if [ "$rc" = 0 ] && [ -n "$HFSTOP" ]; then rc=2; fi
  case $rc in 0) s='done' ;; 2) s=stopped ;; *) s=failed ;; esac
  healsfixset --arg s "$s" --arg t "$(clock)" --arg why "$HFWHY" --slurpfile times <(cat "$w"/j/*.time "$w"/again/j/*.time 2>/dev/null) '
    reduce $times[] as [$step,$a,$b]
      (. ; (.steps[] | select(.name==$step)) |= (
        .started = ([.started, ($a|todate)] | map(strings) | min)
        | .ended = ([.ended, ($b|todate)] | max)
        | .sessionSec //= 0 | .checkSec //= 0
        | .[if $step=="checks" then "checkSec" else "sessionSec" end] += ($b-$a)))
    | .state = $s | .ended = $t | del(.pid, .pidStarted)
    | if $s == "failed" then .reason = (if $why == "" then "the fix could not be finished" else $why[0:600] end) else . end'
  for s in "$w"/wt.* "$w/clean" "$w/again"/wt.*; do [ ! -d "$s" ] || git -C "$MAIN" worktree remove --force "$s" 2>/dev/null; done
  git -C "$MAIN" worktree prune 2>/dev/null; rm -rf "$w"
}
# Count progress across steps after each worker ends. Returns 2 when stopped.
healsfixpool() { # <function> <arg>...
  local f=$1 a p
  shift
  for a in "$@"; do
    while [ -z "$HFSTOP" ] && jobs -pr > "$w/jobs" && [ "$(wc -l < "$w/jobs")" -ge "$HEALSFIXAT" ]; do wait -n 2>/dev/null; healsfixcount; done
    [ -z "$HFSTOP" ] || break
    (
      trap '[ -z "${HFCALL:-}" ] || { kill -TERM "$HFCALL" 2>/dev/null; wait "$HFCALL"; }
            [ -z "${HFSESSION:-}" ] || [ -s "$HFSESSION.s" ] || healsfixcost null
            [ -z "${HFSTART:-}" ] || healsfixelapsed
            exit 143' TERM
      "$f" "$a"
    ) &
  done
  while [ -z "$HFSTOP" ] && jobs -pr > "$w/jobs" && [ -s "$w/jobs" ]; do wait -n 2>/dev/null; healsfixcount; done
  if [ -n "$HFSTOP" ]; then
    jobs -pr > "$w/jobs"; p=$(paste -sd' ' "$w/jobs")
    # shellcheck disable=SC2086 # the pids, a word each
    [ -z "$p" ] || { kill -TERM $p 2>/dev/null; wait $p 2>/dev/null; }
  fi
  wait; healsfixcount
  [ -z "$HFSTOP" ] || return 2
}
# Each worker advances through the steps independently. Count entries assigned and finished.
healsfixcount() {
  local d u c o jd jo sd so
  sd=$(cat "$w"/j/second.*.done 2>/dev/null | wc -l)
  u=$(cat "$w"/j/*.s 2>/dev/null | jq -s 'if any(.[]; .usd == null) then null else (map(.usd) | add // 0) * 10000 | round / 10000 end')
  if [ -n "${retry:-}" ]; then
    healsfixset --argjson p "$prior" --argjson sd "$sd" --argjson u "${u:-null}" '
      .usd = (if $u == null or $p.usd == null then null else $u + $p.usd end)
      | .steps = $p.steps | (.steps[] | select(.name=="second")).done += $sd'
    return
  fi
  d=$(cat "$w/j/fixer".*.done 2>/dev/null | wc -l) c=$(find "$w/j" -maxdepth 1 -name "checks.*.done" | wc -l) o=$(find "$w/j" -maxdepth 1 -name "checks.*.of" | wc -l)
  jd=$(cat "$w"/j/judge.*.done 2>/dev/null | wc -l) jo=$(cat "$w"/j/judge.*.of 2>/dev/null | wc -l)
  so=$(cat "$w"/j/second.*.of 2>/dev/null | wc -l)
  healsfixset --argjson d "$d" --argjson c "$c" --argjson o "$o" --argjson u "${u:-null}" \
    --argjson jd "$jd" --argjson jo "$jo" --argjson sd "$sd" --argjson so "$so" '
    (.steps[] | select(.name=="fixer")).done=$d | (.steps[] | select(.name=="checks")) |= (.done=$c | .of=$o)
    | (.steps[] | select(.name=="judge")) |= (.done=$jd | .of=$jo)
    | (.steps[] | select(.name=="second")) |= (.done=$sd | .of=$so) | .usd=$u'
}
# The index (from 0) of <file> in the run's files.
healsfixk() { awk -v f="$1" '$0 == f { print NR - 1; exit }' "$w/files"; } # <file>
# A worktree <wt> back at main's commit, with nothing staged or added.
healsfixreset() { git -C "$1" reset -q --hard "$sha" && git -C "$1" clean -fdq; } # <wt>
# Jobs keep their own intervals. Only the runner writes the summary, including the last pass.
healsfixelapsed() {
  printf '["%s",%s,%s]\n' "$HFSTEPKEY" "$HFSTART" "$EPOCHREALTIME" >> "$w/j/$BASHPID.time"
}
healsfixtimed() { # <step> <function> [args...]
  local HFSTEPKEY=$1 HFSTART=$EPOCHREALTIME rc
  shift
  "$@"; rc=$?
  healsfixelapsed || return 1
  return "$rc"
}
# Step 2 on <worktree>'s change of <file> (its text before: <before>), against its index: no other file changed, the
# proof (healsproof()) and the pack's size entries (healsfixsize()). Prints why when it fails.
healsfixproof() { # <worktree> <file> <before>
  local o
  o=$({ git -C "$1" diff --name-only; git -C "$1" ls-files -o --exclude-standard; } | grep -vxF -- "$2" | paste -sd' ' -)
  [ -z "$o" ] || { echo "the session changed other files too: $o"; return 1; }
  (cd "$MAIN" && healsproof "$2" "$3" "$1/$2") || return 1
  healsfixsize "$1" "$2"
}
# Step 2's size check of <worktree>'s <file>: each size entry of the pack whose files match it, run as lint runs it
# (lintsize(), lib/lint.sh, with the entry's limit and exempt file), so that the lint of the run's landing finds no file
# over the limit. Fails, printing lintsize()'s line, when the change puts the file over the limit or makes it longer
# while it was over at main's commit (sha); a file over the limit at main's commit that is not longer passes.
healsfixsize() { # <worktree> <file>
  local e c lim ex out rc g n old
  e=$(lintsizeentries) || { echo "the pack's lint field could not be read"; return 1; }
  while IFS= read -r c; do
    [ -n "$c" ] || continue
    g=''; while IFS= read -r -d '' g; do [ "$g" != "$2" ] || break; done < <(lintsizefiles "$1" "$c")
    [ "$g" = "$2" ] || continue
    lim=$(jq -r '.limit' <<<"$c") ex=$(jq -r '.exempt' <<<"$c")
    rc=0; out=$(lintsize "$1" "$lim" "$ex" "$2" 2>&1) || rc=$?
    [ "$rc" != 0 ] || continue
    [ "$rc" = 1 ] || { echo "the size check failed: ${out:-the lines could not be counted}"; return 1; }
    n=${out##*: size } n=${n%% *}
    old=$(git -C "$1" cat-file blob "$sha:$2" | awk 'END { print NR }')
    [[ $old =~ ^[0-9]+$ ]] && [ "$old" -gt "$lim" ] && [ "$n" -le "$old" ] || { echo "$out"; return 1; }
  done <<<"$e"
}
# One worker owns a file through all four steps. Only the runner writes the summary.
healsfixfile() { # <k>
  local k=$1 f wt b n g o why p=false
  f=$(sed -n "$((k + 1))p" "$w/files") wt=$w/wt.$k b=$w/j/k$k
  { git -C "$MAIN" worktree add -q --detach "$wt" "$sha" > /dev/null 2>&1 \
    && git -C "$MAIN" show "$sha:$f" > "$b.orig" && jq -c --arg f "$f" 'select(.file == $f)' "$w/entries" > "$b.in"; } \
    || { git -C "$MAIN" worktree remove --force "$wt" 2>/dev/null; jq -r --arg f "$f" 'select(.file == $f) | .id' "$w/entries" > "$w/j/fixer.$k.done"; exit 1; }
  n=$(($(wc -l < "$b.in")))
  for ((g = 0; g * HEALSFIXGROUP < n; g++)); do
    o=$b.f$g
    sed -n "$((g * HEALSFIXGROUP + 1)),$(((g + 1) * HEALSFIXGROUP))p" "$b.in" > "$o.in" && healsfixprompt fixer "$f" "$o.in" > "$o.ask" || continue
    ! healsfixask fixer "$wt" "$o" "$f" || healsfixread "$o" "$w/j/fixer.$k.v" FIXED STALE NOTCOMMENT
  done
  jq -r .id "$b.in" > "$w/j/fixer.$k.done"
  if ! git -C "$wt" diff --quiet || [ -n "$(git -C "$wt" ls-files -o --exclude-standard)" ]; then
    : > "$w/j/checks.$k.of"; git -C "$wt" diff -- "$f" > "$b.diff1"
    if why=$(healsfixtimed checks healsfixproof "$wt" "$f" "$b.orig"); then p=true; fi
    jq -cn --arg f "$f" --argjson p "$p" --arg why "$why" '{file: $f, pass: $p, why: (if $p then null else $why end)}' > "$w/j/checks.$k.r"
    : > "$w/j/checks.$k.done"
  fi
  local i correct=true
  if $p && jq -se --slurpfile v "$w/j/fixer.$k.v" 'all(.[]; .id as $i | any($v[]; .id==$i and .v=="FIXED"))' "$b.in" >/dev/null; then
    jq -r .id "$b.in" > "$w/j/judge.$k.of" || return 1
    for i in $(<"$w/j/judge.$k.of"); do
      healsfixjudge "$i"
      jq -e '.v=="CORRECT"' "$w/j/judge.$i.v" >/dev/null || correct=false
    done
    if $correct && git -C "$wt" add -- "$f"; then
      echo "$f" >> "$w/judgeok"
      return
    fi
  fi
  jq -r .id "$b.in" > "$w/j/second.$k.of" || return 1
  healsfixsecond "$k"
}
# shellcheck disable=SC2046 # the indexes, a word each
healsfixstep1() { healsfixpool healsfixfile $(seq 0 $(($(wc -l < "$w/files") - 1))); }
# The judge reads one entry and its file's change in the clean worktree.
healsfixjudge() { # <id>
  local o=$w/j/judge.$1 f
  jq -c --arg i "$1" 'select(.id == $i)' "$w/entries" > "$o.in" && f=$(jq -r .file "$o.in") \
    && healsfixprompt judge "$f" "$o.in" "$w/j/k$(healsfixk "$f").diff1" > "$o.ask" \
    && healsfixask judge "$w/clean" "$o" && healsfixread "$o" "$o.v" CORRECT PARTIAL FALSE NEEDLESS MISSED
  echo "$1" > "$o.done"
}
# The second model's sessions of file <k>, a job of healsfixpool(): one an entry, one after the other in the file's
# worktree. A FIXED change that passes step 2 again is staged; any other change is put back to what is staged. Each
# entry's verdict in second.<id>.v, and its step 2 in second.<id>.r: {id, pass, why, checked (whether step 2 ran: false
# for any answer but FIXED, and for a FIXED that changed nothing)}.
healsfixsecond() { # <k>
  local k=$1 f wt i o v p c why
  f=$(sed -n "$((k + 1))p" "$w/files") wt=$w/wt.$k
  { [ -d "$wt" ] || git -C "$MAIN" worktree add -q --detach "$wt" "$sha"; } && healsfixreset "$wt" \
    || { git -C "$MAIN" worktree remove --force "$wt" 2>/dev/null; exit 1; }
  for i in $(jq -r --arg f "$f" 'select(.file == $f) | .id' "$w/entries"); do
    o=$w/j/second.$i p=false c=false why=''
    jq -c --arg i "$i" 'select(.id == $i)' "$w/entries" > "$o.in" && cp "$wt/$f" "$o.before" && healsfixprompt second "$f" "$o.in" > "$o.ask" \
      && healsfixask second "$wt" "$o" "$f" && healsfixread "$o" "$o.v" FIXED STALE NOTCOMMENT
    v=$(jq -r .v "$o.v" 2>/dev/null)
    if [ "$v" = FIXED ]; then
      if git -C "$wt" diff --quiet && [ -z "$(git -C "$wt" ls-files -o --exclude-standard)" ]; then why='the second model called it fixed but changed nothing'
      else c=true; if why=$(healsfixtimed checks healsfixproof "$wt" "$f" "$o.before"); then p=true; git -C "$wt" add -- "$f" || p=false; fi; fi
    fi
    $p || { git -C "$wt" checkout-index -a -f && git -C "$wt" clean -fdq; } || exit 1
    jq -cn --arg i "$i" --argjson p "$p" --argjson c "$c" --arg why "$why" '{id: $i, pass: $p, why: (if $why == "" then null else $why end), checked: $c}' > "$o.r"
    echo "$i" > "$o.done"
  done
}
# One session of step <name> (fixer, judge or second) on its CLI (HFSTEP[<name>]) in <folder>, run by healsrun()
# (lib/healscheck.sh) as a job this one waits for (HFCALL: a TERM to the job ends it, the job's trap), HEALSFIXLIMIT
# seconds at most, with write for a step that changes files (that of <file>): its prompt <out>.ask, its answer text
# <out>.ans, its output <out>.out, its errors <out>.err. A session that fails or gives no answer is started once more,
# HEALSCHECKAGAIN seconds after, and a write step's worktree is first put back to what it held before the session (its
# index, and <file>'s text), so the second try neither reads nor keeps the first one's edits; nor does a write step's
# session that fails at the end leave a change. Not a Claude one whose output says a usage limit or a refused login
# (healschecklimit()): other CLIs get the second try in each case. Its line {step, model, ids, usd} is
# written to <out>.s so TERM can distinguish this session from earlier sessions of the same job.
# Its usd is the price of its tries (<out>.uses), or null on Stop or missing usage. Fails with no answer.
healsfixask() { healsfixtimed "$1" healsfixsession "$@"; }
healsfixsession() { # <name> <folder> <out> [<file>: a step that changes files]
  local o=$3 t=0 rc u ok=false HFSESSION=''
  : > "$o.uses" || return 1
  [ -z "${4:-}" ] || cp -- "$2/$4" "$o.pre" || return 1
  HFSESSION=$o
  while :; do
    healsrun "${HFSTEP[$1]}" "$2" "$o" "$HEALSFIXLIMIT" "$([ "$t" = 0 ] && echo 0 || echo "$HEALSCHECKAGAIN")" "${4:+write}" "fix.$1" & HFCALL=$!
    wait "$HFCALL"; rc=$?; HFCALL=''
    [ ! -s "$o.use" ] || cat "$o.use" >> "$o.uses"
    [ "$rc" != 0 ] || [ ! -f "$o.ans" ] || { ok=true; break; }
    [ -z "${4:-}" ] || { git -C "$2" checkout-index -a -f && git -C "$2" clean -fdq && cp -- "$o.pre" "$2/$4"; } || break
    [ "$t" = 0 ] && { [ "$(jq -r .agent <<<"${HFSTEP[$1]}")" != claude ] || ! healschecklimit "$o"; } || break
    t=1
  done
  u=$(jq -s . "$o.uses" | stepsusd)
  healsfixcost "${u:-null}" || return 1
  $ok
}
healsfixcost() { # <usd or null> for the active session of healsfixtimed
  jq -cn --arg s "$HFSTEPKEY" --arg m "$(jq -r .model <<<"${HFSTEP[$HFSTEPKEY]}")" --slurpfile i "$HFSESSION.in" --argjson u "$1" \
    '{step: $s, model: $m, ids: [$i[].id], usd: $u}' >> "$HFSESSION.s"
}
# The verdicts of session <out> (its entries <out>.in, its answer text <out>.ans), words <word>..., added to <file>.
healsfixread() { # <out> <file> <word>...
  jq -cRn --slurpfile e "$1.in" --argjson w "$(jq -cn '$ARGS.positional' --args "${@:3}")" "$HEALSFIXJQ" "$1.ans" >> "$2" 2>/dev/null
}
# The files of step <step> to land: judge, those of judgeok; second, those with an entry whose change passed.
healsfixfiles() { # <step>
  if [ "$1" = judge ]; then cat "$w/judgeok"
  else cat "$w"/j/second.*.r 2>/dev/null | jq -r 'select(.pass) | .id' | while IFS= read -r i; do jq -r --arg i "$i" 'select(.id == $i) | .file' "$w/entries"; done | awk '!s[$0]++'; fi
}
# Branch heals-fix/<run id>/<step>: one commit on main's commit of the text its files have staged in their worktrees.
healsfixcommit() { # <step> <files>
  local idx=$w/j/$1.index f l t c m
  m="Self-heals fix $id: comment and doc text $([ "$1" = judge ] && echo 'the judge passed' || echo 'the second model fixed')"
  GIT_INDEX_FILE=$idx git -C "$MAIN" read-tree "$sha" || return 1
  while IFS= read -r f; do
    l=$(git -C "$w/wt.$(healsfixk "$f")" ls-files -s -- "$f") && [ -n "$l" ] || return 1
    GIT_INDEX_FILE=$idx git -C "$MAIN" update-index --cacheinfo "$(awk '{ print $1 "," $2 }' <<<"$l"),$f" || return 1
  done <<<"$2"
  t=$(GIT_INDEX_FILE=$idx git -C "$MAIN" write-tree) && c=$(git -C "$MAIN" commit-tree "$t" -p "$sha" -m "$m") && git -C "$MAIN" update-ref "refs/heads/heals-fix/$id/$1" "$c" ""
}
# Drop the runner's descriptor in each child before it starts tools that can outlive the runner.
healsfixdropturn() {
  [ -n "$turn" ] || return 0
  exec {turn}>&- && turn=''
}
healsfixcheck() { # <commit> in the landing's test slot
  local wt rc out
  wt=$(mktemp -d "$w/wt.check.XXXXXXXX") && git -C "$MAIN" worktree add -q --detach "$wt" "$1" || return 2
  out=$(healsfixdropturn && deps "$wt" 2>&1) || { portwhy="the worktree's dependencies failed: $out"; return 2; }
  out=$(
    healsfixdropturn && { slot_mine && healsfixtimed checks treecheck "$wt"; } {HFLOCK}>&- 2>&1
  ); rc=$?
  git -C "$MAIN" worktree remove --force "$wt" || return 2
  if [ "$rc" != 0 ]; then portwhy="the project's checks failed: ${out:0:500}"; fi
  return "$rc"
}
# Check an immutable subset on the pinned main, without touching the saved branch.
healsfixcandidate() { # <file>...
  local idx=$w/j/subset.index rc mid reason first
  local -a left
  if [ -n "$baseline" ] && [ -n "$HFSTOP" ]; then portwhy="the fix stopped during the checks"; return 1; fi
  GIT_INDEX_FILE=$idx git -C "$MAIN" read-tree "$sha" &&
    git -C "$MAIN" --literal-pathspecs ls-tree -z "$tree" -- "$@" > "$w/subset" &&
    GIT_INDEX_FILE=$idx git -C "$MAIN" update-index -z --index-info < "$w/subset" || return 1
  checked=$(GIT_INDEX_FILE=$idx git -C "$MAIN" write-tree) || return 1
  commit=$(git -C "$MAIN" log -1 --format=%B "$tip" | git -C "$MAIN" commit-tree "$checked" -p "$sha") || return 1
  healsfixcheck "$commit"; rc=$?
  if [ "$rc" = 0 ]; then passed=("$@"); return 0; fi
  [ "$rc" = 1 ] || return 1
  # A failing check ends the protected attempt. Diagnose it without holding up cards.
  healsfixdropturn || return 1
  reason=$portwhy
  if [ -z "$baseline" ]; then
    [ -z "$HFSTOP" ] || { portwhy="the fix stopped during the checks"; return 1; }
    healsfixcheck "$sha" || { portwhy="on $BRANCH without the fixes, $portwhy"; return 1; }
    baseline=passed
  fi
  if [ "$#" = 1 ]; then
    passed=()
    rejected[$1]=1
    jq -cn --arg file "$1" --arg why "$reason" '{file:$file,why:$why}' >> "$w/rejected"
    return
  fi
  mid=$(($# / 2))
  healsfixcandidate "${@:1:mid}" || return 1
  left=("${passed[@]}") first=$checked
  healsfixcandidate "${@:mid+1}" || return 1
  [ "${#left[@]}" != 0 ] || return 0
  if [ "${#passed[@]}" = 0 ]; then passed=("${left[@]}"); checked=$first; return 0; fi
  passed=("${left[@]}" "${passed[@]}")
  # Passing halves do not prove the union. Keep a failure caused only by their interaction.
  [ "${#passed[@]}" -lt "$#" ] || { portwhy=$reason; return 1; }
  healsfixcandidate "${passed[@]}"
}
# Port only regular files. Keep main's mode and use its text as the proof baseline.
healsfixport() { # <original tip> <main> <files>
  local tip=$1 sha=$2 idx=$w/j/port.index wt=$w/wt.port f mode blob base before tree why entry
  base=$(git -C "$MAIN" rev-parse "$tip^") && GIT_INDEX_FILE=$idx git -C "$MAIN" read-tree "$sha" || return 1
  : > "$w/excluded" && : > "$w/same" || return 1
  while IFS= read -r f; do
    [ -z "${rejected[$f]:-}" ] || continue
    entry=$(git -C "$MAIN" ls-tree "$sha" -- ":(literal)$f") || return 1
    mode=${entry%% *}
    if [[ $mode != 100644 && $mode != 100755 ]]; then
      echo "$f" >> "$w/excluded"; continue
    fi
    # ls-tree identifies the path, mode and main blob. The source tip is fixed for this send.
    if [ -n "${proved[$entry]:-}" ]; then
      if [ "${proved[$entry]}" = excluded ]; then echo "$f" >> "$w/excluded"; continue; fi
      GIT_INDEX_FILE=$idx git -C "$MAIN" update-index --cacheinfo "$mode,${proved[$entry]},$f" || return 1
      continue
    fi
    blob=$(git -C "$MAIN" rev-parse --verify "$tip:$f") || return 1
    # A saved file identical to its parent has no edit to credit, even if it matches main.
    if [ -n "${saved:-}" ]; then
      before=$(git -C "$MAIN" rev-parse --verify "$base:$f") || return 1
      if [ "$blob" = "$before" ]; then echo "$f" >> "$w/excluded"; continue; fi
    fi
    if [ "$blob" = "$(git -C "$MAIN" rev-parse "$sha:$f")" ]; then
      echo "$f" >> "$w/same"; continue
    fi
    if [ -n "${saved:-}" ] || ! git -C "$MAIN" diff --quiet "$base" "$sha" -- ":(literal)$f"; then
      if [ ! -d "$wt" ]; then
        git -C "$MAIN" worktree add -q --detach "$wt" "$sha" || return 1
      fi
      healsfixreset "$wt" && git -C "$MAIN" cat-file blob "$sha:$f" > "$w/main" &&
        git -C "$MAIN" cat-file blob "$base:$f" > "$w/base" && git -C "$MAIN" cat-file blob "$blob" > "$w/fixed" || return 1
      if ! git merge-file -p "$w/main" "$w/base" "$w/fixed" > "$wt/$f"; then
        echo "$f" >> "$w/excluded"; continue
      fi
      if cmp -s "$w/main" "$wt/$f"; then echo "$f" >> "$w/same"; continue; fi
      blob=$(git -C "$MAIN" hash-object -w "$wt/$f") || return 1
      if ! why=$(healsfixdropturn && healsfixtimed checks healsfixproof "$wt" "$f" "$w/main"); then
        echo "healsfix: $f: $why" >&2
        proved[$entry]=excluded
        echo "$f" >> "$w/excluded"; continue
      fi
    fi
    proved[$entry]=$blob
    GIT_INDEX_FILE=$idx git -C "$MAIN" update-index --cacheinfo "$mode,$blob,$f" || return 1
  done <<<"$3"
  tree=$(GIT_INDEX_FILE=$idx git -C "$MAIN" write-tree) || return 1
  local cc checked baseline=''
  local -a paths passed
  packget test.checkCommand cc || { portwhy="test.checkCommand could not be read"; return 1; }
  if [ -n "$cc" ]; then
    git -C "$MAIN" diff --no-renames --name-only -z "$sha" "$tree" > "$w/paths" || return 1
    mapfile -d '' -t paths < "$w/paths"
    if [ "${#paths[@]}" != 0 ]; then
      slot_pool && slot_take || { portwhy="could not take a test slot"; return 1; }
      if healsfixcandidate "${paths[@]}"; then
        slot_free
      else
        slot_free
        return 1
      fi
      [ "${#passed[@]}" != 0 ] || return 1
      tree=$checked
      healsfixset --arg base "$sha" --arg tree "$tree" '.checked={base:$base,tree:$tree}' || return 1
    elif [ -s "$w/rejected" ]; then
      # Main displaced the passing edits. A no-op landing would delete the rejected fixes.
      portwhy=$(jq -ser '.[0].why' "$w/rejected") || portwhy="could not read the project check failure from the rejected files"
      return 1
    fi
  fi
  target=$br
  if [ "$base" != "$sha" ] || [ "$tree" != "$(git -C "$MAIN" rev-parse "$tip^{tree}")" ]; then
    # Never publish a partial tree over the source that a later saved landing will read.
    commit=$(git -C "$MAIN" log -1 --format=%B "$tip" | git -C "$MAIN" commit-tree "$tree" -p "$sha") || return 1
    target=heals-fix/$id/port-$BASHPID
    git -C "$MAIN" update-ref "refs/heads/$target" "$commit" ""
  fi
}
# A retry takes the turn before reading main. Only the runner owns it, never the check or land-branch.
healsfixtry() { # <files>
  if [ "$attempt" != 1 ]; then
    portwhy="could not take the landing turn"
    exec {turn}>>"$HEALSFIX.turn" && flock -x "$turn" || return 1
  fi
  portwhy="could not prepare the saved files on main. See the fix log"
  main=$(git -C "$MAIN" rev-parse --verify "refs/heads/$BRANCH") && healsfixport "$tip" "$main" "$1" || return 1
  out=$(
    export CONVEYOR_HEALS_TURN=${turn:+1}
    healsfixdropturn && cd "$MAIN" && CONVEYOR_MAIN=$MAIN bash "$HERE/conveyor.sh" land-branch "$target" heals-fix 2>&1 < /dev/null {HFLOCK}>&-
  ); rc=$?
}
# Keep the source tip for every attempt. landone checks the pinned base under the records lock.
healsfixsend() { # <step> <files>
  local s=$1 br=heals-fix/$id/$1 tip target commit main out rc l attempt data portwhy turn='' prepared
  local -A proved=() rejected=()
  # Replace the old result on disk only when we write its successor.
  HFREC=$(jq -c --arg s "$s" '.landing |= map(select(.step!=$s))' <<<"$HFREC") || return 1
  tip=$(git -C "$MAIN" rev-parse --verify "refs/heads/$br") || {
    healsfixset --arg s "$s" '.landing += [{step:$s,landed:false,reason:"the saved branch could not be read"}]'
    return
  }
  # A move of main must not put a rejected edit back into the protected check.
  : > "$w/rejected" || return 1
  for attempt in 1 2 3; do
    healsfixtry "$2"; prepared=$?
    healsfixdropturn || return 1
    if [ "$prepared" != 0 ]; then
      healsfixset --arg s "$s" --arg b "$br" --arg why "$portwhy" --slurpfile rejected "$w/rejected" '
        .landing += [{step:$s,branch:$b,landed:false,reason:$why,rejected:$rejected}]'
      return
    fi
    if [ "$target" != "$br" ]; then git -C "$MAIN" update-ref -d "refs/heads/$target" "$commit" || return 1; fi
    printf '%s\n' "$out" > "$w/j/land.$s.out"
    [ $rc != 0 ] && [ "$main" != "$(git -C "$MAIN" rev-parse "refs/heads/$BRANCH")" ] || break
  done
  data=$(jq -cn --arg s "$s" --arg b "$br" --slurpfile rejected "$w/rejected" --rawfile x "$w/excluded" --rawfile same "$w/same" --arg files "$2" '
    {step:$s, rejected:$rejected, branch:$b, changed: ($x | split("\n") | map(select(length>0))), same: ($same | split("\n") | map(select(length>0))), total: ($files | split("\n") | length)}') || return 1
  if [ $rc = 0 ] && { l=$(sed -n 's/^conveyor: card [^ ]*, branch [^ ]*: landed \([0-9a-f]\{7,\}\).*/\1/p' <<<"$out") && [ -n "$l" ] \
    || { grep -q '^conveyor: nothing to land: ' <<<"$out" && l=; }; }; then
    if [ -n "${saved:-}" ]; then
      printf 'delete refs/heads/%s %s\n' "$br" "$tip" >> "$w/landed" || return 1
    else
      git -C "$MAIN" update-ref -d "refs/heads/$br" "$tip" || return 1
    fi
    healsfixset --argjson d "$data" --arg l "$l" '.landing += [$d + {landed:true} + (if $l == "" then {nothing:true} else {sha:$l} end)]'
  else
    l=$(grep '^conveyor: ' <<<"$out" | tail -n 1); l=${l#conveyor: }; l=${l:-land-branch ended with exit $rc}; l=${l:0:500}
    healsfixset --argjson d "$data" --arg r "$l; its branch $br is kept" '.landing += [$d + {landed:false, reason:$r}]'
  fi
}
healsfixland() {
  local s files
  for s in judge second; do
    files=$(healsfixfiles "$s") && [ -n "$files" ] || continue
    if healsfixcommit "$s" "$files"; then
      healsfixsend "$s" "$files" || return 1
    else
      healsfixset --arg s "$s" '.landing += [{step:$s, landed:false, reason:"the commit of the passed files could not be made"}]' || return 1
    fi
  done
}
# Resolve each entry against its own step, including old runs whose other step kept it open.
healsfixresolve() {
  jq -c --argjson x "$HFREC" '
    . as $e | (last($x.landing[] | select(.step == $e.step)) // null) as $l
    | if .step == null or .result=="fixed" or .changed then .
      elif any($l.rejected[]?; .file==$e.file) then del(.nothing) + {result:"open",why:first($l.rejected[] | select(.file==$e.file) | .why)}
      elif (.file | IN($l.changed[]?)) then del(.nothing) + {changed:true, result:"open", why:"the file changed on main during the run"}
      elif (.file | IN($l.same[]?)) or $l.nothing then . + {result:"fixed", nothing:true,
        why:(if .step=="judge" then "the judge graded the change correct; main held this change already, so this run landed no commit" else "main held this change already" end)}
      elif $l.landed then . + {result:"fixed", why:"landed in \($l.sha)"}
      else . + {result:"open", why:"the landing failed: \($l.reason // "it did not run")"} end' "$w/result" > "$w/resolved" &&
    mv "$w/resolved" "$w/result"
}
# Use fresh jobs so the first verdict, worktree and cost cannot stand in for a second pass.
healsfixagain() {
  local retry=retry refs root=$w w=$w/again sha files prior saved='' n k f
  mkdir -p "$w/j" && : > "$w/judgeok" && sha=$(git -C "$MAIN" rev-parse "refs/heads/$BRANCH") || return 1
  jq -c --slurpfile r "$root/result" 'select(.id | IN($r[] | select(.changed) | .id))' "$root/entries" > "$w/entries" || return 1
  [ -s "$w/entries" ] || return 0
  jq -r .file "$w/entries" | awk '!s[$0]++' > "$w/files" || return 1
  local -a jobs=()
  while IFS= read -r f; do
    k=$(healsfixk "$f")
    if [[ $(git -C "$MAIN" ls-tree "$sha" -- ":(literal)$f") =~ ^100(644|755) ]]; then jobs+=("$k")
    else jq -cn --arg f "$f" '{file:$f,why:"main removed or moved the file"}' > "$w/j/deps.$k.r"; fi
  done < "$w/files"
  n=$(wc -l < "$w/entries")
  healsfixset --arg m "$HFSECOND" --argjson n "$n" '
    .models.second = $m | (.steps[] | select(.name=="second")).of += $n' || return 1
  prior=$HFREC
  healsfixpool healsfixsecond "${jobs[@]}" || [ "$?" = 2 ] || return 1
  files=$(healsfixfiles second)
  if [ -n "$files" ]; then
    # Each pass owns its ref and its rows, even when an earlier pass still awaits landing.
    refs=$(git -C "$MAIN" for-each-ref --format='%(refname:strip=4)' "refs/heads/heals-fix/$id/") || return 1
    retry=$(jq -r --arg refs "$refs" '[(.landing[].step, ($refs | split("\n")[] | select(test("^retry[0-9]*$"))))
      | select(startswith("retry")) | ltrimstr("retry") | if .=="" then 0 else tonumber end]
      | if length==0 then "retry" else "retry\(max+1)" end' <<<"$HFREC") || return 1
    healsfixcommit "$retry" "$files" && healsfixsend "$retry" "$files" || return 1
  fi
  healsfixresult && healsfixresolve || return 1
  jq -c --slurpfile r "$w/result" '
    .id as $i | first(($r[] | select(.id==$i)), null) as $a
    | .second as $old
    | if $a == null then . else del(.nothing) + ($a | del(.judge,.proof,.fixer))
      | if $old == null then .
        elif .second == null then .second = {model:$old.model, usd:$old.usd}
        elif $old.usd == null or .second.usd == null then .second.usd = null
        else .second.usd += $old.usd end
      | if $a.result=="open" and ($a.step==null or $a.changed) then .changed=true else del(.changed) end end' "$root/result" > "$root/combined" &&
    mv "$root/combined" "$root/result"
}
# The run's file: a line an entry (the header's form, with step: judge | second | null, the step whose commit holds
# its change, and nothing: true on one whose step had nothing to land, fixed or kept open), in <w>/result. The map of each file's two diffs goes to jq by file (<w>/diffs), not by argument: one
# argument over 128 KB would stop jq from starting.
healsfixresult() {
  local f k
  while IFS= read -r f; do k=$(healsfixk "$f")
    jq -cn --arg f "$f" --rawfile a <(cat "$w/j/k$k.diff1" 2>/dev/null) --rawfile b <(git -C "$w/wt.$k" diff --cached -U0 -- "$f" 2>/dev/null) '{key: $f, value: {d1: $a, d2: $b}}'
  done < "$w/files" | jq -cs from_entries > "$w/diffs" || return 1
  jq -cn --arg step "${retry:-second}" --slurpfile e "$w/entries" --slurpfile v1 <(cat "$w"/j/fixer.*.v 2>/dev/null) --slurpfile c <(cat "$w"/j/checks.*.r 2>/dev/null) \
    --slurpfile g <(cat "$w"/j/judge.*.v 2>/dev/null) --slurpfile v2 <(cat "$w"/j/second.*.v 2>/dev/null) --slurpfile r2 <(cat "$w"/j/second.*.r 2>/dev/null) \
    --slurpfile dp <(cat "$w"/j/deps.*.r 2>/dev/null) --slurpfile s <(cat "$w"/j/*.s 2>/dev/null) --rawfile ok "$w/judgeok" --slurpfile d "$w/diffs" --argjson x "$HFREC" '
    def lines($t; $c): $t | split("\n") | map(select(startswith($c) and (startswith($c + $c + $c) | not)) | .[1:]);
    ($ok | split("\n") | map(select(. != ""))) as $ok
    | $e[] | . as $n | .file as $f
    | def one($a): first($a[] | select(.id == $n.id)) // null; def usd($st): first(($s[] | select(.step == $st and (.ids | index($n.id))) | .usd), null);
      one($v1) as $a | one($g) as $j | one($v2) as $b | one($r2) as $r | (first($c[] | select(.file == $f)) // null) as $k | (first($dp[] | select(.file == $f)) // null) as $dep
    | (if ($f | IN($ok[])) then "judge" elif $r.pass == true then $step else null end) as $st
    | (if $st != null then {result:"open", why:"awaiting landing"}
       elif $b.v == "STALE" then {result: "stale", why: $b.why} elif $b.v == "NOTCOMMENT" then {result: "open", why: $b.why}
       elif $b.v == "FIXED" then {result: "open", why: ($r.why // "its change failed the checks")}
       elif $r != null then {result: "open", why: ("the second model gave no verdict" + (if $b != null and $b.v == null then ": \($b.why)" else "" end))}
       elif $dep != null then {result: "open", why: $dep.why}
       else {result: "open", why: "the run was stopped before the second model took it"} end) as $res
    | (if $st == "judge" or ($d[0][$f].d2 // "") == "" then $d[0][$f].d1 // "" else $d[0][$f].d2 end) as $t
    | {id, file: $f, fixer: (if $a == null and usd("fixer") == null then null else {model: $x.models.fixer, verdict: $a.v, why: $a.why, usd: usd("fixer")} end),
       proof: (if $k == null then null else {pass: $k.pass, why: $k.why} end),
       judge: (if $j == null and usd("judge") == null then null else {model: $x.models.judge, grade: (($j.v | strings | ascii_downcase) // null), why: $j.why, usd: usd("judge")} end),
       second: (if $r == null then null else {model: $x.models.second, verdict: $b.v, why: $b.why, proof: (if $r.checked then {pass: $r.pass, why: $r.why} else null end), usd: usd("second")} end),
       step: $st} + $res + {old: lines($t; "-"), new: lines($t; "+")}' > "$w/result" \
    && [ "$(wc -l < "$w/result")" = "$(wc -l < "$w/entries")" ] # a line for each entry, or the marks would leave one out
}
# The run's file written, then under the list's lock each entry still open gets fix {run, result, why, nothing?}, and those
# fixed or stale leave the list as fixed (healsgone()); the record's counts are of the run's file.
healsfixmark() {
  local c
  local rows=${HEALSFIX%.json}-$id.jsonl
  { [ -n "${saved:-}" ] || healsfixresult; } && healsfixresolve || { HFWHY="the entry results could not be read"; return 1; }
  if [ -z "${HFSTOP:-}" ] && jq -se 'any(.[]; .changed)' "$w/result" > /dev/null; then
    healsfixagain || HFWHY="the last pass could not be finished"
  fi
  cat "$w/result" > "$rows.new" && mv -f "$rows.new" "$rows" || { HFWHY="the run's file could not be written"; return 1; }
  # Until the rows record exclusions, a restart must still find the original saved edits.
  if [ -s "$w/landed" ]; then git -C "$MAIN" update-ref --stdin < "$w/landed" || return 1; fi
  ( exec 9>>"$SELFHEALS.lock" && flock -w 30 9 || exit 1
    [ -e "$SELFHEALS" ] || exit 0
    jq -c --slurpfile r "$w/result" --arg run "$id" '(reduce $r[] as $e ({}; .[$e.id] = $e)) as $m
      | if type == "object" and .batched == null and (.id | type) == "string" and $m[.id] != null
        then .fix = {run: $run, result: $m[.id].result, why: $m[.id].why} + (if $m[.id].nothing == true then {nothing: true} else {} end) else . end' \
      "$SELFHEALS" > "$SELFHEALS.new" && mv -f "$SELFHEALS.new" "$SELFHEALS" || { rm -f "$SELFHEALS.new"; exit 1; }
    c=$(jq -cs --arg run "$id" '[.[] | objects | select(.batched == null and .fix.run == $run and (.fix.result | IN("fixed", "stale"))) | .id]' "$SELFHEALS") || exit 1
    [ "$c" = '[]' ] || healsgone "$c" fixed ) || { HFWHY="the self-heals list could not be written"; return 1; }
  c=$(jq -cs 'map(. + {landed: (.result=="fixed" and .nothing!=true)})
    | {judgeLanded: map(select(.landed and .step == "judge")) | length, secondLanded: map(select(.landed and .step != "judge")) | length,
    staleDropped: map(select(.result == "stale")) | length, open: map(select(.result == "open")) | length}' "$w/result") && healsfixset --argjson c "$c" '.counts = $c' && [ -z "${HFWHY:-}" ]
}
# What a session is told: the entries (or the one entry, and the change) follow it.
healsfixprompt() { # <fixer | judge | second> <file> <entries> [<the change's diff>: judge]
  case $1 in
    fixer | second) printf '%s\n' "Each entry at the end of this message is an open finding of this project's self-heals list about the comment, file
header or doc text of the file $2. This folder is a worktree of the main branch. Fix each entry in $2 by a change of
comment or doc text alone: never change code, a string, a here-document or a #! first line, and change no other file.
Find each place by the text the finding quotes, not only by its line number: the file may have moved on since." \
      'Then answer with exactly one line for each entry, and no other line: `<id> FIXED: <one sentence>` when your change
fixes it, `<id> STALE: <one sentence>` when the file no longer has the problem, or `<id> NOTCOMMENT: <one sentence>`
when its fix needs a change of code, not of comment or doc text.' '' '# The entries' ;;
    judge) printf '%s\n' "The entry at the end of this message is a finding of this project's self-heals list about the comment or doc text
of the file $2, and the change after it claims to fix it. This folder is main as it was before the change. Grade the
change for this entry alone. Read only: run nothing and change nothing." \
      'Answer with exactly one line: `<id> <grade>: <one sentence>`, with grade correct (it fixes the finding and each
statement it adds is true), partial (it fixes a part), false (a statement it adds is false), needless (the finding
did not hold, or no change was needed) or missed (it does not fix the finding).' '' '# The entry' ;;
  esac
  jq -r '"\(.id): \(.finding)"' "$3"
  [ -z "${4:-}" ] || { printf '\n%s\n' '# The change'; cat "$4"; }
}
