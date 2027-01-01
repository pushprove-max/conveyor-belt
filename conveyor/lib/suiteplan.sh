# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh testaction suite-plan [--target <min>]` (README.md, Test actions): one headless session of the Tests seat
# that plans how the project's whole test suite can run in <min> minutes. It is a test action as a judge is
# (lib/testaction.sh): the seat read by testaction() (exit 2 with none set), queued and started by taqueue(), run by
# tarun() with the judge's tools and read-only copy of main (tastart()), text file, time limit and stop (tastop(),
# by `testaction suite-plan stop <id>` alone: `testaction stop <id>` refuses a plan). At its start (spfacts()) tools/suiteaudit.py writes the suite's facts to $TESTACTS/<id>.facts (not .json:
# each <id>.json is a record); the session is given them whole, the 5 slowest files (slowest), the smallest 1-case
# file (floor) and the worker pool to recommend (poolAdvice). Its record ($TESTACTS/<id>.json) is a judge's with action
# "suite-plan", file null, target (the minutes: --target, else the facts' default, target.minutes), accelerators (the
# facts' {<name>: {on, value}} at its start) and poolAdvice (the facts'); at its end, the plan of its text (spparse(),
# from tarun()): toggles (with poolAdvice's toggle when the text gives none of its setting), cards and skipped. The snapshot's
# tests.suitePlan is the newest plan that ended done (spsnap()). `conveyor.sh suite-plan file <id>` files its cards
# in wave order (spfile()); `conveyor.sh suite-plan apply <id> <setting>...` sets its TOGGLE values (spapply()).
. "${BASH_SOURCE[0]%/*}/issueform.sh" || return 1 # issueform(), which a card's text passes to be kept (spparse()) and filed (spfile())

# What the session is asked. The plan is read from its TOGGLE lines and CARD blocks (spparse()).
SPASK="You plan how the whole test suite of this project can run within its target time on this machine. Below are the target, the 5 slowest files, the smallest file of one case and the facts of the suite, read from its recorded runs and the machine (no test was run): the CPU seconds the machine has in the target time, the time by runner and by folder, the slowest files, the cost of the smallest file of one case of each runner (what the runner costs to start), the files that wait, the accelerators of the engine and whether each is on, and the anti-patterns of each language. Read the repository as you need. Change nothing: do not write or edit a file, do not file an issue, do not change any state. Give your plan in two parts. First, each setting to switch, on a line of its own: TOGGLE: <setting> | <value> | <one-line reason>. The setting is the name of one accelerator of the facts. Then each card that changes the tests, as a block of its own lines:
CARD: <the title, one line>
WAVE: <n>
DEPENDS: <the numbers of the cards it needs, comma-separated, or none>
SAVES: <the CPU seconds it saves in one whole-suite run>
<the text of the issue: what to change and why, and a ## Done when section>
END CARD
Number the cards 1, 2, 3 and so on, in the order you write them. Put a card in wave 1 when it needs no other card, and each card in a later wave than each card it depends on: the cards of one wave can be built at the same time. The fields of a TOGGLE line hold no |. Each Done-when item must be provable from the change itself or from the tests that the engine runs after the build. Do not ask the build session to run the whole suite, to measure time or CPU seconds, or to write to an issue. No Done-when item asks that a named test file, \"the files\" or \"every file\" passes, because the Test step proves that; name the behavior and the case that checks it instead. $DWSANDBOXRULE Keep the expected saving on the SAVES line only: the engine compares it with the next recorded whole-suite run and shows the result with the plan. When the worker pool to recommend has a toggle, give it as a TOGGLE line with its setting and value as they are. When it has a card, give a card of its title, its text the card's text."

# `testaction suite-plan`, after testaction() read the seat: the ask, kept as queued (taask()). A target that is not a
# whole number of minutes from 1 to 1440, or a word the command does not take, is refused (exit 2), and nothing starts.
suiteplan() { # <cli> <model> <effort> [--target <min>]
  local cli=$1 model=$2 effort=$3 tg=null sha id
  shift 3
  case $#:${1:-} in
    0:) ;;
    2:--target) [[ $2 =~ ^[1-9][0-9]{0,3}$ ]] && [ "$2" -le 1440 ] || { echo "conveyor: the target is a whole number of minutes from 1 to 1440, not \"$2\"; no session started" >&2; return 2; }
      tg=$2 ;;
    *) echo "usage: conveyor.sh testaction suite-plan [--target <min>]" >&2; return 2 ;;
  esac
  sha=$(git -C "$MAIN" rev-parse -q --verify "refs/heads/$BRANCH^{commit}" 2>/dev/null) && [ -n "$sha" ] \
    || { echo "conveyor: $BRANCH has no commit; no session started" >&2; return 2; }
  id=$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n')
  mkdir -p "$TESTACTS" || { echo "conveyor: the test actions' folder could not be made; no session started" >&2; return 1; }
  taput "$TESTACTS/$id.json" "$(jq -cn --arg id "$id" --arg p "$REPO" --arg t "$(clock)" --arg c "$cli" --arg m "$model" --arg e "$effort" --argjson l "$TESTACTION_TIMEOUT" \
    --argjson q "${EPOCHREALTIME/[.,]/}" --arg h "$sha" --argjson tg "$tg" '{id: $id, action: "suite-plan", file: null, project: $p, commit: $h, start: $t, end: null,
      state: "queued", asked: $q, cli: $c, model: $m, effort: $e, limit: $l, verdict: null, target: $tg}')" \
    || { echo "conveyor: the record of the test action could not be written; no session started" >&2; return 1; }
  taask "$id"
}

# A suite plan's start (tastart(), which holds the queue's lock: suiteaudit.py and the snapshot it asks for hold no
# descriptor of it). spcommit(): tastart()'s sha and the record's commit become $BRANCH's commit now, not the one of
# the queue's time, before tastart() makes the session's copy of it. Fails the action when $BRANCH has none (return 1).
# shellcheck disable=SC2034 # sha: the commit of tastart()'s worktree
spcommit() { # <id>
  sha=$(git -C "$MAIN" rev-parse -q --verify "refs/heads/$BRANCH^{commit}" 2>/dev/null) && [ -n "$sha" ] \
    || { tafail "$1" "$BRANCH has no commit for the facts of the suite"; return 1; }
  r=$(jq -c --arg h "$sha" '.commit = $h' <<<"$r") || { tafail "$1" "the record of the suite plan does not read"; return 1; }
}
# spfacts(): the facts in $TESTACTS/<id>.facts, of the files of <worktree>, the session's copy (never of $MAIN's
# checkout, whose files may hold a later landing or an edit not committed), and tastart()'s r (the record, with target
# and accelerators) and p (the prompt). Facts that cannot be made fail the action, with suiteaudit.py's error (return 1).
# shellcheck disable=SC2034 # p: tastart()'s prompt, which it gives tarun()
spfacts() { # <id> <worktree>
  local f=$TESTACTS/$1 tg out
  tg=$(jq -r '.target | numbers' <<<"$r")
  out=$(python3 "$CODE/tools/suiteaudit.py" --repo "$2" --state "${STATE%/*}" ${tg:+--target "$tg"} --out "$f.facts" 2>&1 < /dev/null 8>&- {TALOCK}>&-) \
    || { tafail "$1" "the facts of the suite could not be made: ${out:0:300}"; return 1; }
  r=$(jq -ce --slurpfile x "$f.facts" '$x[0] as $x | ($x.accelerators | objects) as $a | ($x.target.minutes | numbers) as $m
    | .target = (if $m == ($m | floor) then $m | floor else $m end) | .accelerators = $a | .poolAdvice = $x.poolAdvice' <<<"$r" 2>/dev/null) \
    || { tafail "$1" "the facts of the suite do not read: no accelerators or target in $f.facts"; return 1; }
  p=$SPASK$'\n\n'"$(jq -r --argjson t "$(jq -c .target <<<"$r")" '"Target: \($t) minutes.\n\nThe 5 slowest files:\n" + (if (.slowest // []) == [] then "none timed" else .slowest[:5] | map(tojson) | join("\n") end)
    + "\n\nThe smallest file of one case: " + (if .floor == null then "none" else .floor | tojson end)
    + "\n\nThe worker pool to recommend: " + (if .poolAdvice == null then "none" else .poolAdvice | tojson end)
    + "\n\nThe facts of the suite:\n" + tojson' "$f.facts")"
}

# The plan of a suite plan's text (tarun(), at its end): {toggles: [{setting, value, reason}], cards: [{n, title, wave,
# depends, saves, body}], skipped: [{line, why}]}, read as an allowlist. A TOGGLE line reads when its setting is an
# accelerator of the record (its facts') and it has a reason and a value its setting takes (SPTAKES, as spapply()
# checks it); a second one of a setting does not. A CARD
# block (numbered from 1 in the order of its CARD lines) reads when it ends with END CARD and has a title, one WAVE (a
# whole number from 1), one DEPENDS (none, or card numbers), one SAVES (CPU seconds, a number) and a text with a
# `## Done when` section that has an item, no second Done-when heading issueform() refuses (one fenced after the
# section's last item passes) and no fenced line that changes its items (issueform(), whose reason skipped names), and each card it depends on read and is of an earlier wave. Each line or block that does not read is left out and named in
# skipped by its line in the text, with why. A line may start with the marks of a list, quote, heading or emphasis.
SPTAG='def tag: sub("^[\\s*`_>#-]+"; "") | sub("[\\s*`_]+$"; "");'
SPPARSE="$SPTAG"'
  def skip($l; $w): .skipped += [{line: $l, why: $w}];
  def trimmed: until(length == 0 or (.[0] | test("\\S")); .[1:]) | until(length == 0 or (.[-1] | test("\\S")); .[:-1]);
  def bad($l; $w): if .cur.bad == null then .cur.bad = {line: $l, why: $w} else . end;
  def unended: skip(.cur.line; "CARD \(.cur.n) has no END CARD line") | .cur = null;
  def ended: .cur as $c | .cur = null
    | if $c.bad != null then skip($c.bad.line; "CARD \($c.n): \($c.bad.why)")
      elif $c.title == "" then skip($c.line; "CARD \($c.n) has no title")
      elif $c.wave == null then skip($c.line; "CARD \($c.n) has no WAVE line")
      elif $c.depends == null then skip($c.line; "CARD \($c.n) has no DEPENDS line")
      elif $c.saves == null then skip($c.line; "CARD \($c.n) has no SAVES line")
      elif ($c.body | trimmed) == [] then skip($c.line; "CARD \($c.n) has no text")
      elif $nodw[$c.n | tostring] != null then skip($c.line; $nodw[$c.n | tostring])
      else .cards += [$c | {n, line, title, wave, depends, saves, body: (.body | trimmed | join("\n"))}] end;
  def field($s; $l; $raw):
    if ($s | startswith("WAVE:")) then
      if .cur.wave != null then bad($l; "a second WAVE line")
      else ([$s | capture("^WAVE:\\s*(?<w>[1-9][0-9]{0,2})$")][0]) as $m
        | if $m == null then bad($l; "WAVE is not a whole number from 1") else .cur.wave = ($m.w | tonumber) end end
    elif ($s | startswith("DEPENDS:")) then
      if .cur.depends != null then bad($l; "a second DEPENDS line")
      elif ($s | test("^DEPENDS:\\s*none$"; "i")) then .cur.depends = []
      else ([$s | capture("^DEPENDS:\\s*(?<d>[1-9][0-9]{0,2}(\\s*,\\s*[1-9][0-9]{0,2})*)$")][0]) as $m
        | if $m == null then bad($l; "DEPENDS is not none or card numbers") else .cur.depends = ($m.d | split(",") | map(gsub("\\s"; "") | tonumber) | unique) end end
    elif ($s | startswith("SAVES:")) then
      if .cur.saves != null then bad($l; "a second SAVES line")
      else ([$s | capture("^SAVES:\\s*(?<s>[0-9]{1,7}(\\.[0-9]+)?)\\s*s?$")][0]) as $m
        | if $m == null then bad($l; "SAVES is not a number of CPU seconds") else .cur.saves = ($m.s | tonumber) end end
    else .cur.body += [$raw] end;
  def toggle($s; $l):
    ([$s | capture("^TOGGLE:\\s*(?<setting>[^|]*?)\\s*\\|\\s*(?<value>[^|]*?)\\s*\\|\\s*(?<reason>.*?)$")][0] | if . == null then null else .setting |= gsub("`"; "") end) as $m
    | if $m == null or $m.value == "" or $m.reason == "" then skip($l; "TOGGLE does not read as TOGGLE: <setting> | <value> | <reason>")
      elif ($names | index($m.setting)) == null then skip($l; "TOGGLE names \($m.setting), no accelerator of the facts")
      elif any(.toggles[]; .setting == $m.setting) then skip($l; "a second TOGGLE of \($m.setting)")
      elif ($m.value | sptakes($m.setting)) != null then skip($l; "TOGGLE sets \($m.setting) to \"\($m.value)\": \($m.value | sptakes($m.setting))")
      else .toggles += [$m] end;
  [inputs] | to_entries
  | reduce .[] as {key: $i, value: $raw} ({toggles: [], cards: [], skipped: [], cur: null, n: 0};
      ($i + 1) as $l | ($raw | tag) as $s
      | if .cur != null and ($s | test("^(CARD|TOGGLE):")) then unended else . end
      | if .cur != null then (if ($s | test("^END CARD$"; "i")) then ended else field($s; $l; $raw) end)
        elif ($s | startswith("TOGGLE:")) then toggle($s; $l)
        elif ($s | startswith("CARD:")) then .n += 1 | .cur = {n: .n, line: $l, title: ($s | sub("^CARD:\\s*"; "")), wave: null, depends: null, saves: null, body: [], bad: null}
        elif ($s | test("^(WAVE|DEPENDS|SAVES):")) or ($s | test("^END CARD$"; "i")) then skip($l; "\($s | sub(":.*"; "")) is outside a CARD block")
        else . end)
  | if .cur != null then unended else . end
  # A card depends on cards of earlier waves alone: read wave by wave, one that names a card left out is left out too.
  | .cards as $cs
  | reduce ($cs | sort_by(.wave, .n))[] as $c (.cards = [];
      . as $st | ($c.depends | map(select(. as $d | $st.cards | any(.n == $d and .wave < $c.wave) | not))) as $miss
      | if $miss == [] then .cards += [$c]
        else skip($c.line; "CARD \($c.n) depends on \($miss | map(tostring) | join(", ")): no card of an earlier wave") end)
  | {toggles, cards: (.cards | sort_by(.n) | map(del(.line))), skipped: (.skipped | sort_by(.line))}'
spparse() { # <text file> <the record>
  local names plan nodw='{}' n b why adv
  names=$(jq -c '.accelerators | if type == "object" then keys else [] end' <<<"$2" 2>/dev/null) || names='[]'
  plan=$(jq -Rnc --argjson names "$names" --argjson nodw '{}' "$SPTAKES$SPPARSE" "$1") || return
  # A card whose text issueform() refuses (gh_write() files no such issue) is left out on a second read, which leaves
  # out the cards that depend on it too. Its why in skipped ({"<n>": "<why>"}) is issueform()'s own reason: no
  # `## Done when` section with an item, more than one Done-when heading (ISSUEFORM_TWICE, with their lines), or a
  # fenced line that changes the section's items (ISSUEFORM_FENCED, with its line).
  while IFS=$'\t' read -r n b; do
    why=$(issueform "$(jq -r . <<<"$b")") && continue
    [ "$why" = "$ISSUEFORM_WHY" ] && why="CARD $n has no ## Done when section with an item" || why="CARD $n: ${why#Not run: }"
    nodw=$(jq -c --arg n "$n" --arg w "$why" '.[$n] = $w' <<<"$nodw")
  done < <(jq -r '.cards[] | "\(.n)\t\(.body | tojson)"' <<<"$plan")
  [ "$nodw" = '{}' ] || plan=$(jq -Rnc --argjson names "$names" --argjson nodw "$nodw" "$SPTAKES$SPPARSE" "$1") || return
  # The facts' built-in worker pool toggle (the record's poolAdvice.toggle, tools/suiteaudit.py pooladvice()) is kept
  # when the text gives no TOGGLE of its setting, so it is always there to switch. Only a toggle of three strings with
  # no |, a setting that is an accelerator of the record and a value that setting takes (sptakes()) is; any other shape
  # adds none.
  adv=$(jq -c "$SPTAKES"'.poolAdvice.toggle | if type == "object" and ([.setting, .value, .reason] | all(type == "string" and length > 0 and (contains("|") | not)))
    and (.setting as $s | .value | sptakes($s)) == null then {setting, value, reason} else null end' <<<"$2" 2>/dev/null) || adv=null
  jq -c --argjson a "${adv:-null}" --argjson names "$names" 'if $a != null and ($names | index($a.setting)) != null
    and (any(.toggles[]; .setting == $a.setting) | not) then .toggles += [$a] else . end' <<<"$plan"
}

# Only an admin can stop a suite plan, pattern scan or registered audit.
# The Board sends a separate stop command for each of these actions.
# `testaction stop <id>` (other: a member may send it) refuses them, and `testaction suite-plan stop <id>` (plan)
# refuses any other action. Refuse unknown actions before tastop() can change their records.
spstopok() { # <id> <plan | other>
  local a=''
  [[ $1 =~ ^[0-9a-f]{12}$ ]] && a=$(jq -ser 'select(length == 1) | .[0].action | strings | select(test("^[a-z0-9-]+\\z"))' "$TESTACTS/$1.json" 2>/dev/null) \
    || { echo "conveyor: cannot read the action for $1; nothing stopped" >&2; return 2; }
  case $2:$a in
    other:suite-plan) echo "conveyor: the test action $1 is a suite plan, stopped with testaction suite-plan stop $1; nothing stopped" >&2; return 2 ;;
    other:pattern-scan) echo "conveyor: the test action $1 is a pattern scan, stopped with testaction pattern-scan stop $1; nothing stopped" >&2; return 2 ;;
    optimize:optimize | other:optimize | plan:suite-plan | other:judge | other:explain | other:run | other:debug | other:trim) return 0 ;;
    optimize:*) echo "conveyor: $1 is not an optimize plan" >&2; return 2 ;;
    other:*)
      if ca_is_audit "$a"; then
        echo "conveyor: stop this audit with testaction $a stop $1; nothing stopped" >&2
      else
        echo "conveyor: unknown test action $a for $1; nothing stopped" >&2
      fi
      return 2 ;;
    *) echo "conveyor: there is no suite plan $1; nothing stopped" >&2; return 2 ;;
  esac
}
# `conveyor.sh suite-plan file <id> [--cards <n>[,<n>...]] [--edit <n> <title> <body>]...` (README.md, Test actions):
# files the cards <n> (each, with no --cards) of the suite plan <id>, a record that ended done, in wave order (wave,
# then n), card <n> of an --edit with that title and text in place of its own (the Board's edit; the record keeps its
# own; refused, exit 2, for a card not to file now, or a text issueform() refuses, the rule off too), each with a `Depends on:`
# line for each card it depends on, which is filed first. With rules.testissues on, each is a GitHub issue with the
# pack's type, its last priority and the area label of the file its body names, held as testissue() holds one (taheld(),
# tahold(), lib/testaction.sh), and its lines name the issues (`Depends on: #<n>`); off, each is a card with no GitHub
# issue (tcadd(), "Suite plan"), held for a Foreman session alone, and its lines name the card ids, or the issues of the
# ones filed before as issues (testpick() waits on both). The record keeps each one filed in filed ({"<n>": "#<issue>"
# or "<card id>"}), so a card is never filed twice and a later run links to the ones filed before; a lock of its own
# ($TESTACTS/<id>.filing) refuses a second run while one files (exit 1). Refused, with nothing filed (exit 2): another
# shape of the command; a record that is no suite plan, has not ended done or has no cards; a card number the plan lacks;
# a card to file as an issue (rules.testissues on), or an edited card, whose text issueform() refuses (with the rule
# off a saved card is filed as it is), named with its reason (no `## Done when` section with an item, a second
# Done-when heading it refuses, such as one outside a fence, or a fenced line that changes the section's items, with its line; lib/issueform.sh: a record kept before spparse() left such cards out); a suite-plan card whose Done-when section asks for a measured time or CPU figure, for a note on an issue, or only that whole test files pass (spdwmove(), using spdwbad's patterns, rules.testissues on or off) is not refused: each such item moves to `## Measured by Conveyor` at the end of the card's text, and when every item moves one placeholder item stays; a card that depends on a card neither chosen nor filed before, or, to be an issue, on
# one filed with no GitHub issue (an issue waits only on issues). One that cannot be filed stops the run there (exit 1);
# the ones filed before it stay filed and in the record. `pattern-scan file` (psfile(), lib/patternscan.sh) files a
# pattern scan's cards the same way, with spact set to pattern-scan: a card's wave is its tier's place in PSTIERS
# (cheapest to hold first), a card with no GitHub issue is shown as Pattern scan, and each
# card filed sets its pattern filed in the patterns store (psmark()). Refused too, with nothing filed: a card of a
# pattern the owner dismissed, or that a scan closed (psclosed(): named with its reason), before the filing (exit 2), an edited card whose title or text psprivate() refuses (exit
# 2), a store that does not read (exit 1). A pattern dismissed or closed during the filing is one that cannot be filed:
# the run stops at its card (exit 1), and the cards filed before it stay filed. Each card is checked and filed under
# the store's lock, so a scan that ends while the card is filed waits for it and keeps the pattern filed.
# ca_file() files audit cards in condition order. Refuse dismissed, filed, landed or verified findings.
# Mark each filed finding in the selected store. With --batch, ca_filebatch() groups two or more
# unfiled findings by area. The optional --prio P0|P1|P2|P3 and --held | --queue override the default priority
# label and hold/queue state (matching healsbatchone(), lib/heals.sh). An audit that takes a profile also takes --auto:
# the cards of --cards that --prio does not change, as a profile can expire before their filing (ca_rank()).
spfileargs() { # <act> <file args...>
  local act=$1 extra='' ranks=''
  shift
  id=${2:-} sel='' ed='{}' held='' queued='' lvl='' batch='' auto=''
  [ -z "$priority" ] || [ "${CA_PROFILE:-false}" != true ] || ranks=' [--auto <n>[,<n>...]]'
  [ -z "$priority" ] || extra=" [--batch] [--prio P0|P1|P2|P3$ranks] [--held | --queue]"
  [ "${1:-}" = file ] && [[ $id =~ ^[0-9a-f]{12}$ ]] && shift 2 || set -- bad
  # --cards once; --edit once a card, with a title of one line and a text, each with a character that is not a space.
  while [ $# -gt 0 ]; do
    if [ "$1" = --cards ] && [ -z "$sel" ] && [[ ${2:-} =~ ^[1-9][0-9]{0,2}(,[1-9][0-9]{0,2})*$ ]]; then sel=$2; shift 2
    elif [ "$1" = --edit ] && [ $# -ge 4 ] && [[ $2 =~ ^[1-9][0-9]{0,2}$ && $3 =~ [^[:space:]] && $3 != *[$'\n\r']* && $4 =~ [^[:space:]] ]] \
      && ! jq -e --arg n "$2" 'has($n)' <<<"$ed" > /dev/null; then ed=$(jq -c --arg n "$2" --arg t "$3" --arg b "$4" '.[$n] = {title: $t, body: $b}' <<<"$ed"); shift 4
    elif [ -n "$priority" ] && [ "$1" = --batch ] && [ -z "$batch" ]; then batch=1; shift
    elif [ -n "$priority" ] && [ "$1" = --held ] && [ -z "$held$queued" ]; then held=held; shift
    elif [ -n "$priority" ] && [ "$1" = --queue ] && [ -z "$held$queued" ]; then queued=1; shift
    elif [ -n "$priority" ] && [ "$1" = --prio ] && [ -z "$lvl" ] && [[ ${2:-} =~ ^P[0-3]$ ]]; then lvl=${2#P}; shift 2
    elif [ -n "$ranks" ] && [ "$1" = --auto ] && [ -z "$auto" ] && [[ ${2:-} =~ ^[1-9][0-9]{0,2}(,[1-9][0-9]{0,2})*$ ]]; then auto=$2; shift 2
    else set -- bad; break; fi
  done
  [ -z "$auto" ] || { [ -n "$lvl" ] && jq -ne --arg a "$auto" --arg s "$sel" '($a | split(",")) - ($s | split(",")) == []' > /dev/null; } || set -- bad
  [ $# = 0 ] || { echo "usage: conveyor.sh $act file <id> [--cards <n>[,<n>...]] [--edit <n> <title> <body>]...$extra" >&2; return 2; }
}
# Resolve effective hold reason (why) and priority label (prio, lbls) for spfile() and ca_filebatch() from control record <c> and flags.
spfileopts() { # <control record json> [<lvl override> [<area>]]
  local olvl=${2-$lvl} area=${3:-}
  taheld "$1"
  [ -z "$held" ] || why='it was filed held'
  [ -z "$queued" ] || [ -n "$fm" ] || why=''
  if [ -z "$olvl" ]; then prio=$(jq -r '.[-1] // empty' <<<"$PRIOS")
  else prio=$(jq -r --argjson i "$olvl" 'if $i == 3 and length < 4 then "" else .[[$i, length - 1] | min] // "" end' <<<"$PRIOS"); fi
  lbls=''
  [ -z "$olvl$area" ] || lbls=$(jq -cn '$ARGS.positional' --args ${TYPE:+"$TYPE"} ${prio:+"$prio"} ${area:+"$area"})
}
# File one card or batch as a no-issue card (tcadd()) or GitHub issue (gh_write issue create + tahold() / control
# release) for spfile() and ca_filebatch(). Sets caller's ref (card id or #<issue>) and qerr=1 on release failure.
spfileone() { # <title> <body> <area> <item desc> <plural: cards|batches> <stdout prefix>
  local title=$1 body=$2 area=$3 item=$4 plural=$5 prefix=$6 ch='' out rc u
  if [ "$nocard" = true ]; then
    ch=${fm:+held}; [ -z "$held" ] || ch=held
    ref=$(tcadd "" "${title:0:200}" "$body" "$ch" "${what^}" "$lbls") \
      || { echo "conveyor: $item could not be queued; it and the $plural after it were not" >&2; return 1; }
    if [ "$plural" = batches ]; then echo "$prefix: $ref"
    else echo "$prefix: card $ref queued with no GitHub issue"; fi
    [ -z "$ch" ] || echo "conveyor: card $ref is held, as $([ -n "$fm" ] && echo 'it was asked for a Foreman session' || echo 'it was filed held'): release it (conveyor.sh control release $ref) once the owner says yes" >&2
  else
    out=$(gh_write issue create --title "${title:0:200}" ${TYPE:+--label "$TYPE"} ${prio:+--label "$prio"} ${area:+--label "$area"} ${why:+--label "$BUILT"} --body "$body" 2>&1); rc=$?
    u=$(grep -oE '[^[:space:]]*/issues/[0-9]+' <<<"$out" | tail -n 1); ref=${u##*/}
    [ -n "$ref" ] || { ghunfiled "$item" "$rc" "$out"; echo "conveyor: it and the $plural after it were not filed" >&2; return 1; }
    echo "$prefix: $u"
    if [ -n "$why" ]; then tahold "$ref" "$why"
    elif [ -n "$queued" ] && [ -z "$fm" ]; then
      locked control release "$ref" > /dev/null 2>&1 \
        || { echo "conveyor: #$ref is filed, but could not be queued: release it (conveyor.sh control release $ref), as a project whose new issues start held holds it" >&2; qerr=1; }
    fi
    waketouch
    ref=#$ref
  fi
}
# Patterns for suite-plan Done-when items a build session should not answer: a measured time or CPU figure, a note on an
# issue, or an item saying only that whole test files pass. Used by spdwmove(); see issues #4522, #4526.
SPDW='
  def spdwtime:
    # 1. Whole/full/test suite (or all tests) required to finish/run within a time bound or faster than before.
    test("\\b(?:(?:(?:whole|full|entire|test)\\s+)?suite|suite\\s+(?:run|runtime|time)|all\\s+tests)\\b[^.;\\n]{0,40}\\b(?:(?:finish(?:es|ed)?|complet(?:e[ds]?|ing)|runs?|takes?|ends?|execut(?:e[ds]?|ing)|is|stays?|remains?)\\b[^.;\\n]{0,25}(?:\\s+(?:in\\s+)?(?:under|below|less\\s+than|at\\s+most|no\\s+more\\s+than|<=?|<)|\\s+(?:within|in))\\s*[0-9]+(?:\\.[0-9]+)?\\s*(?:ms|msecs?|milliseconds?|secs?|seconds?|mins?|minutes?|hrs?|hours?|s)\\b|takes?\\s+[0-9]+(?:\\.[0-9]+)?\\s*(?:ms|msecs?|milliseconds?|secs?|seconds?|mins?|minutes?|hrs?|hours?|s)\\b|(?:is\\s+)?(?:faster|slower)(?:\\s+than\\s+before)?\\b)"; "i")
    # 2. Explicit imperative/request to measure, record, report, benchmark, capture, log, note, or compare a time/CPU metric.
    or test("\\b(?:record|measure[ds]?|benchmark|capture|log|note|compare)\\b\\s+(?:(?:the|a|an|its|each|all|new|old|actual|measured|resulting|final|total|full|whole|suite|test|run|before\\s+and\\s+after)\\s+)*(?:cpu\\s+(?:seconds?|secs?|time|s\\b|figures?)|cpu-time|(?:wall|elapsed|run)\\s*-?\\s*(?:clock\\s+)?(?:time|seconds?|secs?)|execution\\s+time|suite\\s+time|timings?|duration|runtime|before\\s+and\\s+after|seconds?|secs?|minutes?|mins?)\\b"; "i")
    or test("\\breport(?:s|ed|ing)?\\s+(?:(?:the|a|an|its|each|all|new|old|actual|measured|resulting|final|total|full|whole|suite|test|run|before\\s+and\\s+after)\\s+)*(?:cpu\\s+(?:seconds?|secs?|time|s\\b|figures?)|cpu-time|(?:wall|elapsed|run)\\s*-?\\s*(?:clock\\s+)?(?:time|seconds?|secs?)|execution\\s+time|suite\\s+time|timings?|duration|runtime|before\\s+and\\s+after)\\b"; "i")
    # 3. Metric paired with a measured qualifier, before/after comparison, or drop/reduce/bound predicate.
    or test("\\bmeasured\\s+(?:time|cpu|wall|runtime|duration|seconds?|secs?|minutes?|mins?|figures?)\\b"; "i")
    or test("\\b(?:spends?|takes?)\\s+(?:less|fewer)\\s+(?:time|cpu|seconds?|secs?|minutes?|mins?)\\b"; "i")
    or test("\\b(?:cpu\\s+(?:seconds?|secs?|time|s\\b|figures?)|cpu-time|(?:wall|elapsed|run)\\s*-?\\s*(?:clock\\s+)?(?:time|seconds?|secs?)|execution\\s+time|suite\\s+time|timings?|duration|runtime)\\b[^.;\\n]{0,40}\\b(?:drop(?:s|ped)?|reduc(?:e[ds]?|tion)|decreas(?:e[ds]?)|lower|less|fewer|under|below|within|at\\s+most|no\\s+more\\s+than|faster|slower|than\\s+before|before\\s+and\\s+after)\\b"; "i")
    or test("\\b(?:drop(?:s|ped)?|reduc(?:e[ds]?|ing)|decreas(?:e[ds]?|ing)|cut(?:s|ting)?|lower(?:s|ed|ing)?|trim(?:s|med|ming)?|shave(?:s|d)?|before\\s+and\\s+after)\\b[^.;\\n]{0,40}\\b(?:cpu\\s+(?:seconds?|secs?|time|s\\b|figures?)|cpu-time|(?:wall|elapsed|run)\\s*-?\\s*(?:clock\\s+)?(?:time|seconds?|secs?)|execution\\s+time|suite\\s+time|timings?)\\b"; "i")
    or test("\\b(?:record|measure[ds]?)\\b[^.;\\n]{0,60}\\b(?:before\\s+and\\s+after|duration|runtime|seconds?|secs?|minutes?|mins?)\\b"; "i");
  def spdwissue:
    test("\\b(?:(?:record|write|post|note|report|log|put|attach|document|add|leave|comment|update)\\b[^.;\\n]{0,80}\\b(?:in|to|on|into|onto)\\s+(?:(?:this|the|that)\\s+(?:github\\s+)?issue\\b|(?:github\\s+)?issue\\s+#?[0-9]+\\b|#[0-9]+\\b)|(?:comment|note)\\s+on\\s+(?:(?:this|the|that)\\s+(?:github\\s+)?issue\\b|(?:github\\s+)?issue\\s+#?[0-9]+\\b|#[0-9]+\\b)|update\\s+(?:(?:this|the|that)\\s+(?:github\\s+)?issue\\b|(?:github\\s+)?issue\\s+#?[0-9]+\\b|#[0-9]+\\b))"; "i");
  def spdwfiles:
    # Only explicit file-noun phrases or test-file paths/names (never bare backticked names, which collide with t_<case>
    # names exposed by the runner). Single-line items only; spdwmove() keeps any item with indented continuation lines.
    "(?:[A-Za-z0-9_.-]+/)*(?:[A-Za-z0-9_.-]+\\.(?:test|spec)\\.[A-Za-z0-9]+|test_[A-Za-z0-9_.-]+\\.[A-Za-z0-9]+|[A-Za-z0-9_.-]+_test\\.[A-Za-z0-9]+)" as $tfile
    | "`(?!(?:t_|test_)[A-Za-z0-9_-]*`)[A-Za-z0-9_.-]+`" as $stem
    | ("(?:" + $stem + "|`" + $tfile + "`|" + $tfile + ")") as $tok
    | ("(?:" + "`" + $tfile + "`|" + $tfile + ")") as $ftok
    | "(?:\\s*,\\s*and\\s+|\\s*,\\s*|\\s+and\\s+)" as $sep
    | "(?:(?:the|all|both|each|every|its|these|those)\\s+)?(?:(?:changed|affected|modified|touched|listed|named|existing|new|remaining|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|[0-9]+)\\s+){0,2}" as $det
    | "(?:test\\s+)?files?" as $fword
    | ($tok + "(?:" + $sep + $tok + ")*") as $toklist
    | ($ftok + "(?:" + $sep + $ftok + ")*") as $ftoklist
    | "(?:(?:all|both|still|now)\\s+)?(?:are\\s+(?:green|passing)|'"${DWPASSRE//\\/\\\\}"')" as $pass
    | gsub("^\\s+|\\s+$"; "") | sub("[.!]+$"; "")
    | test("^(?:" + $det + $fword + "(?:\\s+" + $toklist + ")?|" + $det + $toklist + "\\s+" + $fword + "|" + $ftoklist + ")\\s+" + $pass + "$"; "i");
  def spdwbad: spdwtime or spdwissue or spdwfiles;'
SPDW_KEEP='The change does what the text above says.'
SPDW_HEAD='## Measured by Conveyor'
SPDW_NOTE='The build session does not answer these items, because the engine compares the next whole suite run with the plan.'
# Move suite-plan Done-when bullets matched by spdwbad (SPDW) from ## Done when to ## Measured by Conveyor at the end
# of the body. Prints JSON {moved: <n>, body: "<text>"} (or {moved: 0} with nothing moved). Keeps SPDW_KEEP when every
# item moves. Reuses unfenced() and DWSECT from lib/issueform.sh. Fails closed on unreadable Markdown or jq errors.
spdwmove() { # <body>
  local b u has st rc
  b=${1//$'\r\n'/$'\n'}; b=${b%$'\r'}
  # shellcheck disable=SC2059 # UNFENCED_WHY is the format, with one %s
  u=$(unfenced 0 "" "$b" && printf x) || { printf "$UNFENCED_WHY"'\n' "$u"; return 2; }
  u=${u%x}
  has=$(printf '%s' "$u" | jq -Rsc "$DWSECT$SPDW"'dwbullets(.) | any(spdwbad)') \
    || { echo "the Done-when proof check could not read this body"; return 1; }
  [ "$has" = true ] || { echo '{"moved":0}'; return 0; }
  # Ask the one fence reader (pylib/fences.py) for each line's fence mark, list depth (len(r.S)) and surviving item
  # count (r.kept), so span() never repeats fence opener/closer regexes or indent math. Isolated (-I) with the engine's
  # pylib first on sys.path, and body text on stdin only (matching planmarked() in lib/planrun.sh).
  st=$(printf '%s' "$b" | python3 -I -S -c 'import json, sys
sys.path.insert(0, sys.argv[1])
import fences
t = sys.stdin.buffer.read().decode("utf-8", "surrogateescape")
if "\r" in t:
    sys.stdout.write(str(fences.Unparsed(t[:t.index("\r")].count("\n") + 1, fences.CR)))
    sys.exit(2)
r, out, info = fences.Reader(False, "", True), [], []
try:
    for no, rec in enumerate(t.split("\n"), 1):
        r.record(no, rec, out)
        info.append([2 if out[-1][:1] == "\x02" else 1 if out[-1][:1] == "\x01" else 0, len(r.S), r.kept])
except fences.Unparsed as e:
    sys.stdout.write(str(e))
    sys.exit(2)
sys.stdout.write(json.dumps(info, separators=(",", ":")))' "${FENCES_PY%/*}"); rc=$?
  if [ "$rc" = 2 ]; then
    # shellcheck disable=SC2059 # UNFENCED_WHY is the format, with one %s
    printf "$UNFENCED_WHY"'\n' "$st"; return 2
  elif [ "$rc" != 0 ]; then
    echo "the Done-when proof check could not read this body"; return 1
  fi
  jq -nc --rawfile b <(printf '%s' "$b") --slurpfile st <(printf '%s' "$st") \
    --arg keep "$SPDW_KEEP" --arg head "$SPDW_HEAD" --arg note "$SPDW_NOTE" "$DWSECT$SPDW"'
    ($b | split("\n")) as $rl
    | $st[0] as $info
    | def isf($i): (($info[$i][0] // 0) > 0);
    (first(range($rl | length) | select((isf(.) | not) and ($rl[.] | dwhead))) // null) as $h
    | if $h == null then {moved: 0} else
        (first(range($h + 1; $rl | length) | select((isf(.) | not) and ($rl[.] | test("^#{1,2}\\s")))) // ($rl | length)) as $e
        | (bulletpos([range($h + 1; $e) | if isf(.) then "" else $rl[.] end]) | map(.at += ($h + 1))) as $top
        | if $top == [] then {moved: 0} else
            def fencehead($line): $line | capture("^(?<p>[ \\t]*(?:(?:[-*+]|[0-9]{1,9}[.)])[ \\t]+)*)(?<f>`{3,}|~{3,})");
            def span($k):
              $top[$k].at as $s
              | (if ($k + 1) < ($top | length) then $top[$k + 1].at else $e end) as $lim
              | ($info[$s][1] // 0) as $d
              | if $d == 0 then {s: $s, e: ($s + 1)}
                else
                  reduce range($s + 1; $lim) as $j ({end: ($s + 1), stop: false};
                      if .stop then .
                      elif ($info[$j][2] // 0) < $d then .stop = true
                      elif isf($j) or ($rl[$j] | test("\\S")) then .end = ($j + 1)
                      else . end)
                  | {s: $s, e: .end}
                end;
              def hasdash($lines): any($lines[]; . as $idx | (isf($idx) | not) and ($rl[$idx] | test("^[ \\t]*-[ \\t]+.*\\S")));
              def hasbullet($lines): bulletpos([$lines[] | if isf(.) then "" else $rl[.] end]) != [];
              def isdropped($spans; $idx): any($spans[]; $idx >= .s and $idx < .e);
              [range($top | length) | span(.)] as $allspans
              | [range($top | length) | select(($top[.].t | (spdwtime or spdwissue)) or ($allspans[.].e == ($allspans[.].s + 1) and ($top[.].t | spdwfiles)))] as $badidx
              | if $badidx == [] then {moved: 0} else
                  ([$badidx[] | $allspans[.]]) as $spans
              | ($spans | map({key: (.s | tostring), value: .}) | from_entries) as $drop
              | (first(range($h + 1; $e) | select((isf(.) | not) and ($rl[.] | test("^[ \\t]*#+([ \\t]|$)")))) // $e) as $fe
              | [range($h + 1; $fe)] as $flines
              | [$flines[] | select(isdropped($spans; .) | not)] as $fkept
              | ($badidx | length == ($top | length)) as $allmoved
              | (hasdash($flines) and (hasdash($fkept) | not)) as $lostdash
              | (hasbullet($flines) and (hasbullet($fkept) | not)) as $lostbullet
              | ($allmoved or $lostdash or $lostbullet) as $needkeep
              | ((first($spans[] | select(.s < $fe) | .s)) // $spans[0].s) as $keepat
              | ([$spans[] | $rl[.s:.e][]]) as $mlines
              | (reduce range($rl | length) as $i ({out: [], skip: 0, cut: false};
                  if $i < .skip then .
                  elif ($drop[$i | tostring] // null) != null then
                    ($drop[$i | tostring]) as $sp
                    | .skip = $sp.e
                    | .cut = true
                    | (if $needkeep and $i == $keepat then .out += [{i: null, t: ($top[0].i + "- " + $keep)}] | .cut = false else . end)
                  elif .cut and ($rl[$i] | test("^\\s*$")) and ((.out | length) > 0 and (.out[-1].t | test("^\\s*$"))) then
                    .cut = false | .
                  else
                    .out += [{i: $i, t: $rl[$i]}] | .cut = false
                  end) | .out) as $rem
              | ($rem | until(length == 0 or (.[-1].t | test("\\S")); .[:-1])) as $trimmed
              | (if ($trimmed | length) > 0 then $trimmed[-1].i else null end) as $lasti
              | (if $lasti != null and isf($lasti) then
                  [range(0; $lasti + 1) | select(($info[.][0] // 0) == 2)] | last
                else null end) as $oi
              | (if $oi != null then
                  fencehead($rl[$oi]) as $m
                  | (reduce ($m.p | explode[]) as $ch (0; if $ch == 9 then . + 4 - (. % 4) else . + 1 end)) as $col
                  | ([range(0; $col) | " "] | join("")) + $m.f
                else null end) as $close
              | {moved: ($badidx | length),
                 body: (($trimmed | map(.t) | join("\n"))
                        + (if $close != null then "\n" + $close else "" end)
                        + "\n\n" + $head + "\n\n" + $note + "\n\n" + ($mlines | join("\n")))}
                end
          end
      end' || { echo "the Done-when proof check could not read this body"; return 1; }
}
# Upfront issueform(), psprivate() and suite-plan Done-when move (spdwmove()) of todo[] before filing any card or batch
# (spfile()). With <all>=1 (audit --batch with 2+ cards), checks every selected card through issueform() and psprivate()
# even when rules.testissues is off or unedited. An edited card of an audit with CA_CARDCHECK=true also passes the
# proof check of the audit's tool. For suite-plan, spdwmove() runs even when rules.testissues is off.
spfilecheck() { # <all: 0|1>
  local all=${1:-0} out='' u='' i k a why n chk rc mv m
  [ "$all" = 1 ] || [ "$act" = suite-plan ] || [ "$act" = security-audit ] || [ "$nocard" != true ] || [ "$ed" != '{}' ] || return 0
  for i in "${!todo[@]}"; do
    k=${todo[$i]}
    a=$(jq -r --argjson k "$k" 'has($k.n | tostring)' <<<"$ed") \
      || { echo "conveyor: the edits of the $what $id do not read; nothing filed" >&2; return 1; }
    chk=1
    [ "$all" = 1 ] || [ "$nocard" != true ] || [ "$a" = true ] || chk=0
    [ "$chk" = 1 ] || [ "$act" = suite-plan ] || [ "$act" = security-audit ] || continue
    n=$(jq -r .n <<<"$k")
    if [ "$all" = 1 ] || [ "$act" = security-audit ] || { { [ "$act" = pattern-scan ] || [ -n "$priority" ]; } && [ "$a" = true ]; }; then
      why=$(psprivate "$(jq -r .title <<<"$k")" "$(jq -r .body <<<"$k")")
      [ -z "$why" ] || u+="${u:+; }$([ "$a" = true ] && echo "the edit of card $n" || echo "card $n") of the $what $id $why"
    fi
    if [ "$chk" = 1 ] && ! why=$(issueform "$(jq -r .body <<<"$k")"); then
      # issueform()'s own reason: no Done-when item (grouped), or more than one Done-when heading or a fenced line that changes its items (one a card).
      [ "$why" = "$ISSUEFORM_WHY" ] && out+="${out:+, }$n" || u+="${u:+; }the text of card $n of the $what $id: ${why#Not run: }" u=${u%.}
      continue
    fi
    # The judge gate checked the record's own text. An edit replaces it, so the audit's tool checks the card again.
    if [ -n "$priority" ] && [ "$a" = true ]; then
      why=$(ca_cardcheck "$k" "$rec"); rc=$?
      [ "$rc" = 0 ] || [ "$rc" = 2 ] || { echo "conveyor: the edit of card $n of the $what $id could not be checked by $CA_TOOL; nothing filed" >&2; return 1; }
      [ "$rc" = 0 ] || u+="${u:+; }the edit of card $n of the $what $id: $why"
    fi
    if [ "$act" = suite-plan ]; then
      mv=$(spdwmove "$(jq -r .body <<<"$k")"); rc=$?
      [ "$rc" = 0 ] || [ "$rc" = 2 ] || { echo "conveyor: the text of card $n of the $what $id: $mv; nothing filed" >&2; return 1; }
      if [ "$rc" = 2 ]; then
        u+="${u:+; }the text of card $n of the $what $id: ${mv#Not run: }" u=${u%.}
      else
        m=$(jq -r .moved <<<"$mv") \
          || { echo "conveyor: the text of card $n of the $what $id: could not read moved item count; nothing filed" >&2; return 1; }
        if [ "$m" -gt 0 ]; then
          todo[i]=$(printf '%s\n%s\n' "$k" "$mv" | jq -cs '.[0] + {body: .[1].body}') \
            || { echo "conveyor: the text of card $n of the $what $id: could not rewrite body; nothing filed" >&2; return 1; }
          moved_n[i]=$m
        fi
      fi
    fi
  done
  # All reasons and "nothing filed" on one line: the Board shows only the last line of a refusal (dashboard_server_handler.py).
  [ -z "$out" ] || out="the text of card $out of the $what $id has no ## Done when section with an item, which $([ "$nocard" = true ] && echo 'a card' || echo 'an issue') needs"
  [ -z "$out$u" ] || { echo "conveyor: $out${out:+${u:+; }}$u; nothing filed" >&2; return 2; }
}
spfile() { # file <id> [--cards <n>[,<n>...]] [--edit <n> <title> <body>]... [--batch] [--prio P0|P1|P2|P3 [--auto <n>[,<n>...]]] [--held | --queue]
  local id='' sel='' ed='{}' held='' queued='' lvl='' auto='' batch='' isbatch=0 prio='' lbls='' qerr=0 f rec plan todo=() moved_n=() moved=0 i c k n w ref body rc a lock fm why nocard r=0 act=${spact:-suite-plan} what pslockfd=''
  local priority='' byrank='' # byrank: each card filed alone gets the priority of its wave, which a batch gets too
  what=${act/-/ }
  if [[ $act != suite-plan && $act != pattern-scan ]]; then
    ca_spec "$act" || { echo "conveyor: unknown filing action $act; nothing filed" >&2; return 2; }
    what="$CA_LABEL audit" priority=$CA_PRIORITY
  fi
  spfileargs "$act" "$@" || return 2
  f=$TESTACTS/$id.json
  [ -f "$f" ] || { echo "conveyor: no $what $id; nothing filed" >&2; return 2; }
  { exec {lock}>>"$TESTACTS/$id.filing"; } 2>/dev/null && flock -n "$lock" || { echo "conveyor: the $what $id is being filed already, or $TESTACTS cannot be written; nothing filed" >&2; return 1; }
  # An edited card is filed with its edited title and text in place of the record's (the record keeps its own). A
  # pattern scan's card takes the wave of its tier (an audit's, its condition).
  rec=$(jq -ce --slurpfile e <(printf '%s' "$ed") --argjson priority "${priority:-null}" --arg act "$act" --argjson tiers "${PSTIERS:-[]}" 'objects | select(.action == $act) | .cards |= (arrays | map(. + ($e[0][.n | tostring] // {})))
    | if $act == "pattern-scan" then .cards |= (arrays | map(.tier as $t | .wave //= ((($tiers | index($t)) // ($tiers | length)) + 1) | .depends //= []))
      elif $priority != null then .cards |= (arrays | map(. + {wave: ($priority[.condition] // 1), depends: []}))
      else . end' "$f" 2>/dev/null) \
    || { echo "conveyor: no $what $id; nothing filed" >&2; exec {lock}>&-; return 2; }
  if [ -n "$priority" ] && [ "${CA_PROFILE:-false}" = true ]; then
    byrank=1
    rec=$(ca_rank "$rec") || { echo "conveyor: the measured costs of the $what $id do not read; nothing filed" >&2; exec {lock}>&-; return 1; }
  fi
  # picked: the level of --prio, on each card that it applies to. A card of --auto has none and keeps its rank.
  if [ -n "$lvl" ]; then
    rec=$(jq -c --argjson l "$lvl" --arg auto "$auto" '($auto | split(",") | map(tonumber)) as $a
      | .cards |= (arrays | map(if .n | IN($a[]) then . else .picked = $l end))' <<<"$rec") \
      || { echo "conveyor: the cards of the $what $id do not read; nothing filed" >&2; exec {lock}>&-; return 1; }
  fi
  jq -e --arg priority "$priority" '
    (.state == "done" or ($priority != "" and (.state | IN("failed", "stopped", "timed out"))))
    and (.cards | arrays | length > 0)' <<<"$rec" > /dev/null \
    || { echo "conveyor: the $what $id has no cards to file (state $(jq -r '.state' <<<"$rec")); nothing filed" >&2; exec {lock}>&-; return 2; }
  c=$(ctl 2>/dev/null) || c=''
  nocard=$(jq -r '.rules.testissues == false' <<<"$c" 2>/dev/null) || nocard=false
  if [ "${CA_PUBLIC_NOCARD:-false}" = true ] && [ "$nocard" != true ]; then
    local _vis=public
    if declare -F privmode >/dev/null 2>&1; then
      _vis=$(privmode) || _vis=public
    fi
    [ "$_vis" = private ] || nocard=true
  fi
  # The cards to file, in wave order, or why none is: each card it depends on is chosen or filed as its kind is.
  plan=$(jq -c --arg sel "$sel" --argjson nocard "${nocard:-false}" --slurpfile e <(printf '%s' "$ed") '(.filed // {}) as $f | .cards as $cs
    | (if $sel == "" then $cs | map(.n) else $sel | split(",") | map(tonumber) | unique end) as $s
    | ($s - ($cs | map(.n))) as $gone
    | def kind: if startswith("#") then "issue" else "card" end;
      if $gone != [] then {error: "the plan has no card \($gone | map(tostring) | join(", "))"}
      else [$cs[] | select(.n | IN($s[])) | select($f[.n | tostring] == null)] as $todo
        | (($e[0] | keys | map(tonumber)) - ($todo | map(.n))) as $odd
        | if $odd != [] then {error: "card \($odd | map(tostring) | join(", ")) is edited but is not one to file: not in the plan, not chosen or filed before"} else
          [$todo[] | .n as $n | .depends[] | tostring as $d
            | if $f[$d] == null then select((tonumber | IN($s[])) | not) | "card \($n) depends on card \($d), which is neither chosen nor filed"
              elif ($nocard | not) and ($f[$d] | kind) == "card" then "card \($n) depends on card \($d), filed as \($f[$d]) with no GitHub issue: an issue waits only on issues (rules.testissues)"
              else empty end] as $why
        | if $why != [] then {error: ($why | join("; "))} else {todo: ($todo | sort_by(.wave, .n)), before: [$s[] | tostring | select($f[.] != null) | "Card \(.): filed before as \($f[.])"]} end end end' <<<"$rec") \
    || { echo "conveyor: the cards of the $what $id do not read; nothing filed" >&2; exec {lock}>&-; return 1; }
  jq -e 'has("error") | not' <<<"$plan" > /dev/null || { echo "conveyor: $(jq -r .error <<<"$plan"); nothing filed" >&2; exec {lock}>&-; return 2; }
  # A pattern scan's card of a dismissed or closed pattern (psheld()), or an audit's card of a dismissed, filed,
  # landed or verified finding (ca_held()), is not filed (spfileheld()).
  spfileheld "$act" "$(jq -c .todo <<<"$plan")" || { rc=$?; exec {lock}>&-; return "$rc"; }
  mapfile -t todo < <(jq -c '.todo[]' <<<"$plan")
  if [ -n "$priority" ] && { [ "${CA_FORCE_HELD:-false}" = true ] || jq -e --slurpfile rec <(printf '%s' "$rec") '
      ([.todo[].pairId | strings] | unique) as $pids
      | any(.todo[]; .forceHeld == true)
        or any($rec[0].findings | arrays // [] | .[]; (.pairId | IN($pids[])) and .forceHeld == true)' <<<"$plan" >/dev/null; }; then
    if [ -n "$queued" ]; then
      if [ "$act" = guard-audit ]; then
        echo "conveyor: a selected guard change needs owner review. File it with --held instead of --queue" >&2
      else
        echo "conveyor: a selected $CA_LABEL finding needs owner review. File it with --held instead of --queue" >&2
      fi
      exec {lock}>&-
      return 2
    fi
    held=held
  fi
  [ -n "$priority" ] && [ -n "$batch" ] && [ "${#todo[@]}" -ge 2 ] && isbatch=1
  spfilecheck "$isbatch" || { rc=$?; exec {lock}>&-; return "$rc"; }
  if [ "$isbatch" = 1 ]; then
    ca_filebatch "$id" "$f" "$rec" "$plan" "$c"; rc=$?; exec {lock}>&-; return "$rc"
  fi
  jq -r '.before[]' <<<"$plan"
  spfileopts "$c"
  for i in "${!todo[@]}"; do
    k=${todo[$i]}
    n=$(jq -r .n <<<"$k") w=$(jq -r .wave <<<"$k")
    # A dismissal, closing or filing made while the cards before this one were filed stands too (pscardok()/ca_cardok(), under the store's lock).
    [ "$act" != pattern-scan ] || pscardok "$k" "$what $id" || { r=1; break; }
    [ -z "$priority" ] || ca_cardok "$k" "$what $id" || { r=1; break; }
    # The `Depends on:` lines go before its `## Done when` section, as a split's slices have them (splitfile(), lib/slices.sh), else at its end.
    body=$(jq -r --argjson f "$(jq -c '.filed // {}' "$f")" '(.depends | map("Depends on: " + $f[tostring]) | join("\n")) as $d | (.body | split("\n")) as $l
      | (first($l | to_entries[] | select(.value | test("^\\s*##\\s+Done when\\s*$"; "i")) | .key) // null) as $i
      | if $d == "" then .body elif $i == null then .body + "\n\n" + $d else $l[:$i] + [$d, ""] + $l[$i:] | join("\n") end' <<<"$k") \
      || { echo "conveyor: card $n of the $what $id: the record could not be read again; it and the cards after it were not filed" >&2; r=1; break; }
    a=''; [ "$nocard" = true ] || { a=$(filearea "" "$body") || a=''; }
    [ -z "$byrank" ] || spfileopts "$c" "$(jq -r '.picked // .wave' <<<"$k")"
    spfileone "$(jq -r .title <<<"$k")" "$body" "$a" "card $n of the $what $id" cards "Card $n, wave $w" || { r=1; break; }
    moved=$((moved + ${moved_n[$i]:-0}))
    rec=$(jq -c --arg n "$n" --arg v "$ref" '.filed[$n] = $v' "$f") && taput "$f" "$rec" \
      || { echo "conveyor: card $n of the $what $id is filed as $ref, but the record could not keep it: the cards after it were not filed, and a run again files it twice" >&2; r=1; break; }
    spfilemark "$act" "$id" "$n" "$what" "$ref" "$k" || { r=1; break; }
  done
  [ "$moved" -eq 0 ] || echo "Moved $moved $([ "$moved" = 1 ] && echo item || echo items) to $SPDW_HEAD"
  [ -z "$pslockfd" ] || exec {pslockfd}>&-
  exec {lock}>&-
  return "$((r ? r : qerr))"
}
# Only suite plans have no store to check or update.
spfileheld() { # <act> <todo json>
  local out
  if [ "$1" = pattern-scan ]; then
    out=$(psheld "$2") || { echo "conveyor: the patterns store $TESTACTS/$PSSTORE does not read; nothing filed" >&2; return 1; }
  elif [ "$1" = suite-plan ]; then return 0
  elif ca_spec "$1"; then
    out=$(ca_held "$2") || { echo "conveyor: the $CA_LABEL findings store $TESTACTS/$CA_STORE does not read; nothing filed" >&2; return 1; }
  else echo "conveyor: unknown filing action $1; nothing filed" >&2; return 2; fi
  [ -z "$out" ] || { echo "conveyor: $out; nothing filed" >&2; return 2; }
}
spfilemark() { # <act> <id> <n> <what> <ref> <card json>
  if [ "$1" = pattern-scan ]; then
    psmark "$2" "$(jq -r .pattern <<<"$6")" filed "$5" \
      || { echo "conveyor: card $3 of the $4 $2 is filed as $5, but its pattern could not be set filed in $TESTACTS/$PSSTORE: the cards after it were not filed" >&2; return 1; }
  elif [ "$1" = suite-plan ]; then return 0
  elif ca_spec "$1"; then
    ca_mark "$2" "$(jq -r .pairId <<<"$6")" filed "$5" \
      || { echo "conveyor: card $3 of the $4 $2 is filed as $5, but its finding could not be set filed in $TESTACTS/$CA_STORE: the cards after it were not filed" >&2; return 1; }
  else echo "conveyor: unknown filing action $1; card $3 was filed as $5 but was not marked" >&2; return 2; fi
}

# `conveyor.sh suite-plan apply <id> <setting>...` (README.md, Test actions; the Board's Apply on a suite plan): sets
# each setting named to the value of its TOGGLE line in the suite plan <id>, a record that ended done. The value is read
# from the record, never given, and each one is checked for its setting before any is set: testTmpfs auto, false or a
# folder from / that testtmpfs() takes (lib/testtmpfs.sh), in the host file, under the machine's lock; test.cache
# manifest or off, test.shellAccel true or false and test.poolCommand a command, in the pack, by one packset()
# (lib/testfiles.sh); suiteAtOnce a whole number from 1 to 999, by `control atonce`. Refused, with nothing set (exit 2):
# another shape of the command, a setting not of SPSETS or named twice, a plan that is not one that ended done, a
# setting the plan has no TOGGLE of, a value its setting does not take. A write that fails stops there (exit 1), and
# the settings set before it, each named on a line, stay set.
SPSETS='["testTmpfs", "test.cache", "test.shellAccel", "test.poolCommand", "suiteAtOnce"]'
# <value> | sptakes(<setting>): null when the setting of SPSETS takes the value (a string) as spapply() checks it before
# a write, else why not. spparse() keeps no TOGGLE that it refuses; spapply() checks a testTmpfs folder by testtmpfs() too.
SPTAKES='def sptakes($s):
  if $s == "testTmpfs" then (if test("^(auto|false)$") or startswith("/") then null else "it must be auto, false or the path of a folder from /" end)
  elif $s == "test.cache" then (if test("^(manifest|off)$") then null else "it must be manifest or off" end)
  elif $s == "test.shellAccel" then (if test("^(true|false)$") then null else "it must be true or false" end)
  elif $s == "test.poolCommand" then (if test("\\S") then null else "it must be a command" end)
  elif $s == "suiteAtOnce" then (if test("^[1-9][0-9]{0,2}$") then null else "it must be a whole number from 1 to 999" end)
  else "the engine sets no such setting" end;'
spapply() { # apply <id> <setting>...
  local id=${2:-} rec s v why t pj='{}' tmp='' at='' done=''
  [ "${1:-}" = apply ] && [[ $id =~ ^[0-9a-f]{12}$ ]] && [ $# -ge 3 ] \
    && jq -ne --argjson k "$SPSETS" '$ARGS.positional | (unique | length) == length and all(IN($k[]))' --args "${@:3}" > /dev/null \
    || { echo "usage: conveyor.sh suite-plan apply <id> <setting>..., each setting once, of $(jq -r 'join(", ")' <<<"$SPSETS")" >&2; return 2; }
  rec=$(jq -ce 'objects | select(.action == "suite-plan" and .state == "done")' "$TESTACTS/$id.json" 2>/dev/null) \
    || { echo "conveyor: no suite plan $id that ended done; nothing set" >&2; return 2; }
  for s in "${@:3}"; do
    v=$(jq -er --arg s "$s" 'first(.toggles | arrays | .[] | objects | select(.setting == $s) | .value | strings)' <<<"$rec") \
      || { echo "conveyor: the suite plan $id has no TOGGLE of $s; nothing set" >&2; return 2; }
    why=$(jq -nr --arg s "$s" --arg v "$v" "$SPTAKES"'$v | sptakes($s) // empty') || return 1
    [ -n "$why" ] || case $s in
      testTmpfs)
          # testtmpfs() reads the value from a host file of its own, so a value it refuses is refused with its reason.
          tmp=$(jq -cn --arg v "$v" 'if $v == "false" then false else $v end') && t=$(mktemp -d) || return 1
          why="it could not be checked"
          mkdir "$t/conveyor" && jq -cn --argjson v "$tmp" '{testTmpfs: $v}' > "$t/conveyor/host.json" && why=$(XDG_CONFIG_HOME=$t testtmpfs) && why=''
          rm -rf "$t"; why=${why//"$t/conveyor/host.json"/$HOST} ;;
      test.cache) pj=$(jq -c --arg v "$v" '.cache = $v' <<<"$pj") ;;
      test.shellAccel) pj=$(jq -c --arg v "$v" '.shellAccel = ($v == "true")' <<<"$pj") ;;
      test.poolCommand) pj=$(jq -c --arg v "$v" '.poolCommand = $v' <<<"$pj") ;;
      suiteAtOnce) at=$v ;;
    esac
    [ -z "$why" ] || { echo "conveyor: the suite plan $id sets $s to \"$v\": $why; nothing set" >&2; return 2; }
  done
  if [ "$pj" != '{}' ]; then
    packset --argjson v "$pj" '.test = ((.test // {}) + $v)' || return 1
    jq -r 'to_entries[] | "Set test.\(.key) to \(.value) in the pack"' <<<"$pj"; done=$(jq -r 'keys | map("test." + .) | join(", ")' <<<"$pj")
  fi
  if [ -n "$tmp" ]; then
    mlocked sphost "$tmp" || { echo "conveyor: the host file $HOST could not be written: testTmpfs is not set${done:+; $done stay set}" >&2; return 1; }
    echo "Set testTmpfs to $tmp in the host file $HOST"; done+="${done:+, }testTmpfs"
  fi
  if [ -n "$at" ]; then
    locked control atonce "$at" > /dev/null || { echo "conveyor: suiteAtOnce is not set${done:+; $done stay set}" >&2; return 1; }
    echo "Set suiteAtOnce to $at in the control record"
  fi
}
# The host file's testTmpfs set to <value>, read and written whole through a file of its own (as hostput(), lib/setup.sh).
sphost() { # <value, JSON>
  local t
  [ -e "$HOST" ] || { mkdir -p "${HOST%/*}" && echo '{}' > "$HOST"; } || return 1
  t=$(mktemp "$HOST.XXXXXX") && jq --argjson v "$1" 'if type == "object" then .testTmpfs = $v else error("not an object") end' "$HOST" > "$t" && mv "$t" "$HOST" || { rm -f "$t"; return 1; }
}

# The snapshot's tests.suitePlan (lib/snapshot.sh): the newest suite plan that ended done, {id, start, end, commit,
# target, toggles, cards, skipped, accelerators: the accelerators' status at its start, filed: the cards filed of it
# ({"<n>": "#<issue>" or "<card id>"}, spfile()), before: the newest full-suite run timed whole at or before its start
# ($SUITERUNS, SPTIMED: {time, wall, cpu}; null with none), landed: the time the last of its
# filed cards landed, once each has a landed line in the card records (recs()), the ended list (endedrecs()) or the
# landed list (landedall()), else null (also with none filed); a card filed with no GitHub issue counts as landed by
# its own landed line or by that of a card that picked its entry again after a retry (the entry on the new card's
# picked line, testpick()), after: the first full-suite run timed whole whose commit holds each filed card's landed
# commit (spafter()), {time, wall, cpu}, else null}; null with none, or when the records do not read (as testacts()
# lists none then). Only the runs on or after the test history's start count (histstart(), lib/testfiles.sh).
# SPTIMED, a jq def on the lines of $SUITERUNS (testlist.sh suiterec()), set in lib/testfiles.sh, where the Tests part's
# suite (testspart()) reads it too: suitetimed, the newest that ran every file and so has a wall (start to end, not its
# files' seconds summed: files run at once overlap; a run of chosen files or a stopped run has none), {time, wall, cpu:
# its files' CPU seconds summed (null with none), files: how many it timed, yieldSec: the seconds it waited for the
# cards' test runs (a Board full run's line; null in any other, or when not a whole number)}, else null.
spsnap() {
  local fs=() p l=''
  [ ! -d "$TESTACTS" ] || fs=("$TESTACTS"/*.json)
  [ -e "${fs[0]:-}" ] || { echo null; return; }
  p=$(jq -cs 'map(objects | select(.action == "suite-plan" and .state == "done")) | sort_by(.start, .asked) | last | if . == null then null
    else {id, start, end, commit, target, toggles: (.toggles // []), cards: (.cards // []), skipped: (.skipped // []), accelerators: (.accelerators // {}),
      filed: ((.filed | objects | with_entries(select(.value | strings))) // {})} end' "${fs[@]}" 2>/dev/null) && [ -n "$p" ] && [ "$p" != null ] || { echo null; return; }
  # The landed and picked lines are read only for a plan with cards filed: each {step, card, entry, issue, time, sha}.
  # The ended list too: once the archive moves a retried card's lines, its picked line (the only one that names the
  # entry it picked again) is there alone. They reach jq as a file (--slurpfile), not one argument: the ended list
  # alone outgrows the size of one argument (Linux: 128 KiB), and jq would then not start.
  jq -e '.filed != {}' <<<"$p" > /dev/null || l=n
  p=$(jq -c --slurpfile l <([ "$l" = n ] || {
      { recs 2>/dev/null || :; endedrecs 2>/dev/null || :; } | grep -F -e '"landed"' -e '"picked"' | jq -cR 'fromjson? | objects | select(.step == "landed" or .step == "picked") | {step, card, entry, issue, time, sha}'
      { landedall 2>/dev/null || :; } | jq -cR 'split("\t") | select(length >= 4) | {step: "landed", card: .[0], entry: null, issue: (.[1] | tonumber? // null), time: .[3], sha: .[2]}'
    }) --arg hs "$(histstart)" --slurpfile su <(jq -cR 'fromjson? | objects' "${SUITERUNS:-/nonexistent}" 2>/dev/null) "$HISTFROM$SPTIMED"'
    ($su | map(fromstart($hs))) as $su | (.start // "") as $s | .before = ($su | map(select((.time | strings) <= $s)) | suitetimed | if . == null then null else {time, wall, cpu} end)
    | ($l | map(select(.step == "landed"))) as $ld
    | [.filed[] | . as $v | ($v | ltrimstr("#") | tonumber? // null) as $n
        | ([$v] + [$l[] | select(.step == "picked" and .entry == $v) | .card]) as $cs
        | [$ld[] | select(if ($v | startswith("#")) then $n != null and .issue == $n else (.card | IN($cs[])) or .entry == $v end)]] as $by
    | .landed = ($by | map([.[].time | strings] | max) | if length > 0 and all(. != null) then max else null end)
    | .after = null
    | .afterOf = (if .landed == null then null else .landed as $t | {shas: ([$by[][].sha] | unique), runs: ($su | map(objects | select((.wall | numbers) and (.sha | strings | test("^[0-9a-f]{7,64}$")) and (.time | strings) > $t))
        | sort_by(.time) | map({sha, run: ([.] | suitetimed | {time, wall, cpu})}))}
        | if all(.shas[]; type == "string" and test("^[0-9a-f]{7,64}$")) then . else null end end)' <<<"$p" 2>/dev/null) && [ -n "$p" ] || { echo null; return; }
  spafter "$p"
}
# The plan's after (spsnap()): the first of afterOf.runs whose commit holds each commit of afterOf.shas, the filed
# cards' landed commits, so a full-suite run that ended after the cards landed but tested an earlier commit (a release
# run started before them) is not taken for one after them. A landed line with no commit gives none (afterOf null).
spafter() { # <plan, with afterOf>
  local h r s ok
  while IFS=$'\t' read -r h r; do
    ok=1
    while IFS= read -r s; do git -C "$MAIN" merge-base --is-ancestor "$s" "$h" 2>/dev/null || { ok=0; break; }; done < <(jq -r '.afterOf.shas[]' <<<"$1")
    [ $ok = 0 ] || { jq -c --argjson r "$r" '.after = $r | del(.afterOf)' <<<"$1"; return; }
  done < <(jq -r '.afterOf.runs[]? | "\(.sha)\t\(.run | tojson)"' <<<"$1")
  jq -c 'del(.afterOf)' <<<"$1"
}

# The snapshot's tests.suiteNow (lib/snapshot.sh): what the Suite speed box shows of this machine now, with or before
# any plan, as tools/suiteaudit.py reads it for one: {run: the newest full-suite run that ran every file ($SUITERUNS,
# SPTIMED: {time, wall, yieldSec, cpu, files}; null with none) on or after the test history's start (histstart()), cores: the machine's cores (p_ncpu) less those the host file keeps
# for the user (slot_reserved(), lib/slots.sh), the CPU budget of a target; accelerators: {testTmpfs: the host file's
# value ("auto" when unset), on when testtmpfs() (lib/testtmpfs.sh) gives a test run a folder other than /tmp;
# test.poolCommand, on when it is a command; test.cache, on when it is manifest}, each {value, on}}. A value that
# cannot be read (no such function in this shell, a pack or host file that does not read) is null, its on null.
spnow() {
  local n c=null k=() tv=null on=null d pc='' cm='' pk=false
  if [ "$(type -t slot_reserved)" = function ] && n=$(p_ncpu) && [[ $n =~ ^[1-9][0-9]*$ ]]; then
    mapfile -t k < <(slot_reserved "$n" 2>/dev/null | grep -E '^[0-9]+$'); c=$((n - ${#k[@]}))
  fi
  if [ ! -e "$HOST" ]; then tv='"auto"'; else tv=$(jq -c 'objects | .testTmpfs | if . == null then "auto" else . end' "$HOST" 2>/dev/null) && [ -n "$tv" ] || tv=null; fi
  if [ "$(type -t testtmpfs)" = function ] && [ "$tv" != null ]; then
    if d=$(testtmpfs 2>/dev/null) && [ -n "$d" ] && [ "$d" != /tmp ]; then on=true; else on=false; fi
  fi
  ! packget test.poolCommand pc test.cache cm 2>/dev/null || pk=true
  jq -cn --argjson c "$c" --argjson tv "$tv" --argjson on "$on" --argjson pk "$pk" --arg pc "$pc" --arg cm "$cm" --arg hs "$(histstart)" \
    --slurpfile su <(jq -cR 'fromjson? | objects' "${SUITERUNS:-/nonexistent}" 2>/dev/null) "$HISTFROM$SPTIMED"'{run: ($su | map(fromstart($hs)) | suitetimed), cores: $c, accelerators: {
    testTmpfs: {value: $tv, on: $on},
    "test.poolCommand": (if $pk then {value: (if $pc == "" then null else $pc end), on: ($pc | test("\\S"))} else {value: null, on: null} end),
    "test.cache": (if $pk then {value: (if $cm == "" then "off" else $cm end), on: ($cm == "manifest")} else {value: null, on: null} end)}}'
}
