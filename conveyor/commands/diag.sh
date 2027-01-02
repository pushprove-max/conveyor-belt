# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh diag <card id | issue> [--full]`: one card's state in one call, read-only, for a check over ssh
# (`foreman.sh ask <repo> diag ...`) in place of many reads of the records, the cards folder and the kept folder. An
# issue number names the cards of that issue (a `cards:` line, oldest first) and the newest one's state. The state is
# its `card:` line, its `steps:` (each record line but the start lines), `live:` (its worktree's live record, process,
# context and change, while the worktree is there), `review:` (its last review and Done-when check) and `failure:`
# (when it blocked or its last step failed: why, its kept folder and the end of its newest error or test log). With no
# --full the output is DIAGCAP bytes at most: the log's lines go first, then the older steps (diagcap()). It writes
# nothing: git runs with --no-optional-locks, so not even the worktree's index is refreshed. Sourced by conveyor.sh.
. "$HERE/lib/prompts.sh" || exit 1
. "$HERE/lib/control.sh" || exit 1 # CARDIDRE
. "$HERE/lib/donewhen.sh" || exit 1 # cardlines(), cardrecords() (lib/dwopen.sh) and dwdetail()
. "$HERE/lib/lane.sh" || exit 1 # RETRYTAGS, which cardrecords() reads
. "$HERE/lib/session.sh" || exit 1 # testlogs()
DIAGCAP=2500
DIAGUSAGE='usage: conveyor.sh diag <card id | issue> [--full]'
DIAG_HEAD=() DIAG_STEPS=() DIAG_MID=() DIAG_FAIL=() DIAG_TAIL=() DIAG_FULL=0

# The ids of the cards of issue <n>, oldest first (an id starts with its time, c<YYYYMMDD>T<HHMMSS>): of its live and
# given-back lines and of the ended list (archived cards), as ownerblock() (commands/retry.sh) reads an issue.
diagcards() { # <issue>
  local l
  l=$({ stdb ask issue cards "$1" && stdb ask issue retried "$1" && endedrecs; } 2>/dev/null) || return 1
  jq -rR --argjson n "$1" 'fromjson? | objects | select(.issue == $n) | .card | strings' <<<"$l" | LC_ALL=C sort -u
}

# The `card:` and `steps:` parts of card <card> from its record lines <records> (a JSON array, oldest first).
diaghead() { # <card> <records>
  local b='' u
  [ ! -e "$CARDS/$1/.git" ] || b=$(git --no-optional-locks -C "$CARDS/$1" rev-parse --short=12 HEAD 2>/dev/null) || b=''
  [ -n "$b" ] || { IFS= read -r b < "$ST/kept/$1/$1.base" && [[ $b =~ ^[0-9a-f]{7,40}$ ]] && b=${b:0:12}; } 2>/dev/null || b=''
  # With no worktree and no kept base (a landed card), the base its picked line records (lib/lane.sh).
  [ -n "$b" ] || b=$(jq -r '[.[] | .base | strings | select(test("^[0-9a-f]{7,40}$"))] | last // "-" | .[0:12]' <<<"$2") || b='-'
  u=$(jq -c '.[]' <<<"$2" | pyview steps 2>/dev/null | stepsusd) || u=null
  [[ $u =~ ^[0-9.e+-]+$ ]] || u=null
  # A step's seconds: its sec, else (a blocked line) those of the session it says failed (spent, block() in lib/push.sh).
  DIAG_HEAD+=("$(jq -r --arg b "$b" --argjson u "$u" "$USDFMT"'def secs: (.sec | numbers) // (.spent.sec? | numbers);
    ([.[] | select(.step | IN("landed", "closed", "blocked"))] | last) as $e
    | (if $e == null then "active" elif $e.step == "landed" then "landed" elif $e.step == "closed" then "shut"
       elif ($e.retriedAt | type) == "string" then "retried" else "blocked" end) as $s
    | "card: \(.[0].card) issue #\(.[0].issue) state \($s) base \($b) \([.[] | secs] | add // 0)s"
      + (if $u == null then "" else " \($u | usd)" end)' <<<"$2")")
  mapfile -t DIAG_STEPS < <(jq -r 'def secs: (.sec | numbers) // (.spent.sec? | numbers); .[] | select(.step != "start")
    | "  \(.time) \(.step) \(.model // "-") \(secs // null | if . == null then "-" else "\(.)s" end) \(.result // "-")"
      + ((.reason | strings | select(. != "") | ": " + (gsub("\\s+"; " ") | .[0:120])) // "")' <<<"$2")
}

# The `live:` part of card <card>, while its worktree is in the cards folder: its live record's step, action and time,
# its process (the worktree line's pid, and whether it still runs), the context of its last session (<card>.claudelast,
# lib/claudelast.sh) and its change against its base, 10 lines at most (the files, then the sum).
diaglive() { # <card> <records>
  local w=$CARDS/$1 l pid='' st='' d=()
  [ -d "$w" ] || return 0
  if [ -e "$w.live" ] || [ -L "$w.live" ]; then
    l=$(jq -r '"live: step \(.step // "-") at \(.at // "-") action \(.action // "-" | tostring | gsub("\\s+"; " ") | .[0:160])"' "$w.live" 2>/dev/null) || l=''
    if [ ! -e "$w.live" ] && [ ! -L "$w.live" ]; then
      l='live: no live record (no step runs now)'
    elif [ -z "$l" ]; then
      l='live: live record could not be read (running step unknown)'
    fi
  else
    l='live: no live record (no step runs now)'
  fi
  DIAG_MID+=("$l")
  IFS=$'\t' read -r pid st < <(jq -r '[.[] | select(.step == "worktree" and (.pid | type) == "number")] | last | select(.) | "\(.pid)\t\(.started // "")"' <<<"$2") || :
  if [ -n "$pid" ]; then if p_alive "$pid" "$st"; then DIAG_MID+=("  pid $pid runs"); else DIAG_MID+=("  pid $pid ended"); fi; fi
  l=$(jq -r '.ctx | numbers | "  context \(.) tokens"' "$w.claudelast" 2>/dev/null) || l=''
  [ -z "$l" ] || DIAG_MID+=("$l (its last session)")
  [ -e "$w/.git" ] || return 0
  mapfile -t d < <(git --no-optional-locks -C "$w" diff --stat HEAD 2>/dev/null)
  [ ${#d[@]} -le 10 ] || d=("${d[@]:0:9}" "${d[-1]}")
  if [ ${#d[@]} = 0 ]; then DIAG_MID+=("  change: none to tracked files"); else DIAG_MID+=("  change:" "${d[@]/#/  }"); fi
}

# The `review:` part of card <card>: its last review line's verdict and finding counts, and its last Done-when check
# (dwdetail(), lib/donewhen.sh): how many items the builder said met and the review holds, and those it does not.
diagreview() { # <card> <records>
  local r d
  r=$(jq -r '[.[] | select(.step == "review")] | last | select(.) | (.counts // {}) as $c
    | "review: \(.result // "-") at \(.time) P0 \($c.P0 // "-") P1 \($c.P1 // "-") P2 \($c.P2 // "-") P3 \($c.P3 // "-")"' <<<"$2")
  [ -n "$r" ] || return 0
  DIAG_MID+=("$r")
  # From the card's lines with the archive's (an archived card's check is there); a builder's line read as the engine
  # reads it (DWLINE, lib/dwwhy.sh).
  d=$(jq -c '.[]' <<<"$2" | dwdetailof "$1" 2>/dev/null | jq -r "$DWLINE"'.items | select(length > 0)
    | "  done-when: the builder says \(map(select([.builder | strings | dwline | .k | ascii_downcase] == ["met"])) | length) of \(length) met, the review holds \(map(select(.reviewer == "holds")) | length)"
      + (map(select(.reviewer != "holds") | "D\(.n)") | if . == [] then "" else "; not held: " + join(" ") end)' 2>/dev/null) || d=''
  [ -z "$d" ] || DIAG_MID+=("$d")
}

# The `failure:` part of card <card>, when its last end line is a block or its last step line failed: why, its kept
# folder (the blocked line's kept, else kept/<card>) and the files in it, and the last 15 lines of the newest of its
# error and test logs (<card>.err, <card>.test and the files of <card>.testlog beside its worktree, the kept folder's
# .err, .test and .log and the files of its .testlog folders).
diagfail() { # <card> <records>
  local why k f n=() l x
  IFS=$'\t' read -r why k < <(jq -r '([.[] | select(.step != "start")] | last) as $l
    | ([.[] | select(.step | IN("landed", "closed", "blocked"))] | last) as $e
    | def one: gsub("\\s+"; " ") | .[0:400];
    if $e.step == "blocked" then "failure: \($e.reason // "" | one)\t\($e.kept // "" | tostring)"
    elif ($l.result | IN("fail", "failed", "blocked")) then "failure: \($l.step) \($l.result): \($l.reason // "" | one)\t" else empty end' <<<"$2") || return 0
  [ -n "$why" ] || return 0
  DIAG_FAIL+=("$why")
  [[ $k =~ ^kept/[A-Za-z0-9._-]+$ ]] || k=kept/$1
  if [ -d "$ST/$k" ]; then
    for f in "$ST/$k"/*; do [ ! -e "$f" ] || n+=("${f##*/}"); done
    x="${n[*]}"; DIAG_FAIL+=("  kept: $k: ${x:0:400}")
  else DIAG_FAIL+=("  kept: none"); fi
  # A .testlog is a folder: the runners' log files in it (testlogs(), lib/session.sh) are the candidates.
  l=("$CARDS/$1.err" "$CARDS/$1.test" "$ST/$k"/*.err "$ST/$k"/*.test "$ST/$k"/*.log)
  for x in "$CARDS/$1" "$ST/$k"/*.testlog; do mapfile -t -O "${#l[@]}" l < <(testlogs "${x%.testlog}"); done
  # Nanoseconds: a .test written later in the same second as a runner log is the newer one.
  f=$(for x in "${l[@]}"; do [ ! -f "$x" ] || printf '%s %s\n' "$(p_mtimens "$x")" "$x"; done | sort -n | tail -n 1)
  f=${f#* }; [ -n "$f" ] && [ -f "$f" ] || return 0
  x=${f#"$ST/"}; [ "$x" != "$f" ] || x=${f##*/}
  DIAG_FAIL+=("  tail of $x:")
  # With no --full each line is cut at 300 bytes, as the cap drops these lines first.
  if [ "$DIAG_FULL" = 1 ]; then mapfile -t DIAG_TAIL < <(tail -n 15 -- "$f" | sed 's/^/    /')
  else mapfile -t DIAG_TAIL < <(tail -n 15 -- "$f" | cut -c1-300 | sed 's/^/    /'); fi
}

diagjoin() {
  printf '%s\n' "${DIAG_HEAD[@]}"
  if [ ${#DIAG_STEPS[@]} = 0 ]; then echo 'steps: none'; else echo 'steps:'; printf '%s\n' "${DIAG_STEPS[@]}"; fi
  [ ${#DIAG_MID[@]} = 0 ] || printf '%s\n' "${DIAG_MID[@]}"
  [ ${#DIAG_FAIL[@]} = 0 ] || printf '%s\n' "${DIAG_FAIL[@]}"
  [ ${#DIAG_TAIL[@]} = 0 ] || printf '%s\n' "${DIAG_TAIL[@]}"
}

# Prints the parts; with no --full (<full> 0), DIAGCAP bytes at most: the log's lines go first, oldest first, then
# the steps but the newest, oldest first; what is still too long is cut at a line's end. A last line says how many lines
# were left out and how to get them. The header, the live, review and failure lines stay while they fit.
diagcap() { # <full> <target>
  local LC_ALL=C out all max=$((DIAGCAP - 160)) n0 n1
  out=$(diagjoin)
  if [ "$1" = 1 ] || [ $((${#out} + 1)) -le "$DIAGCAP" ]; then printf '%s\n' "$out"; return 0; fi
  all=${out//[!$'\n']/}; n0=$((${#all} + 1))
  while [ ${#out} -gt "$max" ] && [ ${#DIAG_TAIL[@]} -gt 0 ]; do DIAG_TAIL=("${DIAG_TAIL[@]:1}"); out=$(diagjoin); done
  while [ ${#out} -gt "$max" ] && [ ${#DIAG_STEPS[@]} -gt 1 ]; do DIAG_STEPS=("${DIAG_STEPS[@]:1}"); out=$(diagjoin); done
  [ ${#out} -le "$max" ] || { out=${out:0:$max}; out=${out%$'\n'*}; }
  all=${out//[!$'\n']/}; n1=$((${#all} + 1))
  printf '%s\n(cut to %s characters: %s lines left out; conveyor.sh diag %s --full prints them all)\n' "$out" "$DIAGCAP" "$((n0 - n1))" "$2"
}

diag() {
  local t=${2:-} full=0 c ids
  case $#:${3:-} in 2:) ;; 3:--full) full=1 ;; *) echo "$DIAGUSAGE" >&2; return 2 ;; esac
  DIAG_FULL=$full
  if [[ $t =~ ^[1-9][0-9]{0,8}$ ]]; then
    ids=$(diagcards "$t") || { echo "conveyor: diag: the records of issue #$t could not be read" >&2; return 1; }
    [ -n "$ids" ] || { echo "conveyor: diag: issue #$t has no card in the records" >&2; return 1; }
    DIAG_HEAD+=("cards: ${ids//$'\n'/ }"); c=${ids##*$'\n'}
  elif [[ $t =~ $CARDIDRE ]]; then c=$t
  else echo "$DIAGUSAGE" >&2; return 2; fi
  local r; r=$(cardrecords "$c" | jq -cs .) || r='[]'
  [ "$r" != '[]' ] || { echo "conveyor: diag: card $c has no line in the records" >&2; return 1; }
  diaghead "$c" "$r"; diaglive "$c" "$r"; diagreview "$c" "$r"; diagfail "$c" "$r"
  diagcap "$full" "$t"
}
diag "$@"; exit
