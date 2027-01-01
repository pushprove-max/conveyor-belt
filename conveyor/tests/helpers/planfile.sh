# SPDX-License-Identifier: Apache-2.0
# Case helpers of planfile.test.sh, the filing of a plan, and of its sibling plan tests (pf_setup, pf_setup_plain,
# pf_bodies, pf_put, pf_batch_write, pf_batch_put, pf_batch, pf_plain_text, pf_plain, pf_round, pf_preflight_batches,
# pf_exit, pf_nowrite, pf_journal): each file that uses them sources this file.
# shellcheck disable=SC2034 # PFID and the PFB bodies are read by the case file that sources this file

# <template name> <make function>: each case gets a fresh main and its own copy of the cached plan and case files.
# Filing checkpoints include the journal from a completed or stopped filing.
pf_copy() {
  setup '[]'
  PFID=0123456789ab
  pf_vars
  template "$1" "$2" || fail "the $1 template could not be made"
  rm -rf "$ST/plans/$PFID" && mkdir -p "$ST/plans" && chmod 700 "$ST/plans" \
    && cp -a "$FIXTURE.$1/plans/$PFID" "$ST/plans/$PFID" \
    && cp -a "$FIXTURE.$1/case/." "$T/$CASE/" \
    || fail "the $1 template could not be copied"
}
# The setup of a filing case (plan.json at planRev 4, decision/plan, mockup/ui, decision/batch, round 1 with no
# finding, and plan.md, ui.html, b2, b3, batch.json).
pf_setup() { pf_copy planfile pf_make; }
# A generated batch with the same input hash that a draft records before a later pick.
pf_generated() {
  pf_setup
  echo '{"id":"D1","title":"Store","options":[{"id":"A","name":"Files"},{"id":"B","name":"SQLite"}],"chosen":"A"}' > "$T/$CASE/D1" || fail "write decision"
  pf_put decision D1 "$T/$CASE/D1"
  pf_recorddraft
}
pf_recorddraft() {
  local of record=$ST/plans/$PFID/plan.json
  of=$( HERE=$SRC && . "$SRC/lib/planspec.sh" && . "$SRC/lib/planreview.sh" && . "$SRC/lib/plandraft.sh" && PLANS=$ST/plans plandraftof "$PFID" ) &&
    jq --arg of "$of" '.draftOf = $of | del(.batchStale)' "$record" > "$record.new" && mv "$record.new" "$record" || fail "record draft inputs"
}
# The setup of a plain-plan filing case (pf_setup's artifacts plus decision/plain, decision/batch with no mockup,
# round 1 with no finding, and plain.md alongside plan.md, ui.html, b2, b3, batch.json).
pf_setup_plain() { pf_copy planfile_plain pf_make_plain; }
# <folder>: builds the immutable baseline plan fixture once per test run into <folder>/plans and <folder>/case,
# using real `loop plan artifact` and `prvmanifest()`, then discards the temporary workspace.
pf_make() (
  T=${1%/*} CASE=${1##*/}/_build
  export XDG_CONFIG_HOME=$1/_build/config
  unset GH_REPO CONVEYOR_NOW
  setup '[]'
  PFID=0123456789ab
  mkdir -p "$ST/plans/$PFID" && jq -cn --arg id "$PFID" '{id: $id, planRev: 1, cli: "codex", model: "gpt-6.1-sol", effort: "low", planusd: 5,
    state: "done", run: 1, pid: null, pstart: null, created: "2026-12-01T00:00:00Z", updated: "2026-12-01T00:00:00Z", reason: null}' > "$ST/plans/$PFID/plan.json" \
    || fail "the plan could not be written"
  pf_bodies
  pf_batch_write "$PFB2" "$PFB3"
  loop plan artifact "$PFID" decision plan "$T/$CASE/plan.md" > /dev/null \
    && loop plan artifact "$PFID" mockup ui "$T/$CASE/ui.html" > /dev/null \
    && loop plan artifact "$PFID" decision batch "$T/$CASE/batch.json" > /dev/null \
    || fail "the plan's artifacts could not be stored"
  pf_round '[]'
  mkdir -p "$1/plans" "$1/case" && chmod 700 "$1/plans" \
    && cp -a "$ST/plans/$PFID" "$1/plans/$PFID" && rm -rf "$1/plans/$PFID/lock" "$1/plans/$PFID/filing" \
    && cp -a "$T/$CASE/plan.md" "$T/$CASE/ui.html" "$T/$CASE/b2" "$T/$CASE/b3" "$T/$CASE/batch.json" "$1/case/" \
    && rm -rf "$1/_build" || fail "the planfile template could not be kept"
)
# <folder>: builds the immutable plain-plan fixture once per test run into <folder>/plans and <folder>/case,
# starting from the baseline planfile template and storing decision/plain and the plain batch with real
# `loop plan artifact` and `prvmanifest()`, then discards the temporary workspace.
pf_make_plain() (
  T=${1%/*} CASE=${1##*/}/_build
  export XDG_CONFIG_HOME=$1/_build/config
  unset GH_REPO CONVEYOR_NOW
  pf_setup
  pf_plain
  pf_batch_write "$PFB2" "$PFB3N" 'del(.mockup) | .plan = "plain"'
  loop plan artifact "$PFID" decision batch "$T/$CASE/batch.json" > /dev/null || fail "the plain batch could not be stored"
  pf_round '[]'
  mkdir -p "$1/plans" "$1/case" && chmod 700 "$1/plans" \
    && cp -a "$ST/plans/$PFID" "$1/plans/$PFID" && rm -rf "$1/plans/$PFID/lock" "$1/plans/$PFID/filing" \
    && cp -a "$T/$CASE/plan.md" "$T/$CASE/plain.md" "$T/$CASE/ui.html" "$T/$CASE/b2" "$T/$CASE/b3" "$T/$CASE/batch.json" "$1/case/" \
    && rm -rf "$1/_build" || fail "the plain planfile template could not be kept"
)
# Baseline issue bodies PFB1 (the umbrella), PFB2, PFB3 (a UI child of lines M1-5 of the mockup) and PFB3N.
pf_vars() {
  PFB1=$'## Cause\nThe plan needs one parent: Umbrella of the plan stepper.\n\nBenefit: one place to follow the plan.\n\n## Done when\n- Each child is a part of it.'
  PFB2=$'## Cause\nA batch is lost: Store the plan batch.\n\nBenefit: no batch is lost.\n\n## Done when\n- The batch is kept.'
  PFB3=$'## Cause\nNo start: Draw the start button.\n\nBenefit: a plan can start.\n\nMockup lines: M1-5\n\n## Controls\n- "Start": starts the plan, and the stepper shows its first step.\n\n## Data\n- the plan batch (M1-M5): written by part 2; read again: page load only\n\n## Done when\n- The button shows.\n- A test clicks "Start" and sees the first step.\n\n## Chain\n- the plan batch: conveyor.sh plan start -> the stepper shows the batch\'s first step.'
  # PFB3N: PFB3 with no `Mockup lines:` line, its Data bullet in the form of a body with no mockup (filing_data.py).
  PFB3N=${PFB3/$'Mockup lines: M1-5\n\n'/} PFB3N=${PFB3N/' (M1-M5)'/} PFB3N=${PFB3N/'; read again: page load only'/}
}
# A good plan and its batch: the plan $T/$CASE/plan.md (three items), the mockup $T/$CASE/ui.html (a button on line 3),
# and the bodies PFB1, PFB2, PFB3 and PFB3N.
pf_bodies() {
  printf '%s\n' '# Plan' 'Approved mockup: ui.html' '' '## Work items' '' '- Umbrella of the plan stepper.' '- Store the plan batch.' '- Draw the start button.' > "$T/$CASE/plan.md"
  printf '%s\n' '<html>' '<body>' '<button>Start</button>' '<p>a plan</p>' '</body></html>' > "$T/$CASE/ui.html"
  pf_vars
}
# <body 2> <body 3> [<jq filter>]: write b2, b3 and batch.json in $T/$CASE without touching the plan's stored state.
pf_batch_write() {
  # The bodies go to jq by file: one argument over 128 KiB (a long body) is refused by Linux.
  printf '%s' "$1" > "$T/$CASE/b2" && printf '%s' "$2" > "$T/$CASE/b3" || fail "the bodies could not be written"
  jq -nc --arg b1 "$PFB1" --rawfile b2 "$T/$CASE/b2" --rawfile b3 "$T/$CASE/b3" '{plan: "plan", mockup: "ui", issues: [{title: "Plan stepper", body: $b1},
    {title: "Plan batch store", body: $b2}, {title: "Start button", body: $b3}]} | '"${3:-.}" > "$T/$CASE/batch.json" \
    || fail "the batch could not be written"
}
# [--id <id>] <decision|mockup> <name> <file>...: store one or more artifacts of <id> (PFID by default) through fx_in
# and the engine's real prvartifact().
pf_put() {
  # shellcheck disable=SC2016 # expanded in fx_in
  local id=${PFID:-} cmd='. "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" && . "$HERE/commands/plan-file.sh"' q
  if [ "${1:-}" = --id ]; then
    [ $# -ge 2 ] || fail "pf_put takes [--id <id>] <kind> <name> <file>..."
    id=$2; shift 2
  fi
  [ -n "$id" ] && [ $# -ge 3 ] && [ $(( $# % 3 )) -eq 0 ] || fail "pf_put takes [--id <id>] <kind> <name> <file>..."
  while [ $# -ge 3 ]; do
    printf -v q ' && prvartifact %q %q %q %q' "$id" "$1" "$2" "$3"
    cmd+=$q
    shift 3
  done
  fx_in "$cmd"
  [ "$RC" = 0 ] || fail "plan artifacts for $id could not be stored (exit $RC): $(cat "$T/$CASE/run.out")"
}
# <body 2> <body 3> [<jq filter>]: write and store PFID's decision batch through the engine's real prvartifact()
# without rewriting review round 1 (use when the case does not assert .saved.review; prvgate() checks only open P0s).
pf_batch_put() {
  pf_batch_write "$@"
  pf_put decision batch "$T/$CASE/batch.json"
}
# <body 2> <body 3> [<jq filter>]: the plan's batch, @1 with PFB1, given to the filter (each value it makes written, a
# line each), stored as its decision batch, then a review round of the plan as it is now (pf_round).
pf_batch() {
  pf_batch_put "$@"
  pf_round '[]'
}
# Prints the plan's items with no mockup named.
pf_plain_text() {
  printf '%s\n' '# Plan' '' '## Work items' '' '- Umbrella of the plan stepper.' '- Store the plan batch.' '- Draw the start button.'
}
# The decision plain: pf_plain_text, for a batch with no mockup (pf_batch's filter 'del(.mockup) | .plan = "plain"').
pf_plain() {
  pf_plain_text > "$T/$CASE/plain.md"
  loop plan artifact "$PFID" decision plain "$T/$CASE/plain.md" > /dev/null || fail "the plain plan could not be stored"
}
# <findings json>: review round 1 of the plan, done, of its planRev and artifacts now (its key from the engine's own
# prvmanifest()), with those findings.
pf_round() {
  local d=$ST/plans/$PFID m rc=0 err
  m=$( HERE=$SRC && . "$SRC/lib/planspec.sh" && . "$SRC/lib/planreview.sh" && m=$(prvmanifest "$d/artifacts") && p_sha256 <<<"$m" ) 2> "$T/$CASE/pf-round.err" || rc=$?
  if [ "$rc" != 0 ] || ! [[ $m =~ ^[0-9a-f]{64}$ ]]; then
    err=$(cat "$T/$CASE/pf-round.err" 2>/dev/null); rm -f "$T/$CASE/pf-round.err"
    fail "the artifacts' manifest could not be read: $m $err"
  fi
  rm -f "$T/$CASE/pf-round.err"
  local tmp=$d/reviews/1/round.json.$BASHPID
  mkdir -p "$d/reviews/1" && chmod 700 "$d/reviews" "$d/reviews/1" \
    && jq -cn --slurpfile p "$d/plan.json" --arg m "$m" --argjson f "$1" \
      '{round: 1, key: {commitSha: "x", planRev: $p[0].planRev, artifactManifestSha: $m}, state: "done", pid: null, pstart: null, stale: false, staleWhy: null,
        reason: null, seats: [{seat: 1, role: "reviewer", status: "ok"}], consensus: {of: 1, ok: 1, failed: 0}, findings: $f}' \
      > "$tmp" && chmod 600 "$tmp" \
    && mv -f "$tmp" "$d/reviews/1/round.json" \
    || { rm -f "$tmp"; fail "the round could not be written"; }
}
# [--id <id>] ([--mockup <name> <file>] <label> <exit> <batch-file> [<want>...] --)...: in one fx_in engine load, store
# each optional mockup and each batch with prvartifact(), run pfpreflight() in a subshell, require its exact exit code
# and every fixed-string <want>, and verify nothing was written to GitHub or kept in filing/.
pf_preflight_batches() {
  local id=${PFID:-} label exit_code file w q batches=0
  local -a wants=()
  # shellcheck disable=SC2016 # expanded in fx_in
  local cmd='. "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" && . "$HERE/commands/plan-file.sh" || exit 9
_pf_mk() {
  local id=$1 name=$2 file=$3 out
  out=$(prvartifact "$id" mockup "$name" "$file" 2>&1) || { echo "mockup [$name]: could not store ($file): $out"; return 1; }
}
_pf_chk() {
  local id=$1 label=$2 want=$3 file=$4 out rc=0 w
  shift 4
  out=$(prvartifact "$id" decision batch "$file" 2>&1) || { echo "batch [$label]: could not store ($file): $out"; return 1; }
  out=$( ( pfpreflight "$id" ) 2>&1 ) || rc=$?
  if [ "$rc" != "$want" ]; then
    echo "batch [$label]: expected exit $want, got $rc: $out"
    return 1
  fi
  for w in "$@"; do
    if ! grep -qF -- "$w" <<<"$out"; then
      echo "batch [$label]: missing expected text: $w"
      echo "output: $out"
      return 1
    fi
  done
  [ ! -e "$STUB/filed" ] && [ ! -e "$STUB/subs" ] && [ ! -e "$PLANS/$id/filing" ] \
    || { echo "batch [$label]: wrote to GitHub or kept a filing: $(cat "$STUB/filed" "$STUB/subs" 2>/dev/null)"; return 1; }
}'
  if [ "${1:-}" = --id ]; then
    [ $# -ge 2 ] || fail "pf_preflight_batches takes [--id <id>] ([--mockup <name> <file>] <label> <exit> <batch-file> [<want>...] --)..."
    id=$2; shift 2
  fi
  [ -n "$id" ] || fail "pf_preflight_batches needs a plan id (PFID or --id <id>)"
  while [ $# -gt 0 ]; do
    if [ "$1" = --mockup ]; then
      [ $# -ge 4 ] && [ -n "$2" ] && [ -f "$3" ] \
        || fail "pf_preflight_batches: --mockup takes <name> <existing file> before a batch"
      printf -v q '\n_pf_mk %q %q %q || exit 1' "$id" "$2" "$3"
      cmd+=$q
      shift 3
      continue
    fi
    [ $# -ge 4 ] || fail "pf_preflight_batches: batch needs <label> <exit> <batch-file> [<want>...] --"
    label=$1; exit_code=$2; file=$3; shift 3
    [ -n "$label" ] || fail "pf_preflight_batches: batch label cannot be empty"
    [[ $exit_code =~ ^[0-9]+$ ]] || fail "pf_preflight_batches: batch [$label]: exit code must be a non-negative integer, got '$exit_code'"
    [ -f "$file" ] || fail "pf_preflight_batches: batch [$label]: missing batch file $file"
    wants=()
    while [ $# -gt 0 ] && [ "$1" != -- ]; do
      [ -n "$1" ] || fail "pf_preflight_batches: batch [$label]: expected text cannot be empty"
      wants+=("$1")
      shift
    done
    [ "${1:-}" = -- ] || fail "pf_preflight_batches: batch [$label]: missing closing --"
    shift
    printf -v q '\n_pf_chk %q %q %q %q' "$id" "$label" "$exit_code" "$file"
    cmd+=$q
    for w in "${wants[@]}"; do
      printf -v q ' %q' "$w"
      cmd+=$q
    done
    cmd+=' || exit 1'
    batches=$((batches + 1))
  done
  [ "$batches" -gt 0 ] || fail "pf_preflight_batches needs at least one batch"
  fx_in "$cmd"
  [ "$RC" = 0 ] || fail "preflight check failed (exit $RC): $(cat "$T/$CASE/run.out")"
}
# <exit> <out file> <command...>: run command capturing combined output and require the exact exit code.
pf_exit() {
  local want=$1 out=$2 rc=0
  shift 2
  "$@" > "$out" 2>&1 || rc=$?
  if [ "$rc" != "$want" ]; then
    printf '\n[expected exit %s, got %s]\n' "$want" "$rc" >> "$out"
    return 1
  fi
}
# <why>: the case fails when anything was written to GitHub (an issue filed, a part attached) or a filing was kept.
pf_nowrite() {
  [ ! -e "$STUB/filed" ] && [ ! -e "$STUB/subs" ] && [ ! -e "$ST/plans/$PFID/filing" ] || fail "$1 wrote to GitHub or kept a filing: $(cat "$STUB/filed" "$STUB/subs" 2>/dev/null)"
}
pf_journal() { jq -c "$1" "$ST/plans/$PFID/filing/journal.json" 2>/dev/null; } # <jq filter>: of the filing journal
# (<label> <commands> --)...: in one fx_in engine load, snapshot $R and $STUB once, then run each row in a subshell on
# its own copy ($ROW) with MAIN/ST/STUB/CALLED and every mutable scalar $ST-derived global repointed to that copy.
# Runs every row and fails naming each failing row's label and output.
pf_stage_rows() {
  local label code q rows=0
  local -a vars=(PFID PFB1 PFB2 PFB3 PFB3N)
  # shellcheck disable=SC2016 # expanded in fx_in
  local cmd='. "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" && . "$HERE/commands/plan-file.sh" || exit 9
_pf_rebind() {
  local _nm=$1 _ns=$2 _nc=$3 _os=$4 _new_st=$1/conveyor/state _v _val _decl
  export MAIN=$_nm CONVEYOR_MAIN=$_nm CALLED=$_nm STUB=$_ns CARDS=$_nc CONVEYOR_CARDS=$_nc
  PACK=$_nm/.conveyor/project.json ST=$_new_st
  CTL_K=() NAMED_CTL=""
  for _v in $(compgen -v); do
    case $_v in
      _nm|_ns|_nc|_os|_new_st|_v|_val|_decl|MAIN|CONVEYOR_MAIN|CALLED|STUB|CARDS|CONVEYOR_CARDS|PACK|ST) continue ;;
    esac
    _decl=$(declare -p "$_v" 2>/dev/null) || continue
    case $_decl in
      "declare -"[rAa]*|"declare -"[[:alpha:]]*"r"*|"declare -n"*) continue ;;
      "declare -- "*|"declare -x "*) ;;
      *) continue ;;
    esac
    _val=${!_v}
    case $_val in
      "$_os"|"$_os"/*) printf -v "$_v" "%s" "$_new_st${_val#"$_os"}" ;;
    esac
  done
}
_pf_base=$T/$CASE/rows-base _pf_orig_main=$MAIN _pf_orig_st=$ST _pf_fail=0
[ "$_pf_orig_st" = "$_pf_orig_main/conveyor/state" ] || { echo "pf_stage_rows: unexpected state dir $_pf_orig_st"; exit 9; }
[ ! -e "$_pf_base" ] || { chmod -R u+w "$_pf_base" && rm -rf "$_pf_base"; } || exit 9
mkdir -p "$_pf_base" && cp -a "$R" "$_pf_base/main" && cp -a "$STUB" "$_pf_base/stub" || exit 9
_pf_row() {
  local _i=$1 _label=$2 _code=$3 _out _rc=0 _row
  _row=$_pf_base/r$_i
  _out=$( (
    mkdir -p "$_row" && cp -a "$_pf_base/main" "$_row/main" && cp -a "$_pf_base/stub" "$_row/stub" || exit 9
    ROW=$_row
    _pf_rebind "$_row/main" "$_row/stub" "$_row/cards" "$_pf_orig_st" || exit 9
    cd "$MAIN" || exit 9
    eval "$_code"
  ) 2>&1 ) || _rc=$?
  if [ "$_rc" != 0 ]; then
    printf "row [%s]: exit %s: %s\n" "$_label" "$_rc" "$_out"
    _pf_fail=1
  fi
}'
  for q in "${vars[@]}"; do
    [ -z "${!q+x}" ] || { printf -v label '\n%s=%q' "$q" "${!q}"; cmd+=$label; }
  done
  while [ $# -gt 0 ]; do
    [ $# -ge 3 ] || fail "pf_stage_rows: row needs <label> <commands> --"
    label=$1; code=$2
    [ -n "$label" ] || fail "pf_stage_rows: row label cannot be empty"
    [ -n "$code" ] || fail "pf_stage_rows: row [$label]: commands cannot be empty"
    [ "$3" = -- ] || fail "pf_stage_rows: row [$label]: missing closing --"
    shift 3
    rows=$((rows + 1))
    printf -v q '\n_pf_row %q %q %q' "$rows" "$label" "$code"
    cmd+=$q
  done
  [ "$rows" -gt 0 ] || fail "pf_stage_rows needs at least one row"
  cmd+=$'\n[ "$_pf_fail" = 0 ]'
  fx_in "$cmd"
  [ "$RC" = 0 ] || fail "stage row check failed (exit $RC): $(cat "$T/$CASE/run.out")"
}
