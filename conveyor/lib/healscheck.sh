# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh heals check [stop [<run id>]]`, `heals check keep <id>...` and `heals fixed <id>...` (docs/commands.md): a check of each open entry of the self-heals list (SELFHEALS) and
# of the docs list (DOCSDRIFT) against main as it is now, in the background, one at a time for each project (HEALSCHECKLOCK, which
# its runner holds). It reads the open entries (no batch card holds them) and a copy of main at its start: `git archive`
# of main's head in a temp folder, with no .claude/settings*.json, made read-only. Step 1, first: the first reader
# (healsmodel check.first) reads the entries in groups of HEALSCHECKGROUP, HEALSCHECKAT groups at once, each one
# read-only call on its CLI in the copy (healsrun()). Step 2, second: the second reader (healsmodel check.second) reads, the same way, each entry the first did
# not call OPEN (also one it gave no verdict for); its verdict is the result for those, and the first's OPEN the result
# for the rest. Step 3: for each FIXED entry, the first file its finding
# names (fileof(), lib/areas.sh) changed when main no longer has it or `git log --since=<the entry's time>` names a
# commit of it; an entry that names no file, or has no time, counts as unchanged. Each entry carries its list through the run. At the end, on
# the entry's own list under that list's lock (healscheckmark()), each FIXED entry whose file changed leaves the list as
# fixed (healsgone(), lib/heals.sh; a docs entry as a landed docs sweep card's does), its dropped line with check
# {run, time, why, models}; each other entry still open gets check {run, time, sha, verdict: open | unsure | fixed-unchanged,
# why, by: first | second, models, and file for fixed-unchanged}; models: {first: {model}, second: {model}}, the record's
# (the Board names the readers by them once a later check has written over the record). An entry that left the list, or that a batch card took, during
# the check is skipped; so is one a review listed again during it (healsagain(), lib/healslist.sh: its sightings grew
# after the check read it; bug: the check marked it on the code before that sighting, and `heals fixed` dropped it on
# that mark). A stopped or failed check drops nothing and marks nothing, on either list; but one that fails as it writes
# the docs list keeps what it wrote to the self-heals list just before, and its counts say so.
# Its record, HEALSCHECK: {id, repo, sha (main's commit), started, ended, state: running | done | stopped | failed, pid
# and pidStarted (p_started(), lib/portable.sh: a pid used again by another process is not the runner) while it runs, reason (failed: why), steps: [{name: first | second | files, done, of}], usd, counts: {fixedDropped,
# fixedUnchanged, open, unsure (the totals of the two lists), docs: {the same four, of the docs list}; all 0 until
# healscheckmark() writes each list's part, first the self-heals counts before the docs lock, then the totals with docs}, models: {first: {model, effort, entries, usd, open}, second: {model, effort, entries, usd, open}}} (model
# and effort, the ones healsmodel() gave the reader as the run started; open, the entries each reader marked open, written with counts), failedAt (a check failed by a call: HEALSCHECKFAILED, which then holds that
# call's ask, out and err; a later failed check writes over it, a check that passes leaves it; none when they could
# not be copied, and the reason says so), written at the start,
# after each group and at the end; a new check replaces it. Each call's usage, read by its CLI's own reader, is priced
# at list price (stepsusd(), lib/spend.sh); a usd is null while one of its calls has no price. A record written before the steps were named
# first and second has haiku and sonnet in their place (steps[].name, by, models); the snapshot reads it as first and
# second (checknames(), pylib/snapshot/heals.py).
HEALSCHECKGROUP=10 HEALSCHECKAT=4 HEALSCHECKLIMIT=1800 HEALSCHECKAGAIN=20
# A Self-heals step's model, {agent, model, effort}. Uses the control record's heals.<kind>.<step> (`control heals`),
# else for a fix step the pack's heals.fix.<step>, else the default from control-defaults.json on claude at medium.
# Resolves the CLI via cli when saved, else catalogue/prefix (cliof()). Fails for an unknown step or with 2 when a
# model has no resolvable CLI.
healsmodel() { # <check.first | check.second | fix.fixer | fix.judge | fix.second>
  local c a p='' r w d
  c=$(ctl 2>/dev/null) || c=null; modelcatalog a 2>/dev/null && [ -n "$a" ] || a='{}'
  [[ $1 != fix.* ]] || packget "heals.$1" p 2>/dev/null || { echo "conveyor: the project pack could not be read" >&2; return 1; }
  r=$(jq -ce --argjson c "$c" --arg s "$1" --arg p "$p" "$SEATNOW"'
    . as $a | ($s | split(".")) as [$k, $n] | (try $c.heals[$k][$n] catch null) as $o
    | def run($g; $m; $e): {agent: $g, model: $m, effort: ($e // (if $g | IN("opencode", "antigravity") then "" else "medium" end))} | ocmark;
      if ($o | type) == "object" and ($o.model | type) == "string" and $o.model != "" then
        ($o.cli // ($a | cliof($o.model))) as $g
        | if $g != null then run($g; $o.model; $o.effort)
          else {why: "cannot tell which CLI runs \($o.model) for Self-heals \($s): name its CLI (claude, codex, opencode, antigravity)"} end
      elif $p != "" then
        ($a | cliof($p)) as $h
        | if $h != null then run($h; $p; null)
          else {why: "cannot tell which CLI runs heals.\($s) (\($p)): name its CLI (claude, codex, opencode, antigravity)"} end
      else run("claude"; null; null) end' <<<"$a") || return 1
  if jq -e 'has("model") and .model == null' <<<"$r" > /dev/null; then
    d=$(healsdefault "$1") || return 1
    r=$(jq -c --arg d "$d" '.model = $d' <<<"$r") || return 1
  fi
  if w=$(jq -er '.why | strings' <<<"$r" 2>/dev/null); then echo "conveyor: $w" >&2; return 2; fi
  printf '%s\n' "$r"
}
# jq, with $e the entries a call was asked about, on the lines of its answer: {id, v: OPEN | FIXED | UNSURE, why} for
# each entry of $e that one line `<id> OPEN|FIXED|UNSURE: <sentence>` answers; an entry with no line, two, or one whose
# sentence has no word (none, or only marks such as a bold verdict's closing `**`: no evidence) has none. Every line
# that names an entry and a verdict word counts toward "two", malformed or not. The one line's verdict word (after any
# closing `**`, `_` or backtick) ends at a colon or a space, and no question mark comes before its sentence: `FIXED?`,
# `FIXED ? ...` or `FIXED : ? ...` (an uncertain answer) is no verdict. The sentence may start with any other mark but
# a colon, so a colon after the word is always read as part of the gap, never as the sentence's start. The line and
# group rules are jq/healsverdict.jq's, which HEALSFIXJQ (lib/healsfix.sh) shares.
HEALSCHECKJQ=$(<"$CODE/jq/healsverdict.jq")'
  [$e[].id] as $ids | [inputs | healsline
    | capture("^(?<id>[hd][0-9A-Za-z-]{1,40})`?:?[[:space:]]+(?<v>OPEN|FIXED|UNSURE)\\b(?<rest>.*)$") | select(.id | IN($ids[]))]
  | healsverdicts("^[*_`]*(:|[[:space:]])[[:space:]]*:?[[:space:]]*(?<why>[^?:[:space:]].*)$"; false)'
# The counts of a list's part (or of the record) before anything is marked.
HCZERO='{"fixedDropped": 0, "fixedUnchanged": 0, "open": 0, "unsure": 0}'

healscheck() { # [stop [<run id>] | keep <id>...]
  case ${1:-}:$# in
    :0) healscheckstart ;;
    stop:1) healscheckstop ;;
    stop:2) [[ $2 =~ ^[0-9a-f]{12}$ ]] || { echo "usage: conveyor.sh heals check stop [<run id: 12 hex digits>]" >&2; return 2; }
      healscheckstop "$2" ;;
    keep:*) healscheckkeep "${@:2}" ;;
    *) echo "usage: conveyor.sh heals check [stop [<run id>]] | heals check keep <id>..." >&2; return 2 ;;
  esac
}
# The ids given that are open entries of <list> (the self-heals list or the docs list) marked fixed-unchanged by a
# check, a JSON list. Fails when the list cannot be read. The caller holds the list's lock.
healscheckmarked() { # <list> <id>...
  healsopenjq "$1" '.check.verdict == "fixed-unchanged"' -cn '$ARGS.positional | unique | map(select(IN($have[])))' "${@:2}"
}
# The marked ids of each list (healscheckmarked()) in HCSELF and HCDOCS; the ids given that neither list so marks in
# HCMISS, one line, empty when each is. Fails when a list cannot be read. The caller holds the two lists' locks.
healscheckmarks() { # <id>...
  HCSELF=$(healscheckmarked "$SELFHEALS" "$@") && HCDOCS=$(healscheckmarked "$DOCSDRIFT" "$@") \
    && HCMISS=$(jq -rn --argjson h "$HCSELF" --argjson d "$HCDOCS" '$ARGS.positional - $h - $d | unique | join(" ")' --args "$@")
}
# How many of the ids each list had: "<n> entr(y|ies) of the self-heals list", of the docs list, or both joined by "and".
healschecksaid() { # <self ids json> <docs ids json>
  jq -rn --argjson h "$1" --argjson d "$2" '[[$h, "self-heals"], [$d, "docs"] | (.[0] | length) as $n | select($n > 0)
    | "\($n) entr\(if $n == 1 then "y" else "ies" end) of the \(.[1]) list"] | join(" and ")'
}
# `conveyor.sh heals fixed <id>...` (the Board's "Drop as fixed"): the owner read entries a check marked
# fixed-unchanged and agrees main fixed them. Each leaves its list, the self-heals list or the docs list, for the dropped
# record as fixed (healsgone(), lib/heals.sh), with its check. When an id is not an open entry so marked, nothing is
# dropped (exit 2). Under the docs list's lock, then the self-heals list's (the dropped record), as healsbatchgone() takes them.
healscheckfixed() { # <id>...
  [ $# -ge 1 ] && healsidsok hd "$@" || { echo "usage: conveyor.sh heals fixed <id>..." >&2; return 2; }
  ( flock 9 && flock 7 || exit 1
    healscheckmarks "$@" || { echo "conveyor: the self-heals list or the docs list could not be read; nothing dropped" >&2; exit 1; }
    [ -z "$HCMISS" ] || { echo "conveyor: the self-heals list and the docs list have no open entry marked fixed-unchanged $HCMISS; nothing dropped" >&2; exit 2; }
    [ "$HCSELF" = '[]' ] || healsgone "$HCSELF" fixed || { echo "conveyor: the self-heals list could not be written; nothing dropped" >&2; exit 1; }
    [ "$HCDOCS" = '[]' ] || healsgone "$HCDOCS" fixed '' '' "$DOCSDRIFT" \
      || { echo "conveyor: the docs list could not be written; its entries were not dropped" >&2; exit 1; }
    echo "conveyor: dropped as fixed $(healschecksaid "$HCSELF" "$HCDOCS")" ) 9>>"$DOCSDRIFT.lock" 7>>"$SELFHEALS.lock"
}
# The fixed-unchanged mark of the open entries <ids> (a JSON list) of <list> made verdict kept, the rest of each check as
# it was. Fails when the list cannot be written. The caller holds the list's lock.
healscheckunmark() { # <list> <ids json>
  [ "$2" != '[]' ] || return 0
  jq -c --argjson ids "$2" 'if type == "object" and .batched == null and (.id | IN($ids[]))
    and .check.verdict == "fixed-unchanged" then .check.verdict = "kept" else . end' "$1" > "$1.new" && mv -f "$1.new" "$1" || { rm -f "$1.new"; return 1; }
}
# `conveyor.sh heals check keep <id>...` (the Board's "Keep (clear the mark)"): the owner read entries a check marked
# fixed-unchanged and keeps them open: each mark, on its own list, becomes verdict kept, the rest of its check as it
# was. When an id is not an open entry so marked, nothing changes (exit 2). Under the two lists' locks, as heals fixed.
healscheckkeep() { # <id>...
  [ $# -ge 1 ] && healsidsok hd "$@" || { echo "usage: conveyor.sh heals check keep <id>..." >&2; return 2; }
  ( flock 9 && flock 7 || exit 1
    healscheckmarks "$@" || { echo "conveyor: the self-heals list or the docs list could not be read; nothing kept" >&2; exit 1; }
    [ -z "$HCMISS" ] || { echo "conveyor: the self-heals list and the docs list have no open entry marked fixed-unchanged $HCMISS; nothing kept" >&2; exit 2; }
    healscheckunmark "$SELFHEALS" "$HCSELF" || { echo "conveyor: the self-heals list could not be written; nothing kept" >&2; exit 1; }
    healscheckunmark "$DOCSDRIFT" "$HCDOCS" || { echo "conveyor: the docs list could not be written; its marks were not cleared" >&2; exit 1; }
    echo "conveyor: cleared the fixed-unchanged mark of $(healschecksaid "$HCSELF" "$HCDOCS")" ) 9>>"$DOCSDRIFT.lock" 7>>"$SELFHEALS.lock"
}
# `heals check`: the copy, the entries and the record, then the runner in the background, holding the lock this takes
# (it lives on in the runner once this process ends). A second start while one runs is refused (exit 2) with the
# running check's start time. Returns once the runner has written its pid (or ended).
healscheckstart() {
  local fd s sha w n id r i q
  mkdir -p "${HEALSCHECK%/*}" && { exec {fd}>>"$HEALSCHECKLOCK"; } 2>/dev/null \
    || { echo "conveyor: the lock of the self-heals check could not be opened; no check started" >&2; return 1; }
  flock -n "$fd" || { s=$(jq -r '.started | strings' "$HEALSCHECK" 2>/dev/null); echo "conveyor: a self-heals check is running, started ${s:-at a time not on record}; no check started" >&2; return 2; }
  sha=$(git -C "$MAIN" rev-parse -q --verify "refs/heads/$BRANCH^{commit}" 2>/dev/null) || { echo "conveyor: $BRANCH has no commit to check against; no check started" >&2; return 1; }
  # The settings files are left out of the archive, not removed from the copy: a .claude main holds as a link would take
  # a removal to the folder it names, outside the copy. The copy is read-only (a link in it is not followed), so a
  # call whose CLI lets a write through still changes nothing of it.
  w=$(mktemp -d) && mkdir "$w/main" && git -C "$MAIN" archive --format=tar "$sha" -- . ':(exclude,glob).claude/settings*.json' | tar -x -C "$w/main" \
    || { healscheckrm "${w:-/nonexistent}"; echo "conveyor: the copy of $BRANCH could not be made; no check started" >&2; return 1; }
  # Each entry carries its list (self: the self-heals list, docs: the docs list), where its verdict is written at the end.
  q=$HEALSONE'select(type == "object" and .batched == null and (.id | type) == "string")
    | {list: $k, id, time: (.time | strings), finding: ((.finding | strings) // "" | one), sightings: (.sightings // 0)}'
  { { cat "$SELFHEALS" 2>/dev/null || :; } | jq -c --arg k self "$q" && { cat "$DOCSDRIFT" 2>/dev/null || :; } | jq -c --arg k docs "$q"; } > "$w/entries" \
    || { healscheckrm "$w"; echo "conveyor: the self-heals list or the docs list could not be read; no check started" >&2; return 1; }
  n=$(($(wc -l < "$w/entries"))) id=$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n')
  r=$(jq -cn --arg id "$id" --arg repo "$REPO" --arg sha "$sha" --arg t "$(clock)" --argjson n "$n" --argjson z "$HCZERO" '{id: $id, repo: $repo, sha: $sha, started: $t, ended: null,
    state: "running", pid: null, steps: [{name: "first", done: 0, of: $n}, {name: "second", done: 0, of: 0}, {name: "files", done: 0, of: 0}], usd: 0,
    counts: ($z + {docs: $z}), models: {first: {entries: $n, usd: 0}, second: {entries: 0, usd: 0}}}') && taput "$HEALSCHECK" "$r" \
    || { healscheckrm "$w"; echo "conveyor: the record of the self-heals check could not be written; no check started" >&2; return 1; }
  HCLOCK=$fd
  # The runner holds no descriptor of this process's but the lock: the Board's ssh ends with this process, not with it.
  ( trap - TERM; trap '' HUP; exec {LOGFD}>&- && exec {LOGFD}>&2; healscheckrun "$w" "$r" ) > "$HEALSCHECKLOG" 2>&1 < /dev/null 8>&- &
  for ((i = 0; i < 100; i++)); do jq -e '.pid != null or .state != "running"' "$HEALSCHECK" > /dev/null 2>&1 && break; sleep 0.1; done
  echo "conveyor: started check $id of $n entries of the self-heals list and the docs list against $BRANCH ${sha:0:12}"
}
# `heals check stop [<run id>]`: TERM to the runner, then waits (up to 60 s) for its lock, which it lets go only once it
# has written its record. None running, or with <run id> (the Board's Stop check: the run its owner confirmed) another
# check running: refused (exit 2), nothing stopped.
healscheckstop() { # [<run id>]
  local r p fd
  r=$(jq -ce 'objects' "$HEALSCHECK" 2>/dev/null) && [ "$(jq -r .state <<<"$r")" = running ] && p=$(jq -er '.pid | numbers' <<<"$r") \
    && p_alive "$p" "$(jq -r '.pidStarted | strings' <<<"$r")" \
    || { echo "conveyor: no self-heals check is running; nothing stopped" >&2; return 2; }
  [ -z "${1:-}" ] || [ "$(jq -r '.id | strings' <<<"$r")" = "$1" ] \
    || { echo "conveyor: the self-heals check that runs is $(jq -r '.id | strings' <<<"$r"), not $1; nothing stopped" >&2; return 2; }
  kill -TERM "$p" 2>/dev/null
  { exec {fd}>>"$HEALSCHECKLOCK"; } 2>/dev/null && flock -w 60 "$fd" || { echo "conveyor: the self-heals check did not end within 60 s of its stop" >&2; return 1; }
  exec {fd}>&-
  echo "conveyor: the self-heals check started $(jq -r .started <<<"$r") is $(jq -r .state "$HEALSCHECK" 2>/dev/null)"
}
# The record (HCREC) changed by jq <args> and written.
healscheckset() { local r; r=$(jq -c "$@" <<<"$HCREC") && taput "$HEALSCHECK" "$r" && HCREC=$r; } # [jq options] <filter>
# The check, in the background (healscheckstart()), in folder <w>: its steps, its marks and its record's end. A TERM
# (healscheckstop()) before the marks stops it: its calls end and it marks nothing.
healscheckrun() { # <w> <the record>
  local w=$1 rc=0 s me kept m1 m2
  HCSTOP='' HCWHY='' HCFAILED='' HCREC=$2
  trap 'HCSTOP=1' TERM
  me=$BASHPID # the runner: a $( ) is a subshell with a BASHPID of its own
  healscheckset --argjson p "$me" --arg s "$(p_started "$me")" '.pid = $p | .pidStarted = $s' || { healscheckrm "$w"; return 1; }
  HCACCT=$(ctlacct "$(ctl 2>/dev/null)")
  # Each step's model, read at the start: a `control heals` while the check runs is for the next one.
  m1=$(healsmodel check.first) && m2=$(healsmodel check.second) || { HCWHY="the models of the check's steps could not be read"; rc=1; }
  if [ "$rc" = 0 ] && jq -es 'any(.agent == "claude")' <<<"$m1 $m2" >/dev/null; then
    if ! command -v claude >/dev/null 2>&1; then
      HCWHY="skipped: Claude Code is not installed, and a Self-heals check reader is set to claude; install Claude Code or set check.first and check.second with conveyor.sh control heals"
      rc=1
    else
      claudedyn # CLAUDE_DYN, CLAUDE_HL, CLAUDE_RESTRICT (lib/control.sh)
    fi
  fi
  # All groups share the copy. Install the guard once before making it read-only.
  if [ "$rc" = 0 ] && jq -es 'any(.agent == "antigravity")' <<<"$m1 $m2" >/dev/null; then
    HCWHY=$(agyready "$w/main" readonly) || rc=1
  fi
  [ "$rc" != 0 ] || chmod -R a-w "$w/main" || { HCWHY="the copy of $BRANCH could not be made read-only"; rc=1; }
  # The record keeps the model and effort of each reader: the Board names the model, and prices the next check from
  # this one only on the same models at the same efforts.
  [ $rc != 0 ] || healscheckset --argjson a "$m1" --argjson b "$m2" \
    '.models.first.model = $a.model | .models.first.effort = $a.effort | .models.second.model = $b.model | .models.second.effort = $b.effort' || rc=1
  [ $rc != 0 ] || healscheckstep first "$m1" "$w/entries" || rc=$?
  if [ $rc = 0 ]; then
    jq -c --slurpfile v "$w/first.v" '. as $x | select(any($v[]; .id == $x.id and .v == "OPEN") | not)' "$w/entries" > "$w/second.in" \
      && healscheckstep second "$m2" "$w/second.in" || rc=$?
  fi
  [ $rc != 0 ] || healscheckfiles "$w" || rc=$?
  [ $rc != 0 ] || [ -z "$HCSTOP" ] || rc=2
  trap '' TERM # from here the marks are made whole
  [ $rc != 0 ] || healscheckmark "$w" || rc=1
  case $rc in 0) s='done' ;; 2) s=stopped ;; *) s=failed ;; esac
  # A failed call's files that could not be kept (a full disk): no part of them is left, and the reason says so.
  kept=''
  if [ "$s" = failed ] && [ -n "$HCFAILED" ]; then
    healscheckkept "$HCFAILED" || { rm -rf "${HEALSCHECKFAILED:?}"; HCFAILED='' kept="; its output could not be kept in $HEALSCHECKFAILED"; }
  else HCFAILED=''; fi
  healscheckset --arg s "$s" --arg t "$(clock)" --arg why "$HCWHY" --arg k "$kept" --arg f "${HCFAILED:+$HEALSCHECKFAILED}" '.state = $s | .ended = $t | del(.pid, .pidStarted)
    | if $s == "failed" then .reason = (if $why == "" then "the check could not be finished" else $why[0:600] end) + $k else . end
    | if $f != "" then .failedAt = $f else . end'
  healscheckrm "$w"
}
# The work folder <w> removed, its copy of main made writable first (it is read-only while the check runs).
healscheckrm() { chmod -R u+w "$1" 2>/dev/null; rm -rf "$1"; } # <w>
# One step's calls: the entries of file <entries> in groups, HEALSCHECKAT calls at once, each group's verdicts added to
# <w>/<name>.v and the record written after each. A group whose call fails (or gives no answer) is started once more,
# HEALSCHECKAGAIN seconds after, while the other calls go on; not a Claude call whose output says a usage limit or a
# refused login (healschecklimit()): other CLIs get the second try in each case. Each call runs on
# <step>'s CLI ({agent, model, effort}, healsmodel()) in the copy of main (healsrun()). Returns 0; 2 when stopped; 1 when
# a group's last try failed (HCWHY says which, HCFAILED is the base path of its files), the other calls stopped.
healscheckstep() { # <name> <step> <entries>
  local name=$1 step=$2 e=$3 n g next=0 got=0 k p rc j ok end agent
  local -A job=() again=()
  agent=$(jq -r .agent <<<"$step") || return 1
  n=$(($(wc -l < "$e"))) && g=$(((n + HEALSCHECKGROUP - 1) / HEALSCHECKGROUP)) && : > "$w/$name.v" && : > "$w/$name.steps" || return 1
  healscheckset --arg s "$name" --argjson n "$n" '(.steps[] | select(.name == $s)) |= (.of = $n | .done = 0) | .models[$s].entries = $n' || return 1
  while :; do
    while [ -z "$HCSTOP" ] && [ ${#job[@]} -lt "$HEALSCHECKAT" ] && [ "$next" -lt "$g" ]; do
      sed -n "$((next * HEALSCHECKGROUP + 1)),$(((next + 1) * HEALSCHECKGROUP))p" "$e" > "$w/$name.$next.in" \
        && healscheckprompt "$w/$name.$next.in" > "$w/$name.$next.ask" || { HCWHY="the $name reader's prompt could not be written"; healscheckkill "${!job[@]}"; return 1; }
      healsrun "$step" "$w/main" "$w/$name.$next" "$HEALSCHECKLIMIT" 0 "" "check.$name" & job[$!]=$next; next=$((next + 1))
    done
    if [ -z "$HCSTOP" ]; then
      [ ${#job[@]} -gt 0 ] || return 0
      p=''; wait -n -p p "${!job[@]}"; rc=$?
    fi
    if [ -n "$HCSTOP" ]; then
      healscheckcost stop || return 1
      return 2
    fi
    if [ -z "${p:-}" ]; then
      # A bash before 5.3 can take a call that ended off its job table before this wait sees it: `wait -n` then returns
      # with p unset (as in watch(), lib/session.sh). Such a call is no running job (p_jobs()); its own wait gives its
      # kept status.
      p_jobs; p=''
      for j in "${!job[@]}"; do grep -qxF -- "$j" <<<"$P_JOBS" || { p=$j; break; }; done
      [ -n "$p" ] || continue
      wait "$p"; rc=$?
    fi
    k=${job[$p]}; unset "job[$p]"
    # Its usage counts whether or not it answered: a call that failed (a limit) can still have cost.
    ok=true; healscheckusage "$w" "$name" "$k" && [ "$rc" = 0 ] && healscheckread "$w" "$name" "$k" || ok=false
    ! $ok || got=$((got + $(wc -l < "$w/$name.$k.in")))
    end=false
    if ! $ok && { [ -n "${again[$k]:-}" ] || { [ "$agent" = claude ] && healschecklimit "$w/$name.$k"; }; }; then
      # The other calls, ended: each one's usage counts too, as calls at once often reach a limit together.
      end=true
    elif ! $ok; then
      rm -f "$w/$name.$k.use" || { healscheckkill "${!job[@]}"; return 1; }
      again[$k]=1; healsrun "$step" "$w/main" "$w/$name.$k" "$HEALSCHECKLIMIT" "$HEALSCHECKAGAIN" "" "check.$name" & job[$!]=$k
    fi
    healscheckcost "$end" || { healscheckkill "${!job[@]}"; return 1; }
    $end || continue
    if [ -n "${again[$k]:-}" ]; then HCWHY="the $name reader's call of group $((k + 1)) of $g failed 2 times; the last ended with exit $rc: $(healscheckwhy "$w/$name.$k")"
    else HCWHY="the $name reader's call of group $((k + 1)) of $g ended with exit $rc and no answer: $(healscheckwhy "$w/$name.$k")"; fi
    HCFAILED=$w/$name.$k
    return 1
  done
}
# Save this reader's price after the last jobs have had a chance to write their usage.
healscheckcost() { # <false while running, true on failure, stop on TERM>
  local j u missing=''
  if [ "$1" != false ]; then
    healscheckkill "${!job[@]}"
    for j in "${job[@]}"; do
      healscheckusage "$w" "$name" "$j" && [ -s "$w/$name.$j.use" ] || missing=1
    done
    job=()
  fi
  [ -n "$missing" ] || u=$(jq -s . "$w/$name.steps" | stepsusd)
  healscheckset --arg s "$name" --argjson d "$got" --argjson u "${u:-null}" '(.steps[] | select(.name == $s)).done = $d | .models[$s].usd = $u
    | .usd = (if .models.first.usd == null or .models.second.usd == null then null else (.models.first.usd + .models.second.usd) * 10000 | round / 10000 end)'
}
# Whether a failed call's output (<base>.out, its errors <base>.err) says a usage limit (API Error 429) or a refused
# login: the readings apitries() (APIERROR) and nostart() (LOGINSAID) of lib/session.sh make of a Claude call's.
healschecklimit() { # <base>
  local s
  [ "$(jq -rRn --argjson codex false --rawfile e "$1.err" "$APIERROR" "$1.out" 2>/dev/null)" != 429 ] || return 0
  s=$(jq -rRn --argjson codex false --rawfile e "$1.err" "$APISAID" "$1.out" 2>/dev/null) && grep -Eqi "$LOGINSAID" <<<"$s"
}
# Why a failed call failed, the first that is not empty: the result text of its JSON output, its subtype, the last 300
# bytes of its errors, of its output, else "it printed nothing"; as cliwords() (lib/session.sh) keeps it (a credential
# left out, as the reason is shown on the Board), its lines joined with "; ".
healscheckwhy() { # <base>
  local s
  s=$(jq -rs 'map(objects) | last | [.result, .subtype] | map(strings | select(test("\\S"))) | first // empty' "$1.out" 2>/dev/null)
  [[ $s =~ [^[:space:]] ]] || s=$(tail -c 300 "$1.err" 2>/dev/null)
  [[ $s =~ [^[:space:]] ]] || s=$(tail -c 300 "$1.out" 2>/dev/null)
  [[ $s =~ [^[:space:]] ]] || { echo 'it printed nothing'; return 0; }
  cliwords "$s" | jq -Rrs 'split("\n") | map(select(. != "")) | join("; ")'
}
# The failed call <base>'s ask, out and err, copied into HEALSCHECKFAILED in place of what it held; the folder and its
# files readable by the user alone, as the work folder (mktemp -d) was. Fails when one of them could not be copied.
healscheckkept() { # <base>
  rm -rf "${HEALSCHECKFAILED:?}" && (umask 077 && mkdir -p "$HEALSCHECKFAILED" && chmod 700 "$HEALSCHECKFAILED" \
    && cp "$1.ask" "$HEALSCHECKFAILED/ask" && cp "$1.out" "$HEALSCHECKFAILED/out" && cp "$1.err" "$HEALSCHECKFAILED/err" \
    && chmod 600 "$HEALSCHECKFAILED/ask" "$HEALSCHECKFAILED/out" "$HEALSCHECKFAILED/err")
}
# The calls still running, ended: TERM to each (healsrun() passes it to its CLI's timeout), then waited for.
healscheckkill() { [ $# = 0 ] || { trap '' TERM; kill -TERM "$@" 2>/dev/null; wait "$@" 2>/dev/null; }; return 0; } # <pid>...
# One call of a Self-heals step, as a background job: <step>'s CLI ({agent, model, effort}, healsmodel()) run in
# <folder> on <base>.ask, after <delay> seconds, with the lock descriptor of the check or the fix (HCLOCK, HFLOCK)
# closed, <seconds> at most, Claude on the account HCACCT names. It reads only: Claude with the tools Read, Grep and
# Glob and no user or project settings or MCP servers, Codex in its read-only sandbox, OpenCode as the review's read-only run (ocrun(),
# lib/review.sh), Antigravity with the shared read-only hook and sandbox. With write, it may change files in <folder>, and only
# there: Claude with the tool Edit too, in permission mode acceptEdits; Codex in its workspace-write sandbox
# without /tmp and $TMPDIR, which hold the run's other worktrees and
# files; OpenCode with edit allowed too and no folder outside (ocrun() edit); Antigravity with the card guards. It leaves the same three
# files for each CLI: <base>.ans, the answer text (none when it gave no answer or only blank text), <base>.use, the call's usage as a step
# line {step, model, usage, tokens or stats, time, cli}, read by its CLI's own reader (SESSIONREAD, CODEXREAD,
# OPENCODEREAD or AGYREAD), with unread (why) when its usage could not be read, or only in part, so the run's cost
# is unknown (stepsusd(), lib/spend.sh), and <base>.err, its errors; <base>.out keeps the
# CLI's own output. A TERM (healscheckkill()) is passed to the CLI, and the files are still left. Exits with the CLI's
# exit (124: its timeout).
healsrun() { # <step> <folder> <base> <seconds> [<delay> [write [of]]]
  local agent model effort d p='' term='' rc tools=Read,Grep,Glob pm=default sb=() restrict=() of=${7:-}
  exec > "$3.out" 2> "$3.err" < /dev/null
  [ -z "${HCLOCK:-}" ] || exec {HCLOCK}>&-
  [ -z "${HFLOCK:-}" ] || exec {HFLOCK}>&-
  rm -f "$3.ans" "$3.use"
  jqget "$1" agent agent model model effort effort || exit 1
  if [ "${6:-}" != write ]; then
    codexsb read-only sandbox
    sb=("${CODEX_SB[@]}") restrict=("${CLAUDE_RESTRICT[@]}")
  else
    tools=Read,Grep,Glob,Edit pm=acceptEdits
    codexsb workspace-write
    sb=("${CODEX_SB[@]}" -c sandbox_workspace_write.exclude_slash_tmp=true -c sandbox_workspace_write.exclude_tmpdir_env_var=true)
  fi
  [ "${5:-0}" = 0 ] || sleep "$5"
  trap 'term=1; [ -z "$p" ] || kill -TERM "$p" 2>/dev/null' TERM
  case $agent in
    claude)
      command -v claude >/dev/null 2>&1 || { echo "conveyor: Self-heals step skipped: Claude Code is not installed" >&2; exit 1; }
      d=$(acctenv "${HCACCT:-}") || { echo "$d" >&2; exit 1; }
      local settings
      settings=$(cardcompact "$HOST" claude) || exit 1
      (cd "$2" && proxyenv && cacheenv && acctrun "$d" && exec timeout --kill-after=30 "$4" claude -p --model "$model" --effort "$effort" \
        --permission-mode "$pm" --tools "$tools" --setting-sources "" --settings "$settings" --strict-mcp-config --no-session-persistence --output-format json \
        "${CLAUDE_DYN[@]}" "${CLAUDE_HL[@]}" "${restrict[@]}") < "$3.ask" & p=$! ;;
    codex) model=$(codexmodel "$model") || { echo "$model" >&2; exit 1; }
      (cd "$2" && cxcardargs "" "${CXACCT:-}" && exec timeout --kill-after=30 "$4" codex exec --json --skip-git-repo-check "${sb[@]}" "${CODEX_PX[@]}" \
        -m "$model" -c "model_reasoning_effort=\"$effort\"" -c 'web_search="disabled"' -o "$3.ans" -) < "$3.ask" & p=$! ;;
    opencode) (REVIEW_TIMEOUT=$4 ocrun "$2" "$model" "$effort" "${6:+edit}") < "$3.ask" & p=$! ;;
    antigravity) (
      if [ "${6:-}" = write ]; then
        cardsettings "$2.settings" && agyready "$2" >&2 && cd "$2" && slot_keepwords &&
          agyexec "$4" "$model" "$effort" --dangerously-skip-permissions
      else
        REVIEW_TIMEOUT=$4 agyro "$2" "$model" "$effort"
      fi
    ) < "$3.ask" & p=$! ;;
    *) echo "a Self-heals step runs on claude, codex, opencode or antigravity, not ${agent:-none}" >&2; exit 1 ;;
  esac
  [ -z "$term" ] || kill -TERM "$p" 2>/dev/null
  wait "$p"; rc=$?
  while kill -0 "$p" 2>/dev/null; do wait "$p"; rc=$?; done
  trap '' TERM
  case $agent in
    claude) ! jq -e 'objects | .is_error != true and (.result | type) == "string"' "$3.out" > /dev/null 2>&1 || jq -j .result "$3.out" > "$3.ans"
      jq -cRn --arg m "$model" --arg e "$effort" --argjson s 0 "$SESSIONREAD" "$3.out" | tail -n 1 \
        | jq -c --arg t "$(clock)" '{step: "judge", model, usage, stats, time: $t, cli: "claude"} + (if (.unread | type) == "string" then {unread} else {} end)' > "$3.use" ;;
    # A Codex call cut off before its turn completed (a timeout, a TERM) is read at the running total of the session
    # file Codex keeps (rollout(), cxtotal(), lib/claudelast.sh), as a Codex review's is (codexreview(), lib/review.sh).
    codex) [ "$rc" = 0 ] || rm -f "$3.ans"
      d=$(rollout "$3.out"); [ -z "$d" ] || d=$(cxtotal "$d")
      jq -Rcn --arg m "$model" --arg e "$effort" --argjson s 0 --argjson run "${d:-null}" --arg now "$(clock)" "$CODEXREAD"' | {step: "judge", model, time: $now, cli: "codex"}
        + if .tokens != null then {usage, tokens} else {unread: "the call output holds no token usage"} end' "$3.out" > "$3.use" ;;
    antigravity) jq -Rcn --arg m "$model" --arg e "$effort" --argjson s 0 --arg now "$(clock)" "$AGYREAD"' | . + {step: "judge", time: $now, cli: "antigravity"}' "$3.out" > "$3.use" || exit 1
      if [ "$rc" = 0 ]; then
        jq -e .ok "$3.use" >/dev/null && jq -Rrn "$AGYANSWER" "$3.out" > "$3.ans" || rc=1
      fi ;;
    opencode) [ "$rc" != 0 ] || jq -Rrn "$OPENCODEANSWER" "$3.out" > "$3.ans" || rm -f "$3.ans"
      jq -Rcn --arg m "$model" --argjson s 0 --arg now "$(clock)" "$OPENCODEREAD"' | {step: "judge", model, time: $now, cli: "opencode"}
        + (if .tokens != null then {usage, tokens} else {} end) + (if (.unread | type) == "string" then {unread} else {} end)' "$3.out" > "$3.use" ;;
  esac
  if [ -n "$of" ]; then
    jq -c --arg of "$of" '. + {of: $of}' "$3.use" > "$3.use.tmp" && mv -f "$3.use.tmp" "$3.use" || exit 1
  fi
  healsspend "$(<"$3.use")" "$of" || exit 1
  [ ! -f "$3.ans" ] || grep -q '[^[:space:]]' "$3.ans" || rm -f "$3.ans" # an answer with no text is no answer
  exit "$rc"
}
# Group <k> of step <name>'s answer (healsrun()'s <base>.ans) read: its verdicts added to <w>/<name>.v. Fails when the
# call gave no answer.
healscheckread() { # <w> <name> <k>
  local b=$1/$2.$3
  [ -f "$b.ans" ] && jq -cRn --slurpfile e "$b.in" "$HEALSCHECKJQ" "$b.ans" >> "$1/$2.v"
}
# Group <k> of step <name>'s usage (healsrun()'s <base>.use, unread when it could not be read) added to
# <w>/<name>.steps; a call that left no such file, nothing. Fails only when it cannot be written.
healscheckusage() { # <w> <name> <k>
  local b=$1/$2.$3
  [ ! -s "$b.use" ] || cat "$b.use" >> "$1/$2.steps"
}
# What a group's call is told: the entries follow it.
healscheckprompt() { # <entries>
  printf '%s\n' 'Each entry at the end of this message is an open finding of the self-heals list or the docs list of this project: a problem
a review found in the code, or in a page that no longer says what the code does, when the entry was listed. This folder
is a copy of the main branch as it is now. For each entry, read the code or the page it names here and say whether main
still has the problem. Find each place by the function names and the text the
finding quotes, not by its line numbers: the code may have moved since. Read only: run nothing and change nothing.' \
    'Answer with exactly one line for each entry, in order, and no other line:
`<id> OPEN: <one sentence>` when main still has the problem, `<id> FIXED: <one sentence>` when main no longer has it,
or `<id> UNSURE: <one sentence>` when you cannot tell. The sentence names the file:line on main that shows it.' '' '# The entries'
  jq -r '"\(.id) (listed \(.time // "at a time not on record")): \(.finding)"' "$1"
}
# Step 3, in <w>/result, a line for each entry: {id, list (self | docs, the entry's), verdict: open | unsure | fixed (its file changed) |
# fixed-unchanged, why, by: first | second, file (of a FIXED one: the file its finding names, or null)}. An entry
# the second reader was asked about and gave no verdict for is unsure. Returns 2 when stopped.
healscheckfiles() { # <w>
  local w=$1 l f t c sha n i=0
  sha=$(jq -r .sha <<<"$HCREC") || return 1
  jq -c --slurpfile h "$w/first.v" --slurpfile s "$w/second.v" --argjson m "$(areamap)" "$AREAJQ"'. as $x | (first($h[] | select(.id == $x.id)) // null) as $hv
    | (first($s[] | select(.id == $x.id)) // null) as $sv
    | if $hv.v == "OPEN" then {id, verdict: "open", why: $hv.why, by: "first"}
      else {id, by: "second"} + (if $sv == null then {verdict: "unsure", why: "the second reader gave no verdict"} else {verdict: ($sv.v | ascii_downcase), why: $sv.why} end) end
    | .list = $x.list | if .verdict == "fixed" then . + {file: ($x.finding | fileof($m; "")), time: $x.time} else . end' "$w/entries" > "$w/verdicts" || return 1
  n=$(jq -s 'map(select(.verdict == "fixed")) | length' "$w/verdicts") || return 1
  healscheckset --argjson n "$n" '(.steps[] | select(.name == "files")) |= (.of = $n | .done = 0)' || return 1
  : > "$w/result" || return 1
  while IFS= read -r l; do
    [ -z "$HCSTOP" ] || return 2
    if [ "$(jq -r .verdict <<<"$l")" = fixed ]; then
      f=$(jq -r '.file // ""' <<<"$l") t=$(jq -r '.time // ""' <<<"$l") c=false
      if [ -n "$f" ] && ! git -C "$MAIN" cat-file -e "$sha:$f" 2>/dev/null; then c=true
      elif [ -n "$f" ] && [ -n "$t" ] && [ -n "$(git -C "$MAIN" log -1 --format=%H --since="$t" "$sha" -- "$f" 2>/dev/null)" ]; then c=true; fi
      l=$(jq -c --argjson c "$c" 'del(.time) | if $c then . else .verdict = "fixed-unchanged" end' <<<"$l") || return 1
      i=$((i + 1))
    fi
    printf '%s\n' "$l" >> "$w/result" || return 1
  done < "$w/verdicts"
  healscheckset --argjson d "$i" '(.steps[] | select(.name == "files")).done = $d'
}
# The end of a check that was not stopped: each list's part (healscheckmarkin()), the self-heals list's under its lock,
# then the docs list's under its lock and the self-heals list's (the dropped record), as healsbatchgone() takes them.
# The record's counts are the totals of the two parts, and counts.docs the docs list's part.
healscheckmark() { # <w>
  local w=$1 t c d
  t=$(clock) || return 1
  c=$( exec 9>>"$SELFHEALS.lock" && flock -w 30 9 || exit 1 # opened in here: a redirection of an assignment alone is not open in its $( )
    healscheckmarkin "$w" "$SELFHEALS" "$t" ) || { HCWHY="the self-heals list could not be written"; return 1; }
  # The self-heals part's counts are kept before the docs list's lock is waited for: a check that fails on the docs list
  # (its lock held by a docs sweep) still says what it dropped from the self-heals list.
  healscheckcounts "$c" "[$HCZERO, {\"first\": 0, \"second\": 0}]" || { HCWHY="the record of the self-heals check could not be written"; return 1; }
  d=$( exec 9>>"$DOCSDRIFT.lock" && flock -w 30 9 && exec 7>>"$SELFHEALS.lock" && flock -w 30 7 || exit 1
    healscheckmarkin "$w" "$DOCSDRIFT" "$t" ) || { HCWHY="the docs list could not be written"; return 1; }
  healscheckcounts "$c" "$d"
}
# The record's counts, the totals of the self-heals part <c> and the docs part <d> (each healscheckmarkin()'s output), and
# counts.docs the docs part. The open split by reader is kept now, with the counts: an entry leaves the list later (a
# batch card, a landing).
healscheckcounts() { # <c> <d>
  healscheckset --argjson c "$1" --argjson d "$2" '.counts = ($c[0] | with_entries(.value += $d[0][.key])) + {docs: $d[0]}
    | .models.first.open = $c[1].first + $d[1].first | .models.second.open = $c[1].second + $d[1].second'
}
# One list's part of the end of a check, <list> the self-heals list or the docs list: each entry of <w>/result from that
# list and still open gets its check, those fixed with their file changed then leave it (healsgone()). Prints
# [counts, the open by reader] of what was done. The caller holds the locks.
healscheckmarkin() { # <w> <list> <time>
  local w=$1 f=$2 t=$3 k=self d
  [ "$f" = "$SELFHEALS" ] || k=docs
  [ -e "$f" ] || { echo "[$HCZERO, {\"first\": 0, \"second\": 0}]"; return 0; } # no list: nothing to mark
  jq -c --slurpfile r "$w/result" --slurpfile s "$w/entries" --argjson x "$HCREC" --arg t "$t" --arg k "$k" '(reduce ($r[] | select(.list == $k)) as $e ({}; .[$e.id] = $e)) as $m
    | (reduce ($s[] | select(.list == $k)) as $e ({}; .[$e.id] = $e.sightings)) as $n
    | {first: {model: $x.models.first.model}, second: {model: $x.models.second.model}} as $md
    | if type == "object" and .batched == null and (.id | type) == "string" and $m[.id] != null and (.sightings // 0) == $n[.id] then $m[.id] as $e
      | .check = (if $e.verdict == "fixed" then {run: $x.id, time: $t, why: $e.why, models: $md}
          else {run: $x.id, time: $t, sha: $x.sha, verdict: $e.verdict, why: $e.why, by: $e.by, models: $md} + (if $e.verdict == "fixed-unchanged" then {file: $e.file} else {} end) end)
      else . end' "$f" > "$f.new" && mv -f "$f.new" "$f" || { rm -f "$f.new"; return 1; }
  d=$(jq -cs --arg run "$(jq -r .id <<<"$HCREC")" '[.[] | objects | select(.check.run == $run and (.check | has("verdict") | not)) | .id]' "$f") || return 1
  # A docs entry leaves the docs list as a docs sweep card's that landed does (healsbatchgone(), lib/healsrejudge.sh).
  [ "$d" = '[]' ] || healsgone "$d" fixed '' '' "$f" || return 1
  jq -cs --arg run "$(jq -r .id <<<"$HCREC")" --argjson d "$d" '[.[] | objects | select(.check.run == $run) | .check] as $k | [$k[].verdict] as $v
    | [{fixedDropped: ($d | length)} + ({fixedUnchanged: "fixed-unchanged", open: "open", unsure: "unsure"} | map_values(. as $w | $v | map(select(. == $w)) | length)),
      ({first: "first", second: "second"} | map_values(. as $m | $k | map(select(.verdict == "open" and .by == $m)) | length))]' "$f"
}
