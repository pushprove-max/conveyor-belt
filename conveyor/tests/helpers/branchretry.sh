# SPDX-License-Identifier: Apache-2.0
# Case helpers of branchretry.test.sh: its blocked land-branch card (brsetup), the next card of it (brnext,
# brnext_in, brretrynext), in-shell retry/decide (brretry_in, brdecide_in), private-index Git plumbing (brcommit,
# brpatch, bramend), and entry helpers (brlater, brbody, broldentry).
# shellcheck disable=SC2034 # the names set here are read by the case files that source this file

# brretry_in <card> [fresh]: runs locked retry() in an already-loaded engine shell (fx_in) with owner RETRYBY/RETRYREC.
brretry_in() { RETRYBY=owner RETRYREC=owner locked retry "$@"; }

# brdecide_in <card> <decision>: loads lib/testcardact.sh if needed and runs decideanswer() + carddecide() as
# commands/testaction.sh does, inside an already-loaded engine shell (fx_in).
brdecide_in() {
  declare -F carddecide >/dev/null || . "$SRC/lib/testcardact.sh" || return 1
  local r; decideanswer "$@"; r=$?; [ "$r" = 3 ] || return "$r"; carddecide "$@"
}

# brcommit <branch> <parent> <path> <text> [message]: creates or updates refs/heads/<branch> with one commit on
# <parent> setting <path> (mode 100644) to <text> plus a trailing newline, using a private Git index (no worktree).
brcommit() {
  local br=$1 par=$2 path=$3 txt=$4 msg=${5:-fix(tooling): $1 change} idx=$T/$CASE/.br.idx p blob tree c rc
  rm -f "$idx"
  p=$(git -C "$R" rev-parse --verify "${par}^{commit}") \
    && blob=$(printf '%s\n' "$txt" | git -C "$R" hash-object -w --stdin) \
    && GIT_INDEX_FILE=$idx git -C "$R" read-tree "$p" \
    && GIT_INDEX_FILE=$idx git -C "$R" update-index --add --cacheinfo "100644,$blob,$path" \
    && tree=$(GIT_INDEX_FILE=$idx git -C "$R" write-tree) \
    && c=$(printf '%s\n' "$msg" | git -C "$R" commit-tree "$tree" -p "$p") \
    && git -C "$R" update-ref "refs/heads/$br" "$c"
  rc=$?; rm -f "$idx"; return "$rc"
}

# brpatch <path> <text> <out>: writes the binary git diff against main for setting <path> (mode 100644) to <text>\n,
# using a private Git index (no worktree or scratch branch).
brpatch() {
  local idx=$T/$CASE/.br.idx blob tree rc
  rm -f "$idx"
  blob=$(printf '%s\n' "$2" | git -C "$R" hash-object -w --stdin) \
    && GIT_INDEX_FILE=$idx git -C "$R" read-tree main \
    && GIT_INDEX_FILE=$idx git -C "$R" update-index --add --cacheinfo "100644,$blob,$1" \
    && tree=$(GIT_INDEX_FILE=$idx git -C "$R" write-tree) \
    && git -C "$R" diff --binary main "$tree" > "$3"
  rc=$?; rm -f "$idx"; return "$rc"
}

# bramend <branch> <message>: rewrites the tip commit of <branch> with <message>, preserving its tree and parent.
bramend() {
  local p tree c
  p=$(git -C "$R" rev-parse --verify "refs/heads/$1^") \
    && tree=$(git -C "$R" rev-parse --verify "refs/heads/$1^{tree}") \
    && c=$(printf '%s\n' "$2" | git -C "$R" commit-tree "$tree" -p "$p") \
    && git -C "$R" update-ref "refs/heads/$1" "$c"
}

# _brmake <folder>: builds one cached brsetup fixture in <folder> from BR_MODE, BR_BR, BR_EXTRA, BR_BASE and BR_MSG
# using real landbranch(), tcadd(), line()/append() and (for retried/decided) brretry_in/brdecide_in. Leaves origin as ../origin.
_brmake() {
  ( CASE=${1#"$T/"} XDG_CONFIG_HOME=$T/config
    local b=$BR_BR
    if [ -n "${BR_BASE:-}" ]; then
      export R=$T/$CASE/main STUB=$T/$CASE/stub ST=$T/$CASE/main/conveyor/state
      mkdir -p "$T/$CASE" && cp -a "$FIXTURE.$BR_BASE/." "$T/$CASE/" || fail "the base brsetup fixture $BR_BASE could not be copied"
      caseown; PATH=$STUB:$PATH
      IFS='|' read -r BRC _ < "$T/$CASE/br.meta" || fail "the metadata of base fixture $BR_BASE could not be read"
      if [ "$BR_EXTRA" = retried ]; then
        fx_in 'brretry_in "'"$BRC"'"'
        [ "$RC" = 0 ] || fail "retry $BRC of the blocked land-branch card failed: $(cat "$T/$CASE/run.out")"
      elif [ "$BR_EXTRA" = decided ]; then
        fx_in 'CONVEYOR_NOW=1764470580 brdecide_in "'"$BRC"'" "Keep the kept patch."'
        [ "$RC" = 0 ] || fail "decide $BRC failed: $(cat "$T/$CASE/run.out")"
      fi
      rm -f "$T/$CASE/run.out"
      ckpt_end
      exit 0
    fi
    setup "[$(issue 7 2026-01-01 area:billing)]"
    if [ "$BR_MODE" = drift ]; then
      printf 'a\nb\nc\n' > "$R/s.txt" && git -C "$R" add s.txt && git -C "$R" commit -qm 'test: s.txt' \
        && brcommit "$b" main s.txt $'a\nb\nC' \
        && printf 'A\nb\nc\n' > "$R/s.txt" && git -C "$R" commit -qam 'test: main changes line 1' \
        || fail "the drifted branch $b could not be made"
    elif [ "$b" != part ]; then
      brcommit "$b" main s.txt tip "${BR_MSG:-}" || fail "branch $b could not be made"
    fi
    if [ "$BR_MODE" = keep ]; then
      brpatch s.txt kept "$T/$CASE/kept.patch" || fail "the kept patch could not be made"
    fi
    # shellcheck disable=SC2016 # expanded in fx_in's shell
    fx_in 'b="'"$b"'"; brc=""
      if [ "$b" = part ]; then
        tcadd "" "A part" "Body." "" "Split part of #7" "[]" 7 > /dev/null || exit 1
        b=$(jq -r ".cards[-1].id" "$ST/testactions/cards.json")
        [[ $b == c*-0 ]] || { echo "the split part was not added: $b"; exit 1; }
        brcommit "$b" main s.txt tip "${BR_MSG:-}" || exit 1
      fi
      card() { brc=$1; local k=""
        if [ -s "$T/$CASE/kept.patch" ]; then k=kept/$1; mkdir -p "$ST/$k" && cp "$T/$CASE/kept.patch" "$ST/$k/$1.patch" || return 1; fi
        append "$(line "$1" "$2" blocked fail "$(jq -cn --arg k "$k" "{reason: \"the review found a fault\", kept: \$k}")")"; }
      landbranch "$b" || :
      [[ $brc == c*-0 ]] || exit 2
      if [ "$BR_EXTRA" = reviews ]; then
        append "$(line "$brc" 0 review NO-GO "{}")" && append "$(line "$brc" 0 review NO-GO "{\"rollout\": [{\"action\": \"drop the old table\", \"fails\": \"old table stays\", \"place\": \"s.txt:1\"}]}")" || exit 3
      fi
      printf "%s|%s\n" "$brc" "$([ "'"$b"'" = part ] && echo "$b")" > "$T/$CASE/br.meta"'
    [ "$RC" = 0 ] && IFS='|' read -r BRC PART < "$T/$CASE/br.meta" \
      && [[ $BRC == c*-0 ]] && [ -n "$(st "select(.card == \"$BRC\" and .step == \"blocked\")")" ] \
      || fail "land-branch $b did not leave a blocked card of issue 0: $(cat "$T/$CASE/run.out")"
    rm -f "$T/$CASE/kept.patch" "$T/$CASE/run.out"
    ckpt_end
  )
}

# _brfrom <template key>: copies a lock-serialized cached fixture into $T/$CASE and sets R, STUB, ST, PATH, BRC and PART.
_brfrom() {
  local base=${BR_BASE:-}
  if [ -n "$base" ]; then
    { flock 9 && BR_EXTRA='' BR_BASE='' template "$base" _brmake 9>&-; } 9>"$FIXTURE.$base.lock" \
      || fail "the base brsetup fixture $base could not be made"
  fi
  { flock 9 && template "$1" _brmake 9>&-; } 9>"$FIXTURE.$1.lock" || fail "the brsetup fixture $1 could not be made"
  export R=$T/$CASE/main STUB=$T/$CASE/stub ST
  mkdir -p "$T/$CASE" && cp -a "$FIXTURE.$1/." "$T/$CASE/" || fail "the brsetup fixture $1 could not be copied"
  caseown
  casestate
  PATH=$STUB:$PATH
  IFS='|' read -r BRC PART < "$T/$CASE/br.meta" || fail "the metadata of brsetup fixture $1 could not be read"
}

# brsetup [keep | drift] [branch, lb if none] [reviews | retried | decided]: the branch (s.txt "tip") landed by
# land-branch, its card (BRC) blocked by a card() stand-in, as card() blocks it. With keep, the card kept a patch whose
# s.txt says "kept", not the tip's "tip". With drift, main's s.txt is "a b c" (a line each), the branch changes line 3
# to "C" and main then changes line 1 to "A". With part, a split part of #7 (PART) is added and landed by that id.
# Cached per parameter tuple (and BRMSG) via template(); retried/decided layer on top of their base template.
brsetup() {
  local m=${1:-} b=${2:-lb} x=${3:-} base k ck
  base="br_${m:-plain}_${b//[^A-Za-z0-9_]/_}"
  if [ -n "${BRMSG:-}" ]; then ck=$(printf '%s' "$BRMSG" | cksum); base=${base}_${ck%% *}; fi
  k=$base${x:+_$x}
  case $x in
    retried | decided) BR_MODE=$m BR_BR=$b BR_EXTRA=$x BR_BASE=$base BR_MSG=${BRMSG:-} _brfrom "$k" ;;
    *) BR_MODE=$m BR_BR=$b BR_EXTRA=$x BR_BASE='' BR_MSG=${BRMSG:-} _brfrom "$k" ;;
  esac
}

# brnext_in: the body of brnext(), run inside an already-loaded engine shell (fx_in). Sets c, note, mode, from, rounds,
# pro and lbl and prints the 5 lines (card id, mode/from/s.txt, rounds/rollout, note, labels). A second call in the
# same case reuses $T/$CASE/wt after resetting to refs/heads/$BRANCH, cleaning untracked/ignored files and clearing
# all $wt.* sidecars.
brnext_in() {
  local n _
  read -r c n _ <<<"$(locked pick "" "" "[]")" && [ "$n" = 0 ] || { echo "pick took ${c:-nothing}"; return 3; }
  echo "$c"; br="" wt=$T/$CASE/wt vrule=on heldto="" inh="" mode="" from="" note="" fin="" rounds=0 pro="[]" lbl="" # fin: card() declares it (lib/card.sh), and resumeplan() reads it in each mode of a card with a kept patch
  rm -rf "$wt".*
  if [ -e "$wt/.git" ]; then
    git -C "$wt" reset -q --hard "refs/heads/$BRANCH" && git -C "$wt" clean -fdx -q || return 5
  else
    git worktree add -q --detach "$wt" "refs/heads/$BRANCH" || return 5
  fi
  issue=$(cardissueof "$c" "$n" "$br" "") && lbl=$(jq -c .labels <<<"$issue") && resumeplan || return 4
  echo "$mode $from $(git -C "$wt" show :s.txt 2>&1 | paste -sd " " -)"; echo "rounds $rounds rollout $pro"; echo "note $note"; echo "labels $lbl"
}

# brnext: runs brnext_in in fx_in and fails if pick or resumeplan fails.
brnext() {
  fx_in 'brnext_in || exit $?'
  [ "$RC" = 0 ] || fail "the next card of $BRC could not be picked or resumed (exit $RC): $(cat "$T/$CASE/run.out")"
}

# brretrynext <card>: runs brretry_in then brnext_in in one fx_in call, keeping retry's output in r.out.
brretrynext() {
  fx_in 'brretry_in "'"$1"'" > "$T/$CASE/r.out" 2>&1 || { cat "$T/$CASE/r.out"; exit 11; }
    brnext_in || exit $?'
}

# brlater: after BRC blocked with its kept patch, branch lb gains a commit whose message says `Depends on: #9`, which
# the kept patch does not hold.
brlater() {
  brcommit lb lb m.txt more $'fix(tooling): lb more\n\nDepends on: #9' || fail "branch lb's later commit could not be made"
}

# brbody <card>: the body of the entry of the record of the cards with no GitHub issue that <card> joined.
brbody() { jq -r --arg c "$1" '.cards[] | select(.card == $c) | .body' "$ST/testactions/cards.json"; }

# broldentry <card>: rewrites <card>'s entry body to the older engine's shape (decision under the commit message's
# `## Owner decisions` heading with no scope line).
broldentry() {
  jq --arg c "$1" '.cards |= map(if .card == $c then .body = "fix(tooling): lb change\n\n## Owner decisions\nDepends on: #9\n\n### The owner'"'"'s decision of 2025-11-30T02:43:00Z\n\n> Keep the kept patch.\n" else . end)' \
    "$ST/testactions/cards.json" > "$T/$CASE/cards.json" && mv "$T/$CASE/cards.json" "$ST/testactions/cards.json" \
    || fail "the older entry could not be written"
}
