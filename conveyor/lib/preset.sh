# SPDX-License-Identifier: Apache-2.0
# Rules presets: a named set of rule values applied to a project's control record in one write (`conveyor.sh preset`,
# commands/preset.sh). The one reader and writer of the two preset files and of the record's preset field.
# - The built-in presets: PRESETS0, a file of the engine. Read-only; a release updates it. Its gone list holds the ids
#   of the built-in presets that a release deleted: no save gives one of them again, and the list says a record that
#   names one has a preset that is no longer a built-in preset (presetlistsh()).
# - Your presets: PRESETS, presets.json beside the host file (HOST, lib/paths.sh), so every project on the machine reads
#   the same list. Its shape: {"conveyorPreset": 1, "presets": [{id, name, what, from, version, set, versions}], "gone": [ids]}.
#   id is made from the name at the first save and never changed, nor given again after a delete (gone); each save
#   is a new version, and the one it replaces goes, whole, to the end of versions (oldest first): PRESETVERSIONS
#   versions in all, so the save past them drops the oldest. The list gives none of them. from is the id of the preset it was copied
#   from, or null. A missing file, or one that is not that shape, lists the built-ins only, with a line that says so.
# - set: the rules a preset sets, in the control record's own shape ({cap, guard, start, ..., rules: {...}}): only the
#   keys PRESETTOP and PRESETRULES name. A key this version does not know is listed as skipped, never dropped silently.
#   A preset never holds the per-card settings (cards), filing, testsFrom or the record's state (held, order,
#   now, startHeld, preset...), nor a devbox suite machine's setupAt. Apply keeps an account the host file does
#   not list, a devbox suite machine on a machine with no devbox command or a named box the account does not have, a
#   seat whose CLI is not installed and, from a Board member (CONVEYOR_PRESET_MEMBER), any suite machine, guard,
#   account or reviewAccount (presetdiff()).
#   A devbox suite machine is applied under this project's tag (suitetag(), lib/control.sh).
# - The record's preset: {id, version, at, set, was}: the preset applied last, its version then, when, the set of that
#   version that the apply took, the changes it left as they are taken out (what the record is compared with, and what
#   Put back puts back), and in was the value before of each rule
#   the apply changed (the set's shape), with the preset in force before it (was.preset), for Undo.
# A preset is a copy source, never a live link: no save, edit, delete or release changes a project's rules.
PRESETS0=$CODE/lib/presets.json
PRESETS=${HOST%/*}/presets.json
PRESETVERSIONS=20 # the versions kept of one preset of yours, the one in force included
PRESETTOP='["cap","lanes","laneLend","guard","suiteAtOnce","suiteMode","suiteMachine","pushCheck","model","reviewer","judge","tests","fix","testFix","judgeOn","judgeSkipP01","judgeRare","judgeAlways","start","startCollaborator","depGuard","landAs","prMerge","account","reviewAccount","fixSession"]'
PRESETRULES='["P0","P1","P2","P3","followups","push","visible","lint","failfast","teststeponly","testskip","teststep","pushbatch","pushbatchwhen","pushbatchtests","split","pick","cardusd","issueusd","dayusd","healsdays","batchsize","testissues","foremanissues","followupissues","releaseissues","splitissues","blockrun","followupdepth","docsweeps","harmbatch","healbatch","flakyheld","never","reviewsmax","reviewsmin","minorstop"]'
# pflat: a set as a list of {key, path, value}, one a rule; pset: such a list as a set again; pknown: whether this
# version knows the rule; pseat: whether it is a seat (a CLI, a model, an effort); pmachine($c; $tag): the entry with
# a devbox suite machine as this project's (the record $c's, its tag $tag): its setupAt that of the record's when it
# is the same box (suitekeep(), lib/control.sh), else none.
PRESETJQ=$SUITEKEEP'def pflat: [(del(.rules) | to_entries[] | {key, path: [.key], value}), ((.rules // {}) | to_entries[] | {key, path: ["rules", .key], value})];
  def pset: reduce .[] as $e ({}; setpath($e.path; $e.value));
  def pknown($t; $r): .path as $p | if $p[0] == "rules" then ($r | index([$p[1]])) != null else ($t | index([$p[0]])) != null end;
  def pseat: .path | length == 1 and (.[0] | IN("model", "reviewer", "judge", "tests", "fix", "testFix"));
  def pmachine($c; $tag): if .path == ["suiteMachine"] and (.value.kind? // null) == "devbox" then .value |= (del(.setupAt) | .tag = $tag | suitekeep($c.suiteMachine)) else . end;
  '
PRESETID='^[a-z0-9][a-z0-9-]{0,63}$'
PRESETVER='^[1-9][0-9]{0,8}$' # a preset's version, as apply and save take it (--version)

# <set json> with a devbox suite machine given by its size (and box) alone, as the Board's editor makes one for a
# project with no devbox (its save and its Copy the file), given the tag and idle stop that `control suite-machine
# devbox` gives a box; an apply writes the project's own tag. A save and an import check the set after it. Any other
# input is printed as it is.
presetdevbox() { # <set json>
  jq -c --arg t "$(suitetag)" --arg i "$SUITEIDLE" --arg m "$SUITEMACHINES" 'if type == "object" and (.suiteMachine | type) == "object" and .suiteMachine.kind == "devbox"
    then .suiteMachine += {tag: (.suiteMachine.tag // $t), idleStop: (.suiteMachine.idleStop // $i)}
    elif type == "object" and (.suiteMachine | type) == "object" and .suiteMachine.kind == "actions" and (.suiteMachine | has("machines") | not) and ($m | test("^[1-9][0-9]*$"))
    then .suiteMachine.machines = ($m | tonumber) else . end' <<<"$1" 2>/dev/null || printf '%s\n' "$1"
}

# The checked part of a set, and the rules left out with why: {set, skipped: [{key, why}]}. Each value is checked
# with the checks of the control record (ctlcheck(), lib/control.sh) and a seat as `control model` checks it (a CLI
# Conveyor runs, a model name, an effort that CLI takes). Exit 1 when <set> is not a set.
presetcheck() { # <set json>
  local s v x bad=()
  s=$(jq -c --argjson t "$PRESETTOP" --argjson r "$PRESETRULES" --argjson d "$CTL0" --argjson ef "$EFFORTS" --arg cl "$CLINAMES" --arg sb "$SOLOBAD" "$PRESETJQ"'
    select(type == "object" and ((.rules // {}) | type) == "object") | pflat
    | map(. as $e | . + {why: (if pknown($t; $r) | not then
          (if ($e.path | length) == 1 and ($d | has($e.key)) or ($e.path[0] == "rules" and ($d.rules | has($e.path[1]))) then "a preset never holds it: it belongs to one project or one machine"
           else "this version of Conveyor has no such rule" end)
        elif .path == ["rules", "pick"] and (.value | IN("off", "on") | not) then "use pick=off or pick=on"
        elif pseat then (.value | if . == null then null
          # A fix or testFix seat can name a model alone (resolved by catalogue or prefix, as `control` writes it).
          elif ($e.key | IN("fix", "testFix")) and type == "object" and (keys - ["effort"]) == ["model"] and (.effort == null or (.effort | type) == "string") then
            (if .model | type == "string" and test("^[A-Za-z0-9][]A-Za-z0-9._:/@[-]{0,191}$") then null else "not a model name" end)
          elif type != "object" or ((keys - ["effort"]) != ["cli", "model"]) or (.cli | type != "string" or (IN($cl | split(" ")[]) | not)) then "not a seat: it names a CLI Conveyor runs, a model and an effort"
          elif (.model | type != "string" or (test("^[A-Za-z0-9][]A-Za-z0-9._:/@[-]{0,191}$") | not)) then "not a model name"
          elif .effort != null and (($ef[.cli] // []) | index([$e.value.effort]) | not) then "\(.cli) takes no effort \(.effort)"
          else null end)
        elif .key == "start" then (if .value | IN("queue", "held") then null else "not queue or held" end)
        elif .key == "guard" and (.value != null and (.value | type != "number" or . != floor)) then "not a value this rule takes: \(.value | tojson)"
        elif .key == "suiteAtOnce" and (.value | type != "number" or . != floor or . > 999) then "not a value this rule takes: \(.value | tojson)"
        elif .key == "judgeAlways" and (.value | type != "array" or length != (unique | length) or any(.[]; type != "string" or (test("^[A-Za-z0-9][A-Za-z0-9_-]{0,39}$") | not))) then "not a list of finding kinds, each 1 to 40 letters, digits, - or _, none twice"
        elif .key == "judgeRare" and (.value | type != "array" or length != (unique | length)) then "not a list of P0 to P3, none twice"
        else null end)}
      # A seat as control model writes it: an effort not named is null, never the default of the seed (a record that leaves it out reads that).
      | if .why == null and pseat and .value != null then .value = (.value | (if has("cli") then {cli} else {} end) + {model, effort: (.effort // null)}) else . end
      # A devbox suite machine with no setupAt: when its box last ran the setup is that box'"'"'s, never a preset'"'"'s.
      | if .why == null and .path == ["suiteMachine"] and (.value | type) == "object" then .value |= del(.setupAt) else . end)
    | if any(.[]; .path == ["rules", "teststep"] and .value == "solo" and .why == null) then map(if .path == ["rules", "teststeponly"] and .value == true then .why = $sb else . end) else . end' <<<"$1" 2>/dev/null) && [ -n "$s" ] || return 1
  # The rest at once on the defaults (start apart: the record holds its spans with it), then one by one when that fails.
  v=$(jq -c "$PRESETJQ"'map(select(.why == null and .key != "start" and (pseat | not))) | pset' <<<"$s")
  if ! jq -c --argjson d "$CTL0" '$d * . | .rules = ($d.rules * (.rules // {}))' <<<"$v" | ctlcheck >/dev/null; then
    while IFS= read -r x; do
      jq -c --argjson d "$CTL0" --argjson e "$x" '$d | setpath($e.path; $e.value)' -n | ctlcheck >/dev/null || bad+=("$(jq -r '.key' <<<"$x")")
    done < <(jq -c "$PRESETJQ"'.[] | select(.why == null and .key != "start" and (pseat | not)) | {key, path, value}' <<<"$s")
  fi
  jq -c --args "$PRESETJQ"'map(if .why == null and (.key | IN($ARGS.positional[])) then .why = "not a value this rule takes: \(.value | tojson)" else . end)
    | {set: (map(select(.why == null)) | pset), skipped: map(select(.why != null) | {key, why})}' "${bad[@]}" <<<"$s"
}

# Your presets, checked: {presets, unread, skipped: [{id, key, why}]}. unread is the line that says the file was not
# read (not a presets file); no file yet is no preset of yours, with unread null. A preset that is not whole is skipped
# as one, a rule this version does not take is skipped and the preset kept without it.
presetsmine() {
  local f p x out='[]' sk='[]' c
  if [ ! -e "$PRESETS" ]; then
    jq -cn '{presets: [], unread: null, skipped: []}'; return 0
  fi
  f=$(jq -ce "$PICKOLD"'select(.conveyorPreset == 1 and (.presets | type) == "array") | .presets | (.[].set? | oldpick) = "off"' "$PRESETS" 2>/dev/null) \
    || { jq -cn --arg u "$PRESETS cannot be read: it is not a presets file, so only the built-in presets are listed" '{presets: [], unread: $u, skipped: []}'; return 0; }
  while IFS= read -r p; do
    if ! jq -e --arg re "$PRESETID" 'type == "object" and (.id | type == "string" and test($re)) and (.name | type == "string" and length > 0)
        and (.version | type == "number" and . >= 1 and . == floor) and (.set | type == "object")' <<<"$p" >/dev/null 2>&1; then
      sk=$(jq -c --argjson p "$p" '. + [{id: ($p.id? // null | strings // null), key: null, why: "not a whole preset: it needs an id, a name, a version and a set"}]' <<<"$sk"); continue
    fi
    c=$(presetcheck "$(jq -c .set <<<"$p")") || continue
    out=$(jq -c --argjson p "$p" --argjson c "$c" '. + [($p | del(.versions)) + {set: $c.set, builtin: false, what: ($p.what // "" | strings // ""), from: ($p.from // null | strings // null)}]' <<<"$out")
    sk=$(jq -c --argjson p "$p" --argjson c "$c" '. + ($c.skipped | map({id: $p.id} + .))' <<<"$sk")
  done < <(jq -c '.[]' <<<"$f")
  jq -cn --argjson p "$out" --argjson s "$sk" '{presets: $p, unread: null, skipped: $s}'
}

# pylib.control makes list, show, diff, apply, putback and undo (presets.py of pylib/control/: presetpy()); the
# functions named *sh below are the shell's own, which CONVEYOR_PY_VERIFY checks it against (pysame() and pyboth(),
# lib/pyverify.sh).
# Its preset <action> on the record at <file> (CONTROL, or a copy of it), each hold it drops logged to <hold log>:
# what it prints, and its exit. An apply, putback or undo that opens or ends a New issues span reads the newest issue's
# number (presetnewest()), one that moves startCollaborator from queue to held the open issues a collaborator opened
# (presetcollab()), one that sets a devbox suite machine of a named box the account's devboxes (presetboxes()), then
# asks again with it: each is read once.
presetpy() { # <file> <hold log> <action> [args]
  local cl rc n='' p='' b=''
  cl=$(presetmissing)
  while :; do
    presetcall "$1" "$2" "$cl" "$n" "$p" "$b" "${@:3}"; rc=$?
    case $rc in
      3) [ -z "$n" ] || return 1; n=$(presetnewest) || return 1 ;;
      4) [ -z "$p" ] || return 1; p=$(presetcollab) || return 1 ;;
      5) [ -z "$b" ] || return 1; b=$(presetboxes) || return 1 ;;
      *) return "$rc" ;;
    esac
  done
}
# reviews: the pack's review.maxReviews and minReviews (reviewrules() of a record with no rules), for an apply, putback
# or undo that changes reviewsmax or reviewsmin; left out when the pack does not read, which refuses such a change.
presetcall() { # <file> <hold log> <commands not installed> <newest issue or ""> <collaborators' open issues or ""> <devboxes or ""> <action> [args]
  local rv
  rv=$(reviewrules '{"rules": {}}') || rv=''
  ctlrun preset "$1" "$CODE/lib/control-defaults.json" repo="$REPO" cap0="$CAP0" nowmax="$NOWMAX" lanesmax="$LANESMAX" lanekinds="$LANEKINDS" \
    cardidre="$CARDIDRE" holdlog="$2" clock="${CONVEYOR_NOW:-}" presets0="$PRESETS0" presets="$PRESETS" presettop="$PRESETTOP" \
    presetrules="$PRESETRULES" efforts="$EFFORTS" clinames="$CLINAMES" missing="$3" host="$HOST" suitetag="$(suitetag)" \
    ${CONVEYOR_PRESET_MEMBER:+member=1} ${4:+"top=$4"} ${5:+"collab=$5"} ${6:+"boxes=$6"} ${rv:+"reviews=${rv% *}"} -- "${@:7}"
}
# The CLIs (CLINAMES) and the devbox command (a devbox suite machine's, lib/suitehost.sh) this machine has not
# installed, as words.
presetmissing() {
  local x cl=()
  for x in $CLINAMES devbox; do command -v "${CLIBIN[$x]:-$x}" >/dev/null || cl+=("$x"); done
  printf '%s\n' "${cl[*]}"
}
# list, show <id> or diff <id>: what it prints, and its exit.
presetread() { pysame "preset $1" presetask presetsh "$@"; } # <list | show | diff> [<id>]
presetask() { presetpy "$CONTROL" "$HOLDLOG" "$@"; }
# apply, putback or undo, under the lock: the record written once, as control writes it (synced with CTLSYNC set,
# ctlput()), then the loop wakes.
presetwrites() { # <apply | putback | undo> [args]
  local rc
  if [ -n "${CONVEYOR_PY_VERIFY:-}" ]; then pyboth "preset $1" lib/preset.sh presetpy presetsh "$@"; rc=$?; [ "$rc" != 3 ] || rc=1; return "$rc"; fi
  presetpy "$CONTROL" "$HOLDLOG" "$@" || return
  [ -z "${CTLSYNC:-}" ] || ctlsync || return 1
  wakeloop
}
presetsh() { # <list | show | diff | apply | putback | undo> [args]
  local p c a=$1; shift
  case $a in list) presetlistsh ;; show) presetgetsh "$1" ;; diff) p=$(presetgetsh "$1") && c=$(ctl) && presetdiff "$c" "$p" ;;
    apply) presetapplysh "$@" ;; putback) presetputbacksh "$@" ;; undo) presetundosh "$@" ;; esac
}
presetlist() { presetread list; }
presetget() { presetread show "$1"; } # <id>
presetapply() { presetwrites apply "$@"; } # <id> [--version <n>] [--skip <rule>]...
presetputback() { presetwrites putback "$@"; } # [<rule>]...
presetundo() { presetwrites undo "$@"; } # [--at <time>]

# Every preset, the built-ins first: {file, unread, presets: [... builtin], skipped, here}. here: this project's
# preset in force ({id, version, at, name (null: no preset of that id now), version now, changed: the rules of the
# set it applied, the record's preset.set, that this record no longer has at that value: a save of a newer version
# changes none of them}, note: "no longer a built-in preset" when no preset of the list has its id and PRESETS0's
# gone list names it, else null), or null.
presetlistsh() {
  local m b c g
  # Factory default's batch size is a new project's, read from the defaults, as factory() of pylib/control/presets.py does.
  b=$(jq -c --slurpfile d "$CODE/lib/control-defaults.json" '.presets | map(if .id == "factory-default" and (.set.rules | type) == "object"
    then .set.rules.batchsize = $d[0].rules.batchsize else . end + {builtin: true})' "$PRESETS0" 2>/dev/null) || { echo "conveyor: the built-in presets, $PRESETS0, cannot be read" >&2; return 1; }
  m=$(presetsmine) || return 1
  c=$(ctl 2>/dev/null) || c=null
  # The ids of the built-in presets that a release deleted, as deleted() of pylib/control/presets.py reads them.
  g=$(jq -c '[.gone | arrays | .[] | strings]' "$PRESETS0") || return 1
  jq -c --argjson b "$b" --argjson m "$m" --argjson g "$g" --arg f "$PRESETS" "$PRESETJQ"'(($b + $m.presets)) as $all | (.preset // null) as $h
    | {file: $f, unread: $m.unread, presets: $all, skipped: $m.skipped,
       here: (if $h == null then null else ($all | map(select(.id == $h.id)) | first) as $p | . as $c
         | {id: $h.id, version: $h.version, at: $h.at, name: ($p.name // null), now: ($p.version // null),
            changed: (if $p == null then [] else [$h.set | objects | pflat[] | select(. as $e | ($c | getpath($e.path)) != $e.value) | .key] end),
            note: (if $p == null and ($g | index([$h.id])) != null then "no longer a built-in preset" else null end)} end)}' <<<"$c"
}

# One preset by id, as the list has it; exit 1, saying so, when there is none.
presetgetsh() { # <id>
  local p
  p=$(presetlistsh | jq -ce --arg i "$1" '.presets | map(select(.id == $i)) | first | objects') \
    || { echo "conveyor: there is no preset $1 (conveyor.sh preset list names them); nothing changed" >&2; return 1; }
  printf '%s\n' "$p"
}

# What applying <preset> to the record <c> would change: {id, name, version, changes: [{key, path, now, after, kept}],
# same: [keys], notin: the rules a preset can set that this one does not}. A devbox suite machine is compared and
# applied as this project's (pmachine()). kept: why a change is left as it is (a suite machine, guard, account or
# reviewAccount from a Board member, CONVEYOR_PRESET_MEMBER: only an admin changes those settings; a seat whose CLI this machine has not installed; an account the host file does not list (acctdir()); a devbox
# suite machine on a machine with no devbox command, or of a box the account's devboxes do not name (presetboxes());
# or the change the record's checks refuse with the record's own rules: teststep solo or testskip on onto teststeponly
# on, or teststeponly on onto either, SOLOBAD and TESTSKIPBAD), which Apply leaves as it is and applies the others.
# The lanes change also has removed: [{lane, kinds}], each lane of the record past the preset's lanes that names
# kinds (Card 1 is lane 1), which Apply drops.
presetdiff() { # <control record> <preset>
  local cl=() x na bx='[]' tg
  read -ra cl <<<"$(presetmissing)"
  tg=$(suitetag)
  na=$(jq -r '.set | objects | .account, .reviewAccount | strings' <<<"$2" | while IFS= read -r x; do acctdir "$x" >/dev/null 2>&1 || printf '%s\n' "$x"; done \
    | jq -Rsc 'split("\n") | map(select(. != ""))') || return 1
  # The account's devboxes are read only for a change to a named box that no other rule keeps.
  if [ -z "${CONVEYOR_PRESET_MEMBER:-}" ] && [[ " ${cl[*]} " != *" devbox "* ]] && jq -e --argjson p "$2" --arg tag "$tg" "$PRESETJQ"'. as $c
      | any($p.set | pflat[] | pmachine($c; $tag); .path == ["suiteMachine"] and (.value.kind? // null) == "devbox" and (.value.box | type) == "string" and .value != $c.suiteMachine)' <<<"$1" >/dev/null; then
    bx=$(presetboxes) || return 1
  fi
  jq -c --argjson p "$2" --argjson t "$PRESETTOP" --argjson r "$PRESETRULES" --argjson na "$na" --argjson bx "$bx" --arg tag "$tg" --arg m "${CONVEYOR_PRESET_MEMBER:-}" \
    --arg sb "$SOLOBAD" --arg tb "$TESTSKIPBAD" --args "$PRESETJQ$PRESETSOLO"'. as $c | [$p.set | pflat[] | pmachine($c; $tag)] as $f
    | {id: $p.id, name: $p.name, version: $p.version,
       changes: ([$f[] | . as $e | ($c | getpath($e.path)) as $now | select($now != $e.value)
         | {key, path, now: $now, after: .value, kept: (if .path == ["suiteMachine"] and $m != "" then "kept: only an admin changes where the release suite runs"
             elif .path == ["guard"] and $m != "" then "kept: only an admin changes the usage guard"
             elif (.path == ["account"] or .path == ["reviewAccount"]) and $m != "" then "kept: only an admin changes the account"
             elif pseat and .value != null and (.value.cli | IN($ARGS.positional[])) then "kept: the CLI is not installed"
             elif .path == ["account"] or .path == ["reviewAccount"] then (if .value | IN($na[]) then "kept: the host file lists no such account" else null end)
             elif .path == ["suiteMachine"] and (.value.kind? // null) == "devbox" then
               (if "devbox" | IN($ARGS.positional[]) then "kept: the devbox command is not installed"
                elif (.value.box | type) == "string" and (.value.box | IN($bx[]) | not) then "kept: the account has no devbox of that name" else null end)
             else null end)}
         + (if .path == ["lanes"] then {removed: [$now // [] | to_entries[] | select(.key >= ($e.value // [] | length) and .value != []) | {lane: (.key + 1), kinds: .value}]} else {} end)]
         | solokept($c; .; "kept: refused, \($sb)") | testskipkept($c; .; "kept: refused, \($tb)")),
       same: [$f[] | . as $e | select(($c | getpath($e.path)) == $e.value) | .key],
       notin: (($t | length) + ($r | length) - ($f | length))}' "${cl[@]}" <<<"$1"
}
# pairkept($c; changes; rule; value; why): <changes> ([{path, after, kept}]) with each one that would make the record
# $c hold <rule> at <value> and teststeponly on together kept, with <why>; the others as they are. solokept: teststep
# solo (SOLOBAD); testskipkept: testskip on (TESTSKIPBAD, lib/control.sh).
PRESETSOLO='def pairkept($c; $x; $k; $v; $why): def aft($r): ($x | map(select(.kept == null and .path == ["rules", $r]))) as $m | if $m == [] then $c.rules[$r] else $m[0].after end;
    if aft($k) == $v and aft("teststeponly") == true
    then $x | map(if .kept == null and ((.path == ["rules", $k] and .after == $v) or (.path == ["rules", "teststeponly"] and .after == true)) then .kept = $why else . end)
    else $x end;
  def solokept($c; $x; $why): pairkept($c; $x; "teststep"; "solo"; $why);
  def testskipkept($c; $x; $why): pairkept($c; $x; "testskip"; true; $why);
  '

# The record <c> with <entries> ([{path, after}]) written into it, each start through its span (as `control start`
# keeps startHeld, lib/control.sh: <top> is the newest issue's number), the issues <seen> (presetseen()) added to
# startSeen, and its preset field set to <preset field>.
presetput() { # <control record> <entries> <top> <preset field> <seen>
  jq -c --argjson x "$2" --argjson n "$3" --argjson pf "$4" --argjson s "$5" 'if $s == [] then . else .startSeen = (.startSeen + $s | unique) end | reduce $x[] as $e (.;
      if $e.path == ["start"] then (if .start == $e.after then . elif $e.after == "held" then .start = "held" | .startHeld += [{from: $n, to: null}]
        else .start = "queue" | .startHeld[(.startHeld | length) - 1].to = $n end)
      else setpath($e.path; $e.after) end) | .preset = $pf' <<<"$1"
}
# The newest issue's number, when <entries> change start (a span opens or ends there); 0 when they do not.
presettop() { # <control record> <entries>
  jq -en --argjson c "$1" --argjson x "$2" 'any($x[]; .path == ["start"] and .after != $c.start)' >/dev/null || { echo 0; return; }
  presetnewest
}
# When <entries> move startCollaborator from queue to held: the open issues a collaborator opened, but those opened
# after the filing hooks' mark, which `control start collaborator held` adds to startSeen so that neither adopted() nor
# the pick holds one (lib/control.sh); else [].
presetseen() { # <control record> <entries>
  local p
  jq -en --argjson c "$1" --argjson x "$2" '$c.startCollaborator == "queue" and any($x[]; .path == ["startCollaborator"] and .after == "held")' >/dev/null || { echo '[]'; return; }
  p=$(presetcollab) || return 1
  jq -c --argjson c "$1" '[.[] | select($c.filing == null or . <= $c.filing)]' <<<"$p"
}
# Read once in a CONVEYOR_PY_VERIFY run (pyonce(), lib/pyverify.sh): an issue that opens between its two sides' reads
# would make them differ.
presetnewest() { pyonce newest presetnewestgh; }
presetcollab() { pyonce collab presetcollabgh; }
presetcollabgh() { collabopen || { echo "conveyor: cannot read who opened the open issues; nothing changed" >&2; return 1; }; }
# The names of the account's devboxes, a JSON list (hostboxes(), lib/suitehost.sh), which a suite machine of a named
# box needs: Apply never sets a box the account does not have.
presetboxes() { pyonce boxes presetboxesls; }
presetboxesls() {
  hostboxes || { echo "conveyor: cannot read the account's devboxes ($SH_WHY), which a preset that names a devbox needs; nothing changed" >&2; return 1; }
  printf '%s\n' "$SH_BOXES"
}
presetnewestgh() {
  newestissue \
    || { echo "conveyor: cannot read the newest issue number, which New issues start in needs; nothing changed" >&2; return 1; }
}
# The new record, checked as control checks one (ctlcheck(), testrulesbad(), presetreviewsbad()), written once
# (ctlput()); then the loop wakes.
presetwrite() { # <the record as read> <the new record> <what>
  local x
  [ -n "$2" ] && ctlcheck <<<"$2" >/dev/null || { echo "conveyor: preset $3: the control record it would make is refused by the record's checks; nothing changed" >&2; return 2; }
  x=$(testrulesbad "$2" "$1"); [ -n "$x" ] || x=$(presetreviewsbad "$1" "$2")
  [ -z "$x" ] || { echo "conveyor: preset $3: $x; nothing changed" >&2; return 2; }
  ctlput "$1" "$2" "preset $3" || return 1
  wakeloop
  printf '%s\n' "$2"
}
# Why the new record is refused for its review rules, as `control rules` refuses them (reviewsbad(),
# pylib/control/rules.py): its reviewsmin in force over its reviewsmax in force, each the record's, else the pack's
# (reviewrules()). Nothing when it holds, or when it keeps the record's reviewsmax and reviewsmin as read.
presetreviewsbad() { # <the record as read> <the new record>
  local rv
  ! jq -en --argjson a "$1" --argjson b "$2" '[$a.rules | .reviewsmax, .reviewsmin] == [$b.rules | .reviewsmax, .reviewsmin]' >/dev/null 2>&1 || return 0
  rv=$(reviewrules '{"rules": {}}') || { printf '%s' "the review rules could not be read (the control record or the pack's review fields)"; return 0; }
  jq -nr --argjson b "$2" --arg rv "$rv" '($rv | split(" ") | map(tonumber? // .)) as [$mx, $mn]
    | ($b.rules.reviewsmax // $mx) as $x | ($b.rules.reviewsmin // $mn) as $n
    | if $n > $x then "reviewsmin \($n) is more than reviewsmax \($x)" else empty end'
}

# Under the lock: apply <id>, the rules named after --skip left as they are, and each change the diff keeps (a seat
# whose CLI is not installed, a rule the record's checks refuse with the record's own rules). With --version, only
# while the preset is at that version: the preview was of it, and a save since (another Board, a shell) is not what
# the owner saw.
presetapplysh() { # <id> [--version <n>] [--skip <rule>]...
  local p v='' sk=()
  p=$(presetgetsh "$1") || return 1; shift
  while [ $# -gt 0 ]; do
    case $1 in --skip) [ $# -ge 2 ] || break; sk+=("$2") ;; --version) [ $# -ge 2 ] && [[ $2 =~ $PRESETVER ]] || break; v=$2 ;; *) break ;; esac; shift 2
  done
  [ $# = 0 ] || { echo "usage: conveyor.sh preset apply <id> [--version <n>] [--skip <rule>]..." >&2; return 2; }
  [ -z "$v" ] || [ "$(jq -r .version <<<"$p")" = "$v" ] \
    || { echo "conveyor: preset $(jq -r '"\(.id) is at version \(.version)"' <<<"$p") now, not the version $v that was previewed: preview it again; nothing changed" >&2; return 2; }
  presetapply_ "$p" apply "${sk[@]}"
}
# Before the lock (presetapplyrun(), presetputbackrun()): each OpenCode builder, fix or test-fix seat that an apply or
# putback of <preset> ({id, version, set}) would write (a change of its diff it keeps none of, not skipped) checked as
# `control model|fix|test-fix opencode <model> [effort]` checks it (occheck(), lib/control.sh): a model or an effort
# OpenCode refuses ends the action, exit 2, nothing written. A seat is OpenCode as the engine reads it (fixseat(),
# FIXSEAT of lib/control.sh): its cli, or, with none, a model in OpenCode's catalogue. The checks run at once (each
# up to 70 s), so three seats take no longer than one and end within the Board's deadline. The diff of the seats alone
# reads no devbox; the whole diff runs beside the checks, so the account's devboxes, when the preset needs them, are
# listed once, at the same time, into PYBOTH_ONCE (pyonce()), where the write under the lock reads them. The seats
# checked go in PRESETOC_SEEN, which the write under the lock holds to (presetocsame()).
presetoc() { # <preset> [<rule to skip>]...
  local c m e oc p ps=() rc=0 r
  PRESETOC_SEEN=''
  c=$(ctl 2>/dev/null) || return 0
  presetdiff "$c" "$1" > /dev/null 2>&1 & ps+=("$!")
  PRESETOC_SEEN=$(presetocseats "$c" "$@")
  oc=$(hostclis 2>/dev/null | jq -c '.opencode' 2>/dev/null)
  while IFS=$'\t' read -r m e; do
    [ -z "$m" ] || { occheck "$oc" "$m" ${e:+"$e"} & ps+=("$!"); }
  done <<<"$PRESETOC_SEEN"
  # The first is the whole diff, which only reads the devboxes for the write: its end is not the checks'.
  wait "${ps[0]}"
  for p in "${ps[@]:1}"; do wait "$p" || { r=$?; [ "$rc" = 2 ] || rc=$r; }; done
  return "$rc"
}
# The OpenCode builder, fix and test-fix seats that an apply or putback of <preset> writes to the record <c> (presetoc()
# says which): each model and effort, tab-separated, one a line, each once.
presetocseats() { # <control record> <preset> [<rule to skip>]...
  local s d a
  s=$(jq -ce '.set |= with_entries(select(.key | IN("model", "fix", "testFix")))' <<<"$2" 2>/dev/null) || return 0
  d=$(presetdiff "$1" "$s" 2>/dev/null) || d='{"changes": []}'
  modelcatalog a 2>/dev/null || a=null
  jq -r --argjson d "$d" --args "$SEATNOW$FIXSEAT"'. as $a | [$d.changes[] | select(.kept == null and (.key | IN("model", "fix", "testFix"))
    and (.key | IN($ARGS.positional[]) | not) and (.after | type) == "object")
    | {(.key): .after} as $c | .key as $k | $a | fixseat($c; $k; null) | objects | select(.agent == "opencode") | [.model, .effort]] | unique[] | @tsv' \
    "${@:3}" <<<"${a:-null}"
}
# Under the lock: exit 2, saying so, when an apply or putback (<what>) of <preset> to the record <c> would write an
# OpenCode seat that is not one of <seen> (presetoc()'s PRESETOC_SEEN): a reset, an undo or another apply during the
# check changed the record or the preset in force, and the seat it now writes was not checked.
presetocsame() { # <seen> <control record> <preset> <apply|putback> [<rule to skip>]...
  local l
  while IFS= read -r l; do
    [ -z "$l" ] || grep -qxF -- "$l" <<<"$1" \
      || { echo "conveyor: preset $4 $(jq -r .id <<<"$3"): a rule or the preset in force changed while its OpenCode seats were checked: run it again; nothing changed" >&2; return 2; }
  done < <(presetocseats "$2" "$3" "${@:5}")
}
# `preset apply`: the preset read once and checked (presetoc()), then written under the lock at the version checked
# (--version, when the caller gave none): a save since is refused, not written unchecked. A preset that is not there,
# or is at another version than the caller's --version, is left to the apply, which says why.
presetapplyrun() { # <id> [--version <n>] [--skip <rule>]...
  local -x PYBOTH_ONCE
  local id=$1 a=("${@:2}") p v='' sk=() rc=0 PRESETOC_SEEN=''
  shift
  while [ $# -ge 2 ]; do case $1 in --skip) sk+=("$2") ;; --version) v=$2 ;; esac; shift 2; done
  PYBOTH_ONCE=$(mktemp -d) || return 1
  if p=$(presetget "$id" 2>/dev/null); then
    # A preset at another version than --version is not checked: the apply refuses it and says to preview it again
    # (bug: the check of the newer version's seats ran first, and its effort error hid that).
    { [ -n "$v" ] && [ "$(jq -r .version <<<"$p")" != "$v" ]; } || presetoc "$p" "${sk[@]}" || rc=$?
    [ -n "$v" ] || ! v=$(jq -e '.version | numbers' <<<"$p") || a+=(--version "$v")
  fi
  [ "$rc" != 0 ] || { locked presetapplyheld "$PRESETOC_SEEN" "$id" "${a[@]}"; rc=$?; }
  rm -rf "$PYBOTH_ONCE"
  return "$rc"
}
# Under the lock: the apply, when each OpenCode seat it writes was checked (presetocsame()). A preset at another
# version than --version is left to the apply, which refuses it and says so.
presetapplyheld() { # <seen> <id> [--version <n>] [--skip <rule>]...
  local c p v='' sk=() a=("${@:3}")
  while [ ${#a[@]} -ge 2 ]; do case ${a[0]} in --skip) sk+=("${a[1]}") ;; --version) v=${a[1]} ;; esac; a=("${a[@]:2}"); done
  if c=$(ctl 2>/dev/null) && p=$(presetget "$2" 2>/dev/null) && { [ -z "$v" ] || [ "$(jq -r .version <<<"$p")" = "$v" ]; }; then
    presetocsame "$1" "$c" "$p" apply "${sk[@]}" || return
  fi
  presetapply "${@:2}"
}
# `preset putback`: the seats it would restore checked (presetoc()), then written under the lock.
presetputbackrun() { # [<rule>]...
  local -x PYBOTH_ONCE
  local c x sk=() rc=0 PRESETOC_SEEN=''
  PYBOTH_ONCE=$(mktemp -d) || return 1
  if c=$(ctl 2>/dev/null) && x=$(presetputbackof "$c" "$@" 2>/dev/null); then
    mapfile -t sk < <(sed 1d <<<"$x")
    presetoc "${x%%$'\n'*}" "${sk[@]}" || rc=$?
  fi
  [ "$rc" != 0 ] || { locked presetputbackheld "$PRESETOC_SEEN" "$@"; rc=$?; }
  rm -rf "$PYBOTH_ONCE"
  return "$rc"
}
# Under the lock: the putback, when each OpenCode seat it writes was checked (presetocsame()).
presetputbackheld() { # <seen> [<rule>]...
  local c x sk=()
  if c=$(ctl 2>/dev/null) && x=$(presetputbackof "$c" "${@:2}" 2>/dev/null); then
    mapfile -t sk < <(sed 1d <<<"$x")
    presetocsame "$1" "$c" "${x%%$'\n'*}" putback "${sk[@]}" || return
  fi
  presetputback "${@:2}"
}
# The preset in force of the record <c> ({id, version, set}, its preset.set) on the first line, then each rule of that
# set a putback of <rule>s leaves as it is (none named: none), one a line. Exit 1, saying so, with no preset in force.
presetputbackof() { # <control record> [<rule>]...
  local p
  p=$(jq -ce '.preset | objects | select((.set | type) == "object") | {id, version, set}' <<<"$1") \
    || { echo "conveyor: no preset in force to put back; nothing changed" >&2; return 1; }
  printf '%s\n' "$p"
  [ $# -le 1 ] || jq -r --args "$PRESETJQ"'.set | pflat[] | .key | select(IN($ARGS.positional[]) | not)' "${@:2}" <<<"$p"
}
# Under the lock: put back each rule named (none named: every rule) of the set the preset in force applied (the
# record's preset.set), not of a newer version: that is an apply of the new version, which the owner chooses.
presetputbacksh() { # [<rule>]...
  local c x sk=()
  c=$(ctl) || return 1
  x=$(presetputbackof "$c" "$@") || return 1
  mapfile -t sk < <(sed 1d <<<"$x")
  presetapply_ "${x%%$'\n'*}" putback "${sk[@]}"
}
# When <entries> ([{path, after}]) write the cap or the lanes and the record <c> with them written would have more
# lanes than its cap (CAP0 when that is null): the words that say so; else nothing. An apply, a putback and an undo
# are each refused whole on them: a `control cap` since an apply can make its undo bring back more lanes than the cap.
presetlanesbad() { # <control record> <entries>
  jq -r --argjson x "$2" --argjson d "$CAP0" 'select(any($x[]; .path == ["cap"] or .path == ["lanes"])) | reduce $x[] as $e (.; setpath($e.path; $e.after))
    | (.cap // $d) as $n | select((.lanes | type) == "array" and (.lanes | length) > $n) | "the record would have \(.lanes | length) lanes, more than its cap of \($n)"' <<<"$1"
}
# Under the lock: the changes of <preset> ({id, version, set}) to the record but the <rules> named, written once, its
# preset field {id, version, at, set, was} set. An apply's set is the preset's but each change it left as it is
# (skipped, a seat whose CLI is not installed, refused): the project did not take it, so it shows as no rule changed
# since and Put back never writes it. A putback's set stays the one in force: a rule it did not name is still that set's.
# One that writes the cap or the lanes is refused whole when the record it would make has more lanes than its cap
# (CAP0 when that is null), whichever of the two it writes or leaves as it is. The cap is written first.
presetapply_() { # <preset> <apply|putback> [<rule to skip>]...
  local p=$1 w=$2 c d x y top new pf sn; shift 2
  c=$(ctl) || return 1
  d=$(presetdiff "$c" "$p") || return 1
  # A rule skipped can leave a change the record refuses with another (teststep solo or testskip on applied,
  # teststeponly on kept): it is kept too.
  x=$(jq -c --argjson c "$c" --args "$PRESETSOLO"'[.changes[] | select(.kept == null) | .kept = (if .key | IN($ARGS.positional[]) then "skipped" else null end)]
    | [solokept($c; .; "refused") | testskipkept($c; .; "refused") | .[] | select(.kept == null) | {key, path, after}]
    | map(select(.path == ["cap"])) + map(select(.path != ["cap"]))' "$@" <<<"$d") || return 1
  y=$(presetlanesbad "$c" "$x") || return 1
  [ -z "$y" ] || { echo "conveyor: preset $w $(jq -r .id <<<"$p"): $y; nothing changed" >&2; return 2; }
  top=$(presettop "$c" "$x") || return 1
  sn=$(presetseen "$c" "$x") || return 1
  pf=$(jq -c --argjson p "$p" --argjson x "$x" --argjson d "$d" --arg w "$w" --arg at "$(clock)" --arg tag "$(suitetag)" "$PRESETJQ"'. as $c
    | (if $w == "apply" then ([$d.changes[].path] - [$x[].path]) as $left | [$p.set | pflat[] | pmachine($c; $tag) | select(.path as $q | $left | index([$q]) | not)] | pset else $p.set end) as $set
    | {id: $p.id, version: $p.version, at: $at, set: $set,
    was: (. as $c | reduce $x[] as $e ({preset: ($c.preset | if . == null then null else del(.was) end)}; setpath($e.path; $c | getpath($e.path))))}' <<<"$c")
  new=$(presetput "$c" "$x" "$top" "$pf" "$sn") || return 1
  presetwrite "$c" "$new" "$w $(jq -r .id <<<"$p")"
}
# Under the lock: Undo of the last apply: each rule it changed back to its value before, and the preset in force before.
# With --at, only while the last apply is the one made at that time (the record's preset.at): the Board's Undo of its
# own apply never undoes one made since, from a shell or another Board. Refused whole when the record it would make has
# more lanes than its cap (presetlanesbad()).
presetundosh() { # [--at <time>]
  local c x y top new pf sn
  [ $# = 0 ] || { [ $# = 2 ] && [ "$1" = --at ]; } || { echo "usage: conveyor.sh preset undo [--at <time>]" >&2; return 2; }
  c=$(ctl) || return 1
  [ $# = 0 ] || jq -e --arg a "$2" '.preset.at == $a' <<<"$c" >/dev/null \
    || { echo "conveyor: the last preset apply is not the one made at $2: $(jq -r '.preset | if . == null then "no preset is in force" else "the apply in force is \(.id) at \(.at)" end' <<<"$c"); nothing changed" >&2; return 2; }
  # Only an admin changes suiteMachine, guard, account, or reviewAccount (presetdiff()): a Board member's Undo never puts one back.
  if [ -n "${CONVEYOR_PRESET_MEMBER:-}" ]; then
    ! jq -e '.preset.was | objects | has("suiteMachine")' <<<"$c" >/dev/null \
      || { echo "conveyor: preset undo: only an admin undoes an apply that changed where the release suite runs; nothing changed" >&2; return 2; }
    ! jq -e '.preset.was | objects | has("guard")' <<<"$c" >/dev/null \
      || { echo "conveyor: preset undo: only an admin undoes an apply that changed the usage guard; nothing changed" >&2; return 2; }
    ! jq -e '.preset.was | objects | (has("account") or has("reviewAccount"))' <<<"$c" >/dev/null \
      || { echo "conveyor: preset undo: only an admin undoes an apply that changed the account; nothing changed" >&2; return 2; }
  fi
  x=$(jq -ce "$PRESETJQ"'.preset.was | objects | del(.preset) | pflat | map({key, path, after: .value})' <<<"$c") \
    || { echo "conveyor: no preset apply to undo; nothing changed" >&2; return 1; }
  y=$(presetlanesbad "$c" "$x") || return 1
  [ -z "$y" ] || { echo "conveyor: preset undo: $y; nothing changed" >&2; return 2; }
  pf=$(jq -c '.preset.was.preset' <<<"$c")
  top=$(presettop "$c" "$x") || return 1
  sn=$(presetseen "$c" "$x") || return 1
  new=$(presetput "$c" "$x" "$top" "$pf" "$sn") || return 1
  presetwrite "$c" "$new" undo
}

# The rules of the record <c> that a preset can hold, as a set: the builder's, reviewer's, judge's and tests seats
# only when `control model` (or reviewer, judge, tests) set it, naming its CLI; one that names none is the seed's
# default, which no other machine need share. The fix and testFix seats always: null is the builder's, and one that
# names a model alone resolves by catalogue or prefix. A key the record does not hold (lanes, laneLend) is saved
# as null, as the record reads it.
presetrules() { # <control record>
  jq -c --argjson t "$PRESETTOP" --argjson r "$PRESETRULES" '. as $c | ([$t[] | select(IN("model", "reviewer", "judge", "tests") and ($c[.].cli? | type) != "string" | not) | {key: ., value: $c[.]}] | from_entries)
    + {rules: ([$r[] | select(. as $k | $c.rules | has($k)) | {key: ., value: $c.rules[.]}] | from_entries)}' <<<"$1"
}
# Your presets' file as it stands, whole ({conveyorPreset, presets}); {..., presets: []} when there is none. Exit 1,
# saying so, when it is there and not a presets file: nothing is written over it.
presetsfile() {
  [ -e "$PRESETS" ] || { echo '{"conveyorPreset": 1, "presets": []}'; return 0; }
  jq -ce 'select(.conveyorPreset == 1 and (.presets | type) == "array")' "$PRESETS" 2>/dev/null \
    || { echo "conveyor: $PRESETS cannot be read: it is not a presets file. Move it away or mend it; nothing saved" >&2; return 1; }
}
# <presets file> put in place whole: written beside it and moved, so a reader finds the old file or the new one.
presetsputfile() { # <presets file json>
  local filter='(.presets[] | (., .versions?[]?) | .set? | oldpick)'
  local migrated
  migrated=$(jq -r "$PICKOLD any($filter; true)" <<<"$1") || return 1
  jq "$PICKOLD $filter = \"off\"" <<<"$1" > "$PRESETS.new" && mv -f "$PRESETS.new" "$PRESETS" || { rm -f "$PRESETS.new"; echo "conveyor: cannot write $PRESETS; nothing saved" >&2; return 1; }
  [ "$migrated" != true ] || echo "conveyor: $PRESETS: $PICKNOTE" >&2
}
# <command> run holding the lock of your presets' file, so two saves at once do not lose one.
presetslocked() { mkdir -p "${PRESETS%/*}" || return 1; ( flock -w 60 9 || exit 1; "$@" ) 9>>"$PRESETS.lock"; }

# Saves a preset of yours: a new one, its id made from <name>, or with --id a new version of yours of that id. The set
# is --set's, else this project's rules now (presetrules()). With --version, only while the preset is at that version:
# the draft was of it, and a save since (another Board, a shell) is not what the owner edited. A value that the checks
# refuse saves nothing. It changes no project.
presetsave() { # <name> [--id <id> [--version <n>]] [--what <text>] [--from <id>] [--set <set json>]
  local nm=${1:-} id='' ver='' what='' wh='' from='' fr='' set='' c
  [ $# = 0 ] || shift
  while [ $# -ge 2 ]; do case $1 in --id) id=$2 ;; --version) ver=$2 ;; --what) what=$2 wh=1 ;; --from) from=$2 fr=1 ;; --set) set=$2 ;; *) break ;; esac; shift 2; done
  [ $# = 0 ] && [[ $nm =~ ^[^[:cntrl:]]{1,80}$ ]] && [ "${#what}" -le 400 ] && [[ $what != *[[:cntrl:]]* ]] \
    && { [ -z "$ver" ] || { [ -n "$id" ] && [[ $ver =~ $PRESETVER ]]; }; } \
    || { echo "usage: conveyor.sh preset save <name, 1 to 80 characters> [--id <id> [--version <n>]] [--what <text>] [--from <id>] [--set <set json>]" >&2; return 2; }
  [ -n "$set" ] || { c=$(ctl) && set=$(presetrules "$c"); } || return 1
  c=$(presetcheck "$(presetdevbox "$set")") || { echo "conveyor: preset save: --set is not a set of rules (a JSON object); nothing saved" >&2; return 2; }
  jq -e '.skipped == []' <<<"$c" >/dev/null || { echo "conveyor: preset save: $(jq -r '.skipped | map("\(.key): \(.why)") | join("; ")' <<<"$c"); nothing saved" >&2; return 2; }
  presetslocked presetsave_ "$nm" "$id" "$what" "$wh" "$from" "$fr" "$(jq -c .set <<<"$c")" "$ver"
}
presetsave_() { # <name> <id> <what> <what given> <from> <from given> <set> [<version the draft was of>]
  local f b g p v
  f=$(presetsfile) || return 1
  b=$(jq -c '[.presets[].id]' "$PRESETS0") || return 1
  # A built-in preset that a release deleted keeps its id too: a record that names it would else show your new preset.
  g=$(jq -c '[.gone | arrays | .[] | strings]' "$PRESETS0") || return 1
  if [ -n "$2" ]; then
    ! jq -e --arg i "$2" 'index([$i])' <<<"$b" >/dev/null || { echo "conveyor: $2 is a built-in preset, which cannot be edited: duplicate it (preset save <name> --from $2); nothing saved" >&2; return 2; }
    jq -e --arg i "$2" 'any(.presets[]; .id == $i)' <<<"$f" >/dev/null || { echo "conveyor: there is no preset of yours $2; nothing saved" >&2; return 1; }
    v=$(jq -r --arg i "$2" 'first(.presets[] | select(.id == $i)) | .version // 0' <<<"$f") || return 1
    [ -z "${8:-}" ] || [ "$v" = "$8" ] \
      || { echo "conveyor: preset $2 is at version $v now, not the version $8 that was edited: open it again; nothing saved" >&2; return 2; }
  fi
  p=$(jq -c --argjson b "$b" --argjson g "$g" --arg n "$1" --arg i "$2" --arg w "$3" --arg wg "$4" --arg fr "$5" --arg fg "$6" --argjson s "$7" --argjson k "$PRESETVERSIONS" '
    ($n | ascii_downcase | gsub("[^a-z0-9]+"; "-") | ltrimstr("-") | .[:50] | rtrimstr("-") | if . == "" then "preset" else . end) as $slug
    | ($b + $g + [.presets[].id] + (.gone // [])) as $taken
    | (if $i != "" then first(.presets[] | select(.id == $i)) else null end) as $o
    | (if $o then $o.id else first($slug, (range(2; 1000) | "\($slug)-\(.)") | select(. as $x | $taken | index([$x]) | not)) end) as $id
    | {id: $id, name: $n, what: (if $wg != "" then $w else ($o.what // "") end),
       from: (if $fg != "" then (if $fr == "" then null else $fr end) else ($o.from // null) end), version: (($o.version // 0) + 1), set: $s,
       versions: (if $o then (($o.versions | arrays) // [] | map(objects)) + [$o | del(.versions)] | .[-($k - 1):] else [] end)}' <<<"$f") || return 1
  presetsputfile "$(jq -c --argjson p "$p" '.presets = (if any(.presets[]; .id == $p.id) then .presets | map(if .id == $p.id then $p else . end) else .presets + [$p] end)' <<<"$f")" || return 1
  printf '%s\n' "$p"
}
# Removes a preset of yours. The projects that used it keep their rules; their preset names one that no longer is.
# Its id is kept in the file's gone list, so no later save makes a preset of that id: a project that used it would
# else show the new one in force with no apply.
presetdelete() { # <id>
  ! jq -e --arg i "$1" 'any(.presets[]; .id == $i)' "$PRESETS0" >/dev/null || { echo "conveyor: $1 is a built-in preset, which cannot be deleted; nothing changed" >&2; return 2; }
  presetslocked presetdelete_ "$1"
}
presetdelete_() { # <id>
  local f
  f=$(presetsfile) || return 1
  jq -e --arg i "$1" 'any(.presets[]; .id == $i)' <<<"$f" >/dev/null || { echo "conveyor: there is no preset of yours $1; nothing changed" >&2; return 1; }
  presetsputfile "$(jq -c --arg i "$1" '.presets |= map(select(.id != $i)) | .gone = ((.gone // []) + [$i] | unique)' <<<"$f")"
}
# One file of one preset, to keep or share: {"conveyorPreset": 1, id, name, what, from, version, set}; with no id, this
# project's rules now (presetrules()), checked as a save checks them (presetcheck()), saved nowhere. It holds no issue
# number, no per-card setting and no devbox's setupAt: an account by its name only, never its folder.
presetexport() { # [<id>]
  local p c
  if [ $# = 0 ]; then c=$(ctl) && c=$(presetcheck "$(presetrules "$c")") || return 1
    p=$(jq -c '{id: "these-rules", name: "These rules", what: "", from: null, version: 1, set}' <<<"$c")
  else p=$(presetget "$1") || return 1; fi
  jq '{conveyorPreset: 1, id, name, what: (.what // ""), from, version, set}' <<<"$p"
}
# Reads a preset's file (an export), checks each value and prints {preset, skipped}: a rule this version does not take
# is listed with why, the others kept. It applies nothing; with --save it is saved as a new preset of yours. Its from
# is the file's from, else the file's own id: the preset it is a copy of.
presetimport() { # <file> [--save]
  local p c
  [ $# = 1 ] || { [ $# = 2 ] && [ "$2" = --save ]; } || { echo "usage: conveyor.sh preset import <file> [--save]" >&2; return 2; }
  p=$(jq -ce 'select(type == "object" and .conveyorPreset == 1 and (.name | type == "string" and length > 0) and (.set | type == "object"))' "$1" 2>/dev/null) \
    || { echo "conveyor: $1 is not a preset's file (conveyorPreset 1, a name and a set); nothing imported" >&2; return 2; }
  c=$(jq -c --arg note "conveyor: $1: $PICKNOTE" "$PICKOLD"'.set | oldpick |= ($note + "\n" | stderr | "off")' <<<"$p") || return 2
  c=$(presetcheck "$(presetdevbox "$c")") || return 2
  if [ $# = 2 ]; then
    presetsave "$(jq -r '.name[:80]' <<<"$p")" --what "$(jq -r '.what // "" | strings // "" | .[:400]' <<<"$p")" \
      --from "$(jq -r '.from // .id // "" | strings // ""' <<<"$p")" --set "$(jq -c .set <<<"$c")" > /dev/null || return
  fi
  jq -c --argjson p "$p" '{preset: {name: $p.name, what: ($p.what // "" | strings // ""), from: ($p.from // $p.id // null | strings // null), version: ($p.version // 1), set}, skipped}' <<<"$c"
}
