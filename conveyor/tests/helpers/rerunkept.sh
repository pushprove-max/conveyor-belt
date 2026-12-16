# SPDX-License-Identifier: Apache-2.0
# Case helpers of rerunkept.test.sh: lock-safe template fixtures (rk_base, rk_fail1, rk_cache), a lean pure-bash
# lock-synchronized test stub (no polling), selective state-daemon routing for engine_once, and narrow unit loaders.
# shellcheck disable=SC2034 # the names set here are read by rerunkept.test.sh

# Pure-bash lock-synchronized test stub for rerunkept.test.sh: matches helpers/rerun.sh's test-cmd semantics with no
# polling (flock assigns/reads $S/n and releases the lock before $STUB/pre; per-place done/wait FIFOs under $S/lock
# preserve $STUB/ran ordering across two-slot pool runs without sleep).
rk_stub() {
  cat > "$STUB/test-cmd" <<'EOF'
L=$CONVEYOR_TEST_LOG/run.log
RR=${CONVEYOR_TEST_RERUN:-/dev/null}
_cp_rr() { [ "$RR" = /dev/null ] || [ ! -f "$RR" ] || { _rr=; IFS= read -r -d '' _rr < "$RR" || :; printf '%s' "$_rr" > "$STUB/rerun.$n"; }; }
p=
[ ! -e "$STUB/perfile" ] || { p=1; S=$CONVEYOR_TEST_LOG/stub; mkdir -p "$S"; }
case $PWD in
  */mainrun/*) n=main; _cp_rr ;;
  *)
    if [ -n "$p" ]; then
      { flock 9
        if [ ! -s "$S/n" ]; then
          n=0; [ ! -s "$STUB/n" ] || read -r n < "$STUB/n"
          n=$((n + 1)); printf '%s\n' "$n" > "$STUB/n"; printf '%s\n' "$n" > "$S/n"; _cp_rr
        else read -r n < "$S/n"; fi; } 9>>"$STUB/n.lock"
    else
      n=0; [ ! -s "$STUB/n" ] || read -r n < "$STUB/n"
      n=$((n + 1)); printf '%s\n' "$n" > "$STUB/n"; _cp_rr
    fi ;;
esac
[ ! -f "$STUB/pre" ] || . "$STUB/pre"
declare -A _cases=() _map=() _plan=() _pass=() _hasfail=() _fails=() _ok=()
_ch=()
while read -r _k _v || [ -n "$_k" ]; do [ -z "$_k" ] || _cases[$_k]=$_v; done < "$STUB/cases"
while read -r _k _v || [ -n "$_k" ]; do [ -z "$_k" ] || _map[$_k]=$_v; done < "$STUB/map"
if [ -f "$STUB/plan" ]; then
  while read -r _pn _pa _pc || [ -n "$_pn" ]; do [ -z "$_pn" ] || _plan["$_pn $_pa $_pc"]=1; done < "$STUB/plan"
fi
if [ "$RR" != /dev/null ] && [ -f "$RR" ]; then
  while IFS=$'\t' read -r _k _a _b _ || [ -n "$_k" ]; do
    case $_k in
      changed|main) _ch+=("$_k"$'\t'"$_a") ;;
      pass) _pass[$_a]=1 ;;
      fail) _hasfail[$_a]=1; [ -z "${_b:-}" ] || _fails[$_a]="${_fails[$_a]:-}${_fails[$_a]:+ }$_b" ;;
      ok) _ok["$_a:$_b"]=1 ;;
    esac
  done < "$RR"
fi
rc=0; k=0; fs="a.test b.test c.test"; of=4
if [ -n "$p" ]; then fs=$CONVEYOR_TEST_FILE; read -r -a _oa <<< "${_cases[$fs]:-}"; of=${#_oa[@]}; fi
if [ -n "$p" ] && [ "${CONVEYOR_TEST_N:-1}" -gt 1 ]; then
  _prev=$((CONVEYOR_TEST_N - 1)); _wait=0
  { flock 9; [ -e "$S/done.$_prev" ] || { mkfifo "$S/wait.$_prev"; _wait=1; }; } 9>>"$S/lock"
  [ "$_wait" = 0 ] || read -r _ < "$S/wait.$_prev" || :
fi
for f in $fs; do
  fr=; fc=; dn=; _why=()
  for _e in "${_ch[@]}"; do
    _kind=${_e%%$'\t'*}; _path=${_e#*$'\t'}; _m=${_map[$_path]:-}
    _r="main changed $_path"; [ "$_kind" = main ] || _r="the card changed $_path"
    if [ "$_path" = "$f" ] || [ "$_m" = "$f" ] || [ "$_m" = all ]; then fr=1; _why+=("$_r")
    elif [ "${_m%%:*}" = "$f" ]; then fc="${fc:+$fc }${_m#*:}"; _why+=("$_r"); fi
  done
  if [ -n "$fr" ]; then cs=${_cases[$f]:-}
  else
    cs=${_fails[$f]:-}; dn=1
    [ "$n" != main ] || [ -n "${_hasfail[$f]:-}" ] || continue
    if [ -z "$cs" ] && [ -n "${_pass[$f]:-}" ]; then [ -n "$fc" ] || continue; dn=
    elif [ -z "$cs" ]; then cs=; for _c in ${_cases[$f]:-}; do [ -n "${_ok["$f:$_c"]:-}" ] || cs="${cs:+$cs }$_c"; done; fi
    if [ -n "$fc" ]; then _want=" $cs $fc "; cs=; for _c in ${_cases[$f]:-}; do [[ $_want == *" $_c "* ]] && cs="${cs:+$cs }$_c"; done; fi
  fi
  [ "$cs" = "${_cases[$f]:-}" ] || for c in $cs; do printf 'TESTRUN case\t%s\t%s\n' "$f" "$c" >> "$L"; done
  printf '== %s\n' "$f"; printf '== %s\n' "$f" >> "$L"; r=ok
  if [ "$RR" != /dev/null ]; then [ -z "$dn" ] || _why+=("did not pass"); for _r in "${_why[@]}"; do printf 'TESTRUN why\t%s\t%s\n' "$f" "$_r" >> "$L"; done; fi
  for c in $cs; do
    k=$((k + 1)); printf '%s %s\n' "$n" "$c" >> "$STUB/ran"
    if [ -n "${_plan["$n hang $c"]:-}" ]; then
      t=$PPID; [ -z "$p" ] || while [ "${t:-1}" -gt 1 ] && [[ $(ps -o args= -p "$t") != *"timeout --kill-after=30 "* ]]; do t=$(ps -o ppid= -p "$t" | tr -d ' '); done
      kill -ALRM "$t"; sleep 30 # sleep: until timeout ends the run
    fi
    [ -z "${_plan["$n stall $c"]:-}" ] || sleep 30 # sleep: a case that hangs, ended only by the run's clock (testclock)
    if [ -n "${_plan["$n fail $c"]:-}" ]; then echo "FAIL [$c]: wrong"; r=FAIL
    elif [ -n "${_plan["$n bare $c"]:-}" ]; then echo "FAIL: wrong"; r=FAIL
    else echo "ok $c"; fi
  done
  printf -- '-- %s %s\n' "$r" "$f" >> "$L"; [ "$r" = ok ] || rc=1
done
printf 'TESTRUN cases=%s of=%s\n' "$k" "$of" >> "$L"
[ "$RR" = /dev/null ] || printf 'TESTRUN kept=%s\n' "$((of - k))" >> "$L"
if [ -n "$p" ]; then
  _wake=0; _me=${CONVEYOR_TEST_N:-1}
  { flock 9; : > "$S/done.$_me"; [ ! -p "$S/wait.$_me" ] || _wake=1; } 9>>"$S/lock"
  [ "$_wake" = 0 ] || : > "$S/wait.$_me"
fi
exit $rc
EOF
  echo '. "$STUB/test-cmd"' > "$STUB/mainrun-cmd"
}

# Relocates a built template folder: stops any engine_once shell, strips sockets/FIFOs/PIDs/locks/engine dirs,
# templatizes $STUB in project.json, and resets origin to ../origin.
rk_save() { # <template folder>
  local p pid sj sp
  for p in "$1"/engine/*/pid; do
    [ ! -f "$p" ] || { pid=$(cat "$p"); kill "$pid" 2>/dev/null || :; wait "$pid" 2>/dev/null || :; }
  done
  jsonstr sj "$STUB"; sj=${sj:1:${#sj}-2}
  { IFS= read -r -d '' sp < "$R/.conveyor/project.json" || :; [ -n "$sp" ] && [[ $sp == *"$sj"* ]]; } \
    || fail "template pack $R/.conveyor/project.json could not be templatized"
  printf '%s' "${sp//"$sj"/__STUB__}" > "$1/project.json.tmpl" && rm -f "$R/.conveyor/project.json" \
    && git -C "$R" remote set-url origin ../origin \
    && rm -rf "$1/engine" "$1/run.out" "$1/slots" "$1/cards/c7.testlog/stub" "$ST"/*.lock "$ST"/state.db* "$STUB/n.lock" \
    || fail "template $1 could not be saved"
}

# Copies lock-safe template <name> into $T/$CASE and rebinds origin, pack, visibility (caseown) and any cards/c7 worktree.
rk_copy() { # <name> <make>
  { flock 9 && template "$1" "$2" 9>&-; } 9>"$FIXTURE.$1.lock" || fail "template $1 could not be made"
  export R=$T/$CASE/main STUB=$T/$CASE/stub ST=$T/$CASE/main/conveyor/state
  mkdir -p "$T/$CASE" && cp -a "$FIXTURE.$1/main" "$FIXTURE.$1/stub" "$FIXTURE.$1/origin" "$T/$CASE/" \
    || fail "template $1 could not be copied"
  [ ! -d "$FIXTURE.$1/cards" ] || cp -a "$FIXTURE.$1/cards" "$T/$CASE/" || fail "template $1 cards could not be copied"
  local FIXTURE=$FIXTURE.$1
  caseown
  [ ! -d "$T/$CASE/cards/c7" ] || git -C "$R" worktree repair "$T/$CASE/cards/c7" 2> /dev/null \
    || fail "template $1 worktree could not be repaired"
  PATH=$STUB:$PATH
}

# Routes compatible engine_once calls through the slot's state daemon (zyg_ok + zyg_stdb), keeping caller SRC scoping.
rk_once() { # <commands>
  local CONVEYOR_STDB_SOCK
  ! zyg_ok || eval "$(zyg_stdb)"
  engine_once "$1"
}

# Wraps rerunstep (helpers/rerun.sh) with selective zyg_stdb routing so the engine shell inherits the slot's state daemon.
rk_step() { # [<testTimeout of the step's first run>]
  local CONVEYOR_STDB_SOCK
  ! zyg_ok || eval "$(zyg_stdb)"
  rerunstep "${1:-}"
}

# Base template: issue #7, failfast=off, GO reviews 1-3, pure-bash stub, per-file a/b/c.test links, live=10 (no 0.2s watch wakeups), no $STUB/pretests.
rk_base_make() (
  CASE=${1#"$T/"}
  setup "$(jq -cs . <(issue 7 2026-01-01))"
  loop control rules failfast=off > /dev/null || fail "control rules failfast=off was refused"
  for i in 1 2 3; do echo "$GO" > "$STUB/review.$i"; done
  printf '%s\n' 'a.test one two' 'b.test flaky' 'c.test three' > "$STUB/cases"
  printf '%s\n' 'a.txt a.test' 'core.txt all' 'x.txt a.test:one' > "$STUB/map"
  : > "$STUB/plan"
  rk_stub
  rerunfiles
  tune '.tunables.live = 10'
  rk_save "$1"
)

# Post-Step-1 failure checkpoint: rk_base + c7 worktree with `echo two >> a.txt` + failed Step 1 (`1 fail flaky`, `2 fail flaky`).
rk_fail1_make() (
  CASE=${1#"$T/"}
  rk_wt 'echo two >> a.txt' '1 fail flaky' '2 fail flaky'
  ! rk_step || fail "the checkpoint's first test step passed"
  rk_save "$1"
)

# Cache/unit template: setup '[]', fileCommand=true, patterns=*.test.sh, and detached worktree cards/c7 ready.
rk_cache_make() (
  CASE=${1#"$T/"}
  setup '[]'
  tune '.test.fileCommand = "true" | .tests.patterns = ["*.test.sh"]'
  git -C "$R" worktree add -q --detach "$T/$CASE/cards/c7" || fail "cache template worktree could not be made"
  rk_save "$1"
)

# Copies rk_base, restores CONVEYOR_PY_VERIFY=1, and writes per-case plan lines.
rk_use() { # [<plan line>...]
  rk_copy rk_base rk_base_make
  export CONVEYOR_PY_VERIFY=1
  if [ $# -gt 0 ]; then printf '%s\n' "$@" > "$STUB/plan"; else : > "$STUB/plan"; fi
}

# Copies rk_base, applies optional RERUNLINKS, adds detached worktree cards/c7, stages <edit>, writes plan lines.
rk_wt() { # <edit> [<plan line>...]
  local b=$1; shift
  rk_use "$@"
  [ -z "${RERUNLINKS:-}" ] || linkset "$RERUNLINKS"
  git -C "$R" worktree add -q --detach "$T/$CASE/cards/c7" || fail "the card's worktree could not be made"
  rerunedit "$b" || fail "the build's edit could not be staged"
}

# Copies post-Step-1 failure checkpoint rk_fail1, restores CONVEYOR_PY_VERIFY=1, and appends any per-case later plan lines.
rk_usefail1() { # [<later plan line>...]
  rk_copy rk_fail1 rk_fail1_make
  export CONVEYOR_PY_VERIFY=1
  [ $# = 0 ] || printf '%s\n' "$@" >> "$STUB/plan"
}

# Copies rk_cache template for rerunsince / codesame / cachehits / testsig cases.
rk_cacheuse() { rk_copy rk_cache rk_cache_make; }

# Narrow loader for rerunsince() cases: state-dir plus prompts, control, issues, testmap, testlist, testcache, and names.
rk_cacherun() { # <commands>
  ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards
    ! zyg_ok || eval "$(zyg_stdb)"
    wt=$T/$CASE/cards/c7
    . "$SRC/conveyor.sh" state-dir > /dev/null \
      && . "$HERE/lib/prompts.sh" && . "$HERE/lib/control.sh" && . "$HERE/lib/issues.sh" \
      && . "$HERE/lib/testmap.sh" && . "$HERE/lib/testlist.sh" && . "$HERE/lib/testcache.sh" \
      && names && mkdir -p "${TESTCACHE%/*}" \
      && awk '{ print "h" NR "\tc0\t" $0 }' <<<"$LASTPASS" > "$TESTCACHE" || exit 1
    eval "$1" ) > "$T/$CASE/run.out" 2>&1 \
    || fail "the engine's code could not be run: $(cat "$T/$CASE/run.out")"
}
