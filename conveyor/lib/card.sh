# SPDX-License-Identifier: Apache-2.0
# One card to its closing line (landed, closed or blocked). Every step checks its own exit and writes its own line when it
# ends; nothing waits between a line and the next step, which is how cards() names the step in progress.
# With a branch and its tip (land-branch) the card skips the build: that commit is merged into the worktree, staged
# and uncommitted, in place of a session's work. Issue 0 is a branch that names no issue: branchissue() stands in.
# Once the worktree is made and holds no stray staged change (cardtree()), the rule Split large issues checks the card's issue (splitcheck(), lib/slices.sh): an issue it splits ends its card there, closed, its slices filed, its worktree removed.
# Then the rule Pick settings records the card's group and builder choice on each of its lines from there on, and with the rule On sets the judge's seats (modelpick(), lib/modelpick.sh).
. "$HERE/lib/slices.sh" && . "$HERE/lib/willcheck.sh" || exit 1 # willcheck(), the section `# What the review will check` of the build's and the fix's prompts
. "$HERE/lib/modelpick.sh" && . "$HERE/lib/tuningdocs.sh" || exit 1 # tuningdocs.sh: the size of the card's rules and brief, for tuning (tn_briefsize())
. "$HERE/lib/lint.sh" || exit 1
. "$HERE/lib/cardland.sh" && . "$HERE/lib/decision.sh" && . "$HERE/lib/mockup.sh" && . "$HERE/lib/mutate.sh" && . "$HERE/lib/cardgit.sh" || exit 1 # cardgit.sh: the card's git calls between its steps under STUCK (cardgit(), cardhung()); decision.sh: a build session's question to the owner (askowner()); mockup.sh: the issue's approved mockup (cardmockup()); mutate.sh: the Test step's mutation check (mutstep())
began() { # <card> <issue> <what begins> [<more fields of the start line, a JSON object>]
  local e=''; [ -n "${4:-}" ] || [ "$3" != test ] || [ -z "${tbefore:-}" ] || set -- "$1" "$2" "$3" "$(jq -cn --arg b "$tbefore" '{before: $b}')" # a test step's start line in pretest() (lib/cardland.sh: tbefore), as settle()'s in its fit onto main there, is marked before: "review", so the Board draws no landing (track.jq)
  case $3 in build | fix | rebase) [ -z "${kwp:-}" ] || warmoff "$1" ;; esac; [ "$3" != fix ] || rm -f "$CARDS/$1.shots.d/count"; switchcode "$1" "$3"; rm -f "$CARDS/$1.firsttry" "$CARDS/$1.firsttry.new" "$CARDS/$1.reviewed"; capmark "$1" "$3"; [ "$3" != review ] || reviewclock # <worktree>.shots.d/count: each fix round gets its own SHOTS_MAX runs of `conveyor.sh shots` (commands/shots.sh), for the pictures its review asks for; warmoff(): the card's keep-warm ping (kwp, lib/claudelast.sh) ends and is joined before a session of the card writes <worktree>.claudelast; capmark(): lib/run.sh; reviewclock(): the review step's clock, for its line's bookSec (lib/records.sh)
  # A card on the code of a commit it switched to: its start line names that commit, so prune() (inflight(),
  # lib/install.sh) keeps its install while the card runs; its worktree line names the commit it started on. Its reloadSec: the seconds switchcode()'s reload took, loaded or kept off (RELOADSEC); with no reload line() (lib/records.sh) gives every start line its 0.
  [ -z "$RAN" ] || [ "$RAN" != "${CODESEEN:-}" ] || e=",\"engine\":\"$RAN\""
  e="{\"of\":\"$3\"$e${RELOADSEC:+,\"reloadSec\":$RELOADSEC}}"; [ -z "${4:-}" ] || e=$(jq -c --argjson m "$4" '. + $m' <<<"$e") || return 1; record "$1" "$2" start ok "$e"
}
# The form of the files a card saves for its steps (<worktree>.review, .test, .ready, .rerun and the rest): a commit
# whose code cannot read the files that the code before it saved raises it, and a running card then keeps its old code (switchcode()).
STEPFILES=1
# A card the loop runs, at the start of each step (began()): when the loop runs a newer Conveyor commit than the card
# (loop.json; a loop that takes a commit stays the same process, as run() restarts by exec, so its pid is the card's
# $$), the card goes on with that commit's code from this step. The commit's engine files are loaded into the card's
# own process between two steps, never in a session: its worktree, claim, passed steps and their results stay as they
# are, and no passed step runs again. What the card set while it ran stays: a variable or function takes the new value
# only where the new files load another value than the old files do (codediff()). The parts of the card's prompts and
# settings that the engine made when the card started are made again by the new code: its settings file (the hooks,
# from the new install), and the card's rules, its header and the engine's review texts in each prompt a session or
# review is given from then on: switchcode() keeps each old text with its new one (SWAPOLD, SWAPNEW) and session()
# and review() put the new one in its place (newtexts()), so a copy of the prompt a function was handed before the
# switch gets them too. The rules and header are the ones card() made (its rules and hdr: began() runs only under
# card()); in the split step (splitcheck(), lib/slices.sh) it has not made them, so neither is swapped. A function that is running (card(), the step of card() it is in, and settle() or began() under it) goes on
# in its old body to its end, as bash runs it: so the card keeps its old code, and says why once, when the new code
# changes one of them, reads another form of step files (STEPFILES), or its files do not load or do not make the card's rules, header and settings. All this is for a commit that changes an engine file: one that changes none since the card's (noengine(), lib/install.sh) moves the card to it with no reload, and only its rules, header and settings are made again. A reload from a checkout gives the card its own copy of that commit (<worktree>.code/<commit>, cardload() in lib/install.sh), which a landing cannot change: the load reads its engine files from it (CODE), the core rules and card-settings.json its rules and settings are made of too.
# shellcheck disable=SC2034 # NAMED: read by names() (lib/prompts.sh)
switchcode() { # <card> <the step it begins>
  local s p d at='' sp=$BASHPID why='' light='' tmp f i k t0 o=() nv=(); RELOADSEC='' # the seconds of this step's reload, to the millisecond, for began()'s start line: none with no reload, or a move with no engine file changed (line() then writes 0)
  s=$(jq -r --argjson p "$$" 'select(.pid == $p) | [.commit // "", .checkout // ""] | @tsv' "$SAYS" 2>/dev/null) || return 0
  IFS=$'\t' read -r p d <<<"$s"
  [ -n "$p" ] && [ -n "$RAN" ] && [ "$p" != "$RAN" ] && [ "$p" != "${CODESEEN:-}" ] && { [ -n "$OWN" ] || [ -z "$d" ] || [ "$(git -C "$d" rev-parse -q --verify HEAD 2>/dev/null)" = "$p" ]; } || return 0 # a checkout's record is a switch only to the commit the checkout holds, the code loaded below: a stale loop's own older commit is not (a card it started on the checkout's new code, cardload(), lib/install.sh), nor one the checkout has moved on from
  [ -n "$OWN" ] || at=$d; CODESEEN=$p; t0=${EPOCHREALTIME//[.,]/}; [ -n "$d" ] || d=$VERSIONS/$p/conveyor; tmp=$(mktemp -d) || return 0
  ! noengine "${d%/*}" "$RAN" "$p" || { light=1; : > "$tmp/load"; } # a commit that changes no engine file since RAN (noengine(), lib/install.sh, in the plugin folder that holds it): the card's code is already its code, so nothing loads (an empty $tmp/load) and the card moves to it with no archive and no codediff(); its start lines name it (began()) and a restart hands it on (cardcode(), lib/run.sh). Its rules, header and settings are made again below all the same, as they read the project's files too (.conveyor/card-rules.md and the area rule files in cardrules(), .conveyor/hooks.json in cardsettings()). One that changes an engine file, or that git cannot compare, is loaded.
  [ -n "$light" ] || { { [ -z "$at" ] || [ -L "$CARDS/$1.code.pid" ] || { s=$sp; [[ " ${FUNCNAME[*]} " != *" card "* ]] || s=${me:-$sp}; ln -s "$s"$'\t'"$(p_started "$s")" "$CARDS/$1.code.pid" && touch -h -t 200001010000 "$CARDS/$1.code.pid"; }; } && why=$(codeuse s switchload "$d" "$p" "$tmp/load" "${at:+$CARDS/$1.code/$p}"); } || why=${why:-"the new code's engine files did not load"}; if [ -z "$light$why" ]; then # under codeuse() (lib/install.sh), so a sweep keeps the shared copies while they are read. From a checkout, the card's copy is kept by its <worktree>.code.pid, made here if the card has none, dated old, naming the card's process as its worktree line does (card()'s me, which a decision's subshell inherits; bug, #2729: a decision's subshell named itself, and a sweep removed the copy once it ended), else this one (sp): this load holds that lock, so a sweep need not wait out a load that takes none (codesweep())
    # The functions running now, from began() up to card(): declare -f heads each one the new code changes "<name> () ".
    for f in "${FUNCNAME[@]:1}"; do
      ! grep -qxF "$f () " "$tmp/load" || { why="the new code changes $f(), which the card is running in"; break; }
      [ "$f" != card ] || break
    done; fi
  [ -n "$why" ] || ( . "$tmp/load" && NAMED='' && names && cardrules "$issue" > "$tmp/rules" && header "$vrule" > "$tmp/hdr" && cardsettings "$tmp/settings" && lintcmdline > "$tmp/lint" ) >/dev/null 2>&1 \
    || why=${why:-"the new code could not make the card's rules, header and settings"}
  [ -n "$why" ] || [ ! -e "$CARDS/$1.briefs/lint.cmd" ] || mv -f "$tmp/lint" "$CARDS/$1.briefs/lint.cmd" 2>/dev/null || why="the new code's lint line for the card could not be saved as $CARDS/$1.briefs/lint.cmd"; [ -n "$why" ] || mv -f "$tmp/settings" "$CARDS/$1.settings" 2>/dev/null || { why="the new code's settings for the card could not be saved as $CARDS/$1.settings"; [ ! -e "$CARDS/$1.briefs/lint.cmd" ] || lintcmdline > "$CARDS/$1.briefs/lint.cmd"; } # the Stop hook's lint line (lintbrief(), lib/lint.sh) from the CODE the new settings run their hooks from, or the old one again when the card keeps its old settings. Bug: it kept the old CODE, so the new hook refused it and ran no lint
  if [ -z "$why" ]; then
    # The texts card() made its prompts of, before the switch and after it: its header and rules, and the review
    # texts its rv is made of (KINDS with the kinds judgeon names now). After the next switch, its new ones are old.
    k=$(judgeon 2>/dev/null) && [ "$k" != '[]' ] && k=$(jq -r 'join(", ")' <<<"$k") || k=''
    o=("${hdr-}" "${rules-}" "$REVIEWOFF" "$REVIEW" "$INHERIT" "$HELD" "${k:+${KINDS//'<kinds>'/"$k"}}")
    . "$tmp/load"; NAMED=''; names >/dev/null 2>&1
    RAN=$p; s=$(readlink "$CARDS/$1.code.pid" 2>/dev/null) && [ "${s%%$'\t'*}" != "$sp" ] && s=kept || s=''; [ -n "$light" ] || if [ -n "$at" ]; then [ -n "$s" ] || find "$CARDS/$1.code" -mindepth 1 -maxdepth 1 ! -name "$p" -exec rm -rf {} + 2>/dev/null; else [ -n "$s" ] || codeoff "$1"; CODE=$HERE; fi # Bug (#2729): only the card's process, the one its .code.pid names (cardload()), removes a copy of its code, as only it runs from it (CODE): a step begun in a subshell (a decision's answer: askall() runs askowner() in $(...)) takes the commit there and keeps the copies (s), which the card's process removes as it takes the commit at its next step. RAN set here, as the load may not: a cached copy in a checkout (the state folder's default place) reads that checkout's HEAD as its RAN, the new commit's too. With an engine file changed, its copy of the old commit goes (cardload(), lib/install.sh): from a checkout the new commit's copy, which the load set CODE on, stays in its place; from an install, CODE is the install's folder. With none, it keeps its code and that copy
    nv=("$(<"$tmp/hdr")" "$(<"$tmp/rules")" "$REVIEWOFF" "$REVIEW" "$INHERIT" "$HELD" "${k:+${KINDS//'<kinds>'/"$k"}}")
    for i in "${!o[@]}"; do [ -z "${o[i]}" ] || [ "${o[i]}" = "${nv[i]}" ] || { SWAPOLD+=("${o[i]}"); SWAPNEW+=("${nv[i]}"); }; done
    hdr=${nv[0]}; rules=${nv[1]}
  fi; rm -rf "$tmp"; [ -z "$why" ] || [ -n "$light" ] || [ -z "$at" ] || rm -rf "$CARDS/$1.code/$p"; [ -n "$light" ] || { t0=$(((${EPOCHREALTIME//[.,]/} - t0 + 500) / 1000)); printf -v RELOADSEC '%d.%03d' $((t0 / 1000)) $((t0 % 1000)); } # a reload, loaded or kept off (why), took its time all the same: the archive, codediff() and the new code's checks
  if [ -n "$why" ]; then echo "conveyor: card $1: Conveyor took commit $p; the card goes on with its old code, commit $RAN: $why"
  elif [ -n "$light" ]; then echo "conveyor: card $1: Conveyor took commit $p, which changes no engine file; the card goes on from its $2 step with no reload"
  else echo "conveyor: card $1: Conveyor took commit $p; the card goes on with the new code from its $2 step, and no passed step runs again"; fi
}
# In switchcode(), under codeuse() (lib/install.sh): the new code's load (codediff()) to <load file>, from each install's own folder, or from a checkout the copies of the two commits that all cards share (codecache(), lib/install.sh), the new one run from the checkout with its files read from the card's own copy of it, made at <copy folder> (as cardload() makes one, with codepy()).
# Its form of step files (STEPFILES) is read from those files too, not from the checkout, which a landing can move on meanwhile. Prints why the card keeps its old code, or nothing.
# shellcheck disable=SC1090,SC2034 # the load file is named at run time; CONVEYOR_MAIN and NAMED: read by paths.sh and names() (lib/prompts.sh)
switchload() { # <new engine folder: the install's, or the checkout's> <commit> <load file> [<copy folder>: from a checkout]
  local old=$HERE new=$1 v w="the new code's engine files did not load"; [ -n "$OWN" ] || { old=$(codecache "$RAN") && new=$(codecache "$2" "${1%/*}"); } || { echo "$w"; return 0; }
  v=$(sed -n 's/^STEPFILES=\([0-9][0-9]*\)$/\1/p' "$new/lib/card.sh" 2>/dev/null); [ "$v" = "$STEPFILES" ] || { echo "the new code cannot read the step files that the old code saved (form $STEPFILES; the new code reads form ${v:-none})"; return 0; }; [ -z "${4:-}" ] || { rm -rf "$4" && mkdir -p "$4" && cp -R "$new" "$4/conveyor" && codepy "$2" "$4" "${1%/*}"; } || { echo "$w"; return 0; }
  ( CONVEYOR_MAIN=$MAIN; codediff "$old" "$new" "${4:+$4/conveyor}" "$1" ) > "$3" 2>/dev/null && ( . "$3" && NAMED='' && names ) >/dev/null 2>&1 || echo "$w"
}
# The engine files of an engine folder, loaded here as `serve` loads them, with CODE (lib/paths.sh) on <code folder> and HERE on <run folder> (a cached copy's commit runs from its own folder: codecache(), lib/install.sh). paths.sh makes its paths from the run folder; the files after it load with HERE on the engine folder, so each file they source ($HERE/lib/...) is the engine folder's too, not the checkout's, which a landing can move on meanwhile.
# shellcheck disable=SC1090,SC2034 # the engine folder is named at run time; CONVEYOR_CODE is read by paths.sh
codeload() { # <engine folder> [<code folder>] [<run folder>, the engine folder by default]
  local f s=0 CONVEYOR_CODE=${2:-${3:-$1}}; HERE=${3:-$1}; . "$1/lib/portable.sh" && . "$1/lib/paths.sh" serve || return 1; HERE=$1; . "$1/lib/records.sh" serve || s=1
  for f in $(sed -n 's/^\. "\$HERE\/\(lib\/[a-z]*\.sh\)" || exit 1$/\1/p' "$1/commands/serve.sh"); do [ "$s" = 0 ] || break; . "$1/$f" serve || s=1; done
  HERE=${3:-$1}; return "$s"
}
# In a subshell of the card: the declarations, to load with `.`, of what the new folder's engine files load other than
# the old folder's do: the variables named in capitals (the engine's own; the rest are the shell's or a function's)
# and the functions. A top-level declare in an engine file needs -g, as this loads inside a function. <code folder> and <run folder>: codeload()'s, for the new folder. Each declaration is read with codedecl(), through a scratch file <t>, as a $(declare ...) forks the whole shell; <t> is made after each load and gone before the next, as a load that fails can exit the shell.
codediff() { # <old engine folder> <new engine folder> [<code folder>] [<run folder>]
  local n d t wd=$PWD sh='BASH.*|EPOCH.*|S?RANDOM|SECONDS|LINENO|PIPESTATUS|FUNCNAME|PWD|OLDPWD|OPTIND|OPTARG|PPID|UID|EUID|GROUPS|DIRSTACK|HISTCMD|SHLVL|COLUMNS|LINES|IFS'
  local -A snap=() # snap: the old folder's declarations; not `was`, card()'s string, which shellcheck takes for this array
  codeload "$1" >/dev/null 2>&1 && cd "$wd" && t=$(mktemp) || return 1 # both loads from the card's folder: records.sh moves into the main checkout, and paths.sh and records.sh read where they start
  for n in $(compgen -v | grep -xE '[A-Z][A-Z0-9_]*' | grep -vxE "$sh"); do codedecl -p "$n" "$t" 2>/dev/null; snap[v$n]=$d; done
  for n in $(compgen -A function); do codedecl -f "$n" "$t"; snap[f$n]=$d; done; rm -f "$t"
  codeload "$2" "${3:-}" "${4:-}" >/dev/null 2>&1 && t=$(mktemp) || return 1
  for n in $(compgen -v | grep -xE '[A-Z][A-Z0-9_]*' | grep -vxE "$sh"); do
    codedecl -p "$n" "$t" 2>/dev/null && [ "$d" != "${snap[v$n]-}" ] && [[ ! $d =~ ^declare\ -[a-zA-Z]*r ]] || continue
    case $d in "declare -- "*) printf '%s\n' "declare -g ${d#declare -- }" ;; *) printf '%s\n' "declare -g${d#declare -}" ;; esac
  done
  for n in $(compgen -A function); do codedecl -f "$n" "$t"; [ "$d" = "${snap[f$n]-}" ] || printf '%s\n' "$d"; done; rm -f "$t"
}
codedecl() { local s; declare "$1" "$2" > "$3"; s=$?; d=''; [ "$s" != 0 ] || IFS= read -r -d '' d < "$3"; while [[ $d == *$'\n' ]]; do d=${d%$'\n'}; done; return "$s"; } # <-p|-f> <name> <scratch file>: sets the caller's d to what $(declare <-p|-f> <name>) gives, with no process: declare writes to <scratch file>, read takes it back, and every newline at its end goes, as a command substitution drops them. Returns declare's status; on a failed one d is empty, as the substitution's output is (a scratch file it could not write holds the last name's). Its one local is in lower case, so a declare -p of an engine variable (capitals) sees the caller's.
# A main-red fix card (issue 0, no branch): a case found failing on its commit while it runs (mainred.sh mainred()) joins its
# brief. card() calls this right before each session, review, judge, settle() and land, as a case can come at any time
# (during a review too, with the fix session straight after it). Sets card()'s issue and sprompt. A case that joined
# brings its links too (issue 615), staged in card()'s worktree (mainred.sh testlinks()) to land with the fix: each call stages
# the links not staged before, so one that could not be is tried again, and one a session took out is not put back. Any other card gets the decisions its issue keeps now (askedbrief(), lib/decision.sh: an answer to its build's question). A card with no GitHub issue that is no main-red fix (a review follow-up, a split part: testcardissue()) gets its entry's text as it is now, with the answer its build was given (tcanswer(), lib/testcardact.sh), in place of its issue's head (ISSUEHEAD) in sprompt.
redbrief() { # <card> <issue> <branch>
  local red h n
  [ "$2" = 0 ] && [ -z "$3" ] || { askedbrief; return 0; }
  testlinks "$1" "$wt" || echo "conveyor: card $1: the test links of the main-red record could not be staged in .conveyor/test-links.json" >&2
  red=$(redissue "$1") || { red=$(testcardissue "$1") && [ "$red" != "$issue" ] && h=$(jq -j "$ISSUEHEAD"' + "."' <<<"$issue") && n=$(jq -j "$ISSUEHEAD"' + "."' <<<"$red") && sprompt=${sprompt/"${h%.}"/"${n%.}"} && issue=$red; return 0; }; [ "$red" != "$issue" ] || return 0
  sprompt=${sprompt/"$(issuepart "$issue")"/"$(issuepart "$red")"}; issue=$red
}
# A main-red fix card's commit message (card(), before it lands): its cases as its entry holds them now (redfix.sh redissue();
# the issue it was built from when the entry cannot be read) and main's commit it was picked for (its mainRed).
redmsg() { # <card> <issue json>
  local t; t=$(redissue "$1") || t=$2
  jq -r --arg c "$1" --arg s "$(stdb ask card "$1" | jq -rs 'map(.mainRed // empty)[0] // ""')" '"fix(product): \(.title) (main \($s[0:12]))\n\nConveyor card \($c)"' <<<"$t"
}
# card()'s wait for main to change (mainred.sh mainwait()), its seconds added to card()'s mainsec, less those of the runs on main it took (mainwait()'s mainrun): mainwait() records each on a start line of card()'s test step as its mainRun, which the Board's mainSec counts. The same seconds are noted as the card's wait main (waitnote(), lib/records.sh; the worktree is $CARDS/<card>).
mainwaited() { # <worktree> <main's commit> <case>...
  local mw=$SECONDS mainrun=null s; mainwait "$@"; s=$((SECONDS - mw - $(jq '.sec // 0' <<<"$mainrun" 2>/dev/null || echo 0))); mainsec=$((mainsec + s)); [ "$s" -le 0 ] || waitnote "${1##*/}" main "$s" || :; }
# A card's landed line's extra (card(), as it lands): <left> (leftover, when it lands on a last NO-GO whose follow-ups it files next; filing, when it files follow-ups next) with waitSec, the seconds it waited
# on other cards (settle()), for main to change (mainwaited()) and for the machine hold or the repair lane (holdwaited(),
# lib/cardland.sh), for the drift watch (bench/drift.sh); yesFrom; and rollout, its rollout actions, as its ready file holds them too.
landextra() { # <left json> <yesfrom json, or none> <rollout json>
  local x; x=$(jq -c --argjson w "$(waited)" '. + $w' <<<"${1:-"{}"}") || x=$1
  [ -z "$2" ] || x=$(jq -c --argjson f "$2" '. + {yesFrom: $f}' <<<"${x:-"{}"}")
  [ "$3" = '[]' ] || x=$(jq -c --argjson r "$3" '. + {rollout: $r}' <<<"${x:-"{}"}")
  printf '%s\n' "$x"
}
# Sessions and reviewers share the rules and brief (plan section 10). For reviews, rulesfirst() inserts the review
# instructions between the rules and `Conveyor card <card>. <header>`. Rules come first so prompt caches can match the shared prefix.
cardprompt() { # <card> <header> <rules> <brief>
  local rhead="Conveyor card $1. $2"$'\n\n'
  printf '%s' $'# Rules\n\n'"$3"$'\n\n'"$rhead${4#"$rhead"}"
}
# Only numbered survivors can bring a judge's reason into the fix session.
fixcontext() { # <worktree> <numbered findings> <review line>
  local stat reasons locks='' path
  stat=$(git -C "$1" diff --cached --stat=72,40,3) || return 1
  reasons=$(jq -rs --slurpfile rv <(printf '%s\n' "${3:-null}") '
    [.[] as $f | first($rv[0].judge.accepted[]? | objects
      | select(.finding == $f.line and .cost != null) | .reason | strings | select(length > 0))
      | {label: "\($f.id) accepted: ", reason: .}]
    | select(length > 0)
    | ((1000 - (map(.label) | join("\n") | length)) / length | floor) as $width
    | if $width < 2 then "Too many judge reasons to show (\(length))."
      else map(.label + (.reason | if length > $width then .[:($width - 1)] + "…" else . end))
        | join("\n") end' <<<"$2") || return 1
  if [ -f "$1/$BUGLOCK" ] && [ ! -L "$1/$BUGLOCK" ] &&
      ! git -C "$1" ls-files --error-unmatch -- "$BUGLOCK" >/dev/null 2>&1; then
    while IFS= read -r path || [ -n "$path" ]; do
      [ -n "$path" ] && [ "$path" != "$BUGLOCK" ] || continue
      if (( ${#locks} + ${#path} > 600 )); then locks+=$'\n... see '"$BUGLOCK"; break; fi
      locks+=$'\n'"$path"
    done < "$1/$BUGLOCK" || return 1
  fi
  printf '\n\n# Staged changes\n%s' "${stat:-None}"
  [ -z "$locks" ] || printf '\n\n# Tests still locked%s' "$locks"
  [ -z "$reasons" ] || printf '\n\n# Judge reasons\n%s' "$reasons"
}

# The prompts of the sessions after the build, each the card's prompt (cardprompt()) with its own part after it: a fix
# of review findings, a fix of the changed tests (the failing cases, then the last 200 lines of their output), and a rebuild or a port onto main. Each fix's card prompt ends with the latest entries of the attempts record of <key> (attemptsin(), lib/attempts.sh).
fixprompt() { # <card prompt> <findings with ids and repeat section> [<key>] [<review line for FIXCLASS>] [<fixcontext output>]
  printf '%s' "$(attemptsin "$1" "${3:-}")${5:-}"$'\n\n'"$FIX$(jq -e '.sameClass == true' <<<"${4:-null}" >/dev/null 2>&1 && printf '\n%s' "$FIXCLASS")"$'\n'"$2"
}
# Why a review ends the fix loop, the first that holds: go (a GO), max-reviews (it is review reviewsmax, counting the rounds a retried card carries), rebased (the one review after a landing conflict), test-fix (after a test fix),
# lint-fix (after the landing gate's lint fix), land (the kept review of a kept patch landed with no review), repeat (a NO-GO that repeats a fixed finding, each P0 or P1 of it a repeat; afterreview() ends the loop so too when a repeated harm one is P0 or P1), new-p2 (from review reviewsmin on, while minorstop is on, a NO-GO with findings that repeats none, none of them P0 or P1 (a finding with no level is P1) but a docs drift one (its effect in <worktree>.effects: issue 2010) and none one the judge gives its one fix round (round1 in <worktree>.effects, judged(), lib/review.sh: issue 3037): the card lands, each harm finding filed as a follow-up and each of another kind sent to its list, issue 1578; afterreview() drops it at the follow-up depth cap, and, once a card, at a review with a P2 harm finding while the build session is warm). Prints nothing when a fix round follows. The review rules (reviewsmax, reviewsmin, minorstop) are reviewsnow()'s line (lib/control.sh).
loopstop() { # <verdict> <reviews so far: pass + rounds> <rebased> <tfix> <lfix> <mode> <donewhen.sh repeats() lines> <review file> <reviewsnow() line: "<reviewsmax> <reviewsmin> <on|off>">
  local mx mn ms; read -r mx mn ms <<<"${9:-$MAX_REVIEWS 1 on}"; if [ "$1" = GO ]; then echo go
  elif [ "$2" -ge "$mx" ]; then echo max-reviews
  elif [ -n "$3" ]; then echo rebased
  elif [ -n "$4" ]; then echo test-fix
  elif [ -n "$5" ]; then echo lint-fix
  elif [ "$6" = land ]; then echo land
  elif [ -n "$7" ] && [ "$(findings "$8" | jq -s --slurpfile r <(jq -c '.line' <<<"$7") 'map(select((.level == "P0" or .level == "P1") and (.line | IN($r[]) | not))) | length')" = 0 ]; then echo repeat
  elif [ -z "$7" ] && [ "$ms" = on ] && [ "$2" -ge "$mn" ] && [ "$(findings "$8" | jq -s --slurpfile r <(jq -c 'objects | select(.round1 == true) | .finding' "${8%.review}.effects" 2>/dev/null || :) \
    --slurpfile d <(jq -c 'objects | select(.effect == "docs drift") | .finding' "${8%.review}.effects" 2>/dev/null || :) \
    'length > 0 and all(.[] | select(.line | IN($d[]) | not); .level != "P0" and .level != "P1") and all(.line | IN($r[]) | not)')" = true ]; then echo new-p2
  fi
}
testfixprompt() { # <card prompt> <worktree> <the test run's exit> [the failures json of testfails(), as cardfailed() read them] [<attempts key>] [<verdicts() json of the run>]
  local f='' file name line n
  # Each failing case with its file and the place it failed, first. A case's line ends with ` (at <file>:<line>: <text>)`
  # when the output gave a stack; a shell case gives none, so its place is the line of its t_<name>() in its file, or, in a
  # standalone test file with no such function, the first line that names the case as `[<name>]` or in quotes (where it
  # prints its FAIL, or hands its name to the check that does). A failed file that names no case has its own at. Then each file its own time limit stopped (testfails() ownLimit, with a first try's: ownfails(), lib/skiptests.sh) that no failed file names, as the output's end may not. Then the notes of failnotes() (lib/failat.sh: the whole output's path, each failure's values and own output, the verdicts, the files not run), which the output's end may have lost. Then the raw end of the output, under its own heading.
  while IFS=$'\037' read -r file name line; do
    [ -n "$file" ] || continue
    if [ -n "$name" ] && [[ $line != *" (at "* ]] && n=$(awk -v p="t_$name() {" -v q="[$name]" -v s="'$name'" -v d="\"$name\"" 'index($0, p) == 1 { print NR; t = 1; exit } !m && (index($0, q) || index($0, s) || index($0, d)) { m = NR } END { if (!t && m) print m }' "$2/$file" 2>/dev/null) && [ -n "$n" ]; then line+=" (at $file:$n)"; fi
    f+="- $file${line:+: $line}"$'\n'
  done < <([ -z "${4:-}" ] || jq -r '[.files[]?.file] as $l | ((.files[]? | .file as $f | if (.cases // []) != [] then .cases[] | [$f, (.name // ""), .line] elif .at then [$f, "", .at] else [$f, "", ""] end), (.ownLimit? | arrays | .[] | strings | select(IN($l[]) | not) | [., "", "went past its own time limit"])) | join("\u001f")' <<<"$4" 2>/dev/null)
  [ -z "$f" ] || f=$'\n\n# The failing cases of the changed tests, each with its file and the place it failed, and each file that went past its own time limit:\n'"$f"
  printf '%s' "$(attemptsin "$1" "${5:-}")$f"$'\n\n'"$(failnotes "${4:-}" "${6:-}" "$2.test")"$'\n\n# The changed tests fail (exit '"$3"$'): fix that and nothing else. The end of the test output:\n'"$(tail -n 200 "$2.test" 2>/dev/null | tr -d '\000')"
}
tfixroute() {
  tfixseen "$wt" && { go=next; return; }
  [ $? = 2 ] || { block "$c" "$n" "$wt" "fix: could not compare the test fix with its starting tree"; return; }
  # Keep the GO. The fix gave up the claim and removed the ready file.
  bugreproof "$c" "$n" "$wt" "$issue" test || return
  cardready; sx=$?; [ -z "$go" ] || return $sx
  go=end; away=''; claimflag test away; rc=$?; [ $rc != 2 ] || return; [ $rc != 0 ] || away=1
  go=again
}
rebaseprompt() { # <card prompt> <worktree> <the conflict message> <the commit its patch was made against> [port]
  local p=''; [ -z "${5:-}" ] || p=$'\nOne review of this port alone follows: change nothing else.'
  printf '%s' "$1"$'\n\n'"$REBASE$p"$'\n\n## The conflict message\n'"$3"$'\n\n## The card\'s patch\nThe file '"$2.patch"$', made against commit '"$4"$'.'
}
# What a review is shown after the card's prompt, beside the diff: the card's commit trailers, the D<n> lines of the last checked reply, a bug
# card's build's `Cause:` lines (bugproof.sh causekept()), the `Assumed: ` lines the card's sessions wrote (<worktree>.assumed, assumedkeep(), lib/donewhen.sh), the optional quoted `## Reuse` section from the pre-edit plan (planreuse(), lib/issueform.sh), the proof of a bug or speed card's tests (<its heading>, then the lines of <worktree>.unfixed), and the advisory test-edits summary (testedits() and testeditsfmt(), lib/testfiles.sh) when positive.
reviewseen() { # <worktree> <the proof's heading>
  local m r='' te='' tj
  m=$(trailerview "$1") || return 1
  if [[ -z $1 || $1 == . || $1 == .. || $1 == ../* || $1 == */.. || $1 == */../* || $1 == */. || $1 == *$'\n'* || $1 == *$'\r'* || $1 == */ ]] || [ -e "$1.briefs" ] || [ -L "$1.briefs" ]; then
    r=$(planreuse "$1") || { printf '%s\n' "$r"; return 1; }
  fi
  if declare -F testedits >/dev/null && declare -F testeditsfmt >/dev/null; then
    if ! { tj=$(testedits "$1") && te=$(testeditsfmt <<<"$tj"); }; then
      echo "conveyor: card ${1##*/}: test-edits scan failed; omitting advisory summary" >&2
      te=''
    fi
  fi
  [ ! -s "$1.donewhen" ] || m+=$'\n\n'"$DONEWHENREVIEW"$'\n'"$(<"$1.donewhen")"; [ ! -s "$1.briefs/cause" ] || m+=$'\n\n'"$CAUSEREVIEW"$'\n'"$(<"$1.briefs/cause")"
  [ ! -s "$1.assumed" ] || m+=$'\n\n'"$ASSUMEDREVIEW"$'\n'"$(<"$1.assumed")"
  [ -z "$r" ] || m+=$'\n\n'"$r"
  [ ! -s "$1.unfixed" ] || m+=$'\n\n'"$2"$'\n'"$(<"$1.unfixed")"
  [ -z "$te" ] || m+=$'\n\n'"$te"
  printf '%s' "$m"
}
# Loads reviewseen() into card()'s more and hashes it into cseen; blocks the card and returns 1 on error.
loadseen() {
  local h=$BUGREVIEW
  if [ -n "$sk" ]; then h=$sk; elif [ -n "$sf" ]; then h=$SPEEDREVIEW; fi
  more=$(reviewseen "$wt" "$h") \
    || { block "$c" "$n" "$wt" "review $pass: ${more:-the engine could not read the commit trailers of the card}"; return 1; }
  cseen=$(git -C "$wt" hash-object --stdin <<<"$more") || cseen=''
}
# The commit message of a card of an issue: its subject from the pack's type label (fix, else feat) and area prefix
# (its first area label, else product), then its Closes and card lines; a card with no GitHub issue's (number 0) names no issue, and carries its body (the words it came from), a closing keyword's issue named without its # or address so the push closes none (DWNOCLOSE, lib/dwopen.sh). In a public repository (privmode()), such a message has each word the privacy check flags masked (privmask(), lib/issues.sh), as a follow-up's text is: the body can quote test output, and the push checks no commit message. Fails when the pack or the check could not be read. A branch that names no issue lands under its stand-in's title alone (its first commit's subject, or its slice's title), with its card and branch line, masked as above: a slice's title is staff text.
cardsubject() { # <card> <issue json> [<branch>]
  local m='' pm num key='' tr=''
  [ -z "${3:-}" ] || [ "$(jq -r .number <<<"$2")" != 0 ] || m=$(jq -r --arg c "$1" --arg b "$3" '"\(.title)\n\nConveyor card \($c), branch \($b)"' <<<"$2") || return 1
  if [ -z "$m" ]; then
    num=$(jq -r .number <<<"$2") || return 1
    if [ "$num" != 0 ]; then
      key=$(jq -r '.key // "" | strings' <<<"$2") || return 1
      tr=$(closetrailer "$num" "$key") || return 1
    fi
    m=$(jq -r --arg c "$1" --arg t "$TYPE" --arg p "$AREA" --arg k "$key" --arg tr "$tr" "$DWNOCLOSE"'(.labels | map(.name)) as $l | (.number != 0) as $i | "\(if $l | index($t) then "fix" else "feat" end)(\($l | map(select(startswith($p)) | ltrimstr($p)) | .[0] // "product")): \(.title)\(if $i then " (\(if $k != "" then $k else "#\(.number)" end))" else "" end)\n\n\(if $i then $tr + "\n" else .body // "" | noclose | sub("\\s+\\z"; "") | if . == "" then "" else . + "\n\n" end end)Conveyor card \($c)"' <<<"$2") || return 1
  fi
  pm=$(privmode) || return 1
  if [ "$pm" = public ] && [ "$(jq -r .number <<<"$2")" = 0 ]; then privmask "$m"; else printf '%s\n' "$m"; fi
}
# A failed (or held) test step's line, past its common fields: the run's record (testrec()), its reason (the exit, and
# the timeout with the file still running when there was one), its failures (testfails(), less host: the record check has no
# such field), the last 60 lines of its output (its tail, each line whole), its first-run marks (firstrun()), the
# verdicts of what ran again on main (mainred.sh verdicts()) and its carried and partial part (testlist.sh carriedrec()).
failline() { # <worktree> <exit> <seconds> <failures json, or null> <verdicts json> <carried and partial json>
  tail -n 60 "$1.test" 2>/dev/null | tr -d '\000' | jq -cRs --slurpfile x <(testrec "$1" "$2" "$3") --slurpfile f <(printf '%s' "$4") --arg rc "$2" --slurpfile r <(firstrun "$1") --slurpfile v <(printf '%s' "$5") --slurpfile o <(printf '%s' "$6") \
    '$x[0] as $x | $f[0] as $f | $r[0] as $r | $v[0] as $v | $o[0] as $o | sub("\n+$"; "") as $t | $x + $o + {
       reason:("exit " + $rc + (if $f.timeout then ": timed out after \($f.timeout.sec)s" + (if $f.timeout.file and (($f.ownLimit // []) | index($f.timeout.file)) then " in \($f.timeout.file)" else "" end) else "" end) + ($f.notRun // [] | if . == [] then "" else "; it stopped at its first failure, so these files did not run: " + join(", ") end))}
     + (if $f then {failures:($f | del(.passed, .okcases, .passcases, .host))} else {} end) + (if $t == "" then {} else {tail:$t} end) + $r + $v'
}
# What card() does after a review, decided from its verdict (res) and the loop's state, with nothing done: after is priv (a last
# NO-GO still holds a privacy hit of its own after PRIVFIXES fix rounds: the card is shut, its work kept, the hit on the self-heals list),
# go (land), last (a last review: land with follow-ups, whatever the level of its findings, issue 1670), nofinding (a NO-GO with no
# finding to fix: block) or fix (a fix round). It reads card()'s wt, issue, res, fin, finrev, finend, pass, rounds (the rounds a retried card carries), rebased, tfix, lfix, lintfixed, mode, privfix and p1fix, and sets card()'s after, last, earlier, earlyend, fin, rep, hard, priv, p1, p2warm (p2warmed: cardfix() has run the card's one warm P2 round), stop, last0, ended, isfu and why (bash's dynamic scope).
# Docs drift, on the card's own lines too, is a kind kept off the belt (harmonly(), lib/followups.sh): it never blocks the card, and the docs list takes it (issue 2010).
afterreview() {
  local d
  # The review of a port carries the earlier loop's last NO-GO: its findings are filed again as the card lands, whatever later reviews say. A NO-GO on
  # it is fixed and goes round the loop as any card's. Bug: only a GO on it carried them, so a GO after a fix of the port's own finding filed none.
  last=''; [ "$fin" != NO-GO ] || { earlier=$finrev; earlyend=$finend; }; fin=''
  [ -z "${rlrev:-}" ] || [ "$mode" = land ] || [ -n "$earlier" ] || earlier=$rlrev # A retry by review-land files its kept review's findings (rlrev, resumeplan()) whatever a later review says: each review after that one (mode no longer land) carries it as the earlier loop's last NO-GO. Bug: a GO after a test fix, or after the fix of a port's own finding, dropped the finding that blocked the card. An earlier already set is kept: after the port of a last NO-GO it is that review (finrev), which cardland() made of rlrev's findings and the review's own. Bug: rlrev replaced it, and a P2 that review added was filed nowhere.
  # A NO-GO that repeats a finding a fix round was told to fix (donewhen.sh repeats()) spends no more rounds on it: when every
  # P0 or P1 finding of the review is such a repeat this is the last review (loopstop()); so is one where a repeated harm one
  # is P0 or P1 (hard: that finding), whatever else it holds. A review finding never blocks a card (issue 1670), save a privacy hit of its own (priv, below): at the last review the card lands, each
  # harm finding filed as a follow-up and each of a kind kept off the belt (harmonly(), lib/followups.sh) sent to its list. The kept review of a retry by review-land (rland) or of a Test-step block (tland), in mode land with no fix rounds carried, gives its P0 or P1 no fix round (p1, below).
  rep=''; [ "$res" != NO-GO ] || rep=$(repeats "$wt")
  hard=$(harmonly "$wt" <<<"$rep" | jq -rs 'map(select(.level == "P0" or .level == "P1")) | first // empty | .line[:300]')
  # A last NO-GO with a finding that is a privacy hit in the card's own change (privown(), lib/followups.sh) gets
  # another fix round, up to PRIVFIXES of them (privfix counts them), and lands only once a last review finds no such hit: a
  # follow-up would land the hit on main. A hit still there after them shuts the card (after priv, cardfix()). Bugs: it was filed as a follow-up the privacy check refused; after its round, a new hit landed. Only in a public repository (privmode()): a private one's main is not published, so there such a hit lands as any finding.
  # stop: why this review ends the loop (loopstop()), empty when a fix round follows.
  # last0: the first P0 finding of a last NO-GO that ends the loop: the card lands with it filed (issue 1670); empty when that P0 gets its fix round (p1, below).
  # p1: the first P0 finding of a last NO-GO, else its first P1, with no repeat, no privacy hit and no lint-only fix before it (lintfixed: that finding is filed as a follow-up) (one still there here has had its
  # PRIVFIXES rounds: bug, a new P1 beside it gave it one more). It gets one fix round, once a card (p1fix), and a fix-only
  # review; a P0 or P1 still held after that lands as a follow-up. Bug: a P0 got no such round and landed on main at once, filed.
  priv=''; stop=''; last0=''; p1=''; p2warm='' # p2warm: the fix round is the card's one warm P2 round (p2warmed), for the warm session only (cardfix())
  if [ -n "$hard" ]; then stop=repeat
  else
    stop=$(loopstop "$res" "$((pass + rounds))" "$rebased" "$([ "${tfix:-0}" -le "${pretfix:-0}" ] || echo "$tfix")" "$lfix" "$mode" "$rep" "$wt.review" "$(reviewsnow "${wt##*/}")") # a test fix before the first review (pretest(), lib/cardland.sh: pretfix) makes no review a last one
    [ "$stop" != new-p2 ] || { d=$(fudepth "$issue") && [ "$d" -lt "$MAX_DEPTH" ]; } || stop=''; [ "$stop" != new-p2 ] || [ -n "${p2warmed:-}" ] || [ "$(findings "$wt.review" | harmonly "$wt" | jq -s 'any(.level == "P2")')" != true ] || ! fixcanresume "$wt" || { stop=''; p2warm=1; } # a card at the follow-up depth cap files none: it gets the fix round (bug: its P2s landed, declined); a review (any pass) with a P2 harm finding, while the build session is warm (fixcanresume(), lib/claudelast.sh), gets one fix round in it, once a card (p2warmed): a second such review, P3s alone, or a cold session stop (bug: known P2s landed while that session could fix them; issue 2934: review 2 on got none)
  fi
  [ -z "$stop" ] || [ "$res" = GO ] || [ "$(privmode)" != public ] || ! priv=$(privown "$wt") || [ -z "$priv" ] || [ "${privfix:-0}" -ge "$PRIVFIXES" ] || stop=''
  [ -z "$stop" ] || [ "$res" = GO ] || last0=$(findings "$wt.review" | harmonly "$wt" | jq -rs 'map(select(.level == "P0")) | first // empty | .line[:300]')
  [ -z "$stop" ] || [ "$res" = GO ] || [ -n "$hard$priv${lintfixed:-}" ] || { [ "$mode" = land ] && [ -n "${rland:-}${tland:-}" ]; } || p1=${last0:-$(findings "$wt.review" | harmonly "$wt" | jq -rs 'map(select(.level == "P1")) | first // empty | .line[:300]')}; [ -z "$p1" ] || [ -n "$p1fix" ] || { stop=''; last0=''; }
  ended=$(jq -cn --arg s "$stop" --argjson p "$pass" --argjson r "$rounds" 'if $s == "" then {} else {stop: $s, pass: $p, rounds: $r} end') # the review line, and the filed line after it, say why the loop ended: stop, with pass and rounds as they are here
  if [ -n "$stop" ] && [ -n "$priv" ]; then after=priv
  elif [ "$res" = GO ] && [ -z "$earlier" ]; then after=go
  elif [ -n "$stop" ]; then
    # A card whose issue is a follow-up at the depth cap (fudepth(), lib/fufile.sh) files none: as it lands, its P2 and P3 findings go on the self-heals list and each P0 or P1 gets its own card (capheals(), lib/fufile.sh). A depth that cannot be read counts as the cap.
    after=last; last=1; isfu=1; d=$(fudepth "$issue") && [ "$d" -lt "$MAX_DEPTH" ] && isfu=''
  # A NO-GO with no finding (an UNPROVEN line alone, say) has nothing for a fix session to fix, or to number: the card blocks with the reviewer's own line (its first UNPROVEN line, else its VERDICT line), cut at 200 characters.
  elif ! grep -Evq "$NOTFINDING" "$wt.review"; then after=nofinding; why=$(grep -m1 '^UNPROVEN:' "$wt.review" || grep -m1 '^VERDICT:' "$wt.review")
  else after=fix
    # The fix round is told this review's findings: those of earlier (by findings() key, level aside) go out of it, as the reviews after the round judge them. Bug: a GO after a fix of a finding of the port's review that earlier held too filed it, a follow-up of code already fixed. With no finding left, earlier is empty: cardland() would block one with none to file (nofiling()). A read that fails keeps earlier whole.
    [ -z "$earlier" ] || { d=$(jq -rRn --slurpfile k <(findings "$wt.review" | jq -c .key) --slurpfile e <(findings <(printf '%s\n' "$earlier") | jq -c '{line, key}') \
      '[$e[] | select(.key | IN($k[])) | .line] as $x | [inputs | select((sub("^[[:space:]]+"; "") | sub("[[:space:]]+$"; "")) | IN($x[]) | not)] | join("\n")' <<<"$earlier") && earlier=$d && { [ -n "$(leftovers <(printf '%s\n' "$earlier"))" ] || earlier=''; }; }
  fi
}
# What a bug card does after its bug-card check (bugproof.sh bugproof()), from that check's exit: close (3: every case passes on
# main without the change, so the card closes as already done), block (2: the check cannot hold, and a build session
# cannot mend it), build (another failure: one build session is told why), or nothing (0: on to the review). With
# again (the check after that build session), exit 2 still prints block, and any other failure prints unproved: the
# card blocks with the reason the check gave (BUGWHY).
bugstep() { # <the exit of bugproof.sh bugproof()> [again]
  case $1 in
    0) ;;
    2) echo block ;;
    3) [ -n "${2:-}" ] && echo unproved || echo close ;;
    *) [ -n "${2:-}" ] && echo unproved || echo build ;;
  esac
}
# Use the turn's copy even if the reader replaced it between the pick and this job.
startpicked() { # <card> <issue> <turn queue or empty>
  local CARDISSUE='' CARDQUEUE=$3
  if [ -n "$CARDQUEUE" ] && [ "$2" != 0 ]; then
    CARDISSUE=$(ghissue "$2") ||
      { echo "conveyor: card $1: cannot read #$2 from the picked queue" >&2; return 1; }
  fi
  card "$1" "$2"
}
# Whether a card's staged change is no change (exit 0), after it stages the whole worktree (cardchange(): a git call that hung is exit 0 too, its reason for cardhung(), which each caller asks first; bug: it held the card with no reason): nothing is
# staged, or the stage fails, or a main-red fix card (issue 0, no branch) stages only the links the engine staged
# (mainred.sh linksonly()). The links come with a fix, so with none they are dropped: the worktree is reset to its commit (issue
# 323). Exit 1: a change to review.
emptychange() { # <card> <issue number> <worktree> <branch, or ''>
  cardchange "$3" || return 0
  [ "$2" = 0 ] && [ -z "$4" ] && linksonly "$1" "$3" || return 1
  git -C "$3" reset -q --hard HEAD || :
}
# card()'s steps, in turn: cardtree(), cardopen(), cardbuild(), then on each pass of the review loop cardreview() and cardfix() here, cardready(), cardlanding() and landconflict() in lib/cardland.sh. Each reads and sets card()'s locals (bash's
# dynamic scope) and says in go what follows. card() sets go=end before each: a step that returns leaving it so ends
# the card, with the step's exit as card()'s; else '' (the next step), next (the next pass of the review loop),
# landed (its landing landed it) or out (its landing did not land: landconflict()).
# shellcheck disable=SC2034 # locals that only its steps in lib/cardland.sh, or settle() (lib/claim.sh), read
card() { # <card> <issue> [<branch> <tip>]
  local c=$1 n=$2 br=${3:-} tip=${4:-} wt=$CARDS/$1 issue b t pass res vis pvis pinh unclear msg d err isfu='' dec='' why ups='' fileup='' left='' rebased='' tfix='' last rc sec out merged away
  local from='' fromk='' was='' mode='' note='' old cf='' more base inh='' ib='' rv=$REVIEW yesfrom='' extra
  local yfile='' mline='' # yfile: ybase is written beside the worktree, as .approvals; mline: the brief line of the card's mockup copy (cardmockup())
  local me cc seen=none sect='' nyes=0 heldto='' vmode='' ybase rules sprompt asksaid hdr fin='' finrev earlier='' prv='' caught='' owe tdrop tsess='' cmsg rtr rrev ro='[]' pro='[]' rmsg ported='' kp='' t5=() trc ran sf='' sk='' mk='' pk='' pt='' ps='' pre='' tb=false
  local PREPASS=()
  local vrule=on rounds=0 rep hard refix='' waitsec=0 behind='[]' cpid ctree chead cseen own kept='' docpass='' docs parsecheck='' fitafter='' pfix='' # waitsec, behind: the seconds it has waited on other cards, and those cards (settle())
  local sv sc scr an ex ids fl kwp='' # kwp: the keepwarm() handle (warmon(), lib/claudelast.sh) that keeps the session a fix would resume warm from the build's end through the checks before the review (cardbuild()) and while a review pass's review and judge run (cardreview()), which warmoff() ends and records before each build, fix or rebase session (began()), an end line and card()'s return; sv, sc, an, ex: a review's survived findings, whether it found more of the same kind (donewhen.sh sameclass()), its answers and the lines it cites (donewhen.sh repeats(), answers(); excerpts.sh excerpts()); ids, fl: the fix round's numbered findings and its lines (donewhen.sh numbered(), fixlines())
  local grown='' pretested='' tbefore='' pretfix='' pretold='' # pretold: the section on pretest()'s run (pretestseen(), lib/judgerun.sh) for the review right after it, cleared once that review has run; grown: the judge was asked about the size of its change (growcheck(), lib/slices.sh); pretested: pretest() ran or was skipped, once a card, and is not due again until a test-fix round; tbefore: review while pretest() runs, the before field of its test lines (cardfailed()); pretfix: the test-fix rounds (tfix) given before the first review
  local rline='' ended='{}' stop='' finend='{}' earlyend='' fe # rline, ended, stop: a review's line before it is written, and why the loop ended (loopstop()); finend, earlyend, fe: why the loop of a port's kept review ended, and the stop the filed line carries
  local lfix='' lintfixed='' cfix='' cland='' cwaived='' adfix='' lrelint='' # lrelint: set once a review stands for the change (the end of cardreview()), so the start line of the review gate's lint run after it is not marked before "review" (lintgate(), lib/lint.sh); a pass that went on before its review (a fix of pretest()'s run, go=next) leaves it unset; cwaived: the owner's reason for letting its change past the persisted-contract check (contractgate(), lib/contract.sh), for its landed line; adfix: the reviewer's findings on its ALREADY-DONE line, which its one rebuild is told (nochange(), alreadyfix()); lfix: the change the landing gate's lint fix left, its cardpatch() (lintgate(), lib/lint.sh); lintfixed: a lint fix at the review or landing gate (lintgate() returned 2) ran after the last review fix or test fix, which clear it: the review after it gets no P0 or P1 fix round (afterreview()); cfix: the BLOCKED lines its persisted-contract fix sessions were given, one a line (contractgate(), lib/contract.sh); cland: those its landings were refused with (cardland(), lib/cardland.sh)
  local redt='' redout='' # redt, redout: the verdicts and failures of a run that passed by redelse() (cardfailed()), which cardland() reads again after its waits
  local fixtree='' rtree='' ftree='' # ftree: one `<file>\t<from>\t<to>\t<tree>` a line for each ruled finding's citations at its first ruling (judgeruled(), rulingtrees()), kept for the card (a later ruling on the same place does not replace it), which the judge is given beside fixtree to tell lines a fix round changed after that ruling (judgefindings()); fixtree: the tree before the last fix round, which holds the lines that fix deleted (excerpts()); rtree: the one the last review read, which a reused review reads again
  local after p2warm='' p2warmed='' rland='' rlrev='' rlfind='' tland='' # tland: the kept review is that of a card blocked in its Test step, whose P0 or P1 has had its fix round (resumeplan(), afterreview()); after: what follows a review (afterreview()); rland: the card lands its kept patch on its kept review, a retry by review-land's (resumeplan()); rlrev: that kept review; rlfind: the finding its block names
  local priv privfix=0 p1 p1fix='' # priv: a last-review finding that is a privacy hit in the card's own change (privown()); privfix: the fix rounds given for such hits (PRIVFIXES at most); p1: the P0 or P1 finding that gets one fix round, p1fix: that round was given
  local fixed=0 # fixed: the fix sessions this card has run, review fixes and test fixes (the round of a block's attempts entry, blockattempt(), lib/attempts.sh); each runs at the effort of its seat
  local tmain='' # tmain: set once a failed test step has fitted the card onto a main that had moved (#582)
  local voids=0 # voids: the test runs in a row that gave no result (voidrun())
  local held # held: its test step waited for main or the machine (mainred.sh mainwait(), holdwait())
  local route # route: where a failed test run goes (testroute())
  local cr # cr: a failed test line's carried and partial part (testlist.sh carriedrec())
  local mainsec=0 mwon # mwon: main's commit and the cases it waits on there (mainred.sh mainwait()); mainsec: the seconds it has waited for main to change or for the machine (mainwaited(), holdwaited()); its landed line's waitSec adds them to waitsec
  # repaired says why the repair lane passed the run or why a reviewed card or main-red fix card can land with main's failures.
  local repaired='' lane tskip='' # lane: repairlane()'s exit; tskip: why cardtest() skipped this pass's Test step (testskip(), read once before the run), so a rule changed during a run that passed does not record it as skipped
  local ins rr rseen # ins, rr: the review's instructions, and fix when it reviews the fix alone (donewhen.sh rereview()), reused when the last review stands (reusable()); rseen: reviewseen()'s section with no rereview() part, for the judge (judged())
  local ph pf pb pl vy vl=null # ph, pf: the hash and the files of the change's lint policy diff (lintpolicy()); pb: the body kept by the card it resumes; pl: the pack's lint field; vl, vy: the approval lines that are yeses to a visible change, and their count, after a stop for lint policy alone (cardready(): vislines())
  local go sx plan=0 # go, sx: what the step that returned says follows (above), and its exit; plan: 1 when its build sessions write a plan before they edit (planneed(), lib/modelpick.sh; cardbuild())
  # shellcheck disable=SC2034 # SEATCARD is read by seat() in lib/control.sh
  local SEATCARD=$n # every step of this card, its split check too, runs on the seats the control record keeps for its issue (seat(), lib/control.sh)
  trap 'warmoff; trap - RETURN' RETURN; go=end; cardtree; sx=$?; [ "$go" != end ] || return $sx # the trap: no keep-warm ping outlives card(), on any return (it runs in card()'s scope, which its steps do not inherit)
  [ -n "$br" ] || [ "$n" = 0 ] || splitcheck "$c" "$n" || { clean "$wt"; return 0; }
  # shellcheck disable=SC2034 # PICK and PICKCARD are read by line() in lib/records.sh, PICKSEAT and PICKSEATS by seat() in lib/control.sh
  local PICK='' PICKCARD='' PICKSEAT='' PICKSEATS='' # the card's pick (modelpick(), lib/modelpick.sh), which line() puts on each of its lines, and the judge's seats
  [ -n "$br" ] || [ "$n" = 0 ] || modelpick "$c" "$n"
  local slicej=''
  go=end; cardopen; sx=$?; [ "$go" != end ] || return $sx
  go=end; cardbuild; sx=$?; [ "$go" != end ] || return $sx
  msg=$(cardsubject "$c" "$issue" "$br") || { block "$c" "$n" "$wt" "the engine could not make the card's commit message, or its privacy check could not be made, so nothing landed"; return; }
  prv=$PORTREVIEW; [ "$mode" != merge ] || prv=$MERGEREVIEW; kp=$fromk/$from.patch # a merge's one review is not told that a session ported the patch (MERGEREVIEW, lib/landprompts.sh); a port after it (landconflict()) sets PORTREVIEW
  # A NO-GO is fixed and reviewed again; a NO-GO on a last review (review reviewsmax, counting the rounds a retried
  # card carries, or the one review after a landing conflict, a test fix or the landing gate's lint fix, or one that
  # repeats a finding after its fix, or one whose findings are all new and all P2 or P3, from review reviewsmin on while minorstop is on: loopstop() new-p2, save one review a card with a harm P2 while the build session is warm: afterreview()) lands with follow-ups,
  # after one fix round and a review on a P0 or P1 (none when a lint fix alone came before it: lintfixed), or after up to PRIVFIXES fix rounds on a privacy hit in its own change (afterreview()).
  # A GO card whose landing conflicts goes round once more: rebase, review. A finished loop whose landing still conflicts is ported once, as `retry` would port it.
  # Whatever the review, the changed tests pass here before anything is filed or landed.
  while pass=$((${pass:-0} + 1)); do
    go=end; cardreview; sx=$?; case $go in end) return $sx ;; next) continue ;; esac
    go=end; cardfix; sx=$?; case $go in end) return $sx ;; next) continue ;; esac
    go=end; cardready; sx=$?; case $go in end) return $sx ;; next) continue ;; esac
    go=end; cardlanding; sx=$?; case $go in end) return $sx ;; next) continue ;; landed) break ;; esac
    go=end; landconflict; sx=$?; [ "$go" != end ] || return $sx
  done
  clean "$wt"
}
# The worktree, with a branch's tip merged in, before anything asks GitHub for the issue (splitcheck(), modelpick(), cardopen()): a stray staged change blocks the card at once, not when GitHub answers. go: ''.
cardtree() {
  err=$(git worktree add -q --detach "$wt" "refs/heads/$BRANCH" 2>&1) || { block "$c" "$n" "$wt" "worktree: $err"; return; }
  [ -z "$br" ] || err=$(git -C "$wt" merge -q --squash "$tip" 2>&1) \
    || { block "$c" "$n" "$wt" "worktree: branch $br does not merge into main as it stands; rebase it on main and land it again: ${err:0:400}"; return; }
  # A staged change in the new worktree of main (a checkout hook's), before a kept patch is applied (resumeplan()), is no work of this card: it stops.
  [ -n "$br" ] || err=$(git -C "$wt" diff --cached --name-only 2>&1) || { block "$c" "$n" "$wt" "worktree: the engine could not read the staged change of the new worktree: ${err:0:400}"; return; }
  [ -n "$br" ] || [ -z "$err" ] || { block "$c" "$n" "$wt" "worktree: the new worktree already holds a staged change that is no kept work of this issue: $(paste -sd ' ' - <<<"$err" | cut -c 1-400)"; return; }
  go=''
}
# The issue a card is built and reviewed against, as gh prints it. A card of issue 0 (no GitHub issue): its local record stands in, a branch's (branchissue()), a main-red fix card's (redissue()) or a Tests page card's
# (testcardissue(), lib/testaction.sh). None is split for its size (splitcheck() above); testpick() picks a Tests page card only once released and the cards it depends on by card id landed, and retries a first block once unless it waits on the owner, a shut sibling, or a dollar limit (tcfirst(), lib/partwait.sh).
# A branch landed as a split's slice (slicetake(), lib/lane.sh) is held to the slice's own entry, its Done-when items, as the slice's card would be. A GitHub issue's body is the one the owner released, when it changed since, with the `Visible change approved:` lines the owner added since after it (relbody(), lib/pick.sh; relyes(), lib/relfix.sh), and the owner's answers `retry` kept after that (saidbody(), lib/lane.sh).
# A picked card uses the pick's list when it holds the issue body. Otherwise it asks the tracker.
# A branch with an issue always asks the tracker because land-branch reads no list.
# A read refused by GitHub's rate limit fails with 3 (ghissue(), lib/ghlimit.sh). Its stderr goes to the card's log; cardopen() blocks the card with the last line of it that names the issue (relbody(): held after the yes or its kept title gone, each saying to release it again; or changed since with its kept text gone), else with `could not read #<n>` (or `could not read the local issue record for card <c>`) and its last non-blank line, or with `(no error output)` when stderr is blank.
# Retry reads the original branch area against the picked base (branchissue()).
cardissueof() { # <card> <issue> <branch or ""> <tip> [base]
  if [ -n "$3" ] && [ "$2" = 0 ]; then
    testcardissue "$1" || branchissue "$3" "$4" "" "${5:-}"
  elif [ "$2" = 0 ]; then
    redissue "$1" || testcardissue "$1"
  else
    local v
    if [ -n "${CARDISSUE:-}" ] && [ -z "$3" ]; then v=$(jq -c 'del(.comments, .commentOwners)' <<<"$CARDISSUE") || return 1
    else v=$(ghissue "$2" "${3:+fresh}") || return
    fi
    v=$(relbody "$2" "$v") && saidbody "$2" "$v"
  fi
}
# Formats stderr from a failed cardissueof() or brief() call as one line via recwhy() (at most 300 chars): prefers the
# last line matching <ere> (leading `conveyor: ` stripped), else prefixes the last non-blank line with <what> (or
# `<what> (no error output)` when stderr has no non-blank line).
brieferrline() { # <ere> <what> <stderr>
  local l s=${3//$'\r'/}
  [ -n "${s//[[:space:]]/}" ] || { printf '%s (no error output)' "$2"; return 0; }
  l=$(recwhy "$s" "$1")
  if [[ $l =~ $1 ]]; then printf '%s' "${l#conveyor: }"; else printf '%s: %s' "$2" "${l#conveyor: }"; fi
}
# The worktree's dependencies and the brief (sprompt), with the resume of a retried card (resumeplan()). go: ''.
cardopen() {
  # Its issue's retried lines, read by prior() and carried(), kept in this shell (stdb, lib/records.sh).
  # shellcheck disable=SC2034 # GHRETRY is read by ghissue() and ghback() in lib/ghlimit.sh
  local GHRETRY=$wt.ghretry
  [ "$n" = 0 ] || stdb ask issue retried "$n" >/dev/null 2>&1 || :
  local ierr irc; issue=$(cardissueof "$c" "$n" "$br" "$tip" 2>"$wt.issueerr"); irc=$?; ierr=$(cat -- "$wt.issueerr" 2>/dev/null); rm -f -- "$wt.issueerr"; [ -z "$ierr" ] || printf '%s\n' "$ierr" >&2; [ "$irc" = 0 ] && ierr='' || { [ "$irc" != 3 ] || ! ghback "$c" "$n" "$wt" || return 0; issue=''; ierr=$(brieferrline "^conveyor: #$n([: ]|\$)" "could not read $([ "$n" != 0 ] && printf '#%s' "$n" || printf 'the local issue record for card %s' "$c")" "$ierr"); } # 3: GitHub's limit refused the read: the card is given back, not blocked (ghback(), lib/ghlimit.sh)
  # With approval off, the issue's own section and conditions still bind the review (visplan).
  yesrule "${CARDCTL:-}" || { vrule=off; rv=$REVIEWOFF; }
  # The test file of a speed-up or Optimize card (a bug card whose issue speedproof.sh speedfile() names): its build is told the
  # target (speedproof.sh speedbrief()).
  [ -z "$issue" ] || ! jq -e --arg t "$TYPE" 'any(.labels[]?; .name == $t)' <<<"$issue" >/dev/null || sf=$(speedfile "$issue") || sf=$(speedfile "$issue" "$OPTIMIZE") || sf=$(speedfile "$issue" "$REWRITE") || sf=$(speedfile "$issue" "$SPLIT") || sf=''
  # The visible-change gate before the build: seen, nyes, sect, ybase, heldto, vmode and yfile (visplan()).
  visplan
  # shellcheck disable=SC2034 # SLICEP and SLICEJ: read by sliceget() (lib/paths.sh). A follow-up whose parent (or one up its chain) has the owner's yes (inherit()); one with no GitHub issue too (its stand-in's body opens as an issue's). With the rule off, the yes goes to the build brief alone (ib), held to by no gate or review: a host project's own rules can ask the session for an approval line, and a follow-up's body names only its parent (issue 1855). A slice's parent is read once (slicepre(), lib/paths.sh), for inherit() and the brief.
  local SLICEP SLICEJ=''; slicepre "$issue" "$c"; slicej=$SLICEJ; if [ -n "$issue" ] && [ "$vrule" = off ]; then ib=$(inherit "$issue"); elif [ -n "$issue" ]; then inh=$(inherit "$issue"); fi
  # The issue's approved mockup beside the worktree (lib/mockup.sh), copied once, before the resume: resumeplan() holds a kept patch that would land with no review to the review of this copy, and a mockup stored after it reaches only the next card. 3: GitHub's limit refused a read up the follow-up chain: given back (ghback()), as for the card's own issue.
  mline=$(cardmockup "$wt" "$n" "$issue") || { [ $? != 3 ] || ! ghback "$c" "$n" "$wt" "$mline" || return 0; block "$c" "$n" "$wt" "brief: $mline"; return; }
  cc=${CARDCTL:-}; [ -n "$cc" ] || cc=$(ctl 2>/dev/null)
  # The resume of a retried card: how it takes up the kept patch of its issue's blocked cards.
  resumeplan || { block "$c" "$n" "$wt" "$err"; return; }
  # A main-red fix card commits, with its fix, the links from the files of the landing that broke a case to its test
  # file (issue 598: mainred.sh testlinks()). After the check above that the new worktree holds no staged change.
  testlinks "$c" "$wt" || { block "$c" "$n" "$wt" "the test links of the main-red record could not be staged in .conveyor/test-links.json"; return; }
  # ybase is kept beside the worktree (yesbase() reads it for the next card) once the checks of the new worktree have
  # passed: a card that stops on one of them keeps no count.
  [ -z "$yfile" ] || printf '%s\n' "$ybase" > "$wt.approvals"
  [ -z "$note" ] || echo "conveyor: card $c: $note"
  # The worktree line is written before the linking, so the linking's seconds are those of the deps line.
  # The weekly limit as the card begins: asked for here (at most every LIMIT_TTL seconds), guard or no guard,
  # so the first card of a loop has its before reading too. The landed, closed or blocked line asks again for after.
  # The accounts the card runs on are the control record's as it starts, for the whole card: the worktree line names
  # them (account; reviewAccount when its reviewer is Claude and reviews on another; none for the default login).
  # The loop's card starts on the record its guard read (CARDCTL), which pick found unchanged in its accounts.
  [ -z "$cc" ] || { ACCT=$(ctlacct "$cc") && RACCT=$(cardaccts "$cc" | sed -n 2p); [ "$RACCT" != "$ACCT" ] || RACCT=''; }
  reading >/dev/null 2>&1
  # The card's process (p_started: with pid, it names it), for health to tell a card whose process is gone; left out
  # when ps does not say when it started. Read here: inside $(...) BASHPID is that subshell's.
  # The engine commit the card runs on to its end (RAN), for what built what and for prune() (lib/install.sh).
  me=$BASHPID
  record "$c" "$n" worktree ok "$(jq -cn --arg r "$note" --argjson f "$(pidfields "$me")" --argjson e "$(ending)" --arg a "$ACCT" --arg ra "$RACCT" --arg g "$RAN" \
    '{reason:$r} + $f + (if $a == "" then {} else {account:$a} end) + (if $ra == "" then {} else {reviewAccount:$ra} end) + (if $g == "" then {} else {engine:$g} end) + $e')"
  err=$(deps "$wt") || { block "$c" "$n" "$wt" "$NODEPS: ${err:0:400}"; return; }
  record "$c" "$n" deps ok
  hdr=$(header "$vrule" 2>&1) || { block "$c" "$n" "$wt" "brief: the engine could not read the project pack $PACK: ${hdr:0:400}"; return; }
  # The brief's stderr is kept to name, in the block's reason, the issue up the follow-up chain that could not be read
  # (chainbrief(), lib/session.sh). Bug: the reason said only that the brief could not be made.
  local berr brc=1
  [ -z "$issue" ] || { b=$(brief "$c" "$issue" "$hdr" 2>"$wt.brieferr"); brc=$?; berr=$(cat -- "$wt.brieferr" 2>/dev/null); rm -f -- "$wt.brieferr"; [ -z "$berr" ] || printf '%s\n' "$berr" >&2; }
  [ "$brc" = 0 ] \
    || { [ "$brc" != 3 ] || ! ghback "$c" "$n" "$wt" "${b##*$'\n'}" || return 0
      [ -n "$ierr" ] || berr=$(brieferrline '^conveyor: .*Chain' "could not make the brief for $([ "$n" != 0 ] && printf '#%s' "$n" || printf 'card %s' "$c")" "${berr:-}")
      block "$c" "$n" "$wt" "brief: ${ierr:-$berr}"; return; }
  rules=$(cardrules "$issue") || { block "$c" "$n" "$wt" "brief: ${rules:0:400}"; return; }
  err=$(cardsettings "$wt.settings" 2>&1) || { block "$c" "$n" "$wt" "brief: the engine could not make the card settings from $CARD_SETTINGS and the hooks.json of the pack: ${err:0:400}"; return; }
  [ -z "$br" ] || b+=$'\n\n# This card skipped the build\nIts change is the change of branch '"$br"$' against main. It is already in this worktree, staged: review that change, or fix what you are told to fix in it. Do not build it again.'
  for more in "$(carried "$n" "$wt" "$c")" "$([ "$n" = 0 ] || healsbrief "$n")"; do [ -z "$more" ] || b+=$'\n\n'"$more"; done # of a card with no GitHub issue, carried() gives only its attempts record
  [ -z "$mline" ] || b+=$'\n\n'"$mline" # the copy of the issue's approved mockup, made before the resume, named in the brief (lib/mockup.sh)
  local body stamp h stored digest
  if [[ $issue == *'Plan: '* ]] && body=$(jq -r '.body // ""' <<<"$issue") && body=$(unfenced 0 "" "$body"); then
    # Filing appends its stamp after any examples in the body.
    stamp=$(grep -E '^Plan: [^[:space:]]+ [0-9a-f]{12}$' <<<"$body" | tail -n 1)
    h=${stamp##* }
    stored=$FILEDPLANS/$h.md
    if [ -n "$h" ] && [ -e "$stored" ]; then
      [ -f "$stored" ] && [ ! -d "$wt.plan.md" ] && cp "$stored" "$wt.plan.md" \
        && digest=$(p_sha256 < "$wt.plan.md") && [[ $digest == "$h"* ]] \
        || { block "$c" "$n" "$wt" "brief: plan $h changed"; return; }
      b+=$'\n\n'"Plan (the approved spec): $wt.plan.md"
    fi
  fi
  # A follow-up whose parent (or an issue up its chain) has the owner's yes: the brief says so, and the reviewer
  # is asked whether this change stays inside that yes.
  [ -z "$inh$ib" ] || b+=$'\n\n'"$(inherited_brief "$inh$ib")"; [ -z "$inh" ] || rv=$REVIEW$'\n\n'$INHERIT
  [ -z "$heldto" ] || heldbrief "$issue" "$sect" "$nyes"
  # The finding kinds the judge always accepts: the reviewer tags a finding of one with its kind (KINDS).
  old=$(judgeon) || old='[]'
  [ "$old" = '[]' ] || rv+=$'\n\n'${KINDS//'<kinds>'/"$(jq -r 'join(", ")' <<<"$old")"}
  more=$(trailerbrief "$wt") || { block "$c" "$n" "$wt" "brief: the engine could not read the commit trailers of the project pack"; return; }
  b+=$'\n\n'"$more"$'\n\n'"$(precheckbrief)"
  more=$(lintbrief "$wt") || { block "$c" "$n" "$wt" "brief: the engine could not read the lint field of the project pack, or write its lint command to $wt.briefs/lint.cmd"; return; }
  [ -z "$more" ] || b+=$'\n\n'"$more"
  sprompt=$(cardprompt "$c" "$hdr" "$rules" "$b"); askedbrief made; tn_briefsize "$c" "$rules" "$b" # askedbrief made: asksaid, the kept decisions sprompt holds (lib/decision.sh)
  d=$(jq -r '.body // ""' <<<"$issue" | sed -nE 's/^Follow-up depth: ([0-9]+)[[:space:]]*$/\1/p' | head -n 1)
  [ ${#d} -le 3 ] && d=$((10#${d:-0})) || d=''
  record "$c" "$n" brief ok "$([ -z "$d" ] && echo '{}' || echo "{\"depth\":$d}")"
  go=''
}
# The findings the resumed session of a retried card is told came back (donewhen.sh again()), in card()'s rep: those the kept
# review repeats (donewhen.sh repeats()) when its verdict stands after the last of its fix rounds (<worktree>.rounds/answered,
# cardreview(): a reused review's too), else none. It reads card()'s wt. Bugs: it compared the last round's number with the
# reviews carried, which a port's round numbers outgrow (roundno()); then it read rounds/told, which a reused review lacks.
keptrep() {
  rep=''; [ "$(verdict "$wt.review" 2>/dev/null)" != NO-GO ] || [ ! -e "$wt.rounds/answered" ] || rep=$(repeats "$wt")
}
# Ends a main-red fix card as closed, its reason the first line of <worktree>.unfixed (bugproof.sh redgreen(), redproof()): main is no
# longer red for its cases. Its change is dropped: the worktree goes. A closed line that cannot be written (bugproof.sh redclosed(): a case or a push block joined its entry as they ran, too) blocks the card, its reason without the result's "so the card closes" clause.
greenclose() { # <card> <issue number> <worktree>
  local t out err=''; [ -z "${kwp:-}" ] || warmoff "$1" # its warm lines before its closed line, which record() does not write (nochange(), lib/followups.sh)
  t=$(head -n 1 "$3.unfixed") && out=$(line "$1" "$2" closed ok "$(jq -cn --arg r "$t" --argjson e "$(ending)" --argjson w "$(waited)" '{reason: $r} + $e + $w')") && err=$(locked redclosed "$1" "$out") \
    || { t=$(head -n 1 "$3.unfixed" 2>/dev/null); t=${t/, so the card closes as already done/}; block "$1" "$2" "$3" "build: ${t%.}. ${err:-The engine could not write the closed line.}"; return; }
  redflaky "$1"
  clean "$3"
}
# The build, then the checks a bug card's change must pass before its review (or, on a retry with no build, those of
# one of the Board's fix issues: land, review, merge: a kept patch merged three ways, resumeplan()). go: '', or the card ends: blocked or closed as already fixed on main.
# shellcheck disable=SC2034 # it declares no variable of its own: mk, as the rest, is card()'s, read in lib/cardland.sh
cardbuild() {
  if [ -z "$br" ] && [ "$mode" != land ] && [ "$mode" != review ] && [ "$mode" != merge ]; then
    if dwallgone "$issue"; then
      block "$c" "$n" "$wt" "build: $GONECLOSE. Do you want to turn on mutation checks with \`conveyor.sh control rules mutwhen=test\` and retry, or close the issue?"
      return
    fi
    more=''
    [ "$mode" != session ] || more=$'\n\n# This card resumes blocked card '"$from"$'\nThe staged change in this worktree is no leftover: it is the kept work of card '"$from"$', an earlier card of this issue, applied to main as it stands. That card was blocked: '"${was:0:600}"$'\nThat change is yours now: keep, change or drop each part of it. Start from it, not from nothing: finish what the issue asks, fix the findings carried over above, and leave alone what is already right. The checks at the end (the bug-card check too) judge the whole staged change as this card\'s, that card\'s tests included.'
    if [ "$mode" = port ]; then
      base=$(git rev-parse -q --verify "$(cat "$fromk/$from.base" 2>/dev/null)^{commit}" 2>/dev/null) && base="commit $base" || base='a commit that was not recorded'
      more=$'\n\n# This card brings the change of blocked card '"$from"$' onto main\nThat card\'s change is kept as a patch, and it no longer applies to main as it stands. Do not build the change again from nothing. The patch is the file '"$fromk/$from.patch"$', built on '"$base"$'. Bring that change onto main as it is now, in this worktree, and resolve the conflicts: `git apply --3way --index` on that file applies what still fits and leaves conflict marks in the rest, and `git diff <that commit> HEAD -- <file>` shows what main changed in a file since. Read the patch in parts if it is large. Keep what main changed and what the card changed. '
      if [ -n "$fin" ]; then more+="Change nothing else: that change finished its review loop, and one review of this port alone follows. The findings carried over above are not this session's to fix: that loop fixed them or files them as follow-ups when this card lands."
      else more+='Then finish what the issue asks and fix the findings carried over above.'; fi
      more+=" The card was blocked: ${was:0:600}"
    fi
    [ "$mode" != stale ] || more=$'\n\n# The kept patch of blocked card '"$from"$' cannot be read\nBuild the issue\'s change on main as it is now. The patch is the file '"$fromk/$from.patch"$': git cannot parse it, so it was not applied; read what you can of it there for what was already worked out. The card was blocked: '"${was:0:600}"
    keptrep; [ -z "$rep" ] || more+=$'\n\n'"$(again "$rep")"
    [ -z "${adfix:-}" ] || more+=$'\n\n'"$ADFIX"$'\n'"$adfix"
    ! t=$(bugfirst "$issue") || more+=$'\n\n'"$t" # a bug card reproduces first (bugproof.sh bugfirst())
    [ -z "$sf" ] || { t=$(speedbrief "$c" "$wt" "$sf" "$issue") && more+=$'\n\n'"$t"; } \
      || { block "$c" "$n" "$wt" "brief: the engine could not read the project pack for the split allowance of $sf"; return; }; t=$(surveytimes "$issue" "$wt") || { block "$c" "$n" "$wt" "build: $t"; return; }; [ -z "$t" ] || more+=$'\n\n'"$t" # a survey card's files timed by the engine, outside buildTimeout (lib/survey.sh)
    # A main-red fix card (its entry in the main-red record names it, with no push block: redfix.sh pushred(), whose check its cases passing does not make pass)
    # whose cases all pass on main, in their one run (bugproof.sh redgreen()), closes as already done before its build session starts, as redproof() closes one after it. Not with the rule Skip the Test step on (testskip(), lib/testrun.sh): its cases do not run.
    if jq -e --arg c "$c" 'any(.reds[]?; .card == $c and .push == null and .post == null)' "$MAINRED" >/dev/null 2>&1 && ! testskip "$c" && redgreen "$c" "$wt"; then greenclose "$c" "$n" "$wt"; return; fi
    more+=$(startbrief "$wt" "$issue" "${slicej:-}" 2>/dev/null) || :; depsback "$c" "$n" "$wt" || return 0; began "$c" "$n" build # startbrief() gives its own blank line, or nothing; depsback() (lib/pick.sh), the last dependency check before the build session, gives the card back for a Depends on line its issue got after the pick
    plan=$(planneed "$issue" "$n" "${from:-}" "$c") || { block "$c" "$n" "$wt" "build: the engine could not read the issue's size. Check the project pack and retry."; return; }
    local wct; redbrief "$c" "$n" "$br"; t=$(mockupshots "$wt"); [ -z "$t" ] || more=$'\n\n'"$t$more"; t=$(willcheck "$c" "$issue" "" times) || { block "$c" "$n" "$wt" "build: the engine could not make the section What the review will check: the card records, the patterns store or the review prompt's rules could not be read"; return; }; willsplit t wct; [ -z "$t" ] || more+=$'\n\n'"$t"; t=$(buildsession "$c" "$n" "$wt" "$sprompt$more$(planbrief "$plan" "$wt")" "$plan") || { BLOCKCLASS=$(failclass "$t") block "$c" "$n" "$wt" "build: $t"; return; } # buildsession(): it may ask the owner (lib/decision.sh); more holds the build's own sections (the shots line first, mockupshots() in lib/mockup.sh, then willcheck(), lib/willcheck.sh), so a rebuild's prompt below has it too: never sprompt, which the review, the judge and every other session read; the plan section (planbrief(), lib/prompts.sh) goes to the build sessions alone, not to mutsession()'s repair, which runs with no plan
    t=$(mutsession "$c" "$n" "$wt" "$sprompt$more" build builder "$t") || { block "$c" "$n" "$wt" "build: $t"; return; }; t=$(willtimed "$wct" "$t")
    [ "$n" != 0 ] || redbrief "$c" "$n" "$br" # askowner may have added a decision to the card body
    causekept "$wt" "$issue"; checked "$c" "$n" "$wt" "$issue" "$sprompt" build "$t" || return # checked() starts the keep-warm ping (warmon(), lib/claudelast.sh) that keeps the build's session warm through the checks below and in cardreview(); each repair among them ends it (began()) and starts it again (its own checked())
    # With Prove a bug card's tests on, the tests it adds or changes must fail on main's code without the fix
    # (bugproof.sh bugproof(); a change that selects no test of its own is proved by the test files its issue's Done-when names,
    # and goes on unchecked when it names none). When none does, or it adds none, it goes back to its build session once, told why; when the check
    # still does not hold after it, the card is blocked with that reason and no review. The review is shown the
    # check's result. A bug card that speeds up one test file (speedproof.sh speedfile()) is checked by speedproof.sh speedproof() instead, and one
    # that optimizes one (speedproof.sh speedfile() with OPTIMIZE, REWRITE: Rewrite as a direct check, #778, or SPLIT: Split it, #1330) by speedproof.sh optproof(): when the change does not do what its issue's verdict
    # asks, its files cost more than the limit set for its verdict (by speedproof(), or by optproof() for a merge that removes the file), a split takes more CPU seconds than it may, or a file does not pass, the card is blocked with that reason and no review (here and, as below, before each later review: pt), its blocked line
    # carrying the check's version (SPEEDCHECK, lib/speedproof.sh). One that fixes the failures of one (speedproof.sh speedfile() with
    # FIXFAILS) is checked by speedproof.sh steadyproof(): when its file fails in one of its runs in a row, the card is blocked naming that run, with no review.
    # So are the Board's other fix issues (#189): Fix the waiting (WAITFIX), Fix hollow cases (HOLLOWFIX), Delete it (DELFILE) and Make it run alone (#190; ALONEFIX, before Make it run, whose title starts the same) by speedproof.sh fixproof() (pk), here and again before each later review on a change
    # a fix or rebase session made (pt: the tree it last held on), and Make it run (MAKERUN) by speedproof.sh runproof() now and by speedproof.sh ranproof() once its test step passed (mk).
    if ! jq -e --arg t "$TYPE" 'any(.labels[]?; .name == $t)' <<<"$issue" >/dev/null; then :
    elif sf=$(speedfile "$issue"); then
      speedproof "$c" "$wt" "$issue" "$sf" || { SPEEDCHECKED=$SPEEDCHECK BLOCKCLASS='proof check' block "$c" "$n" "$wt" "build: $(<"$wt.unfixed")"; return; }; ! cardhung "$c" "$n" "$wt" build || return 0 # cardhung(): a proof's git that did not end
    elif sf=$(speedfile "$issue" "$OPTIMIZE") || sf=$(speedfile "$issue" "$REWRITE") || sf=$(speedfile "$issue" "$SPLIT"); then
      sk=$OPTREVIEW; optproof "$c" "$wt" "$issue" "$sf" || { SPEEDCHECKED=$SPEEDCHECK BLOCKCLASS='proof check' block "$c" "$n" "$wt" "build: $(<"$wt.unfixed")"; return; }; ! cardhung "$c" "$n" "$wt" build || return 0; pt=$(cardgit "$wt" add -A && cardgit "$wt" write-tree) || ! cardhung "$c" "$n" "$wt" build || return 0; ps=$(stabilised "$wt")
    elif sf=$(speedfile "$issue" "$FIXFAILS"); then
      sk=$STEADYREVIEW; steadyproof "$c" "$wt" "$sf" || { BLOCKCLASS='proof check' block "$c" "$n" "$wt" "build: $(<"$wt.unfixed")"; return; }; ! cardhung "$c" "$n" "$wt" build || return 0
    elif { pk=$WAITFIX sk=$WAITREVIEW; sf=$(speedfile "$issue" "$pk"); } || { pk=$HOLLOWFIX sk=$HOLLOWREVIEW; sf=$(speedfile "$issue" "$pk"); } \
      || { pk=$DELFILE sk=$DELREVIEW; sf=$(speedfile "$issue" "$pk"); } || { pk=$ALONEFIX sk=$ALONEREVIEW; sf=$(alonefile "$issue"); } || { pk='' sk=''; false; }; then
      fixproof "$c" "$wt" "$issue" "$sf" "$pk" || { BLOCKCLASS='proof check' block "$c" "$n" "$wt" "build: $(<"$wt.unfixed")"; return; }
      ! cardhung "$c" "$n" "$wt" build || return 0; pt=$(cardgit "$wt" add -A && cardgit "$wt" write-tree) || ! cardhung "$c" "$n" "$wt" build || return 0
    elif sf=$(speedfile "$issue" "$MAKERUN"); then
      sk=$RUNREVIEW; mk=$sf; runproof "$wt" "$sf" || { BLOCKCLASS='proof check' block "$c" "$n" "$wt" "build: $(<"$wt.unfixed")"; return; }; ! cardhung "$c" "$n" "$wt" build || return 0
    else
      # A run on main that gave no result for a test file, twice (bugproof.sh bugproof() exit 2), is blocked with that reason: a
      # build session cannot repair the runner. A main-red fix card is proved by main's failing cases (bugproof.sh redproof()):
      # one that does not hold is blocked with that reason (exit 2), and one whose every case passes on main without
      # its change (exit 3) closes as already done, as nochange() closes a card, its change dropped.
      # bugstep() gives what each exit of the check leads to.
      bugproofed "$c" "$wt" "$issue"; trc=$(bugstep $?)
      if [ "$trc" = close ]; then
        greenclose "$c" "$n" "$wt"; return
      fi
      [ "$trc" != block ] || { BLOCKCLASS='proof check' block "$c" "$n" "$wt" "build: $(<"$wt.unfixed")"; return; }
      if [ "$trc" = build ]; then
        began "$c" "$n" build
        local bp; redbrief "$c" "$n" "$br"; bp="$sprompt$more"$'\n\n'"${BUGBUILD//'<why>'/"$BUGWHY"}"$'\n'"$(<"$wt.unfixed")"; t=$(buildsession "$c" "$n" "$wt" "$bp$(planbrief "$plan" "$wt")" "$plan") || { block "$c" "$n" "$wt" "build: $t"; return; }
        t=$(mutsession "$c" "$n" "$wt" "$bp" build builder "$t") || { block "$c" "$n" "$wt" "build: $t"; return; }
        [ "$n" != 0 ] || redbrief "$c" "$n" "$br" # askowner may have added a decision to the card body
        causekept "$wt" "$issue"; checked "$c" "$n" "$wt" "$issue" "$sprompt" build "$(jq -c --arg r "$BUGWHY" '. + {reason: $r}' <<<"$t")" || return
        bugproofed "$c" "$wt" "$issue"; trc=$(bugstep $? again)
        [ "$trc" != block ] || { BLOCKCLASS='proof check' block "$c" "$n" "$wt" "build: $(<"$wt.unfixed")"; return; }
        [ "$trc" != unproved ] || { BLOCKCLASS='proof check' block "$c" "$n" "$wt" "build: $BUGWHY"$'\n'"$(<"$wt.unfixed")"; return; }
      fi
    fi
  elif [ -z "$br" ] && [ -n "$sf" ] && { speedfile "$issue" "$OPTIMIZE" || speedfile "$issue" "$REWRITE" || speedfile "$issue" "$SPLIT"; } >/dev/null 2>&1; then
    # A retry with no build (land, review: its kept patch, after the owner's yes) of an Optimize, Rewrite or Split card, its file in sf from cardopen(): its kept patch passed optproof() after its build and before each review of its loop, so it is not run here (a stabilise check reads the build's reply, which a retry has not): its tree and STABILISED lines now are what a later fix round is checked against (pt, ps; cardreview()).
    # Bugs: a retry under review whose fix made the split slower went on to review unchecked; this was a branch of the one below, which cardopen()'s sf kept it out of.
    sk=$OPTREVIEW pt=$(cardgit "$wt" add -A && cardgit "$wt" write-tree) || ! cardhung "$c" "$n" "$wt" "$mode" || return 0; ps=$(stabilised "$wt")
  elif [ -z "$br" ] && [ -z "$sf" ] && jq -e --arg t "$TYPE" 'any(.labels[]?; .name == $t)' <<<"$issue" >/dev/null 2>&1; then
    # A retry with no build (land, review: its kept patch, after the owner's yes) of one of the Board's fix issues (#189) is checked as after a build: the kept change lands only on the proof of what lands (pk, pt), and a Make it run card only when its test step ran its file (mk).
    if { pk=$WAITFIX sk=$WAITREVIEW; sf=$(speedfile "$issue" "$pk"); } || { pk=$HOLLOWFIX sk=$HOLLOWREVIEW; sf=$(speedfile "$issue" "$pk"); } \
      || { pk=$DELFILE sk=$DELREVIEW; sf=$(speedfile "$issue" "$pk"); } || { pk=$ALONEFIX sk=$ALONEREVIEW; sf=$(alonefile "$issue"); } || { pk='' sk=''; false; }; then
      fixproof "$c" "$wt" "$issue" "$sf" "$pk" || { BLOCKCLASS='proof check' block "$c" "$n" "$wt" "$mode: $(<"$wt.unfixed")"; return; }
      ! cardhung "$c" "$n" "$wt" "$mode" || return 0; pt=$(cardgit "$wt" add -A && cardgit "$wt" write-tree) || ! cardhung "$c" "$n" "$wt" "$mode" || return 0
    elif sf=$(speedfile "$issue" "$MAKERUN"); then
      sk=$RUNREVIEW; mk=$sf; runproof "$wt" "$sf" || { BLOCKCLASS='proof check' block "$c" "$n" "$wt" "$mode: $(<"$wt.unfixed")"; return; }; ! cardhung "$c" "$n" "$wt" "$mode" || return 0
    fi
  fi
  go=''
}
# A review's lines (<card> <issue> <result> <the review line>): when the line holds a retried first attempt's judge object (.firstTry.spent.judge), that judge's line first (reviewjudge(), lib/records.sh); then the review's judge line (step judge, of review: the judge's model, effort, sec, tokens, usage and stats, the CLI its seat ran it on (cli), and judgedAt, when its call ended (judged()); unread when its call ran (sec) and gave no usage, as one that timed out, so its tokens are not read as zero, or the judge call's own unread (judgecall(): its usage only part of what it used); result failed with its reason when the judge failed; none when the line has no judge with a model: no finding, or a reused review), then the review line with its bookSec (bookstamp(), lib/records.sh), which stays the newest of the pass. The review line's judge field is unchanged: replay and the snapshot read it.
reviewlines() { local f; f=$(jq -c '.firstTry.spent | objects | select(.judge | type == "object")' <<<"$4" 2>/dev/null) || f=''; [ -z "$f" ] || reviewjudge "$1" "$2" "$f"; reviewjudge "$1" "$2" "$4"; record "$1" "$2" review "$3" "$(bookstamp "$4")"; }
# A fresh review and its judge share one retry, even when the judge or minor() turns a NO-GO into a GO.
freshreview() {
  # The review right after a fix of review findings also sees what that fix was told and changed (donewhen.sh rereview()):
  # not part of seen, so a fix that changed nothing still reuses the last review, unless that review has a round1 finding (reusable(), lib/review.sh). It reviews the fix alone, its
  # instructions opening with FIXREVIEW in place of REVIEWHEAD, unless the fix touches more than the pack's
  # review.rereviewWhole share of the change's lines (donewhen.sh fixonly()), or a retried card's (no fixtree: its session may have changed more): then the whole change.
  ins=$rv${fin:+$'\n\n'"$prv"$'\n'"The difference is the file $wt.port."}; rr=''; pinh=''; rm -f "$wt.trust" # pinh: the last review's INHERITED answer, read before this review takes its file (fixvisible()); <worktree>.trust: review() added the security check to this review (trustreview(), lib/trust.sh), which its line records as trust
  if [ "${res:-}" = GO ] && [ -z "${last:-}$fin" ] && [[ $ins == "$REVIEWHEAD"* ]] &&
    postgofix "$wt" "$ctree"; then
    rr=fix
    ins=$POSTGOFIXREVIEW${ins#"$REVIEWHEAD"}
  elif [ -n "$refix" ] && [ -n "$fixtree" ] && [[ $ins == "$REVIEWHEAD"* ]] && fixonly "$wt" "$refix"; then
    rr=fix
    ins=$FIXREVIEW${ins#"$REVIEWHEAD"}
  fi
  [ "$rr" != fix ] || pinh=$(inheritance "$wt.review")
  warmon "$c" "$n" "$wt"; redbrief "$c" "$n" "$br"; t="the engine could not write the re-review section"; rseen=$more; { [ -z "$refix$rr" ] || more+=$'\n\n'"$(rereview "$c" "$wt" "$refix" "$rr" "${vis:-}")"; } \
    && { [ ! -s "$wt.tfixseen" ] || { t=$(<"$wt.tfixseen") && more+=$'\n\n'$t && { [ "$rr" != fix ] || rseen+=$'\n\n'$t; }; }; } \
    && { [ ! -s "$wt.fitseen" ] || { t=$(<"$wt.fitseen") && more+=$'\n\n'$t && rseen+=$'\n\n'$t; }; } \
    && t=$(reviewed "$wt" "$sprompt$more$pretold" "$ins" "$active"); rc=$?
  local attempt ft='' jh reviewp3
  for attempt in 1 2; do
    [ $rc = 0 ] || { warmoff; rm -f "$wt.port"; block "$c" "$n" "$wt" "review $pass: $t"; return; }
    # The judge (judged()): a finding it declines is no finding from here on, and a review left with none is a GO; the issue tells it whether the card is a follow-up, and its area. It reads the card's prompt with reviewseen()'s section (rseen) and the fast resolver's merge (<worktree>.fitseen: what the merge may have dropped from the card), not the rereview() part: fixedbefore() gives it the last fix round's findings. While it runs, <worktree>.reviewed holds the review's fields (its usage; began() drops it), as a bench reads its cost (SWE_LIVES). REVIEWWHOLE=yes tells it this review read the whole change (not the fix alone, rr=fix, nor a port's difference, fin): its GO with no finding line takes each entry the card's reviews listed whose own file:line, the first it cites, is in a file the code changed since off its list (healsnone(), lib/review.sh).
    jh=''; [ "$attempt" != 1 ] || [ "$active" = '[]' ] || [ -e "$wt.firsttry" ] || jh=1
    # Judge and minor must agree on which findings survive this attempt.
    reviewp3=$(ctl 2>/dev/null | jq -r '.rules.P3' 2>/dev/null)
    redbrief "$c" "$n" "$br"; printf '%s\n' "$t" > "$wt.reviewed"; t=$(JUDGEHOLD=$jh REVIEWWHOLE=$([ -n "$rr$fin" ] || echo yes) judged "$c" "$n" "$wt" "$sprompt$rseen" "$t" "$issue" "$fixtree" "${ftree:-}" "$active"); warmoff
    ! jq -e '.judge.stalled | strings' <<<"$t" >/dev/null 2>&1 || { t=$(judgecommit "$c" "$n" "$wt" "$t"); jq -c '{step: "review"} + . | .stalls = ((.stalls // 0) + 2)' <<<"$t" > "$wt.spent"; block "$c" "$n" "$wt" "review $pass: $(jq -r .judge.failed <<<"$t")"; return; } # a judge that stalled twice (judgecall(): judge.stalled) blocks the card, as a review that stalled twice does (reviewed()), its line priced with the review's fields and the judge's stalls added
    # With P3 off, list P3 findings unless the fixer needs them for a missing hold.
    minor "$wt" "$t" "$reviewp3"
    if [ "$attempt" = 1 ] && [ "$active" != '[]' ] && [ ! -e "$wt.firsttry" ] && [ "$(verdict "$wt.review")" = GO ] && [ "$(reviewverdict "$wt.review" "$active")" = none ]; then
      rm -f "$wt.judge.hold" "$wt.judge.said" "$wt.judge.said.pre" "$wt.review.pre" "$wt.judge.raw"
      warmon "$c" "$n" "$wt"
      t=$(reviewed "$wt" "$sprompt$more$pretold" "$ins" "$active" "$t"); rc=$?
      continue
    fi
    t=$(judgecommit "$c" "$n" "$wt" "$t")
    if judgeruled "$t"; then ft=$(cardgit "$wt" write-tree) || ! cardhung "$c" "$n" "$wt" "review $pass" || return 0; [ -z "$ft" ] || ftree=$(rulingtrees "$wt" "$t" "$ft" "${ftree:-}"); fi
    break
  done
  pretold=''; rm -f "$wt.port"; tb=false; [ ! -e "$wt.trust" ] || tb=true # pretold: the section on pretest()'s run, for this review alone
  go=''
}
# One pass's review: the review gate and the checks before a review, then a review session and its judge, or the
# review it reuses or keeps, its verdict in res and its line, still to be written, in rline. go: '', or prereview()'s or pretest()'s (next: a fix round, no review).
# shellcheck disable=SC2034 # pc and active are local: docpass, as the rest, is card()'s, read in lib/cardland.sh
cardreview() {
  redbrief "$c" "$n" "$br"
  # A staged change that is no change (emptychange(): a main-red fix card's links alone too) goes to nochange().
  ! emptychange "$c" "$n" "$wt" "$br" || { ! cardhung "$c" "$n" "$wt" "review $pass" || return 0; nochange "$c" "$n" "$wt" "$sprompt"; return; }
  # The review gate (lintgate(), lib/lint.sh): a fix of lint findings changed the change, so a kept review, a kept patch's review (land) and a test pass no longer stand for it, and the review of this pass reads all of it; a fix that left no change goes to nochange() as above.
  # A pending parse check of a merge onto main (mergeparse(), lib/cardland.sh) runs before the review gate, on a pass with a kept review or a kept patch's landing too: a pack's
  # lint reads a file that does not parse as a finding, and its lint fix would run with no word of the merge. Its fix session is a fix round with no review (go next, pass not counted),
  # and, as a lint fix does, it changed the change: no kept review or kept patch's landing stands for it (bug: the next pass kept the review of the merge before the fix).
  # pc: the check was pending; a lint fix below sets it pending again, for prereview() to run on what that fix left (bug: the fix could leave a file that does not parse).
  local pc=${parsecheck:-}
  go=end; mergeparse; sx=$?; [ -z "${parsecheck:-}" ] || { [ "$go" != next ] || { pass=$((pass - 1)); docpass=''; kept=''; refix=''; [ "$mode" != land ] || mode=''; }; return $sx; }
  lintgate "$c" "$n" "$wt" "$issue" "$sprompt" "$br"; case $? in 1) return ;; 2) lintfixed=1; parsecheck=$pc;! emptychange "$c" "$n" "$wt" "$br" || { ! cardhung "$c" "$n" "$wt" "review $pass" || return 0; nochange "$c" "$n" "$wt" "$sprompt"; return; }; kept=''; docpass=''; refix=''; [ "$mode" != land ] || mode='' ;; esac; bugreproof "$c" "$n" "$wt" "$issue" "review $pass" || return # a bug card's proved test that a fix, test-fix or rebase session changed is proved again before this review or landing (bugcase.sh)
  local active
  active=$(reviewactive "$issue") \
    || { block "$c" "$n" "$wt" "review $pass: the engine could not read the Done-when items"; return; }
  if [ "$mode" = land ] || { [ -n "${LANDHEALSFIX:-}" ] && printf '%s\n' 'USER-VISIBLE: no' 'VERDICT: GO' > "$wt.review"; }; then
    # Landing from the kept patch: the kept review is this change's review, and it let the card land (a GO, or a
    # last review's NO-GO), so there is no review here and no review line. A review after this is this card's first. So too `heals fix`'s branch (landbranch() heals-fix, lib/lane.sh): its proof, checks and judge stand for the review, a GO written as its review file (a write that fails leaves it reviewed).
    res=$(reviewverdict "$wt.review" "$active"); vis=$(visible "$wt.review" any); pass=0; pretested=1 # pretested: a card that starts from a kept review runs no tests before a review (pretest())
  elif [ -n "$kept" ]; then
    # landconflict() keeps the review only for a documentation clash with the same non-Markdown patch, no doubt
    # about the merge and no *.md difference from either the reviewed tree or main. With kept set, no review runs
    # or counts. A Markdown edit needs fresh review even when the test pass stands (docpass).
    res=$(reviewverdict "$wt.review" "$active"); vis=$(visible "$wt.review" "$vmode"); pass=$((pass - 1)); kept=''
  else
    # Same-file cards review in parallel: no claim and no wait before a review. They line up only to land (at
    # settle() below), and a card is reviewed again there only when an earlier landing changed the lines it changed,
    # or when an ordered card went past it and main moved meanwhile (then even when its patch still applies).
    # A change grown past the pack's split.growFiles, or a split part's past split.partFiles (growcheck(), lib/slices.sh): asked once a card; split, its one
    # fix session dropped the slices' parts, so this review reads the whole change, not that fix alone, and the
    # review gate runs again on what that fix left; a change it left empty goes to nochange(). Once asked (grown), each later review, and the review after a lint fix of the split's pass, first checks the change against the open slices of a stopped grown filing (growbeside(), lib/grow.sh), as growcheck() does: not a split part's (issue 0), which has no GitHub follow-ups. Bug: a fix session added a file of such a slice after the one check, and the change landed beside it.
    if [ -z "$grown" ] && [ -z "$br" ]; then growcheck "$c" "$n" "$wt" "$issue" "$sprompt"; case $? in 1) return ;; 2) refix=''; cardgit "$wt" add -A || ! cardhung "$c" "$n" "$wt" "review $pass" || return 0
      lintgate "$c" "$n" "$wt" "$issue" "$sprompt" "$br"; case $? in 1) return ;; 2) lintfixed=1; parsecheck=$pc; [ "$n" = 0 ] || growbeside "$c" "$n" "$wt" || return ;; esac; docpass=''; ! emptychange "$c" "$n" "$wt" "$br" || { ! cardhung "$c" "$n" "$wt" "review $pass" || return 0; nochange "$c" "$n" "$wt" "$sprompt"; return; }
      # The split's fix and this lint fix may change a proved test after the check above (a lint finding unlocks it, lintgate()): its proof runs again before this review. Bug: a proved test changed here went to review unproved.
      bugreproof "$c" "$n" "$wt" "$issue" "review $pass" || return ;; esac; elif [ -z "$br" ] && [ "$n" != 0 ]; then growbeside "$c" "$n" "$wt" || return; fi
    # A fix or rebase session changed a Fix the waiting, Fix hollow cases, Delete it or Make it run alone card (pk), or an Optimize, Rewrite or Split one (its STABILISED lines too, ps): its check runs again on what this review reads (speedproof.sh rechecked()), and the card is blocked when it no longer holds.
    if [ -n "$pk$pt" ] && rechecked "$wt" "$pt" "$pk" "$ps"; then
      ! cardhung "$c" "$n" "$wt" "review $pass" || return 0; if [ -n "$pk" ]; then fixproof "$c" "$wt" "$issue" "$sf" "$pk"; else optproof "$c" "$wt" "$issue" "$sf"; fi || { SPEEDCHECKED=$([ -n "$pk" ] || echo "$SPEEDCHECK") BLOCKCLASS='proof check' block "$c" "$n" "$wt" "review $pass: $(<"$wt.unfixed")"; return; }
      ! cardhung "$c" "$n" "$wt" "review $pass" || return 0; pt=$(cardgit "$wt" add -A && cardgit "$wt" write-tree) || ! cardhung "$c" "$n" "$wt" "review $pass" || return 0; [ -n "$pk" ] || ps=$(stabilised "$wt")
    fi
    # The review sees the card's commit trailers beside the diff, the D<n> lines of the last checked reply, the Assumed: lines of the card's sessions (<worktree>.assumed), the optional quoted `## Reuse` section from the pre-edit plan, and the advisory test-edits summary when positive.
    loadseen || return
    # What this review reads, kept on its line: the staged change (its patch-id, and its tree, from which a judge replay rebuilds
    # it after a fix round replaced it, lib/replay.sh), the main commit and what it is shown beside the diff (seen: the trailers,
    # D<n> lines, Assumed: lines, Reuse plan excerpt and advisory test-edits summary above). A review due on the same four (patch-id, tree, main, seen) as the card's last review is that review again
    # (reusable()), with no review session. Not the one review of a port, which reads the port's difference, not the change alone.
    # The tree is held (heldtree()) only by a review that reads it: here the one reused, else the call after pretest()
    # below. Bug: it was held here, and a pass that prereview() or pretest() ended with no review kept its tree through git gc.
    cpid=$(cardpatch "$wt"); ctree=$(git -C "$wt" write-tree 2>/dev/null); chead=$(git -C "$wt" rev-parse HEAD 2>/dev/null)
    if [ -z "$fin" ] && t=$(reusable "$c" "$cpid" "$chead" "$cseen" "$ctree"); then
      heldtree "$wt" >/dev/null; warmoff; began "$c" "$n" review; echo "conveyor: card $c: its staged change, main, trailers, D<n> lines and Assumed: lines are those of its last review: that review stands, with no review session"; fixtree=$rtree rr=reused tb=false
    else
      local ptree=$ctree phead=$chead
      prereview; sx=$?; [ -z "$go" ] || return $sx; pretest; sx=$?; [ -z "$go" ] || return $sx; go=end; began "$c" "$n" review; cpid=$(cardpatch "$wt"); ctree=$(heldtree "$wt"); chead=$(git -C "$wt" rev-parse HEAD 2>/dev/null) # first the checks with no model call on the tree this review reads (prereview(), lib/cardland.sh: go next, a fix round with no review), then the card's changed tests, once before its first review session (pretest(), lib/cardland.sh): a fail goes to a test-fix round, and this pass ends with no review; a fail fitted onto a main that moved (cardfailed()) and passed there leaves the review another patch and main commit, read again; a pass leaves go '', set back to end, so a block below still ends the card
      if [ "$chead" != "$phead" ] || [ "$ctree" != "$ptree" ]; then
        loadseen || return
      fi
      # The one review of a port reads what the port changed: the kept patch against the staged change.
      if [ -n "$fin" ]; then
        finrev=$(<"$wt.review")
        diff -u --label kept --label ported <(sed '/^index /d' "$kp") \
          <(git -C "$wt" diff --cached --binary --no-renames | sed '/^index /d') > "$wt.port"
        [ $? -le 1 ] || { rm -f "$wt.port"; block "$c" "$n" "$wt" "review $pass: the engine could not compare the port with the kept patch"; return; }
      fi
      ins=$rv; [ ! -f "$wt.mockup.html" ] || ins+=$'\n\n'"$(mockupreviewshots "$wt")"
      rv=$ins freshreview; sx=$?; [ -z "$go" ] || return $sx; go=end
    fi
    scr=$refix; refix=''; tfixclear "$wt"; rm -f "$wt.fitseen" # the test fix's section (tfixseen(), lib/failat.sh) and the fast resolver's merge's (fithigh(), lib/claim.sh), in the review above, not in seen, are this review's alone, reused or not
    pvis=${vis:-}; res=$(reviewverdict "$wt.review" "$active"); vis=$(visible "$wt.review" "$vmode"); unclear=''; [ "$rr" != fix ] || vis=$(fixvisible "$wt.review" "$vis" "$pvis" "$pinh") || { block "$c" "$n" "$wt" "review $pass: the engine could not keep the last review's USER-VISIBLE answer in the review of the fix"; return; } # fixvisible(): keep the last yes on no/matches, or the last differs on a missing or invalid answer
    [ -n "$vis" ] || { [ "$res" = none ] || unclear=": it does not hold exactly one USER-VISIBLE line, written as asked"; res=none; }
    [ "$res" = none ] || [ ! -d "$wt.rounds" ] || { : > "$wt.rounds/answered"; [ "$rr" = reused ] || : > "$wt.rounds/told"; } # a review with a verdict answered the fix rounds before it, until the next round (donewhen.sh rounded()): told, which resumeplan() reads, not for a reused one, written before the round (bug: a retry's first review lost the round's finding ids and diff); answered, which keptrep() reads, for a reused one too, as the loop blocks on its repeats
    # A NO-GO's line names the findings that came back after a fix round told to fix them (survived: id, rounds), for the Board.
    # Every review's line keeps its answers on the findings fix rounds were told, each beside its first location
    # and proof (donewhen.sh answers()), so a review that blocks or ends the loop keeps them too.
    sv='[]'; [ "$res" != NO-GO ] || sv=$(repeats "$wt" | jq -sc 'map({id, rounds})'); sc=false; [ "$res" != NO-GO ] || sc=$(sameclass "$wt" "$scr") || sc=false; [ "$sc" = true ] || sc=false # sc: sameClass on the line, which the next fix brief reads (fixprompt()), against the fix round this review answered (scr, kept from refix above; none after a lint fix)
    an=$(answers "$wt")
    # doneWhenHolds: the D<n> its `DONE-WHEN: D<n> holds` lines name, which the reason leaves out (UNRECORDED); the
    # Board reads them on demand (history donewhen). excerpts: the lines its findings cite, from the tree it read
    # (excerpts(), lib/excerpts.sh), which the Board reads on demand too (history excerpts); after a fix round, also
    # from the tree before that fix (fixtree), which holds the lines the fix deleted; a reused review, from the tree the review it reuses read (rtree).
    ex=$(excerpts "$wt" "$fixtree"); rtree=$fixtree; fixtree=''
    # The line is written once the loop's end is known (stop, below); a review with no verdict blocks with it here. Its tail, the review's recorded lines (no USER-VISIBLE or VERDICT line; their last 60, TAIL in records.sh), as the reason is cut at 1500 characters: on a NO-GO, and on a GO with an OUTSIDE, SELFHEALS or DECLINED line, which the Board lists.
    # Its rollout: the actions its ROLLOUT lines name; on a GO of a review session of the whole change or of the fix alone (not a port's difference or a reused review), [] when it names none, as that GO says the change needs none (cardready(), lib/cardland.sh); one of the fix alone was told the actions in force (rereview()). Bug: its GO naming none kept a NO-GO's migration the fix took out. Its scope: fix for a review of the fix alone (fixonly()), reused for a last review that stands (reusable()), whole otherwise; the one review of a port (fin: it reads the port's difference from the kept patch, <worktree>.port) has portDiff true in place of a scope, a name an older check leaves for a newer reader where a scope it does not know is bad (pylib/schema.py), so a count can tell what each review read.
    rline=$(grep -Ev "$UNRECORDED" "$wt.review" | jq -cRs --arg res "$res" --argjson t "$t" --arg v "$vis" --argjson k "$(counts "$wt.review")" --arg p "$cpid" --arg ct "$ctree" --arg m "$chead" --arg s "$cseen" --argjson sv "${sv:-[]}" --argjson sc "$sc" --argjson an "${an:-[]}" --argjson tr "$tb" --arg rr "$(if [ -n "$fin" ]; then echo port; else printf '%s' "$rr"; fi)" \
      --argjson ro "$(rollouts "$wt.review" ROLLOUT)" --argjson h "$(reviewholds "$wt.review")" --argjson ex "${ex:-[]}" --argjson pl "$(proofline "$wt" | jq -Rsc 'split("\n") | {match: map(select(. == "match")) | length, differs: map(select(. == "differs")) | length, none: map(select(. == "none")) | length}')" --argjson gosession "$([ "$res" = GO ] && [ "$rr" != reused ] && [ -z "$fin" ] && echo true || echo false)" \
      'sub("\n+$"; "") as $r | $t + {reason:$r,visible:$v,counts:$k,proofLines:$pl,patch:$p,main:$m,seen:$s} + (if $ct == "" then {} else {tree: $ct} end) + (if $res == "NO-GO" or ($r | test("(^|\n)(OUTSIDE|SELFHEALS|DECLINED): ")) then {tail: $r} else {} end) + (if $sv == [] then {} else {survived: $sv} end) + (if $sc then {sameClass: true} else {} end) + (if $an == [] then {} else {answers: $an} end) + (if $h == [] then {} else {doneWhenHolds: $h} end) + (if $ro != [] or $gosession then {rollout: $ro} else {} end) + (if $ex == [] then {} else {excerpts: $ex} end) + (if $tr then {trust: true} else {} end) + (if $rr == "port" then {portDiff: true} else {scope: (if $rr == "" then "whole" else $rr end)} end)')
    [ -n "$rline" ] || rline='{}' # the grep finds no line in a review of only unrecorded lines: that is no failure
    if [ "$res" = none ]; then
      reviewlines "$c" "$n" "$res" "$rline"
      if [ -n "$unclear" ]; then block "$c" "$n" "$wt" "review $pass ended without one clear verdict$unclear"
      else block "$c" "$n" "$wt" "review $pass: $(reviewproblem "$wt.review" "$active")"; fi
      return
    fi
  fi
  [ "$res" != none ] || { block "$c" "$n" "$wt" "review $pass: $(reviewproblem "$wt.review" "$active")"; return; }
  lrelint=1 go='' # a review stands for the change (card()'s lrelint)
}
# What follows the review (afterreview()): its line is written (with why the loop ended: ended), then the card is shut (privshut(), lib/cardland.sh), blocks on a NO-GO with no finding or at a fix round whose work folder is gone, goes to a fix round (go: next) or goes on to land (go: '').
# shellcheck disable=SC2034 # last and isfu: card()'s, read by cardlanding() (lib/cardland.sh) when a warm-only fix round finds its session cold
cardfix() {
  # rl: this review's line, whose judge's reasons go with the fix round's findings (rounded()).
  afterreview; local rl=$rline dwh=''; [ -z "$rline" ] || reviewlines "$c" "$n" "$res" "$(jq -c --argjson e "$ended" '. + $e' <<<"$rline")"; rline=''
  [ "$after" != priv ] || { privshut "$c" "$n" "$wt" "$issue" "$priv" "$pass"; return; }
  [ "$after" != nofinding ] || { block "$c" "$n" "$wt" "review $pass is NO-GO with no finding to fix: ${why:0:200}"; return; }
  if [ "$after" != fix ]; then mode=''
  else
    # A kept patch landed with no review (land) is reviewed after this fix, as after lintgate's fix.
    [ -d "$wt" ] || { block "$c" "$n" "$wt" "fix: the card's work folder $wt is gone, so the step did not start"; return; }; [ "$mode" != land ] || mode=''; [ -z "$priv" ] || { privfix=$((${privfix:-0} + 1)); echo "conveyor: card $c: a finding of its last review is a privacy hit in its own change, so it goes to fix round $privfix of $PRIVFIXES for it: ${priv:0:200}"; } # its work folder gone (#2713: removed under a card in flight, as by a restart), the card blocks here, its reason naming the folder: a fix session run in an empty place made no change and blocked with a reason that did not
    [ -z "$p1" ] || { p1fix=1; echo "conveyor: card $c: its last review holds a P0 or P1 finding, so it goes to one fix round and a review of that fix: ${p1:0:200}"; }
    lintfixed=''; locked giveway "$c" "$wt" fix; began "$c" "$n" fix
    old=$(cardgit "$wt" write-tree) || ! cardhung "$c" "$n" "$wt" fix || return 0; dwh=$(dwhold "$wt" "$old" "$issue"); more=''; [ -z "$rep" ] || more=$'\n\n'"$FIXBACK"$'\n\n'"$(again "$rep")" # dwh: the Done-when evidence the review read, which a fix that changes nothing keeps (dwheld(), lib/dwwhy.sh), so reusable() can take that review again
    # The fix is told the accepted findings only: a finding the judge declined (a DECLINED line) or found outside the change (an OUTSIDE line, filed when the card lands), a P3 listed only
    # (a MINOR line, minor()), a plain opening line (a NOTE line, reviewnotes()), or a rollout action (a ROLLOUT line, no defect), is not its to fix. Each finding it is told is led by its id (donewhen.sh numbered(), fixlines()).
    # It runs on the fix seat (seat(): the builder's unless the control record sets fix). Its round's number is one no round in the folder has (roundno()), and its entry in the attempts record, which the next fix prompt and a retry's brief show (fixattempt(), lib/attempts.sh), is written when it and its mutation check's resumes end, with the last reply: checked() can run a session that replaces that reply, and can block the card.
    ids=$(numbered "$wt") && fl=$(fixlines "$wt" "$ids") || { block "$c" "$n" "$wt" "fix: the engine could not give the review's findings their ids"; return; }; bugunlock "$wt" "$ids"; bugdecided "$wt" "$n" "${from:-}" "$issue" # an accepted finding at a proved test unlocks it (bugproof.sh bugunlock()), and so does the owner's answer kept since the block of the card whose work this one took up (bugdecided())
    local context
    context=$(fixcontext "$wt" "$ids" "$rl") || { block "$c" "$n" "$wt" "fix: could not read staged changes, test locks or judge reasons"; return; }
    local fp fd wct; redbrief "$c" "$n" "$br"; fp=$(willcheck "$c" "$issue" "$ids" times) || { block "$c" "$n" "$wt" "fix: the engine could not make the section What the review will check: the card records, the patterns store or the review prompt's rules could not be read"; return; }; willsplit fp wct; fd=$(mockupshots "$wt"); [ -z "$fd" ] || fp=$fd${fp:+$'\n\n'$fp}; fd=$(fixprompt "$fp" "$fl$more" "$(attemptkey "$n" "$c")" "$rl" "$context"); fd=${fd#"${fd%%[!$'\n']*}"}; [ -z "$fp" ] || fp=$'\n\n'$fp; fp=$(fixprompt "$sprompt$fp" "$fl$more" "$(attemptkey "$n" "$c")" "$rl" "$context"); rm -f "$wt.p2cold"; [ -z "${p2warm:-}" ] || { : > "$wt.p2warm"; p2warmed=1; }; t=$(ASSUMEDALL=1 session "$wt" "$fp" fix fix "$fd" "$sprompt") || { [ ! -e "$wt.p2cold" ] || { rm -f "$wt.p2cold" "$wt.p2warm"; echo "conveyor: card $c: $t: review $pass ends the loop as new-p2, its findings filed"; after=last last=1 isfu='' stop=new-p2 mode='' go='' ended=$(jq -cn --argjson p "$pass" --argjson r "$rounds" '{stop: "new-p2", pass: $p, rounds: $r}'); record "$c" "$n" loopend ok "$ended"; return 0; }; rm -f "$wt.p2warm"; block "$c" "$n" "$wt" "fix: $t"; return; }; rm -f "$wt.p2warm" # ASSUMEDALL: its reply's Assumed: lines replace the kept ones it is shown (assumedshown(), lib/donewhen.sh), and a reply with none withdraws them all (assumedkeep(), lib/donewhen.sh); p2warm: a fix round for the warm session only, which session1() runs no session for once that session went cold (lib/session.sh), so the card lands with its findings filed, as afterreview() would have ended it (isfu: new-p2 held under the follow-up depth cap), and a loopend line gives the review's line, written with no stop before the wait, its stop (the Board's reviewStops, the track's and history reviews' loopEnd); fd: the fix's delta, fixprompt() of the shots line (mockupshots(), lib/mockup.sh), the willcheck section and the attempts record as they are now, without the card prompt: session1() tells it in place of fp to a warm session it resumes that did not compact and was told sprompt as it is now, its attempts section aside (fixwarm(), lib/claudelast.sh)
    fixed=$((fixed + 1)); local fr mt=0 nt fa; fr=$(roundno "$wt" "$((pass + rounds))"); t=$(mutsession "$c" "$n" "$wt" "$fp" fix fix "$t") || mt=1 # mutsession() before fixattempt(): a resume's reply tells the round's final diff
    # fa: the round's last reply; when the last resume failed (mt), only the reply kept before it (<worktree>.mutreply, mutsession()),
    # never <worktree>.out (whose result is the failed resume's error, even when the fix itself left no reply); when it ended well
    # with no reply, fall back to <worktree>.mutreply (bugs: a failed resume left the entry with no approach, the provider's error, or the fix's reply instead of the first resume's)
    fa=''; if [ "$mt" = 0 ]; then fa=$(lastreply "$wt.out"); [ -n "$fa" ] || fa=$(cat "$wt.mutreply" 2>/dev/null); else fa=$(cat "$wt.mutreply" 2>/dev/null); fi; rm -f "$wt.mutreply"
    fixattempt "$(attemptkey "$n" "$c")" "$c" "$wt" "$fr" "$pass" "$res" "$fa" "$ids" "$rl" || :; [ "$mt" = 0 ] || { block "$c" "$n" "$wt" "fix: $t"; return; }; t=$(willtimed "$wct" "$t"); checked "$c" "$n" "$wt" "$issue" "$sprompt" fix "$t" || return
    # This fix round's findings, with their ids, and the diff it made, for the review after it (donewhen.sh repeats(), rereview()).
    mkdir -p "$wt.rounds" && cardgit "$wt" add -A && nt=$(cardgit "$wt" write-tree) && dwheld "$wt" "$dwh" "$nt" "$issue" && git -C "$wt" diff "$old" "$nt" > "$wt.rounds/$fr.diff" \
      && rounded "$wt" "$fr" "$ids" "$rl" && refix=$fr && fixtree=$old || ! cardhung "$c" "$n" "$wt" fix || return 0
    go=next; return
  fi
  go=''
}
# The resume of a retried issue or a card given back with kept work (resumewas(), lib/issues.sh).
# The last kept review of its blocked cards comes along (its findings go in the brief,
# and stay kept if this card blocks before a review of its own), and the last kept patch is applied when it still
# applies. No build and no review only when that review is the review of that patch: both kept by the same card
# (in its kept folder, or beside its worktree when it could not be moved there). A legacy review-land retry (rland)
# uses that kept review or, when the patch no longer applies, ports the patch and reviews the port.
# A card blocked in its Test step (testkept(), lib/issues.sh) starts at its tests from the kept patch.
# A patch that no longer applies is still used: git merges it three ways first (keptmerge(), lib/claim.sh), once; when that merge fails or leaves a conflict, a session brings it onto main. A clean merge for a card that would go on to a session goes on as a patch that applied; one for a card that would land with no review, or whose review loop had finished, gets no session and one review of the merged change (mode merge: the port's one review, fin), then its tests and landing: a merge git made alone never lands unreviewed. Only one git cannot parse is given up, or one whose
# issue's section of what customers or staff will see changed since its review (keptway() build, below): that card is built from nothing.
# It reads card()'s n, br, wt, issue, heldto and inh, and sets its from, fromk, was, mode (land, review,
# session, port, merge, stale, or none: built from nothing), note, fin, finend, pro, rounds and tland (a Test-step block's kept patch), and the files
# beside the worktree that come with the kept patch (review, rerun, keptat, linted for an owner's yes, trailers, covered, stabilised, assumed, bugproved, outside, effects, rounds). It fails, with the
# reason in err, when the card must block: a kept patch it could not take out again, or retried lines it could not read (cardtree() has checked the new worktree holds no staged change).
resumeplan() {
  local prev d t rev='' kw='' crev='[]' yk='' m3='' tried='' mg='' kv # m3: the kept patch was merged three ways onto main (keptmerge()); tried: that merge was tried for a card that would go on to a session; mg: merged for a card that would land with no review or whose loop had finished, kv: its kept review's verdict; yk: the kept patch that no longer applies is one yeskept() holds for; rev: the kept review prior() found; kw: keptway()'s answer for a kept patch; crev: the review lines of the kept-patch chain this card carries (pro and rounds are read from them)
  if [ -z "$br" ] && prev=$(prior "$n" "$([ "$n" != 0 ] || resumewas "$c")") && [ -n "$prev" ]; then
    from=$(jq -r .card <<<"$prev"); fromk=$(jq -r .kept <<<"$prev"); was=$(jq -r .reason <<<"$prev"); rev=$(jq -r .review <<<"$prev")
    [ -z "$rev" ] || cp "$rev" "$wt.review"
    rland=''; [ "$(jq -r '.by // ""' <<<"$prev")" != review-land ] || ! { [ "$rev" = "$fromk/$from.review" ] || [ "$rev" = "$CARDS/$from.review" ]; } || [ "$(verdict "$wt.review")" = none ] || rland=1
    if [ -n "$from" ]; then
      if git -C "$wt" apply --index "$fromk/$from.patch" 2>/dev/null || { [ -z "$rland" ] && { ! yeskept "$prev" && ! testkept "$prev" "$n" || { [ -n "$issue" ] && d=$fromk/$from.body && { [ -e "$d" ] || d=$CARDS/$from.body; } && kw=$(keptway "$issue" "$d"); [ "$kw" = review ]; }; } && ! { [[ $was == "rebase onto main conflicts: "* ]] && { [ "$rev" = "$fromk/$from.review" ] || [ "$rev" = "$CARDS/$from.review" ]; } && [ -s "$wt.review" ] && [ "$(verdict "$wt.review")" != none ]; } && tried=1 && keptmerge "$wt" "$fromk/$from.patch" && m3=1; }; then # the three-way try here only for a card that would go on to a session: not one that lands with no review (yeskept(), testkept() or rland, unless keptway() below would send it to a session: the issue changed since its review), nor one whose review loop had finished (the merge branch below)
        # What the tests of the blocked card had passed (block(); revive() for a card whose process was gone), with the commit of the run that passed each (testlist.sh keptadd()),
        # which a later reuse of its pass names (testcache.sh reusedrec()): its run goes on from there, as a run again does, on main as it is now (rerunsince()).
        cp "$fromk/$from.rerun" "$wt.rerun" 2>/dev/null || :; cp "$fromk/$from.keptat" "$wt.keptat" 2>/dev/null || :
        mode=session; note="resumed from the kept patch of card $from: one session, then review"; [ -z "$m3" ] || note="merged the kept patch of card $from onto main: one session, then review"
        if yeskept "$prev"; then mode=land; cp "$fromk/$from.linted" "$wt.linted" 2>/dev/null || :; note="landing from the kept patch of card $from: no build and no review"; elif testkept "$prev" "$n"; then mode=land; tland=1; note="starting at the tests from the kept patch of card $from: no build and no review"; fi
        [ -z "$rland" ] || { mode=land; note="landing from the kept patch of card $from, blocked by its review again after review-retry: no build and no review, its review's findings filed as follow-ups"; }
      elif [ -z "$tried" ] && [ -r "$fromk/$from.patch" ] && { [ "$rev" = "$fromk/$from.review" ] || [ "$rev" = "$CARDS/$from.review" ]; } && [ -s "$wt.review" ] && kv=$(verdict "$wt.review") && [ "$kv" != none ] && keptmerge "$wt" "$fromk/$from.patch"; then # a card that would land with no review, or whose review loop had finished (no try above), with a kept review that has a verdict: a clean three-way merge gets the port's one review (fin) with no session before it; a land case goes through the land checks below as a plain apply would (tland too), and one still land after them is the merge mode (mg, below). Not clean: keptmerge() put the worktree back at HEAD, and the port branch runs.
        cp "$fromk/$from.rerun" "$wt.rerun" 2>/dev/null || :; cp "$fromk/$from.keptat" "$wt.keptat" 2>/dev/null || :; m3=1 mg=1 fin=$kv mode=merge note="merged the kept patch of card $from onto main: no session, one review of the merged change"; if [ -n "$rland" ] || yeskept "$prev"; then mode=land; elif testkept "$prev" "$n"; then mode=land tland=1; fi
      elif [ -r "$fromk/$from.patch" ] && git apply --numstat "$fromk/$from.patch" >/dev/null 2>&1; then
        mode=port; note="the kept patch of card $from no longer applies to main: one session brings it onto main, then review"
        # Its loop finished: only a landing conflict blocked it, and the kept review is the review of that patch (a GO, or a last NO-GO whose follow-ups are filed once it lands); or a retry by review-land;
        # or its card stopped for the owner's yes after that review (yeskept(): yk; bug: it went round the full loop again). One review of the port alone, then tests and landing.
        if { [[ $was == "rebase onto main conflicts: "* ]] || [ -n "$rland" ] || { yeskept "$prev" && yk=1; }; } &&{ [ "$rev" = "$fromk/$from.review" ] || [ "$rev" = "$CARDS/$from.review" ]; } \
          && [ -s "$wt.review" ] && fin=$(verdict "$wt.review") && [ "$fin" != none ]; then
          note="the kept patch of card $from finished its review loop and no longer applies to main: one session brings it onto main, then one review of that port alone"
        else fin=''; fi
      else
        mode=stale; note="the kept patch of card $from cannot be read: built from nothing"
      fi
      [ -z "$fin" ] || finend=$(keptend "$n" "$from") # why the kept loop ended, for the filed line of a port's or a merge's one review (keptend(), lib/claim.sh)
      # Its commit trailers, the COVERED-BY lines of its replies (speedproof.sh hollowproof()), their STABILISED lines (speedproof.sh stabilised()) and their `Assumed: ` lines (assumedkeep(), lib/donewhen.sh) come with its patch (a card that
      # lands from it has no session to write them again, its deleted hollow cases are checked again on them, a fix whose reply names no cause keeps them, and the review of the kept patch is shown the guesses it is built on); so do, whatever the patch, the findings its judge found outside its change and the kinds it gave the findings (judged()), which this card files when it lands. So does the record of its proved test files (bugcase.sh bugkeep()): a session of this card that changes one has it proved again before the review (bugreproof()).
      [ "$mode" = stale ] || for t in trailers covered stabilised assumed bugproved; do cp "$fromk/$from.$t" "$wt.$t" 2>/dev/null || cp "$CARDS/$from.$t" "$wt.$t" 2>/dev/null; done; for t in outside effects; do cp "$fromk/$from.$t" "$wt.$t" 2>/dev/null || cp "$CARDS/$from.$t" "$wt.$t" 2>/dev/null || :; done
    fi
  fi
  # A kept patch lands unreviewed only on the issue its review read (keptway(): the body its card kept when it stopped for the yes, on a landing conflict, or in its Test step). A body changed
  # since: the patch is built on and reviewed against the issue as it is now. A section of what customers or staff will see changed since: the issue asks for another change, built from
  # nothing, a port too (bug: it ported the refused change); the old block reason (was) goes too, so its own landing conflict gets its port (landconflict(); bug: it was skipped). Not for a retry by review-land: its card kept no body, and the owner's standing order lands it.
  if { [ "$mode" = land ] || [ "$mode" = port ] || [ "$mode" = merge ]; } && [ -n "$issue" ] && [ -z "${rland:-}" ]; then
    [ -n "$kw" ] || { d=$fromk/$from.body; [ -e "$d" ] || d=$CARDS/$from.body; kw=$(keptway "$issue" "$d"); } # once a card: the three-way try above may have asked it already, of the same issue and body (d set there)
    case $mode:$kw in
      land:review) mode=session; note="resumed from the kept patch of card $from: the issue changed since its review: one session, then review"; [ -z "$m3" ] || note="merged the kept patch of card $from onto main: one session, then review" ;;
      *:build) git -C "$wt" reset -q --hard 2>/dev/null || { err="worktree: the kept patch of card $from could not be taken out of the worktree"; return 1; }
        rm -f "$wt.rerun" "$wt.keptat" "$wt.trailers" "$wt.covered" "$wt.stabilised" "$wt.assumed" "$wt.bugproved"; mode='' fin='' was=''; note="the issue's section of what customers or staff will see changed since the review of the kept patch of card $from: built from nothing" ;;
    esac
  fi
  # The owner's yes with a condition: the kept review was written before that line was, so nothing has held the change
  # against the condition. The reviewer does (an unmet condition is a finding, and its fix session builds it). Not so for a card blocked in its Test step on the issue as its review read it, approval lines word for word (tland, keptway() wait, sameyes()): that review came after the line and held the change to it.
  [ "$mode" != land ] || [ -z "$issue" ] || { [ -n "${tland:-}" ] && [ "$kw" = wait ] && sameyes "$d" "$issue"; } || ! conditional "$issue" \
    || { mode=review; note="reviewing the kept patch of card $from against the condition of $OWNER's yes: no build"; }
  # Held to the section approved before the build (heldto): a kept review that did not say the change matches it was
  # not asked (or said it differs, and no second yes has come since), so the kept patch is reviewed against it: no build.
  [ "$mode" != land ] || [ -z "$heldto" ] || [ "$(visible "$wt.review" any)" = matches ] \
    || { mode=review; note="reviewing the kept patch of card $from against the change $OWNER approved before the build: no build"; }; [ "$mode" != land ] || [ -n "${rland:-}" ] || mockupsame "$fromk/$from.mockup.html" "$wt.mockup.html" || { mode=review; note="reviewing the kept patch of card $from against the approved mockup stored since its review: no build"; } # The approved mockup: the kept review read the copy its card kept (block(), lib/push.sh); this card's copy (made before, cardopen()), when it is another (or one where it read none), is a spec no review held the change to, so the kept patch is reviewed against it, with no build. Not for a retry by review-land: the owner's standing order lands it, as above.
  # A follow-up whose parent (or an issue up its chain) has the owner's yes (inh): a kept review that gave no INHERITED
  # answer was not asked whether the change stays inside that yes, so the kept patch is reviewed again (no build):
  # the card neither lands unasked nor blocks on the same review at every retry. So is one whose answer was
  # "beyond": that answer was given against the approval line as it was then, and the yes up the chain may since
  # have grown to cover the change; only a kept "part" lands unreviewed.
  [ "$mode" != land ] || [ -z "$inh" ] || [ "$(inheritance "$wt.review")" = part ] \
    || { mode=review; note="reviewing the kept patch of card $from: is its visible change part of the yes of #$(jq -r .from <<<"$inh")? No build"; }
  [ "$mode" != port ] || [ -z "$yk" ] || [ -z "$fin" ] || { [ "$kw" != review ] && { [ -z "$issue" ] || ! conditional "$issue"; } && { [ -z "$heldto" ] || [ "$(visible "$wt.review" any)" = matches ]; } && { [ -z "$inh" ] || [ "$(inheritance "$wt.review")" = part ]; }; } || { fin='' finend='{}'; note="the kept patch of card $from no longer applies to main: one session brings it onto main, then review"; } # The port of an approved kept patch (yk) has one review of it alone only where that patch would land unreviewed: a body changed since its review (keptway() review), a yes with a condition, a held section the kept review did not match or an inherited yes with no kept "part" (as above) give it the full loop (fin empty).
  [ -z "$mg" ] || if [ "$mode" = land ]; then mode=merge; tland=''; note="merged the kept patch of card $from onto main: no session, one review of the merged change"; elif [ "$mode" != merge ]; then fin='' finend='{}'; fi # a kept patch merged three ways (mg) never lands unreviewed: one still land after the checks above gets the one review of the merged change (merge), then its tests (not tland: no start at the tests); one sent to a review or a session by them, or built from nothing, goes round the full loop (no fin)
  if [ -n "${rland:-}" ] && [[ $mode =~ ^(land|port|merge|review|session)$ ]]; then rlrev=$(cat "$wt.review") || rlrev=''; rlfind=${was#the fix for }; rlfind=${rlfind% did not hold after *}; else rland=''; fi # A retry by review-land that carries its kept patch keeps the kept review (rlrev, afterreview()) and the finding its block names (rlfind, "the fix for <finding> did not hold after ...": followups() files it released); one built from nothing is no such retry.
  # pro: the rollout actions of the retried cards whose kept patch this card carries ($from, the one whose kept patch that one resumed, and so on back to one built from nothing):
  # `retry` moved their review lines out, and a new review replaces the kept one, so its landing reads them (ro, cardready()): the newest review line with a rollout, one that
  # names any or a GO of the whole change or of the fix alone ([] when it names none). Bugs: a patch `retry --fresh` discarded brought its action back; so did a NO-GO's that its card's GO replaced,
  # and a GO's that a GO after the retry replaced (R234). The chain stops before a card whose kept patch `retry` made from its branch (branchPatch, retry(), branchmark()): its reviews, and those of the cards before it, saw the patch that one replaced. Bug: `retry --fresh` of a land-branch card counted the dropped patch's reviews as rounds and carried their rollout.
  # One read gives the chain's review lines and port lines (crev): pro is the reviews' rollout actions, and rounds (below) counts the reviews.
  if [ -n "$from" ] && [ -n "$mode" ] && [ "$mode" != stale ]; then
    # shellcheck disable=SC2034 # pro: card()'s, read by cardready() (lib/cardland.sh)
    crev=$(stdb ask issue retried "$n" | jq -cs --argjson n "$n" --arg f "$from" 'map(select(.issue == $n)) as $l
      | def up: . as $c | ($l | map(select(.card == $c and .step == "worktree")) | first | .reason // ""
          | select(test("built from nothing") | not) | capture("kept patch of card (?<c>c[A-Za-z0-9-]+)").c) // null; def bp: . as $c | any($l[]; .card == $c and .step == "blocked" and .branchPatch == true);
      [limit(100; $f | select(bp | not) | recurse(up | select(. != null and (bp | not))))] as $chain
      | [$l[] | select((.step == "review" or (.step == "rebase" and .port == true)) and (.card | IN($chain[])))]') \
      && pro=$(jq -c '[.[] | select(.step == "review" and has("rollout")) | .rollout] | last // []' <<<"$crev") \
      || { err="worktree: the engine could not read the rollout actions of the retried cards of the issue"; return 1; }
  fi
  # A card that takes up the kept patch of a loop that did not finish carries that loop's review rounds: the round
  # limit counts every review of the issue's retried cards, not just this card's. So does a kept patch reviewed again
  # with no build: a NO-GO there is fixed and goes round the loop. Not the port of a finished loop: its loop ended,
  # and this review checks something new.
  # Its fix rounds' findings and diffs come with them, so a finding that comes back is known as one (donewhen.sh repeats()).
  # Only the reviews of that loop count: those of the cards whose kept patch this card carries (crev, the lines pro
  # is read from). A card's id is its own, so another project's cards are not in the chain; the lines' repo is not
  # read, as a project renamed in host.json keeps its chain. Bug (issue 1071): every review line of the issue in the
  # retried file was counted, another chain's and another project's too, so a card's first NO-GO could be its last review.
  # After an automatic port (landconflict() marks its rebase line port), only the reviews after the port's own review count: those before it ended a loop, and the port's review checked
  # the port alone. Bug (issue 1385): 3 reviews, a port and 2 reviews carried 5 rounds (then 2): a last review.
  if [ "$mode" = session ] || [ "$mode" = review ] || { [ "$mode" = port ] && [ -z "$fin" ]; }; then
    rounds=$(jq '(to_entries | map(select(.value.step == "rebase")) | last | .key) as $p | if $p == null then length else .[$p + 2:] | length end' <<<"$crev" 2>/dev/null) || rounds=0
    [[ $rounds =~ ^[0-9]+$ ]] || rounds=0
    # Rounds still beside the old worktree are the ones its block could not move (a folder of that name in the kept folder stopped it, so that one is not the history): those are copied.
    if [ -d "$CARDS/$from.rounds" ]; then cp -R "$CARDS/$from.rounds" "$wt.rounds" 2>/dev/null; else cp -R "$fromk/$from.rounds" "$wt.rounds" 2>/dev/null; fi
    # A last round no review with a verdict answered (no <worktree>.rounds/told, cardreview(): the card blocked before its review, or the review ended with none or blocked
    # unrecorded): this card's first review is told it (refix, rereview()). Bug: the record lines were counted to find it, and a review that blocked with no line, or a port, put that count off, so it was not told.
    [ -e "$wt.rounds/told" ] || { refix=$(jq -rs 'last | .round // empty' "$wt.rounds/findings.jsonl" 2>/dev/null); [[ $refix =~ ^[0-9]+$ ]] || refix=''; }
  fi
  return 0
}
# The visible-change gate before the build (card()). Approve before build (the rule at the top): an issue whose section names a change and that has an approval line holds the card to that section (heldto).
# An approval line is the owner's yes to what a card shows only when it was written after a card of the issue stopped
# for that yes. ybase is the count of approval lines when the last one stopped (kept beside its card, carried by
# every card after it). A section saying nothing visible changes: with no such stop, the lines there are now.
# A section naming a change: it holds the card until a card stopped for differing from it (or for not saying whether it matches) and an approval line has come since; however many lines it had before any such stop,
# they are all yeses to the section, not to something else a build shows. After a stop for lint policy alone, only the yeses to a visible change count (visyes(), lib/lint.sh, on the body kept by the card resumeplan() takes up, read here before it runs). Bug: a lint approval held the card to a section added after it, and a review saying `matches` landed it.
# It reads card()'s n, c, br, issue and vrule, and sets its seen, nyes, sect, ybase, heldto, vmode and yfile.
visplan() {
  local p v from='' fromk='' # p, from, fromk: prior()'s line and the card whose kept body lintkept() reads, as resumeplan() reads them; v: the visible-change yeses (visyes())
  if [ -n "$issue" ]; then
    seen=$(jq -r "$SEE"' seen' <<<"$issue" 2>/dev/null) || seen=none
    nyes=$(jq -r "$SEE"' approvals' <<<"$issue" 2>/dev/null) || nyes=0
    sect=$(jq -r "$SEE"' section // ""' <<<"$issue" 2>/dev/null) || sect=''
  fi
  local minimum=1
  ybase=$nyes
  if [ "$vrule" = off ]; then
    vmode=any
    [ "$seen" = change ] || { [ "$nyes" != 0 ] && conditional "$issue"; } || return 0
    minimum=0 # An explicit section binds even before the first yes.
  elif [ "$seen" = nothing ]; then
    ybase=$(yesbase "$n"); [[ $ybase =~ ^[0-9]{1,3}$ ]] || ybase=$nyes
    yfile=1
    return 0
  elif [ "$seen" != change ]; then
    return 0
  fi
  if [[ $nyes =~ ^[0-9]+$ ]] && [ "$nyes" -ge "$minimum" ] && { [ -n "${br:-}" ] || ! p=$(prior "$n" "$([ "$n" != 0 ] || resumewas "$c")") || [ -z "$p" ] || { from=$(jq -r .card <<<"$p"); fromk=$(jq -r .kept <<<"$p"); }; } \
    && v=$(visyes "$(lintkept)" "$issue") && [ "${v:-$nyes}" -ge "$minimum" ]; then
    ybase=$(yesbase "$n")
    if [[ $ybase =~ ^[0-9]{1,3}$ ]]; then yfile=1; else ybase=''; fi
    [ -n "$ybase" ] && [ "${v:-$nyes}" -gt "$ybase" ] || { heldto=1; vmode=held; }
  fi
  return 0
}
# The visible-change gate after a review that would let the card land (card(); the rule is told there). A card held to
# the approved section (heldto) goes on when the review says its change matches it, and stops when it differs or the
# review did not say. One not held to a section stops for a visible change in product code with no yes of its own,
# unless its reviewer says the change is part of an inherited yes (inh): then yesfrom names the issue whose yes it lands on.
# It reads card()'s c, wt, issue, vrule, heldto, vis, nyes (vy in its place after a stop for lint policy alone: cardready()), vl, seen, ybase, inh, ph and pf, and sets its yesfrom, more
# and old. It fails when the card must stop, with the reason in err and the issue body this review read written to
# .body beside the worktree (visstopbody(), lib/lint.sh: with the lint policy hash when ph is set, and the visible-change yeses vl, marked visible: each approval line after it is a yes to both). The count of visible-change yeses (y) goes to .approvals beside it
# on a held card's stop, and on a stop of one not held only when its section said nothing visible changes (seen=nothing): visplan() compares the next count with it, so both count the same lines. Bug: it kept the count of every approval line, a lint yes too, so a visible yes after the stop did not raise the count above it.
visgate() {
  local said y=${vy:-$nyes} # said: the review's answer on the inherited yes (inheritance()); y: the visible-change yeses
  if [ -n "$heldto" ] && git -C "$wt" diff --cached --no-renames --name-only | productpaths; then
    case $vis in
      matches) echo "conveyor: card $c: what it shows matches the change $OWNER approved before the build" ;;
      "differs: "*) printf '%s\n' "$y" > "$wt.approvals"; visstopbody "$issue" "$ph" "${vl:-null}" > "$wt.body"; err="${YES}it differs from the change approved before the build: ${vis#differs: }${pf:+; it also changes lint policy: $pf}"; return 1 ;;
      *) printf '%s\n' "$y" > "$wt.approvals"; visstopbody "$issue" "$ph" "${vl:-null}" > "$wt.body"; err="${YES}the review did not say whether it matches the change approved before the build${pf:+; it also changes lint policy: $pf}"; return 1 ;;
    esac
  elif [ "$vrule" = on ] && [ -z "$heldto" ] && [ "$vis" != no ] && git -C "$wt" diff --cached --no-renames --name-only | productpaths \
    && { [ "$y" = 0 ] || { [ "$seen" = nothing ] && [ "$y" -le "$ybase" ]; }; }; then
    more=''
    if [ -n "$inh" ]; then
      said=$(inheritance "$wt.review"); old=$(jq -r .from <<<"$inh")
      case $said in
        part) yesfrom=$old ;;
        "beyond: "*) more=" (it goes beyond the yes of #$old: ${said#beyond: })" ;;
        *) more=" (the review did not say whether it is part of the yes of #$old)" ;;
      esac
    fi
    [ -n "$yesfrom" ] || { [ "$seen" != nothing ] || printf '%s\n' "$y" > "$wt.approvals"; visstopbody "$issue" "$ph" "${vl:-null}" > "$wt.body"; err="$YES${vis#yes: }$more${pf:+; it also changes lint policy: $pf}"; return 1; }
    echo "conveyor: card $c: its visible change is part of the change $OWNER approved in #$yesfrom: the yes is inherited"
  fi
  return 0
}
