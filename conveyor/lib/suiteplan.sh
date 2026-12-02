# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh testaction suite-plan [--target <min>]` (README.md, Test actions): one headless session of the Tests seat
# that plans how the project's whole test suite can run in <min> minutes. It is a test action as a judge is
# (lib/testaction.sh): the seat read by testaction() (exit 2 with none set), queued and started by taqueue(), run by
# tarun() with the judge's tools and read-only copy of main (tastart()), text file, time limit and stop (`testaction stop
# <id>`). At its start (spfacts()) tools/suiteaudit.py writes the suite's facts to $TESTACTS/<id>.facts (not .json:
# each <id>.json is a record); the session is given them whole, the 5 slowest files (slowest) and the smallest 1-case
# file (floor). Its record ($TESTACTS/<id>.json) is a judge's with action "suite-plan", file null, target (the minutes:
# --target, else the facts' default, target.minutes) and accelerators (the facts' {<name>: {on, value}} at its start);
# at its end, the plan of its text (spparse(), from tarun()): toggles, cards and skipped. The snapshot's
# tests.suitePlan is the newest plan that ended done (spsnap()).

# What the session is asked. The plan is read from its TOGGLE lines and CARD blocks (spparse()).
SPASK="You plan how the whole test suite of this project can run within its target time on this machine. Below are the target, the 5 slowest files, the smallest file of one case and the facts of the suite, read from its recorded runs and the machine (no test was run): the CPU seconds the machine has in the target time, the time by runner and by folder, the slowest files, the cost of the smallest file of one case of each runner (what the runner costs to start), the files that wait, the accelerators of the engine and whether each is on, and the anti-patterns of each language. Read the repository as you need. Change nothing: do not write or edit a file, do not file an issue, do not change any state. Give your plan in two parts. First, each setting to switch, on a line of its own: TOGGLE: <setting> | <value> | <one-line reason>. The setting is the name of one accelerator of the facts. Then each card that changes the tests, as a block of its own lines:
CARD: <the title, one line>
WAVE: <n>
DEPENDS: <the numbers of the cards it needs, comma-separated, or none>
SAVES: <the CPU seconds it saves in one whole-suite run>
<the text of the issue: what to change and why, and a ## Done when section>
END CARD
Number the cards 1, 2, 3 and so on, in the order you write them. Put a card in wave 1 when it needs no other card, and each card in a later wave than each card it depends on: the cards of one wave can be built at the same time. The fields of a TOGGLE line hold no |."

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
# descriptor of it): the facts in $TESTACTS/<id>.facts, and tastart()'s r (the record, with target and accelerators)
# and p (the prompt). Facts that cannot be made fail the action, with suiteaudit.py's error (return 1).
# shellcheck disable=SC2034 # p: tastart()'s prompt, which it gives tarun()
spfacts() { # <id>
  local f=$TESTACTS/$1 tg out
  tg=$(jq -r '.target | numbers' <<<"$r")
  out=$(python3 "$HERE/tools/suiteaudit.py" --repo "$MAIN" --state "${STATE%/*}" ${tg:+--target "$tg"} --out "$f.facts" 2>&1 < /dev/null 8>&- {TALOCK}>&-) \
    || { tafail "$1" "the facts of the suite could not be made: ${out:0:300}"; return 1; }
  r=$(jq -ce --slurpfile x "$f.facts" '$x[0] as $x | ($x.accelerators | objects) as $a | ($x.target.minutes | numbers) as $m
    | .target = (if $m == ($m | floor) then $m | floor else $m end) | .accelerators = $a' <<<"$r" 2>/dev/null) \
    || { tafail "$1" "the facts of the suite do not read: no accelerators or target in $f.facts"; return 1; }
  p=$SPASK$'\n\n'"$(jq -r --argjson t "$(jq -c .target <<<"$r")" '"Target: \($t) minutes.\n\nThe 5 slowest files:\n" + (if (.slowest // []) == [] then "none timed" else .slowest[:5] | map(tojson) | join("\n") end)
    + "\n\nThe smallest file of one case: " + (if .floor == null then "none" else .floor | tojson end)
    + "\n\nThe facts of the suite:\n" + tojson' "$f.facts")"
}

# The plan of a suite plan's text (tarun(), at its end): {toggles: [{setting, value, reason}], cards: [{n, title, wave,
# depends, saves, body}], skipped: [{line, why}]}, read as an allowlist. A TOGGLE line reads when its setting is an
# accelerator of the record (its facts') and it has a value and a reason; a second one of a setting does not. A CARD
# block (numbered from 1 in the order of its CARD lines) reads when it ends with END CARD and has a title, one WAVE (a
# whole number from 1), one DEPENDS (none, or card numbers), one SAVES (CPU seconds, a number) and a text, and each
# card it depends on read and is of an earlier wave. Each line or block that does not read is left out and named in
# skipped by its line in the text, with why. A line may start with the marks of a list, quote, heading or emphasis.
SPPARSE='def tag: sub("^[\\s*`_>#-]+"; "") | sub("[\\s*`_]+$"; "");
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
  local names
  names=$(jq -c '.accelerators | if type == "object" then keys else [] end' <<<"$2" 2>/dev/null) || names='[]'
  jq -Rnc --argjson names "$names" "$SPPARSE" "$1"
}

# The snapshot's tests.suitePlan (lib/snapshot.sh): the newest suite plan that ended done, {id, start, end, commit,
# target, toggles, cards, skipped, accelerators: the accelerators' status at its start}; null with none, or when the
# records do not read (as testacts() lists none then).
spsnap() {
  local fs=()
  [ ! -d "$TESTACTS" ] || fs=("$TESTACTS"/*.json)
  [ -e "${fs[0]:-}" ] || { echo null; return; }
  jq -cs 'map(objects | select(.action == "suite-plan" and .state == "done")) | sort_by(.start, .asked) | last | if . == null then null
    else {id, start, end, commit, target, toggles: (.toggles // []), cards: (.cards // []), skipped: (.skipped // []), accelerators: (.accelerators // {})} end' "${fs[@]}" 2>/dev/null || echo null
}
