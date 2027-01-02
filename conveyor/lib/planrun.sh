# SPDX-License-Identifier: Apache-2.0
declare -F gh_run >/dev/null 2>&1 || . "${BASH_SOURCE[0]%/*}/tracker.sh" || return 1 # gh_run()
# The planner: `conveyor.sh plan start | seed | step | mockup | draft | recover | resend | repair | resume | stop | list` (commands/plan.sh). A plan is a talk between the
# owner and one model, on the CLI, model and effort the owner names at its start (planseat()): no belt seat, no
# askmodel() (lib/askmodel.sh), no builder model in its place. The plan's state is this host's, in PLANS:
#   index.lock          taken first (planlocked()). `plan list` upgrades from shared to exclusive for pending edits.
#   spend.jsonl         the planning spend ledger, one line a run: {plan, run, time, cli, model, effort, usd, step};
#                       usd null when the run's usage could not be priced (stepsusd(), lib/records.sh). A review seat's
#                       line has review and seat in place of run (lib/planreview.sh).
#   <id>/artifacts/, <id>/reviews/  the plan's decisions, mockups and specs and its review rounds (lib/planreview.sh).
#   <id>/lock           the plan's own lock, taken second.
#   <id>/plan.json      its record, each write to a new file then moved over it (plansave()): {id, planRev (1 at the
#                       start, one more at each write), cli, model, effort (none on a plan seeded with no seat, until its
#                       first turn), planusd (its cap in dollars), state (seeded: made from a spec with no run yet, planseed(); running,
#                       done, stopped, failed, refused or timed out), run (last run number, 0 before the first), runId (launch token), pid and pstart (its live
#                       runner), kind and startedAt of that run, created, updated, reason, and mockupRun (the last mockup turn's run, plango()) once
#                       there is one, draftRun (the last draft turn's run, plango()), draftFrom ({of: plandraftof(),
#                       mockup: the newest version, decisions or null, acceptedFindings: the accepted versions at launch}),
#                       adminOnly (with issueTarget: true for a Local Markdown issue, else false, planmember()),
#                       incorporatedFindings (the last successful draft's acceptedFindings, planfinish()),
#                       draftOf (draftFrom's of, when a draft saved its batch, plandraftsave()),
#                       batchStale (true from a spec change, planspecstore(), until the next batch is saved),
#                       spec (the metadata of artifacts/spec/spec.md) and specWas (that of the spec it replaces, or null:
#                       there only while that replacement is not finished, planspecsettle()),
#                       draftPoints (filing faults at the last save and any unreadable answer since then),
#                       repairRun and repairRev (the targeted repair run and its revision at launch),
#                       draftRepair (the repair note when the saved draft's issues block was repaired, plandraftsave();
#                       removed when another batch replaces it, prvput(), planeditfinish(), plandraftsave()),
#                       and ground, the grounding state of its runs once one has started: running (set as a run
#                       starts, before its worktree is made), complete (its worktree made and the plan holds 1 or
#                       more decisions, plangrounded()) or failed (no worktree, or a run ended with no decision in the plan),
#                       planrun() and planfinish(), with no planRev more (planground()); plan list gives pending for a record with none}.
#   <id>/messages.jsonl the talk, one message a line: {run, role (user or assistant, or note: the engine's, as a
#                       decision block of the answer not saved, plandecsave(), or a repaired draft note, plandraftsave()),
#                       text, time}, mode on new user lines ("" for chat, mockup, draft, resend or repair), draftOnly on a
#                       draft's (the line of its text that only draft turns are given, plandraftonly()), formatError and
#                       draftFrom on an unreadable draft answer, and on an assistant line
#                       usd (the run's spend, planfinish(); none on a line written before it was added) and mockup:
#                       the version its mockup turn saved, or null (planline()). A generated version keeps its sha256 and from paths here.
#   <id>/events.jsonl   the runs' events, one a line, only ever added to: {run, kind: start, time, cli, model, effort}
#                       (and sharedAccount: true when the run spends the cards' Claude account, plango()),
#                       {run, kind: text, time, text} as the model writes, {run, kind: saved, time, artifact} and
#                       {run, kind: note, time, level (error for a decision block not saved, plandecsave(), or info for
#                       a repaired draft, plandraftsave()), text},
#                       {run, kind: end, time, state, reason, usd} (no usd on an event written before it was added). A
#                       reader keeps the count of lines it has read as its cursor and reads on from there.
#   <id>/runs/<n>.out   run n's CLI output less mockup deltas, and <n>.err its errors; <n>.cap when the run was cut at the
#                       plan's cap (planwatch()); <n>.<runId>.prompt its prompt from its start (plango()) until it ends;
#                       <n>.cli the pid of its CLI and its start (planrun(), planclilive()); <n>.wt once its worktree
#                       is made (planrun(), plangrounded()). A live mockup can have <n>.preview.html and <n>.preview.json.
# A run reads only: it works in a detached worktree of main ($CARDS/plans/<id>.<n>) that no one may write, with the
# CLI's read-only tools (planexec()). A resend starts fresh with just the answer and format errors.
# Each turn starts fresh. The prompt supplies the context for that turn. A plan's
# runs, errors and spend are written under PLANS alone: no card record, control record or limit mark, so a plan that
# fails, spends or meets a rate limit stops no card. Sourced by commands/plan.sh.
PLANS=$ST/plans
PLANUSD0=20      # a plan's cap in dollars when its start gives no --usd
PLANLIMIT=1800   # the seconds one run may take
PLANTICK=5       # the seconds a quiet Codex run waits before its session file is read again (planwatch())
# The form of a decision and its blocks in an answer (jq/plandecision.jq), and the limits of the blocks a turn saves
# (plandecsave()): the blocks read in one turn, the decisions of one plan, the bytes of one block.
PLANDECJQ=$(<"$CODE/jq/plandecision.jq")
PLANDECTURN=12
PLANDECMAX=20
PLANDECBYTES=65536
# The owner's message of a draft turn (`plan draft`, plancmd() and plango()), whose answer the engine saves as the plan
# and its batch: the form of the answer. The rules of form that the filing's checks apply (pfdraftcheck(),
# commands/plan-file.sh; planissues and heldcheck(), commands/parts.sh) are in PLANFORM, which plandraftmsg() puts
# after it. Bug: the message named some of those rules only, so each draft that followed it met the next check.
PLANDRAFT='Write the plan and its issues from the decisions as chosen and the newest mockup. Answer with one fenced block that starts with three backticks and the word plan and holds the plan as Markdown (if the plan contains triple-backtick code fences, wrap the outer block in four backticks, ````plan, or tildes, ~~~plan), and one fenced block that starts with three backticks and the word issues and holds a JSON array of 1 to 40 objects with title, body and planItems. Escape every quote mark, backslash and line break inside a JSON string. Prefer one standalone issue for a small, cohesive change. Conveyor can split large issues automatically. Only for distinct phases, put the parent issue first, then its parts in the order they land. The plan and each body follow the rules below.'
PLANFORM=$HERE/lib/plan-issue-form.md # the rules of form of a plan and its issues, the one text of them a planner gets
# The text events of a run, from its CLI's output lines (TATEXT, lib/testaction.sh): Claude's, Codex's, OpenCode's and agy's.
PLANTEXT="($TATEXT) as \$t | {run: \$n, kind: \"text\", time: (now | todate), text: \$t}"
plandie() { echo "conveyor: $1" >&2; return "${2:-2}"; } # <why> [exit]
# The message of a draft turn: PLANDRAFT, the text of PLANFORM, then the rule on the tests a change needs (testneed(),
# lib/paths.sh), a blank line between. Exit 2 when PLANFORM is missing or holds no text, as a draft without its rules
# fails the filing's checks, or when the core card rules lack that rule.
plandraftmsg() {
  local f t
  t=$(testneed) || return 2
  f=$(cat -- "$PLANFORM" 2>/dev/null) && [ -n "${f//[[:space:]]/}" ] \
    || { plandie "the rules of form of a plan's issues, $PLANFORM, are missing or empty: install the plugin again (/plugin install conveyor-belt@conveyor-belt); no draft started"; return; }
  printf '%s\n\n%s\n\n%s' "$PLANDRAFT" "$f" "$t"
}
# <a draft's message, plandraftmsg()>: its one line that no other turn is given, the one with the words PLANDRAFTKEY.
# plango() keeps it with the message, so plantalk() can leave it out of later turns even after the form changes. Exit 2
# when not exactly one line has the words: a reworded form must not put the line in each later prompt unseen.
PLANDRAFTKEY='stored or shared state'
plandraftonly() {
  local x
  x=$(grep -F -- "$PLANDRAFTKEY" <<<"$1") && [[ $x != *$'\n'* ]] \
    || { plandie "the rules of form of a plan's issues, $PLANFORM, do not have exactly one line with \"$PLANDRAFTKEY\": install the plugin again (/plugin install conveyor-belt@conveyor-belt); no draft started"; return; }
  printf '%s' "$x"
}
planok() { [[ ${1:-} =~ ^[0-9a-f]{12}$ ]] && [ -f "$PLANS/$1/plan.json" ]; } # <id>: a plan of this host
# The plans folder made, it and each folder and file under it open to its owner alone (an older one made with the umask
# too, at each plan command: plancmd()): the talks are private, and only the planner may change a record or the ledger.
# Bug: with the umask 0002 another user of the host read the talks and one of the checkout's group could edit plan.json
# and spend.jsonl, and a folder made before the fix stayed open until a plan started or changed; with the plans folder
# alone closed, a user who had opened a plan's folder before kept reading and editing it through that handle. Files are
# closed too: a hard link to one from outside the plans folder reaches it with no folder of it. Bug: with folders alone
# closed, such a link to a mode-664 spend.jsonl kept its group write. A file or folder that goes while this runs (one
# renamed away by prvput() or plansave(), a filing's folder, commands/plan-file.sh) is no fault. Bug: `chmod -R` that
# met a file renamed away failed the command, so a Board refresh failed during a save.
planhome() {
  local x
  mkdir -p "$PLANS" || return 1
  while IFS= read -r -d '' x; do
    chmod go-rwx "$x" 2> /dev/null || [ ! -e "$x" ] || return 1
  done < <(find "$PLANS" \( -type d -o -type f \) -perm /077 -print0 2> /dev/null)
}
# <id> <command...>: the command run with the plans' index lock held, then the plan's own: always in that order.
planlocked() {
  local id=$1; shift
  planhome || return 1
  ( exec {PIX}>>"$PLANS/index.lock" && flock "$PIX" && exec {PLK}>>"$PLANS/$id/lock" && flock "$PLK" \
      && planeditfinish "$id" && planvisible "$id" "$1" && planspecsettle "$id" && "$@" )
}
# <id> <jq filter> [jq option...]: plan.json changed by the filter, written to a new file then moved over it. The
# caller holds the plan's lock.
planwrite() {
  local f=$PLANS/$1/plan.json n
  n=$f.$BASHPID
  jq -c "${@:3}" "$2" "$f" > "$n" && mv -f "$n" "$f" || { rm -f "$n"; return 1; }
}
# <id> <jq filter> [jq option...]: plan.json changed by the filter, with planRev one more than the file on disk and
# updated now. The caller holds the plan's lock.
plansave() { planwrite "$1" "($2) | .planRev += 1 | .updated = \$now" "${@:3}" --arg now "$(clock)"; }
planevent() { printf '%s\n' "$2" >> "$PLANS/$1/events.jsonl"; } # <id> <event json>
planrevdie() { plandie "plan $1 is at planRev $2, not $3: it changed since it was read; nothing changed"; } # <id> <rev> <wanted>
# <id> <planRev, or "" for any> <command...>: the command run only while plan.json is at that planRev, else refused
# (exit 2) with nothing changed. The caller holds the plan's lock, so no run starts between the check and the command.
planat() {
  local id=$1 want=$2 rev
  shift 2
  rev=$(jq -r '.planRev' "$PLANS/$id/plan.json") || return 1
  [ -z "$want" ] || [ "$rev" = "$want" ] || { planrevdie "$id" "$rev" "$want"; return; }
  "$@"
}
PLANSPENT='if any(.usd == null) then null else (map(.usd) | add // 0) end'
# <id>: what the plan has spent, the sum of its ledger lines; null when one of them has no price.
planspent() {
  [ -s "$PLANS/spend.jsonl" ] || { echo 0; return 0; }
  jq -sc --arg p "$1" '[.[] | objects | select(.plan == $p)] | '"$PLANSPENT" "$PLANS/spend.jsonl"
}
. "$HERE/lib/planrename.sh" || exit 1
. "$HERE/lib/planlaunch.sh" || exit 1
# <message file | ->: the owner's message, which has some text. A relative file is read from the folder the command
# was called in (CALLED, lib/records.sh), not from main, where conveyor.sh runs.
planmsg() {
  local m f=$1
  [[ $f == /* || $f == - ]] || f=$CALLED/$f
  if [ "$f" = - ]; then m=$(cat); else [ -f "$f" ] && m=$(<"$f") || { plandie "the message file $1 cannot be read; nothing started"; return; }; fi
  [[ $m == *[![:space:]]* ]] || { plandie "the message is empty; nothing started"; return; }
  printf '%s' "$m"
}
# <run> <role> <text> [<JSON object of more fields>]: the talk's line of a message, {run, role, text, time}, mockup null
# on an assistant's line, and those fields: mockup, the version a mockup turn saved (planmocksave()): the Board reads a
# mockup turn by it, not by its text, and an assistant's line with no mockup (saved before it was written) by its text.
# The text goes to jq on stdin: Linux starts no program with one argument over 128 KiB, and a planner's mockup page can
# be larger (bug: its answer was never kept).
planline() {
  local x=${4:-}
  [ -n "$x" ] || x='{}'
  printf '%s' "$3" | jq -nc --rawfile text /dev/stdin --argjson n "$1" --arg r "$2" --arg now "$(clock)" --argjson x "$x" \
    '{run: $n, role: $r, text: $text, time: $now} + (if $r == "assistant" then {mockup: null} else {} end) + $x'
}
# The Claude account a plan's run uses, "" for the default login, else why there is none (exit 1). Through a proxy
# (proxyroute(), the builder's route), which spends no usage limit, the builder's account; on the subscription the
# first of the default login and the host's accounts (acctnames()) whose usage limit the guard does not read for the
# cards (subaccts(), guardread()), so a plan cannot spend the quota that holds the cards back: those of the project's
# seats and of the seats the record keeps for each issue (`control card`: SEATCARD, as cardheld() of lib/pick.sh reads
# them). Bug: with Codex project seats and a Claude builder for one issue, a plan ran on that card's login.
# With none, the first of that list, the cards' own, and a second line "shared" (the start event's sharedAccount,
# plango()); refused while the guard holds the cards back on it (its last reading at or over the control record's
# guard, as state() says "paused by guard"). Issue 3194: on a host with one login, each Claude plan was refused.
planacct() {
  local c a n d rd p f='' g=$'\n' gd=$'\n'
  c=$(ctl 2>/dev/null)
  [ "$(proxyroute 2>/dev/null)" != proxy ] || { ctlacct "$c"; return 0; }
  while IFS= read -r a; do
    g+=${a#* }$'\n'
    if [ -z "${a#* }" ]; then d=$HOME/.claude; else d=$(acctdir "${a#* }" 2>/dev/null || :); fi
    [ -z "$d" ] || gd+=$(p_realpath "$d" 2>/dev/null || printf '%s' "${d%/}")$'\n'
  done < <(subaccts "$c"
    jq -r '.accountOrder.claude // [] | .[] | "pool \(. // "")"' <<<"${c:-null}" 2>/dev/null
    jq -r '.cards // {} | objects | keys[]' <<<"${c:-null}" 2>/dev/null | while IFS= read -r n; do SEATCARD=$n subaccts "$c"; done)
  while IFS= read -r a; do
    if [ -z "$a" ]; then d=$HOME/.claude; else d=$(acctdir "$a" 2>/dev/null || :); fi
    rd=''; [ -z "$d" ] || rd=$(p_realpath "$d" 2>/dev/null || printf '%s' "${d%/}")
    [[ $g == *$'\n'"$a"$'\n'* ]] || { [ -n "$rd" ] && [[ $gd == *$'\n'"$rd"$'\n'* ]]; } || { printf '%s\n' "$a"; return 0; }
    [ -n "$f" ] || f=$a$'\n'
  done < <(printf '\n'; acctnames | jq -r '.[]')
  a=${f%$'\n'}; p=$(ACCT=$a guardlast | jq -r '.pct // empty' 2>/dev/null)
  if [ -n "$p" ] && jq -en --argjson c "${c:-null}" --argjson p "$p" '$c.guard != null and $p >= $c.guard' > /dev/null 2>&1; then
    echo "the usage limit holds the cards back now: the plan can start when it lets them go on, or with an account for plans in the host file ($HOST)"
    return 1
  fi
  printf '%s\nshared\n' "$a"
}
# <folder of a plan, or of a review's packet>: the names of its decisions (artifacts/decision/<name>), by name, one a
# line. The decisions batch and plan are the filing's (commands/plan-file.sh; a draft turn writes both,
# plandraftsave()), not ones of the plan's: they are left out. A decision
# being saved is not yet one: its file has a name with a dot first until it is renamed (prvput(), lib/planreview.sh).
plandecnames() {
  local f
  for f in "$1"/artifacts/decision/*; do
    [ -f "$f" ] && [ "${f##*/}" != batch ] && [ "${f##*/}" != plan ] || continue
    printf '%s\n' "${f##*/}"
  done
}
# <id>: combine the chosen previews in decision order, leaving their HTML intact.
planmockfromdec() {
  local ds
  ds=$(plandecisions "$1") || return 1
  jq -r '[[.decisions, .names] | transpose[] | .[1] as $name
    | .[0] | .chosen as $c | .options[]? | select(.id == $c)
    | .visualHtml // "" | select(test("\\S"))
    | "<!-- decision/\($name): \($c) --><div data-decision=\"\($name | @html)\" data-option=\"\($c | @html)\">\n\(.)\n</div>"]
    | select(length > 0)
    | "<!doctype html><html><head><meta charset=\"utf-8\"><title>Decision mockups</title></head><body>", .[], "</body></html>"' <<<"$ds"
}
. "$HERE/lib/planprompt.sh" || exit 1
. "$HERE/lib/planmock.sh" || exit 1
. "$HERE/lib/plandraft.sh" || exit 1
. "$HERE/lib/planexec.sh" || exit 1
# <cli> <model> <effort> <output> [agyid]: the run's usage as a step line {step, model, usage, tokens or stats, time,
# cli}, read by its CLI's own reader (SESSIONREAD, CODEXREAD, OPENCODEREAD, AGYREAD), with unread when it could not be
# read. With agyid, an Antigravity line keeps agyId (only planspend() asks for it).
planuse() {
  local d='' roll agyid=false
  [ "${5:-}" != agyid ] || agyid=true
  case $1 in
    claude) jq -cRn --arg m "$2" --arg e "$3" --argjson s 0 "$SESSIONREAD" "$4" | tail -n 1 \
      | jq -c --arg t "$(clock)" '{step: "plan", model, usage, stats, time: $t, cli: "claude"} + (if (.unread | type) == "string" then {unread} else {} end)' ;;
    codex) roll=$(rollout "$4"); [ -z "$roll" ] || d=$(cxtotal "$roll")
      jq -Rcn --arg m "$2" --arg e "$3" --argjson s 0 --argjson run "${d:-null}" --argjson approvals "$(cxchecks "$roll")" --argjson cxb "$(cxbaseof "$4")" --rawfile roll "${roll:-/dev/null}" --arg now "$(clock)" "$CODEXREAD"' | ({step: "plan", model, time: $now, cli: "codex", cxThread, countingFault, stats} | del(.[] | nulls))
        + if .tokens != null then {usage, tokens} else {unread} end' "$4" ;;
    opencode) jq -Rcn --arg m "$2" --argjson s 0 --arg now "$(clock)" "$OPENCODEREAD"' | {step: "plan", model, time: $now, cli: "opencode"}
        + (if .tokens != null then {usage, tokens} else {} end) + (if (.unread | type) == "string" then {unread} else {} end)' "$4" ;;
    antigravity) jq -cRn --arg m "$2" --arg e "$3" --argjson s 0 --argjson agyid "$agyid" "$AGYREAD" "$4" | tail -n 1 \
      | jq -c --arg t "$(clock)" '{step: "plan", model, usage, tokens, stats, time: $t, cli: "antigravity", agyId, unread} | del(.[] | nulls)' ;;
  esac
}
# <ledger line json> <cli> <model> <effort> <output>: the line, with the usd and step of the run's output, added to
# the ledger: an output with no JSON event reached no model and costs 0; else its usage is priced, null when it has no
# price. A plan's runs (planfinish()) and its review seats (lib/planreview.sh) write it. The usd written is printed.
planspend() {
  local u usd=0
  if jq -Rne 'any(inputs; fromjson? | objects)' "$5" > /dev/null 2>&1; then
    u=$(planuse "$2" "$3" "$4" "$5" agyid) && [ -n "$u" ] || u=$(jq -cn --arg m "$3" --arg c "$2" '{step: "plan", model: $m, cli: $c, unread: "the usage reader failed"}')
    if [ "$2" = codex ] && jq -e '.cxThread' <<<"$u" >/dev/null; then
      jq -c '.cxThread | {id, cxTotal: .total}' <<<"$u" > "$5.cxthread" || return 1
      cxfault "$u" "$(jq -r .plan <<<"$1")" 0
    fi
    usd=$(printf '[%s]' "$u" | stepsusd)
  else u=null; fi
  jq -c --argjson usd "$usd" --argjson u "$u" '. + {usd: $usd, step: $u}' <<<"$1" >> "$PLANS/spend.jsonl" && printf '%s\n' "$usd"
}
# <id> <run> <why>: a note of the engine on run n: a note event and a note line in the talk, so the chat shows it after
# a reload (plandecsave()).
plandecnote() {
  planevent "$1" "$(jq -cn --argjson n "$2" --arg now "$(clock)" --arg t "$3" --arg l "${4:-error}" '{run: $n, kind: "note", time: $now, level: $l, text: $t}')" \
    && planline "$2" note "$3" >> "$PLANS/$1/messages.jsonl"
}
# <folder of a plan> <id of a decision>: the name of the decision saved with that id (the first, as `plan list` and the
# Board read them), which may differ from the id (`plan artifact` saves a decision under any name); else the id itself,
# when no decision has a name that is the id in any case (a volume that ignores case reads them as one file); else
# nothing, exit 1.
plandecfile() {
  local x i taken=''
  while IFS= read -r x; do
    i=$(jq -Rsr 'try (fromjson | .id? | strings) catch empty' "$1/artifacts/decision/$x") || return 1 # the whole file, as plan list reads it, of the form or not (a turn repairs one with fields missing). Bugs: read a line at a time, a decision of JSON over several lines had no id; read by its form, one with fields missing had none
    [ "$i" != "$2" ] || { printf '%s\n' "$x"; return 0; }
    [ "${x,,}" != "${2,,}" ] || taken=1
  done < <(plandecnames "$1")
  [ -z "$taken" ] && printf '%s\n' "$2"
}
# <id> <run> <answer>: the decision blocks of a done turn's answer (decblocks, jq/plandecision.jq, of the answer as the
# fence reader marks it in its loose read: unfenced() of pylib/fences.py, which refuses no answer and reads no fence in
# an HTML block or a quote), in order, each saved (prvput(), lib/planreview.sh) as the
# decision of its id (plandecfile()), which it replaces, or as decision/<its id>, with the event saved. The stored
# decision's chosen stays when the block still has that option: the choice is the owner's. A block not saved (past
# PLANDECTURN of the turn, with no closing line, over PLANDECBYTES, not JSON or not of the form: decblock; an id that
# names the file of another decision; or a new id when the plan has PLANDECMAX decisions) gets a note (plandecnote()).
# Before the check, an option's pros or cons that is a list of texts becomes one text, its items joined with "; ": a
# planner writes them as lists, and the form (decwhy) takes text. A list with an item that is not text is refused. And a
# comparison row that is an object of just a text label and a list of texts cells becomes [label, cells...]: a planner
# writes rows so, and the form takes a row as one list of texts. Any other row goes to the check as it is.
# Bug: the strict read refused an answer with a `<details>` block or a fence in a quote, so none of its blocks was
# saved. The stored decision goes to jq as a file, as a decision saved by `plan artifact` can be over the 128 KiB of
# one argument on Linux (planline()). The turn still ends done. The caller holds the plan's lock.
plandecsave() {
  local id=$1 n=$2 d=$PLANS/$1 k=0 b x why f o m
  m=$(planmarked "$3") || return 1
  while IFS= read -r b; do
    k=$((k + 1)) why=''
    if [ "$k" -gt "$PLANDECTURN" ]; then why="a turn saves $PLANDECTURN decision blocks at most"
    else
      x=$(jq -c --argjson m "$PLANDECBYTES" "$PLANDECJQ"'decblock($m)' <<<"$b") && why=$(jq -r '.why // empty' <<<"$x") || return 1
    fi
    if [ -z "$why" ]; then
      if f=$(plandecfile "$d" "$(jq -r .dec.id <<<"$x")"); then
        f=$d/artifacts/decision/$f
        [ -f "$f" ] || [ "$(plandecnames "$d" | wc -l)" -lt "$PLANDECMAX" ] || why="the plan has $PLANDECMAX decisions, the most it keeps"
      else why="its id names the file of another decision"; fi
    fi
    if [ -n "$why" ]; then
      plandecnote "$id" "$n" "decision block $k not saved: $why" || return 1
      continue
    fi
    o=/dev/null; [ ! -f "$f" ] || o=$f
    x=$(jq -cn --argjson x "$x" --rawfile o "$o" '($o | try fromjson catch null) as $o | $x.dec
      + (if ($o | type) == "object" and ($o.chosen | type) == "string" and any($x.dec.options[]; .id == $o.chosen) then {chosen: $o.chosen} else {} end)') \
      && prvput "$id" decision "${f##*/}" "$x" > /dev/null \
      && planevent "$id" "$(jq -cn --argjson n "$n" --arg now "$(clock)" --arg a "decision/${f##*/}" '{run: $n, kind: "saved", time: $now, artifact: $a}')" || return 1
  done < <(jq -nc --rawfile answer /dev/stdin "$PLANDECJQ"'$answer | decblocks[]' <<<"$m")
}
# <cli> <output file>: the answer of a turn without a mockup.
plananswer() {
  # jq -R can split UTF-8 characters even when reading one event per line.
  local read="inputs | $TATEXT"
  [ "$1" != antigravity ] || read=$AGYPLAN
  jq -nrj --rawfile events "$2" 'def inputs: $events | split("\n")[]; '"$read"
}
# Why a run whose answer could not be saved failed (planfinish()).
PLANNOSAVE="its answer could not be saved in the plan's folder"
# <id> <run> <state> <reason, or ""> [ground] [mockup sources, JSON] [previous refusal reason]
# After recording a refused mockup run, start one automatic retry (plango ... retry) unless a previous reason was given.
# Run n ended, once: its spend added to the ledger (planspend()), the answer of one that is done
# added to the talk and its decision blocks saved as decisions (plandecsave()); for the run mockupRun names, its HTML
# document saved as the next mockup version and the text after it added to the talk (planmocksave()), or, with no
# document, the run failed with nothing saved and no talk line, so `plan resume` runs the mockup turn again; for the
# run draftRun names, its plan and batch saved (plandraftsave()), an unreadable answer kept for resend,
# or the run failed with its reason and nothing saved;
# the end event added and then the record's state set, so a reader that sees the state sees the end event too. The
# assistant line and the end event have usd, the run's spend as the ledger has it (null when it has no price), for the
# cost the chat shows. Nothing when the plan's run is no longer n or
# no longer running (its runner or `plan stop` ended it already). The caller holds the plan's lock. A save of the
# answer that fails (a write the plan's folder refuses) ends the run failed with PLANNOSAVE, its end event and state
# written all the same; and a run the ledger has a line of already is not priced again. Bug: the plan stayed running
# with no process, and the stop after it added the run's spend a second time. The record's ground is set with its
# state: the fifth argument when given (failed, from a runner whose worktree could not be made), else complete when
# the plan holds 1 or more decisions (plandecnames()) after the answer is saved, else failed.
planfinish() {
  rm -f "$PLANS/$1/runs/$2."{preview.json,preview.html,streams} || :
  local id=$1 n=$2 st=$3 why=$4 d=$PLANS/$1 r cli model effort o=$PLANS/$1/runs/$2.out a rc usd gr
  r=$(<"$d/plan.json") && jq -e --argjson n "$n" '.state == "running" and .run == $n' <<<"$r" > /dev/null || return 0
  jqget "$r" cli cli model model effort effort || return 1
  usd=$(jq -rn --arg p "$id" --argjson n "$n" 'first(inputs | objects | select(.plan == $p and .run == $n) | .usd | tojson) // empty' "$PLANS/spend.jsonl" 2> /dev/null) || usd=''
  [ -n "$usd" ] || { usd=$(planspend "$(jq -cn --arg p "$id" --argjson n "$n" --arg now "$(clock)" --arg c "$cli" --arg m "$model" --arg e "$effort" \
    '{plan: $p, run: $n, time: $now, cli: $c, model: $m, effort: $e}')" "$cli" "$model" "$effort" "$o") && [ -n "$usd" ]; } || return 1
  if [ "$st" = 'done' ]; then
    if [ -n "${6:-}" ]; then a=$(planmocktext "$o")
    else a=$(plananswer "$cli" "$o"); fi
    if [[ $a != *[![:space:]]* ]]; then st=failed why="the model gave no answer"
    elif jq -e --argjson n "$n" '.mockupRun == $n' <<<"$r" > /dev/null; then
      rc=0; planmocksave "$id" "$n" "$a" "$usd" "$6" || rc=$?
      if [ "$rc" = 3 ]; then st=failed why="the answer has no HTML document"
      elif [ "$rc" != 0 ]; then st=failed why=$PLANNOSAVE; fi
    elif jq -e --argjson n "$n" '.repairRun == $n' <<<"$r" > /dev/null; then
      if why=$(planrepairapply "$id" "$a" 2>&1); then why=''
      else st=failed why=${why:-$PLANNOSAVE}; fi
      planline "$n" assistant "$a" "{\"usd\": $usd}" >> "$d/messages.jsonl" || { st=failed why=$PLANNOSAVE; }
    elif jq -e --argjson n "$n" '.draftRun == $n' <<<"$r" > /dev/null; then
      rc=0; why=$(plandraftsave "$id" "$n" "$a" "$usd") || rc=$?
      if [ "$rc" = 3 ]; then
        local meta
        st=failed
        if meta=$(jq -c --arg w "$why" --argjson u "$usd" '{usd:$u, formatError:$w, draftFrom}' <<<"$r") &&
          planline "$n" assistant "$a" "$meta" >> "$d/messages.jsonl"; then
          why="The planner's answer could not be read as a plan"
        else rc=1 why=$PLANNOSAVE; fi
      elif [ "$rc" = 4 ]; then st=failed
      elif [ "$rc" != 0 ]; then st=failed why=$PLANNOSAVE; fi
    else planline "$n" assistant "$a" "{\"usd\": $usd}" >> "$d/messages.jsonl" && plandecsave "$id" "$n" "$a" || st=failed why=$PLANNOSAVE; fi
  fi
  gr=${5:-}
  [ -n "$gr" ] || { gr=failed; [ -z "$(plandecnames "$d")" ] || gr=complete; }
  planevent "$id" "$(jq -cn --argjson n "$n" --arg now "$(clock)" --arg s "$st" --arg w "$why" --argjson u "$usd" '{run: $n, kind: "end", time: $now, state: $s, reason: (if $w == "" then null else $w end), usd: $u}')" || return 1
  # Publish the launch snapshot only after the draft, answer and end event are saved.
  plansave "$id" '. + {state: $s, pid: null, pstart: null, reason: (if $w == "" then null else $w end), ground: $g}
    | if $rc == "3" and .draftRun == .run then
        .draftPoints = [{kind:"unreadable", issue:null, line:null, text:$w}]
          + [.draftPoints[]? | select(.kind != "unreadable")]
      elif $s == "done" and .draftRun == .run then .incorporatedFindings = .draftFrom.acceptedFindings
      else . end' --arg rc "${rc:-}" \
    --arg s "$st" --arg w "$why" --arg g "$gr" || return 1
  if [ "$st" = refused ] && [ -z "${7:-}" ]; then
    plango "$id" "" "" retry
  fi
}
# <id>: ground complete when its live run's worktree is made (runs/<n>.wt, planrun()) and the plan holds 1 or more
# decisions (plandecnames()); else nothing. The runner calls it once its worktree is made, and each decision saved
# (prvput(), lib/planreview.sh) calls it, so whichever comes second sets it. Bug: a decision saved by `plan artifact`
# while the run lived left running until the run ended. The caller holds the plan's lock.
plangrounded() {
  local n
  n=$(jq -r 'select(.state == "running") | .run // empty' "$PLANS/$1/plan.json") || return 1
  [ -n "$n" ] && [ -e "$PLANS/$1/runs/$n.wt" ] && [ -n "$(plandecnames "$PLANS/$1")" ] || return 0
  planwrite "$1" '.ground = "complete"'
}
# <id> <run> <cli> <model> <effort> <dollars left of the cap> <runner pid>: the run's output, a line at a time from
# stdin, added to runs/<n>.out and its text to the events. Usage lines trigger pricing at most once a second
# (planuse(), stepsusd()); once that reaches the dollars left, runs/<n>.cap is made and the runner sent a TERM, which
# ends the CLI's tree (planrun()). A CLI that writes its usage only at its end is cut there, when it has spent it.
# Codex writes its running total during a turn to its session file (rollout(), lib/claudelast.sh), not to its output:
# check for growth on each output line and each PLANTICK seconds with no line (a part of a line
# read before the wait ended is kept for the rest of it). Bug: a Codex run went on past the cap until its turn ended, or
# while its output was quiet.
planwatch() {
  local d=$PLANS/$1 o=$PLANS/$1/runs/$2.out l p='' rc=0 u usd cut='' rf='' rs='' x t=()
  local pending='' next=0 now
  # Quote complete lines for jq's JSON reader. Its raw reader can split a UTF-8 character (plananswer).
  while [ "$rc" = 0 ] || [ "$rc" -gt 128 ]; do
    t=()
    if [ -n "$pending" ]; then t=(-t 1)
    elif [ "$3" = codex ]; then t=(-t "$PLANTICK"); fi
    l=''; IFS= read -r "${t[@]}" l; rc=$?
    if [ "$rc" -gt 128 ]; then p+=$l
    else
      l=$p$l p=''
      [ "$rc" = 0 ] || [ -n "$l" ] || break
      printf '%s\n' "$l" >> "$o"
      printf '%s\n' "$l"
    fi
    [ -z "$cut" ] || continue
    if [ -n "$pending" ] || { [ "$rc" -le 128 ] && [[ $l == *'"usage"'* || $l == *'"tokens"'* ]]; }; then :
    elif [ "$3" = codex ] && { [ -n "$rf" ] || rf=$(rollout "$o"); } && [ -n "$rf" ] && x=$(wc -c < "$rf" 2> /dev/null) && [ "$x" != "$rs" ]; then rs=$x
    else continue; fi
    # A burst can end in silence. Wake to price the pending output even without another line.
    now=${EPOCHREALTIME/[.,]/}
    if (( now < next )); then pending=1; continue; fi
    pending=''
    next=$((now + 1000000))
    u=$(planuse "$3" "$4" "$5" "$o") && [ -n "$u" ] && usd=$(printf '[%s]' "$u" | stepsusd) && [ "$usd" != null ] || continue
    jq -en --argjson s "$usd" --argjson c "$6" '$s >= $c' > /dev/null || continue
    cut=1; : > "$d/runs/$2.cap"; kill -TERM "$7" 2> /dev/null
  done | python3 -I -S -u -c 'import json, sys
for n, line in enumerate(sys.stdin.buffer, 1):
    try:
        print(json.dumps(line.decode("utf-8")))
    except UnicodeDecodeError as error:
        print(f"Cannot read plan output line {n}: {error}", file=sys.stderr)' |
    jq --unbuffered -c --argjson n "$2" "$PLANTEXT" >> "$d/events.jsonl"
}
# <id> <run>: the pid of the run's CLI (runs/<n>.cli, planrun()) while it lives, else nothing. The CLI is a child of
# the runner, and lives on after a kill of the runner alone, as planwatch() does, which still writes its output.
planclilive() {
  local p ps
  [ -f "$PLANS/$1/runs/$2.cli" ] && read -r p ps < "$PLANS/$1/runs/$2.cli" && p_alive "$p" "$ps" && echo "$p"
  return 0
}
# <id> <run> <dollars left of the cap> <retry reason or empty> <mockup, draft or empty> <token>: one run in the background,
# its worktree made, its CLI run on the launch prompt (removed as the run ends) with its output going to runs/<n>.out and its text
# to the events as it comes (planwatch()), the CLI's process and its start in runs/<n>.cli (planclilive()), then the worktree removed and
# the run ended (planfinish()), so a record that says the run ended has no worktree left. A TERM (`plan stop`, which
# ends the whole tree, or planwatch() at the cap) ends the CLI, and the run ends stopped.
planrun() {
  local sources=''
  local id=$1 n=$2 d=$PLANS/$1 wt=$CARDS/plans/$1.$2 r cli model effort sha x tx txp tp rc=0 stopped='' st='done' why='' gr='' me=$BASHPID
  trap 'stopped=1' TERM
  local prompt=$d/runs/$n.$6.prompt
  planlocked "$id" planground "$id" "$n" "$6" "$me" || { rm -f "$prompt"; return 1; }
  r=$(<"$d/plan.json") && jqget "$r" cli cli model model effort effort || return 1
  : > "$d/runs/$n.out"
  sha=$(git -C "$MAIN" rev-parse -q --verify "refs/heads/$BRANCH^{commit}" 2>/dev/null)
  if ! x=$( { [ -n "$sha" ] || { echo "$BRANCH has no commit"; false; }; } && mkdir -p "$CARDS/plans" \
    && git -C "$MAIN" worktree add -q --detach "$wt" "$sha" 2>&1 < /dev/null && { [ "$cli" != antigravity ] || agyready "$wt" readonly; } && chmod -R a-w "$wt" 2>&1); then
    st=failed why="the read-only worktree could not be made: ${x:0:400}" gr=failed
  elif ! x=$(planshotcopy "$d/plan.json" "$wt"); then
    st=failed why=$x gr=failed
  else
    # A write that fails here leaves running, which the run's end sets again (planfinish()): the run goes on, as a
    # return would leave its worktree behind. Its error is in runs/<n>.err.
    # The mark goes in before the check, under no lock: a decision saved before the check is seen by it, and one
    # saved after it sees the mark (plangrounded()).
    : > "$d/runs/$n.wt" && planlocked "$id" plangrounded "$id" || :
    if [[ $5 = mockup ]]; then
      exec {tx}> >(planpreview "$d/runs/$n" "$wt" 2>> "$d/runs/$n.err" | planwatch "$id" "$n" "$cli" "$model" "$effort" "$3" "$me")
    else
      exec {tx}> >(planwatch "$id" "$n" "$cli" "$model" "$effort" "$3" "$me")
    fi
    txp=$!
    ( planexec "$cli" "$model" "$effort" "$wt" "$5" "$d/runs/$n" "$n" ) < "$prompt" 1>&"$tx" 2>> "$d/runs/$n.err" & tp=$!
    printf '%s %s\n' "$tp" "$(p_started "$tp")" > "$d/runs/$n.cli"
    [ -n "$stopped" ] || { wait "$tp"; rc=$?; }
    if [ -n "$stopped" ]; then trap '' TERM; kill -TERM -- "-$tp" "$tp" 2>/dev/null; wait "$tp" 2>/dev/null; rc=$?; fi
    exec {tx}>&-; wait "$txp" 2>/dev/null
    if [ "$rc" = 124 ]; then st="timed out" why="the run took more than $PLANLIMIT seconds"
    elif [ "$rc" != 0 ]; then st=failed why="exit $rc: $(tail -n 5 "$d/runs/$n.err" 2>/dev/null | cut -c1-300)"; fi
  fi
  # At the cap, a CLI that had ended well already keeps its answer; a stop is a stop whatever the CLI's exit, and a
  # stop while the worktree was made too.
  if [ -e "$d/runs/$n.cap" ]; then [ "$rc" = 0 ] || { st=stopped why="the run reached the plan's cap: it had \$$(LC_ALL=C printf '%.2f' "$3") of it left"; }
  elif [ -n "$stopped" ]; then st=stopped why="stopped by plan stop"; fi
  trap '' TERM
  if [ "$st" = 'done' ] && [ "$5" = mockup ]; then
    if ! sources=$(planmockcheck "$wt" "$d/runs/$n.out"); then st=failed why=$PLANNOSAVE
    elif [[ $sources != "["* ]]; then st=refused why=$sources; fi
  fi
  planwtdrop "$wt"
  rm -f "$prompt"
  planlocked "$id" planfinish "$id" "$n" "$st" "$why" "$gr" "$sources" "$4"
}
# <id> [<run>] [<planRev>] [<round>]: its live run ended with the whole tree it started (taend(), lib/testaction.sh), and the run
# ended stopped (planfinish()); its talk, events and earlier runs' files are kept. No lock is held while the tree ends,
# as the runner takes the plan's lock to write its own end. A plan with no live run is left as it is. What it prints is
# the state the run's end event holds (planfinish()): a run whose CLI had ended before the stop reached it is recorded
# by its runner as it ended (done, say), and the stop then says so. The event, not the record, as a resume can start the
# next run once the lock is let go (bug: the stop printed that run's state as the end of the one it stopped). With a run, another live run is refused (exit 2); with a
# planRev, a record at another one (a run started since the caller read it) is refused (exit 2): nothing is stopped,
# and both are checked on the same read the stop acts on. With no run named, a running review round of the plan (its
# latest, round.json, which plan.json does not name) is stopped too, first (prvhalt(), lib/planreview.sh), and the run
# after it when one lives (bug: a live run left the round's seats running). With a round, only that round is stopped:
# while another round runs, it is refused (exit 2), so a stop confirmed for a round that has ended stops no newer one.
planstop() {
  local id=$1 want=${3:-} k=${4:-} r state pid ps n rev l
  r=$(<"$PLANS/$id/plan.json") && jqget "$r" state state pid pid pstart ps run n planRev rev || return 1
  [ -z "$want" ] || [ "$rev" = "$want" ] || { planrevdie "$id" "$rev" "$want"; return; }
  if [ -z "${2:-}" ]; then
    l=$(prvrunning "$id") || return 1
    if [ -n "$k" ]; then
      [ -z "$l" ] || [ "$l" = "$k" ] || { plandie "review round $k is not the running round of plan $id (round $l is); nothing stopped"; return; }
      [ -f "$PLANS/$id/reviews/$k/round.json" ] || { plandie "plan $id has no review round $k; nothing stopped"; return; }
      prvhalt "$id" "$k"; return
    fi
    [ -z "$l" ] || prvhalt "$id" "$l" || return 1
    [ -z "$l" ] || [ "$state" = running ] || return 0
  fi
  [ "$state" = running ] || { echo "conveyor: plan $id has no live run (its last ended $state); nothing changed"; return 0; }
  [ -z "${2:-}" ] || [ "$2" = "$n" ] || { plandie "run $2 is not the live run of plan $id (run $n is); nothing stopped"; return; }
  ! p_alive "$pid" "$ps" || taend "$pid"
  l=$(planclilive "$id" "$n"); [ -z "$l" ] || taend "$l" # the CLI of a run whose runner was killed alone
  planwtdrop "$CARDS/plans/$id.$n"
  planlocked "$id" planfinish "$id" "$n" stopped "stopped by plan stop" || return 1
  state=$(jq -rn --argjson n "$n" '[inputs | select(.run == $n and .kind == "end") | .state] | last // "running"' "$PLANS/$id/events.jsonl") || return 1
  if [ "$state" = stopped ]; then echo "conveyor: plan $id: run $n stopped"
  else echo "conveyor: plan $id: run $n ended $state before the stop reached it; nothing stopped"; fi
}
# <id> <decision> <option | none>: the owner's pick, the option's id as the chosen of the decision saved as
# decision/<decision> (prvput(), lib/planreview.sh: one more planRev and the latest round stale); none takes the
# chosen key away (also a null or empty one), and a pick that leaves the decision as it is changes nothing. Refused
# (exit 2), with nothing changed: a running turn (its end saves the decision blocks of its answer, plandecsave()), a
# decision the plan does not have (plandecnames()) or not of the form (plandecread()), and an option the decision does
# not have. The caller holds the plan's lock and checks a --rev (planat()), so no turn starts between the checks and
# the write.
planpick() {
  local id=$1 dec=$2 opt=$3 state x y
  state=$(jq -r '.state' "$PLANS/$id/plan.json") || return 1
  [ "$state" != running ] || { plandie "a turn is running: pick again when it ends; nothing changed"; return; }
  x=$(plandecnames "$PLANS/$id") || return 1
  [[ $'\n'$x$'\n' == *$'\n'"$dec"$'\n'* ]] || { plandie "plan $id has no decision $dec; nothing changed"; return; }
  x=$(plandecread "$PLANS/$id/artifacts/decision/$dec") || return 1
  [ "$x" != null ] || { plandie "the decision $dec is not of the form of a decision; nothing changed"; return; }
  [ "$opt" = none ] || jq -e --arg o "$opt" 'any(.options[]; .id == $o)' <<<"$x" > /dev/null \
    || { plandie "the decision $dec has no option $opt: it has $(jq -r '[.options[].id] | join(", ")' <<<"$x"); nothing changed"; return; }
  y=$(jq -c --arg o "$opt" 'if $o == "none" then del(.chosen) else .chosen = $o end' <<<"$x") || return 1
  [ "$y" != "$x" ] || { echo "conveyor: plan $id: the decision $dec has the choice $opt already; nothing changed"; return 0; }
  prvput "$id" decision "$dec" "$y"
}
# <dollars>: 0 when a new plan may have that cap (--usd), else exit 2.
planusdok() {
  [[ $1 =~ ^[0-9]+(\.[0-9]+)?$ ]] && jq -en --argjson c "$1" '$c > 0' > /dev/null || plandie "--usd is a number of dollars above 0, not $1; nothing started"
}
# --cli <cli> --model <model> --effort <effort> [--usd <dollars>] [--issue <n or key> [--from <place>]] [--shot <name> <file>]...
# <message file | ->: a new plan, its first run started; prints its id. --from is what the list of issues gave for the
# issue (tracker_planrows(), lib/tracker.sh), or github: with another place now, the number is another issue, so it is refused.
planstart() {
  local cli='' model='' effort='' cap=$PLANUSD0 m id issue='' link='{}' repo from='' tt
  local moved='was picked from the list of another issue tracker or project. Refresh the issues and pick it again. No plan started.'
  local -a shots=()
  while [ $# -gt 1 ]; do
    case $1 in
      --cli) cli=$2 ;; --model) model=$2 ;; --effort) effort=$2 ;; --usd) cap=$2 ;; --from) from=$2 ;;
      --issue) [[ $2 =~ ^([1-9][0-9]{0,9}|$TRACKER_KEY_RE)$ && -z $issue ]] || { plandie "Give one issue number or key (ABC-12) after --issue."; return; }
        issue=$2 ;;
      --shot) [[ $# -ge 4 && ${#shots[@]} -lt 16 ]] || { plandie "Give up to eight screenshot names and files."; return; }
        shots+=("$2" "$3"); shift ;;
      *) plandie "plan start takes --cli, --model, --effort, --issue, --from, --shot and --usd, then the message file, not $1; nothing started"; return ;;
    esac
    shift 2
  done
  [ $# = 1 ] || { plandie "plan start needs the message file, or - for stdin, at its end; nothing started"; return; }
  planusdok "$cap" || return
  planseat "$cli" "$model" "$effort" || return
  m=$(planmsg "$1") || return
  tt=$(_tracker_type)
  if [ -n "$issue" ] && [ "$tt" != github ]; then
    [ "$from" != github ] || { plandie "Issue $issue $moved"; return; }
    repo=$(tracker_target) && link=$(TRACKERTARGET=$repo TRACKER_TIMEOUT=15 tracker_ask '' "issue $issue" tracker_issuerow "$issue") || { plandie "Could not read issue $issue. No plan started." 1; return; }
    [ "$tt" != local ] || tt=$repo # as plan_issues() (pylib/tracker/__init__.py) gives it
    [ -z "$from" ] || jq -e --arg f "$from" --arg t "$tt" "$TRACKERROW"'issuefrom($t) | . == $f or . == ({url: $f} | issuefrom($t))' <<<"$link" > /dev/null || { plandie "Issue $issue $moved"; return; }
    link=$(jq -ce --arg t "$(tracker_holder "$repo")" '{issueNum: .number, issueTitle: .title, description: .body, issueKey: .key, issueUrl: .url, issueTarget: $t,
      adminOnly: ($t | startswith("local:"))}' <<<"$link") || return 1 # planmember()
  elif [ -n "$issue" ]; then
    [ -z "$from" ] || [ "$from" = github ] || { plandie "Issue $issue $moved"; return; }
    [[ $issue != *-* ]] || { plandie "This project keeps its issues on GitHub, which has no issue $issue: give the issue's number. No plan started."; return; }
    repo=$(pfghrepo "plan start") || return 1
    repo=${repo#https://}
    link=$(GH_REPO=${repo#github.com/} gh_run --timeout 30 issue view "$issue" --json number,title,body < /dev/null) &&
      link=$(jq -ces --argjson n "$issue" --arg repo "$repo" '
        select(length == 1) | .[0] | select(.number == $n and (.title | type == "string") and (.body | type == "string"))
        | {issueNum: .number, issueTitle: .title, description: .body, issueRepo: $repo}' <<<"$link") ||
      { plandie "Could not read issue #$issue from GitHub. Check the number and your access." 1; return; }
  fi
  planhome || return 1
  id=$(plannewid) || return 1
  ( exec {PIX}>>"$PLANS/index.lock" && flock "$PIX" && mkdir "$PLANS/$id" \
    && jq -c --arg id "$id" --arg c "$cli" --arg m "$model" --arg e "$effort" --argjson u "$cap" --arg now "$(clock)" \
      '. + {id: $id, planRev: 0, cli: $c, model: $m, effort: $e, planusd: $u, state: "new", run: 0, pid: null, pstart: null, created: $now, updated: $now, reason: null}' <<<"$link" > "$PLANS/$id/plan.json" ) \
    || { plandie "the plan's folder could not be made; nothing started" 1; return; }
  planlocked "$id" planfirst "$id" "$m" "${shots[@]}" || return
  echo "$id"
}
# <id> <decisions> <manifest>: what the plan has saved after its record, as the Board reads it
# (parts/ct-shell-rules.js planSaved): {decision, mockup, review, filed}, each true when the Decisions tick is
# (plandecticked()), a mockup artifact
# (or a decision batch that needs none: one the filing takes, pfbatch(), commands/plan-file.sh, that names no mockup
# and has no `Mockup lines:` line outside fenced blocks, pfuiats()), a latest review round done, not stale and of the plan's artifacts now
# (its key's artifactManifestSha, prvmanifest(), lib/planreview.sh: a turn of talk alone, which raises planRev, leaves
# it valid), and a filing journal done (commands/plan-file.sh).
plansaved() {
  local d=$PLANS/$1 a=${planlistroot:-$PLANS/$1/artifacts} f n b dec sha mk=false rv=false fl=false
  dec=$(plandecticked "$1" "$2") || return 1
  for f in "$a"/mockup/*; do if [ -f "$f" ]; then mk=true; break; fi; done
  if [ "$mk" = false ] && [ -f "$a/decision/batch" ] && b=$(pfbatch "$a/decision/batch") && [ -n "$b" ] \
    && jq -e '.mockup == null' <<<"$b" > /dev/null && [ "$(pfuiats "$b" 2> /dev/null)" = '[]' ]; then mk=true; fi
  n=$(prvlast "$1")
  if [ "$n" -gt 0 ]; then
    sha=$(p_sha256 <<<"$3") || return 1
    if jq -e --arg a "$sha" "$PRVDONE"' and .stale != true and .key.artifactManifestSha == $a' \
      "$d/reviews/$n/round.json" > /dev/null 2>&1; then rv=true; fi
  fi
  if jq -e '.state == "done"' "$d/filing/journal.json" > /dev/null 2>&1; then fl=true; fi
  jq -cn --argjson a "$dec" --argjson b "$mk" --argjson c "$rv" --argjson e "$fl" '{decision: $a, mockup: $b, review: $c, filed: $e}'
}
# Of plandecisions(): [decision, name] of each decision that counts, the names batch and plan, in any case, left out.
PLANDECOWN='def owndecs: [.decisions, .names] | transpose | map(select(.[1] | ascii_downcase | IN("batch", "plan") | not));'
# <id> <decisions>: the Decisions tick, true when the plan has 1 decision or more (the files batch and plan, in any case,
# not counted) and each of them is of the form (plandecisions(): JSON that decwhy, jq/plandecision.jq, takes) and has a
# chosen, or when it has no decision saved and has a spec (planspecfile()), which then settles each choice; else
# false. plansaved() gives it, and a draft turn needs it (plango()).
plandecticked() {
  local spec=false
  ! planspecfile "$1" > /dev/null || spec=true
  jq --argjson spec "$spec" "$PLANDECOWN"'owndecs | map(.[0])
    | if length == 0 then $spec else all(.chosen | type == "string" and . != "") end' <<<"$2"
}
# <id>: the plan's mockup artifacts as a JSON
# array of {name, sha256, from?}, the one written last at the end (by mtime, then name); [] with none.
planmockups() {
  local a=${planlistroot:-$PLANS/$1/artifacts} f s t m talk=$PLANS/$1/messages.jsonl
  m=$(for f in "$a"/mockup/*; do
    [ -f "$f" ] || continue
    t=$(p_mtimens "$f") && s=$(planartifactsha "$a" "mockup/${f##*/}") && jq -cn --arg n "${f##*/}" --arg s "$s" --arg t "$t" '{name: $n, sha256: $s, t: $t}' || exit 1
  done) || return 1
  [ -n "$m" ] && [ -f "$talk" ] || talk=/dev/null
  jq -cs --slurpfile talk "$talk" 'sort_by(.t, .name) | map(del(.t) | . as $v
    | . + (last($talk[] | select(.mockup == $v.name and .sha256 == $v.sha256) | {from}) // {}))' <<<"$m"
}
# <file>: a decision's text read as JSON, or null when it is not JSON or not of the form of a decision (decwhy,
# jq/plandecision.jq), as plandecisions() lists it and planpick() picks from it.
plandecread() { jq -nc --rawfile dec "$1" "$PLANDECJQ"'try ($dec | fromjson | if decwhy == null then . else null end) catch null'; }
# <id>: its decisions as the Board's Decisions stage reads them (parts/plan-decisions.js decisionsOf), a JSON object
# {decisions, names, shas}: decisions the text of each decision (plandecnames()) by name, read as JSON, or null when it
# is not JSON or not of the form of a decision (decwhy, jq/plandecision.jq); names each one's <name>, in the same order
# (a review quotes a decision as decision/<name>); shas the sha256 of each one's file, in the same order, as a round's
# manifest gives it (prvmanifest(), lib/planreview.sh), so the Board can tell a decision a round reviewed from one
# saved again since.
plandecisions() {
  local a=${planlistroot:-$PLANS/$1/artifacts} x s out=() names=() shas=()
  while IFS= read -r x; do
    out+=("$(plandecread "$a/decision/$x")") || return 1
    s=$(planartifactsha "$a" "decision/$x") || return 1
    names+=("$x") shas+=("$s")
  done < <(plandecnames "${a%/artifacts}")
  [ ${#out[@]} -gt 0 ] || { echo '{"decisions":[],"names":[],"shas":[]}'; return 0; }
  printf '%s\n' "${out[@]}" | jq -cs --argjson n "${#names[@]}" --args '{decisions: ., names: $ARGS.positional[:$n], shas: $ARGS.positional[$n:]}' "${names[@]}" "${shas[@]}"
}
# <id>: the plan's latest review round as the Board's Review plan reads it (parts/plan-review.js roundOf), its
# round.json whole (lib/planreview.sh) with previousP0 (on a round that did not complete: the count of open P0s in
# the last completed round, prvcompleted() | prvblockers), decisionIds: each name its packet saved a decision as (plandecnames()), to
# the id that decision had then (a decision of no text id, or not JSON, left out), so a quote of decision/<name> links
# the decision the round reviewed, not one saved under that name since; and manifest: its packet's manifest.json (the
# sha256 of each artifact it reviewed, prvmanifest(), lib/planreview.sh), null when it has none or it is no JSON array,
# which the Board's Decisions rail compares with plandecisions()'s shas to mark a decision revisit. null with no round,
# or one that is no JSON object.
planround() {
  local n d x r mf open ids='{}'
  n=$(prvlast "$1") d=$PLANS/$1/reviews/$n
  [ "$n" -gt 0 ] && r=$(jq -ce 'objects' "$d/round.json" 2> /dev/null) || { echo null; return 0; }
  if ! jq -e "$PRVDONE" <<<"$r" > /dev/null; then
    open=$(prvcompleted "$1" | prvblockers) || return 1
    r=$(jq -c --argjson count "$(jq length <<<"$open")" '.previousP0 = $count' <<<"$r") || return 1
  fi
  while IFS= read -r x; do
    ids=$(jq -Rsc --argjson m "$ids" --arg n "$x" '(try fromjson catch null) as $x
      | if ($x | type) == "object" and ($x.id | type) == "string" then $m + {($n): $x.id} else $m end' "$d/packet/artifacts/decision/$x") || return 1
  done < <(plandecnames "$d/packet")
  mf=$(jq -Rsc 'try (fromjson | arrays) catch null // null' "$d/packet/manifest.json" 2> /dev/null) && [ -n "$mf" ] || mf=null
  # The round and its manifest go to jq on stdin, not as an argument: a manifest of many artifacts is over Linux's
  # limit for one argument (128 KiB), and jq could not start.
  printf '%s\n%s\n' "$r" "$mf" | jq -cs --argjson m "$ids" '.[0] + {decisionIds: $m, manifest: .[1]}'
}
# <id> [list]: the plan's batch as the Board reads it (parts/plan-file.js batchOf), a JSON array of {at, title,
# body, ui, mockupLines, mockupRanges, batchMockup, batchMockupSha, seen, section, approved, benefit} in order: the batch its filing
# froze (filing/batch.json, commands/plan-file.sh) once a filing has begun, else its decision batch while that is of
# the form a filing takes (PFOK) and the plan and mockup it names are stored; "refused" for a stored decision batch
# that is not (or, with `list`, `{batch: "refused", batchMissingMockup: <name>}` when a valid unfrozen batch names a
# mockup file the plan no longer has), so the Board sends you to
# the preflight for the validator's refusal; null with neither. Each title and body is as `plan file` files it
# (heldform() with the plan's line, then ghnamed(), lib/issues.sh: each `Depends on: @<k>` of an issue the journal has
# filed as its number); ui is the journal's (a standalone issue or child with a `Mockup lines:` line outside fenced blocks, pfuiats(), of
# a batch with a mockup), mockupLines that line (pfuilines()), else null, and mockupRanges its ranges in
# the batch's mockup (pfuiranges()), else null; batchMockup is the name of the mockup the batch names, or null, and
# batchMockupSha its sha256 (the frozen copy's once a filing has begun, so a mockup saved again under that name is not
# taken for it), or null; seen,
# section and approved (approvals > 0) are the engine's reading of its visible change (SEE, lib/prompts.sh); benefit is
# hold (benefitwait, lib/benefit.sh, as the pick reads the filed text: a claim of no live benefit outside a code fence
# with no approval line outside one, or a claim in a text the fence reader refuses), missing (no `Benefit:` or
# `Guards:` line with text, as heldcheck() refuses, commands/parts.sh) or ok.
planbatch() {
  local d=$PLANS/$1 a=${planlistroot:-$PLANS/$1/artifacts} b p line mk mn ms='' mf ui rs='[]' x k t y tb=() ns=() out=()
  if [ -f "$d/filing/batch.json" ]; then
    b=$(<"$d/filing/batch.json") && line=$(jq -r '"Plan: \(.plan.name) \(.plan.sha256[0:12])"' <<<"$b") || return 1
    mn=$(jq -r '.mockup.name // empty' <<<"$b") && ms=$(jq -r '.mockup.sha256 // empty' <<<"$b") && mf=$d/filing/mockup.html || return 1
    [ ! -f "$d/filing/journal.json" ] || x=$(jq -r '.issues[] | select(.state == "filed") | .number' "$d/filing/journal.json") || return 1
    [ -z "${x:-}" ] || mapfile -t ns <<<"$x"
  else
    [ -f "$a/decision/batch" ] || { echo null; return 0; }
    # The filing's own reader (pfbatch, commands/plan-file.sh): a batch it refuses is refused here, not an error of the list.
    b=$(pfbatch "$a/decision/batch") || b=''
    p=$(jq -r '.plan // empty' <<<"${b:-null}") && mn=$(jq -r '.mockup // empty' <<<"${b:-null}") && mf=$a/mockup/$mn || return 1
    if ! { [ -n "$b" ] && [ -f "$a/decision/$p" ] && { [ -z "$mn" ] || [ -f "$mf" ]; }; }; then
      if [ "${2-}" = list ] && [ -n "$b" ] && [ -n "$mn" ] && [ ! -f "$mf" ]; then
        jq -cn --arg m "$mn" '{batch: "refused", batchMissingMockup: $m}'
      else
        echo '"refused"'
      fi
      return 0
    fi
    line=$(planartifactsha "$a" "decision/$p") || return 1
    line="Plan: $p ${line:0:12}"
    [ -z "$mn" ] || ms=$(planartifactsha "$a" "mockup/$mn") || return 1
  fi
  # Each title and body to a NUL (jq -j), as $(...) would drop a body's last line ends.
  mk=$(jq '.mockup != null' <<<"$b") && x=$(jq '.issues | length' <<<"$b") && mapfile -d '' tb < <(jq -j '.issues[] | .title, "\u0000", .body, "\u0000"' <<<"$b") \
    && [ ${#tb[@]} = $((2 * x)) ] || return 1
  for ((k = 0; k < x; k++)); do
    heldform t y "${tb[2 * k]}" "${tb[2 * k + 1]}" "$line" "${ns[@]:0:k}"
    ghnamed t "$t"; ghnamed y "$y"; out+=("$t" "$y")
  done
  x=$(printf '%s\0' "${out[@]}" | jq -nc --rawfile fields /dev/stdin '$fields | split("\u0000")[:-1] | [range(0; length; 2) as $i | {at: ($i / 2 + 1), title: .[$i], body: .[$i + 1]}]') \
    && x=$(benefitmarked "$x" 2> /dev/null) || return 1
  ui='[]'; [ "$mk" = false ] || { ui=$(pfuilines "$b") && rs=$(pfuiranges "$ui" "$mf"); } || return 1 # a fenced `Mockup lines:` line is an example
  jq -c --argjson mk "$mk" --argjson ui "$ui" --argjson rs "$rs" --arg mn "$mn" --arg ms "$ms" "$SEE$BENEFIT"'(length == 1) as $single
    | map(($mk and ($single or .at > 1) and $ui[.at - 1] != null) as $u | {at, title, body} + {ui: $u,
    mockupLines: (if $u then $ui[.at - 1] else null end), mockupRanges: (if $u then $rs[.at - 1] else null end),
    batchMockup: (if $mk then $mn else null end), batchMockupSha: (if $mk then $ms else null end), seen: seen, section: section, approved: (approvals > 0),
    benefit: (if (.body | benefitclaims) and (.benefitmarked | type != "string" or (benefitclaims and (benefitapproves | not))) then "hold"
      elif .body | test("(^|\n)[ \t]*(Benefit|Guards):[ \t]*[^[:space:]]") then "ok" else "missing" end)})' <<<"$x"
}
# <id> [list]: the plan's filing journal as the Board reads it (parts/plan-file.js filingOf): {state, reason,
# repo, digest, running, queue, queued, issues: [{at, title, state, url, number, ready, attached, ui, mockup}]}, running true while the filing
# command its journal names runs (a filing whose command ended is stopped by the next `plan file`, pfclaim()), queue
# defaulting to false and queued to null when missing, mockup true once the issue's mockup is stored; null with no journal.
# A filing in a tracker that is not GitHub also gives tracker (its type) and each issue's key, and its repo is its target.
# A filing is done only when each issue has ready != false and, with queue true, queued is set.
planfiling() {
  local j=$PLANS/$1/filing/journal.json st pid ps r=false digest='' repo=''
  [ -f "$j" ] || { echo null; return 0; }
  jqget "$(<"$j")" state st pid pid pstart ps || return 1
  [ "$st" != filing ] || ! p_alive "$pid" "$ps" || r=true
  if [ "${2-}" = list ]; then
    digest=$(p_sha256 < "$j") && repo=$(pfrepo "$j" known) || return 1
  fi
  jq -c --argjson r "$r" --arg digest "$digest" --arg repo "$repo" '(.queue == true) as $q | (.queued // null) as $qd | .target as $t
    | (.state == "done" and all(.issues[]; .ready != false) and (($q | not) or $qd != null)) as $done
    | {state: (if .state == "done" and ($done | not) then "stopped" else .state end), reason, $repo, $digest, running: $r,
      queue: $q, queued: $qd,
      issues: [.issues[] | {at, title, state, url, number, ready: (if $done and (has("ready") | not) then true else .ready end), attached, ui, mockup: (.mockup != null)}
        + (if $t then {key} else {} end)]}
    + (if $t then {tracker: ($t | split(":")[0])} else {} end)' "$j"
}
# <id>: true when the plan's newest start event has sharedAccount (its run spends the cards' Claude account, plango()),
# else false, as the Board's Plan page reads it after a reload. A line still being added is not JSON yet: it is
# skipped, so the list does not fail while a run starts.
planshared() {
  local e=$PLANS/$1/events.jsonl
  [ -f "$e" ] || { echo false; return 0; }
  jq -Rs 'split("\n") | map(fromjson? | select(type == "object" and .kind == "start")) | last | .sharedAccount == true' "$e"
}
# <id>: the plan's automatic title as JSON, PLANTITLE characters at most: the leading `# ` H1 heading of
# artifacts/decision/plan when saved, else, when the plan has no name of its own, the title of its spec
# (planspectext(), planspectitle()), else the first line of the first user message of its talk (no CR of a CRLF
# ending), trimmed on a word boundary with `…` (hard cut at PLANTITLE - 1 with `…` only for a single unbroken token
# longer than PLANTITLE); null when none exists. A line that is not JSON is skipped, as planshared() does. A spec that its
# reader refuses gives no title, with why on stderr: it does not stop the list of the other plans.
plantitle() {
  local p=${planlistroot:-$PLANS/$1/artifacts}/decision/plan m=$PLANS/$1/messages.jsonl h='' s rc=0
  if [ -f "$p" ] && [ ! -L "$p" ] && [ -s "$p" ]; then h=$(planh1 false < "$p") || return 1; fi
  if [ -z "$h" ] && planspecfile "$1" > /dev/null && jq -e '.name == null' "$PLANS/$1/plan.json" > /dev/null; then
    s=$(planspectext "$1") || rc=$?
    [ "$rc" = 0 ] || [ "$rc" = 2 ] || return 1
    h=$(planspectitle "$s") || return 1
  fi
  [ -z "$h" ] || { printf '%s\n' "$h"; return 0; }
  [ -f "$m" ] || { echo null; return 0; }
  jq -Rn --argjson k "$PLANTITLE" "$PLANTRIM"'
    first(inputs | fromjson? | select(type == "object" and .role == "user") | .text | strings) // null
    | if . == null then . else split("\n")[0] | trimtitle end' "$m"
}
. "$HERE/lib/plantitle.sh" || exit 1
. "$HERE/lib/planspec.sh" || exit 1
. "$HERE/lib/planedit.sh" || exit 1
. "$HERE/lib/planlist.sh" || exit 1
. "$HERE/lib/planshots.sh" || exit 1
# <subcommand> <its arguments>: the one plancmd names; a wrong form is refused (exit 2) with the forms conveyor.sh's
# command table gives (`conveyor.sh` with no command prints them).
plancmd() {
  local c=${1:-} m='' run='' rnd='' rs='' ks='' cli='' model='' effort='' u=''
  shift
  [ ! -d "$PLANS" ] || planhome || { plandie "the plans folder $PLANS could not be made open to its owner alone; nothing done" 1; return; }
  case $c:$# in
    start:*) planstart "$@" ;;
    seed:*) planseed "$@" ;;
    list:0) planlist ;;
    list:1 | list:2) if [[ " $* " =~ ^\ (--all\ )?(--member\ )?$ ]]; then planlist "$@"; else plandie "Use plan list [--all] [--member]."; fi ;;
    shots:*) planshots "$@" ;;
    update-issue:3 | edit:4 | edit:5 | read-draft:1 | spec:[2-9] | spec:10 | read-spec:1 | delete:3 | restore:3 | archive:3 | unarchive:3 | purge:3 | rename:4 | rename:6 | copy:4 | move:5 | step:2 | step:4 | step:8 | step:10 | mockup:2 | mockup:4 | draft:[1-4] | draft:[7-9] | draft:10 | recover:1 | recover:3 | resend:1 | resend:3 | repair:1 | repair:3 | repair:4 | resume:1 | resume:3 | resume:7 | resume:9 | stop:[1-5] | pick:3 | pick:5 | budget:2 | budget:4 | review:[1-9]* | artifact:4 | decide:[3-8] | gate:1 | preflight:1 | preflight:3 | file:[1-6] | file:[89] | file:10)
      planok "$1" || { plandie "$1 is no plan of this host; nothing changed"; return; }
      # A stop's run is its last word when it has two or four: `stop <id> [--rev <planRev>] [<run> | --round <n>]`; a
      # --round <n> ends it when it has three or five, and is taken off before the rest is read. Each given is checked
      # as given (rs, ks), so an empty one is refused, not read as none (bug: `--round ""` stopped each live run).
      if [ "$c" = stop ]; then
        m=' [<run> | --round <n>]'
        if (($# % 2)) && [ $# -ge 3 ] && [ "${*: -2:1}" = --round ]; then rnd=${!#} ks=1; set -- "${@:1:$#-2}"
        elif ! (($# % 2)); then run=${!#} rs=1; fi
      fi
      local usage=''
      if [[ $c = draft || $c = step || $c = resume ]]; then
        usage="plan $c takes <id> [--cli <cli> --model <model> --effort <effort>] [--rev <planRev>]"
        if [ "$c" = draft ]; then usage+=' [<message file | ->]'
        elif [ "$c" = step ]; then usage+=' <message file | ->'; fi
        usage+=", not: $*; nothing started"
      elif [ "$c" = mockup ]; then
        usage="plan mockup takes <id> [--rev <planRev>] <message file | ->, not: $*; nothing started"
      fi
      if [[ ( $c = draft || $c = step || $c = resume ) && $# -ge 7 ]]; then
        [[ $2 = --cli && $4 = --model && $6 = --effort && -n $3 && -n $5 && -n $7 ]] \
          || { plandie "$usage"; return; }
        cli=$3 model=$5 effort=$7
        set -- "$1" "${@:8}"
      fi
      if [[ $c = draft || $c = step || $c = mockup ]] && (( $# % 2 == 0 )); then
        [[ -n ${!#} && ${!#} != --* ]] || { plandie "$usage"; return; }
        u=${!#}
        set -- "${@:1:$#-1}"
      fi
      [[ $c != recover && $c != resend && $c != repair && $c != resume && $c != stop && $c != draft && $c != step && $c != mockup && $c != preflight || $# = 1 || ($c = stop && $# = 2 && -z $ks) || ($2 = --rev && $3 =~ ^(0|[1-9][0-9]{0,8})$) ]] \
        || { plandie "${usage:-plan $c takes <id> [--rev <planRev>]$m, not: $*}"; return; }
      [[ $c != pick || $# = 3 || ($4 = --rev && $5 =~ ^(0|[1-9][0-9]{0,8})$) ]] \
        || { plandie "plan pick takes <id> <decision> <option | none> [--rev <planRev>], not: $*; nothing changed"; return; }
      [[ $c != budget || $# = 2 || ($3 = --rev && $4 =~ ^(0|[1-9][0-9]{0,8})$) ]] \
        || { plandie "plan budget takes <id> <dollars> [--rev <planRev>], not: $*; nothing changed"; return; }
      # A filing's --rev comes first, then pfclaim()'s own words; with no --rev, a fourth word is refused there.
      [[ $c != file || ${2-} != --rev || ${3-} =~ ^(0|[1-9][0-9]{0,8})$ ]] \
        || { plandie "plan file takes <id> [--rev <planRev>] [--found <issue link> | --not-filed] [--queue], not: $*; nothing filed"; return; }
      [ -z "$rs" ] || [[ $run =~ ^[1-9][0-9]{0,8}$ ]] || { plandie "a run is a number from 1, not \"$run\"; nothing stopped"; return; }
      [ -z "$ks" ] || [[ $rnd =~ ^[1-9][0-9]{0,8}$ ]] || { plandie "a review round is a number from 1, not \"$rnd\"; nothing stopped"; return; }
      case $c in
        update-issue|delete|restore|archive|unarchive|purge)
          [[ $2 = --rev && $3 =~ ^(0|[1-9][0-9]{0,8})$ ]] || { plandie "Use plan $c <id> --rev <planRev>."; return; }
          case $c in
            update-issue) planlocked "$1" planat "$1" "$3" planupdateissue "$1" ;;
            restore|purge) planlocked "$1" "plan$c" "$1" "$3" ;;
            delete) planlocked "$1" planat "$1" "$3" plantrash "$1" '$now' ;;
            *) planlocked "$1" planat "$1" "$3" planarchive "$1" "$c" ;;
          esac ;;
        rename|copy) planname "$c" "$@" ;;
        move) planmove "$@" ;;
        edit) planedit "$@" ;;
        read-draft) planlocked "$1" planreaddraft "$1" ;;
        spec) planspecset "$@" ;;
        read-spec) planlocked "$1" planspecread "$1" ;;
        step) m=$(planmsg "$u") || return; planlocked "$1" planat "$1" "${3:-}" plango "$1" "$m" "" "" "$cli" "$model" "$effort" ;;
        mockup) m=$(planmsg "$u") || return; planlocked "$1" planat "$1" "${3:-}" plango "$1" "$m" mockup ;;
        draft)
          m=$(plandraftmsg) || return
          if [ -n "$u" ]; then
            u=$(planmsg "$u") || return
            m="Revise the drafted plan and its issues with these changes from the owner:"$'\n\n'"$u"$'\n\n'"$m"
          fi
          planlocked "$1" planat "$1" "${3:-}" plango "$1" "$m" draft "" "$cli" "$model" "$effort" ;;
        recover) planlocked "$1" planat "$1" "${3:-}" planrecover "$1" ;;
        repair)
          local requested=''
          if [ "$#" = 4 ]; then
            [ "$4" = - ] || { plandie "Use plan repair $1 --rev <planRev> -."; return; }
            requested=$(plandraftinput) || return 2
          fi
          planlocked "$1" planat "$1" "${3:-}" plango "$1" "" repair "$requested" ;;
        resend) planlocked "$1" planat "$1" "${3:-}" plango "$1" "" resend ;;
        resume) planlocked "$1" planat "$1" "${3:-}" plango "$1" "" "" "" "$cli" "$model" "$effort" ;;
        stop) planstop "$1" "$run" "${3:-}" "$rnd" ;;
        pick) planlocked "$1" planat "$1" "${5:-}" planpick "$1" "$2" "$3" ;;
        budget) planlocked "$1" planat "$1" "${4:-}" planbudget "$1" "$2" ;;
        review) prvreview "$@" ;;
        artifact) prvartifact "$@" ;;
        decide) prvdecide "$@" ;;
        gate) planlocked "$1" prvgate "$1" ;;
        preflight) pfpreflight "$1" "${3:-}" ;;
        file) pffile "$@" ;;
      esac ;;
    *) plandie "plan takes start, seed [<option>...] <spec.md | ->, step <id> [--cli <cli> --model <model> --effort <effort>] [--rev <planRev>] <message file>, mockup <id> [--rev <planRev>] <message file>, draft <id> [--cli <cli> --model <model> --effort <effort>] [--rev <planRev>] [<message file | ->], spec <id> [--rev <planRev>] [--name <filename.md>] [--source-path <path>] [--source-session <id>] <spec.md | ->, read-spec <id>, recover <id> [--rev <planRev>], resend <id> [--rev <planRev>], repair <id> [--rev <planRev> [-]], edit <id> --rev <planRev> (- | <line> <issue | leave | remove | note>), update-issue <id> --rev <planRev>, rename <id> --rev <planRev> - [--description <text>], shots add|list|remove, delete|restore|archive|unarchive|purge <id> --rev <planRev>, copy <id> --rev <planRev> -, move <id> --to <project> --rev <planRev>, resume <id> [--cli <cli> --model <model> --effort <effort>] [--rev <planRev>], stop <id> [--rev <planRev>] [<run> | --round <n>], pick <id> <decision> <option | none> [--rev <planRev>], budget <id> <dollars> [--rev <planRev>], list, review <id> [--rev <planRev>] --seat ..., artifact <id> decision|mockup|spec <name> <file>, decide <id> <findings> accept|defer|decline|open [<reason file>] [--round <n> [--decided <counts>]], gate <id>, preflight <id> [--rev <planRev>] or file <id> [--rev <planRev> [--journal-sha <sha> --at <k>]] [--found <issue link> | --not-filed] [--queue], not: ${c:-nothing}${*:+ $*} (conveyor.sh with no command prints each form); nothing changed" ;;
  esac
}
