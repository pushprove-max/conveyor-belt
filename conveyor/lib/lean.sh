# SPDX-License-Identifier: Apache-2.0
# The lean settings (#1825), on the user's yes to setup's question (`setup --lean-settings yes|no`, commands/setup.md):
# in Claude Code's user settings, ${CLAUDE_CONFIG_DIR:-~/.claude}/settings.json (a link followed to its target),
# prompt suggestions and away summaries off and each skill's description in the skill listing capped (LEANKEYS); in
# Serena's config, ${SERENA_HOME:-~/.serena}/serena_config.yml when it is there, its web dashboard off. Card sessions
# read neither file (they start with --setting-sources "" and Serena's dashboard off on its command line): this is for
# the user's own sessions.
# The record, one per machine (leanrec): {v: 2 (leanpath), answer: yes|no, added: the keys Conveyor wrote, claude and serena: the two
# files that were written, each link followed (leanput), at: the UTC time it was last written}. A key is written only when
# it is absent and not in added, so a key the user set is never changed, and a key the user removed after Conveyor
# wrote it stays removed. Loaded when first needed by install() (lib/install.sh),
# which runs leansettings after it installs a new commit, so each engine update writes again only the keys never
# written, and by setup() and doctor() (lib/setup.sh). The same callers, and a take (taken(), lib/install.sh), run
# auto-update for Conveyor's marketplace, below (autoupdate, aucatchup, audoctor).
LEANKEYS='[{"key": "env.CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION", "path": ["env", "CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION"], "value": "false"},
  {"key": "env.CLAUDE_CODE_ENABLE_AWAY_SUMMARY", "path": ["env", "CLAUDE_CODE_ENABLE_AWAY_SUMMARY"], "value": "0"},
  {"key": "skillListingMaxDescChars", "path": ["skillListingMaxDescChars"], "value": 400}]'
LEANSERENA=serena:web_dashboard
# Serena's web_dashboard line with the value <true|false>, any spaces and a comment after it kept (sed -E: \1 the
# key, \2 what follows the value).
leandash() { echo "^(web_dashboard:[[:space:]]*)$1([[:space:]]*(#.*)?)\$"; }
leanrec() { echo "${XDG_DATA_HOME:-$HOME/.local/share}/conveyor/lean-settings.json"; }
# The <claude|serena> file: the record's (the file a link led to when written) while its added names a key of that file, so an update, an undo
# and doctor read the file the keys were written to whatever CLAUDE_CONFIG_DIR or SERENA_HOME is then (an undo under
# another one would take the user's own value from a file Conveyor never wrote); else the one the environment names.
# A record leanput writes has v 2 and names each file with its links followed; only that shape is taken. A record an
# older engine wrote (no v 2) is refused while its added names a key of that file, the record and the name in the
# error: it named a link's own name, or no Serena file, and an older engine's update may have saved it again with the
# file a link led to only after the user pointed the link elsewhere (install() loads the running engine's lean.sh), so
# even a name with no link in it now (a link the user since replaced with a file) may be a file Conveyor never wrote.
# A v 2 name is taken only while it still leads to itself: when the user has put a link at it (or in a folder of its
# path), the file Conveyor wrote is gone from that name and following the link would change the user's other file.
leanpath() { # <claude|serena>
  local r k p t
  r=$(leanrec)
  k=$(jq -r --arg f "$1" --arg s "$LEANSERENA" 'select(.added | arrays | any(.[]; strings | (. == $s) == ($f == "serena")))
    | (if .v == 2 then "new " else "old " end) + (.[$f] | strings // "")' "$r" 2>/dev/null) || k=''
  p=${k#* }
  case $k in
    '') case $1 in claude) leanclaudeenv ;; *) echo "${SERENA_HOME:-$HOME/.serena}/serena_config.yml" ;; esac
      return 0 ;;
    'new /'*) t=$(p_realpath "$p") || t=''
      [ "$t" != "$p" ] || { echo "$p"; return 0; }
      k="names the $1 file $p, which is now a link to ${t:-a path that cannot be read}" ;;
    *) k="names the $1 file as an older engine wrote it (${p:-no file})" ;;
  esac
  # The way out names the values Conveyor wrote (LEANKEYS): a setting the user changed since is the user's, as leanno() keeps it.
  t=$(jq -r 'map("\(.key) \(.value | tojson)") | join(", ")' <<<"$LEANKEYS") || t=''
  echo "conveyor: the lean settings' record $r $k: the file that Conveyor wrote is not known, so the lean settings were not changed; to undo them, take away by hand only the settings that the record's added list names and that still have the value Conveyor wrote ($t; for serena:web_dashboard, set web_dashboard back to true while it is false) and keep your other changes, then remove $r" >&2
  return 1
}
leanclaudef() { local p; p=$(leanpath claude) && p_realpath "$p"; }
# The Claude settings file of the Claude Code folder the environment names now (no link followed).
leanclaudeenv() { echo "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json"; }
leanserenaf() { local p; p=$(leanpath serena) && p_realpath "$p"; }
# Runs <command> with the record's lock held: two engine updates of this machine at once, or one beside setup, would
# each read the settings file and write it whole, and the second write would lose the first one's keys.
leanlocked() { # <command> [args]
  local r; r=$(leanrec) && mkdir -p "${r%/*}" || return 1
  ( flock -w 60 9 || { echo "conveyor: the lean settings' lock $r.lock was held for 60 s; the lean settings were not changed" >&2; exit 1; }
    "$@" ) 9>>"$r.lock"
}
# Whether <file> is one JSON object, the one shape a settings file is written back as (an empty file, or two values
# one after the other, is not).
leanjson() { jq -se 'length == 1 and (.[0] | type == "object")' "$1" >/dev/null 2>&1; }
leanadded() { jq -c '.added | arrays | map(strings)' "$(leanrec)" 2>/dev/null || echo '[]'; }
# The files are named as leanclaudef and leanserenaf name them before this write, each link followed: the files the
# keys were just written to or taken from. A link's own name would let an undo follow the link again after the user
# points it at another file, and take the user's own value from that one.
leanput() { # <answer> <added keys, JSON>
  local r t c s; r=$(leanrec); c=$(leanclaudef) && s=$(leanserenaf) && t=$(mktemp "$r.XXXXXX") || return 1
  jq -n --arg a "$1" --argjson k "$2" --arg c "$c" --arg s "$s" '{v: 2, answer: $a, added: ($k | unique), claude: $c, serena: $s, at: (now | todate)}' > "$t" && mv "$t" "$r" \
    || { rm -f "$t"; echo "conveyor: the lean settings' record $r could not be written" >&2; return 1; }
}
# <file> written by <command> [args] (its output is the file's new text), kept whole: copied first to
# <file>.conveyor-<UTC time>.bak, written beside it with the file's mode and moved in. A backup already there (a write
# before in the same second: setup's auto-update step, then its lean settings) is kept, and this one is named
# <file>.conveyor-<UTC time>.<n>.bak, so the file as it was before Conveyor's first write is never lost.
leanwritef() { # <file> <command> [args]
  local f=$1 t b n=1; shift
  t=$(date -u +%Y%m%dT%H%M%SZ) && b=$f.conveyor-$t.bak || return 1
  while [ -e "$b" ] || [ -L "$b" ]; do b=$f.conveyor-$t.$n.bak; n=$((n + 1)); done
  [ ! -e "$f" ] || cp -p "$f" "$b" || return 1
  mkdir -p "${f%/*}" && t=$(mktemp "$f.XXXXXX") || return 1
  { [ ! -e "$f" ] || cp -p "$f" "$t"; } && "$@" > "$t" && mv "$t" "$f" || { rm -f "$t"; return 1; }
}
# The Claude keys of LEANKEYS that are absent from the settings file (a missing file reads as {}) and not in <added>,
# written; each one written is added to the caller's array w. A file that is not a JSON object is left as it is.
leanclaude() { # <added keys, JSON>
  local f k
  f=$(leanclaudef) || return 1
  if [ -e "$f" ] && ! leanjson "$f"; then echo "Claude settings not changed: $f is not valid JSON"; return 0; fi
  # A key is absent when its parent is absent, or an object without it; a parent of another type is the user's.
  k=$({ cat "$f" 2>/dev/null || echo '{}'; } | jq -c --argjson a "$1" --argjson l "$LEANKEYS" '. as $s | [$l[] | select(.key | IN($a[]) | not)
    | select(. as $k | (try ($s | getpath($k.path[:-1])) catch "x") as $o | $o == null or (($o | type) == "object" and ($o | has($k.path[-1]) | not)))]') || return 1
  [ "$k" != '[]' ] || return 0
  leanwritef "$f" jq --argjson l "$k" 'reduce $l[] as $k (.; setpath($k.path; $k.value))' <(cat "$f" 2>/dev/null || echo '{}') \
    || { echo "conveyor: the Claude settings $f could not be written" >&2; return 1; }
  mapfile -t -O "${#w[@]}" w < <(jq -r '.[].key' <<<"$k")
  echo "conveyor: wrote $(jq -r 'map(.key) | join(", ")' <<<"$k") in the Claude settings $f"
}
# Serena's web_dashboard line set to false, when the config is there, the line is true and <added> does not name it;
# LEANSERENA is then added to the caller's array w.
leanserena() { # <added keys, JSON>
  local f
  jq -e --arg k "$LEANSERENA" 'index($k) == null' <<<"$1" >/dev/null && f=$(leanserenaf) && [ -f "$f" ] || return 0
  grep -Eq "$(leandash true)" "$f" || return 0
  leanwritef "$f" sed -E "s/$(leandash true)/\\1false\\2/" "$f" \
    || { echo "conveyor: Serena's config $f could not be written" >&2; return 1; }
  w+=("$LEANSERENA"); echo "conveyor: turned off Serena's web dashboard in $f"
}
# Each key never written, written while the record's answer is yes; install() runs it after it installs a new commit.
# A machine with no yes takes no lock (the answer is read again under it). A record whose file leanpath refuses
# changes nothing. A record that does not name the files as leanput names them now (an older one whose added names
# no key, or a file name that is now another one) is saved again with no key written.
leansettings() { [ "$(jq -r '.answer' "$(leanrec)" 2>/dev/null)" != yes ] || leanlocked leanwrite; }
leanwrite() {
  local a w=() rc=0
  [ "$(jq -r '.answer' "$(leanrec)" 2>/dev/null)" = yes ] || return 0
  leanclaudef >/dev/null && leanserenaf >/dev/null || return 1
  a=$(leanadded); leanclaude "$a" || rc=1; leanserena "$a" || rc=1
  if [ ${#w[@]} != 0 ]; then leanput yes "$(jq -c '. + $ARGS.positional' --args "${w[@]}" <<<"$a")" || rc=1
  elif ! leanfresh; then leanput yes "$a" || rc=1; fi
  return $rc
}
# Whether the record is leanput's (v 2) and names both files as leanclaudef and leanserenaf name them now.
leanfresh() {
  local c s; c=$(leanclaudef) && s=$(leanserenaf) || return 1
  jq -e --arg c "$c" --arg s "$s" '.v == 2 and .claude == $c and .serena == $s' "$(leanrec)" >/dev/null 2>&1
}
# setup's step (`setup --lean-settings yes|no`): yes saves the answer and writes each key never written; no takes
# away each key of the record's added that still holds the value Conveyor wrote (the dashboard line set back to true
# while it is false), keeps every other, and saves the answer no. No answer changes nothing.
leanset() { # <yes|no|"">
  case $1 in yes) leanlocked leanyes ;; no) leanlocked leanno ;; *) return 0 ;; esac
}
leanyes() { leanput yes "$(leanadded)" && echo "conveyor: saved the answer yes to the lean settings in $(leanrec)" && leanwrite; }
leanno() {
  local a f k left
  a=$(leanadded); left=$a; f=$(leanclaudef) && leanserenaf >/dev/null || return 1
  if [ -e "$f" ] && leanjson "$f"; then
    k=$(jq -c --argjson a "$a" --argjson l "$LEANKEYS" '. as $s | [$l[] | select(.key | IN($a[])) | select(. as $k | try ($s | getpath($k.path) == $k.value) catch false)]' "$f") || return 1
    [ "$k" = '[]' ] || { leanwritef "$f" jq --argjson l "$k" 'delpaths([$l[].path])' "$f" \
      && echo "conveyor: took away $(jq -r 'map(.key) | join(", ")' <<<"$k") from the Claude settings $f"; } \
      || { echo "conveyor: the Claude settings $f could not be written" >&2; return 1; }
    left=$(jq -c --argjson l "$LEANKEYS" 'map(select(IN($l[].key) | not))' <<<"$left")
  elif [ -e "$f" ]; then echo "Claude settings not changed: $f is not valid JSON"; fi
  if jq -e --arg k "$LEANSERENA" 'index($k) != null' <<<"$a" >/dev/null && f=$(leanserenaf) && [ -f "$f" ]; then
    ! grep -Eq "$(leandash false)" "$f" || { leanwritef "$f" sed -E "s/$(leandash false)/\\1true\\2/" "$f" \
      && echo "conveyor: turned Serena's web dashboard back on in $f"; } || { echo "conveyor: Serena's config $f could not be written" >&2; return 1; }
  fi
  left=$(jq -c --arg k "$LEANSERENA" 'map(select(. != $k))' <<<"$left")
  leanput no "$left" && echo "conveyor: saved the answer no to the lean settings in $(leanrec)"
}
# doctor's one line: the answer, each key of LEANKEYS as set (Conveyor's value, written by Conveyor), set by the user
# (there, not written by Conveyor or since changed) or missing, and Serena's web dashboard the same way.
leandoctor() {
  local a k f s=none o
  a=$(jq -r '.answer | strings' "$(leanrec)" 2>/dev/null) && [ -n "$a" ] || a='not given'
  k=$(leanadded); o="not read, the record $(leanrec) names it as an older engine wrote it"
  ! jq -e '.v == 2' "$(leanrec)" >/dev/null 2>&1 || o="not read, the record $(leanrec) names a file that is now a link"
  if ! f=$(leanclaudef 2>/dev/null); then f="Claude settings: $o"
  elif [ -e "$f" ] && ! leanjson "$f"; then f="not read, $f is not valid JSON"
  else f=$({ cat "$f" 2>/dev/null || echo '{}'; } | jq -r --argjson a "$k" --argjson l "$LEANKEYS" '. as $s | [$l[] | . as $k
      | (try ($s | getpath($k.path)) catch null) as $v | "\($k.key) \(if $v == null then "missing" elif $v == $k.value and ($k.key | IN($a[])) then "set" else "set by the user" end)"] | join(", ")'); fi
  if ! leanserenaf >/dev/null 2>&1; then s=$o
  elif [ -f "$(leanserenaf)" ]; then
    if ! grep -Eq '^web_dashboard:' "$(leanserenaf)"; then s='web_dashboard missing'
    elif grep -Eq "$(leandash false)" "$(leanserenaf)" && jq -e --arg k "$LEANSERENA" 'index($k) != null' <<<"$k" >/dev/null; then s='web_dashboard set'
    else s='web_dashboard set by the user'; fi
  fi
  echo "note: lean settings (setup --lean-settings): answer $a; $f; Serena config: $s"
}

# Auto-update for Conveyor's marketplace (#2112). Claude Code keeps background auto-update off for a marketplace that
# is not Anthropic's, and marketplace.json has no field to turn it on; extraKnownMarketplaces.<name>.autoUpdate in the
# user's settings does, and Claude Code reads it before the /plugin toggle, so the user turns it off only in that file.
# Written in the settings file of the Claude Code folder the environment names now (leanclaudeenv, its link followed),
# the folder whose known_marketplaces.json gives the source Claude Code recorded for the marketplace: the lean
# settings' record may name another profile's file. Only while autoUpdate is absent: a value the user set is never
# changed. The record ({file, at}, aurec) names the file written, which doctor reads (audoctor).
AUNAME=conveyor-belt
aurec() { echo "${XDG_DATA_HOME:-$HOME/.local/share}/conveyor/autoupdate.json"; }
# setup's step, and an engine update's (install(), lib/install.sh) with --quiet: a line only for a write or a failure.
autoupdate() { leanlocked auwrite "${1-}"; }
# A take's (taken(), lib/install.sh) while no write is recorded: an engine update by an older engine's install(), which
# had no auto-update step, put this engine in place, so the engine now taken writes it at its next take.
aucatchup() { [ -e "$(aurec)" ] || autoupdate --quiet; }
auwrite() { # [--quiet]
  local q=${1-} l="Auto-update for the $AUNAME marketplace:" m f s r t
  m=${CLAUDE_CONFIG_DIR:-$HOME/.claude}/plugins/known_marketplaces.json
  # The source object of the entry, "none" with no entry (or no file), "bad" for any shape not read here.
  s=$(jq -sc --arg n "$AUNAME" 'if length != 1 or (.[0] | type) != "object" then "bad" else .[0]
    | if has($n) | not then "none" elif (.[$n] | type) == "object" and (.[$n].source | type) == "object" then .[$n].source else "bad" end end' "$m" 2>/dev/null) || s='"bad"'
  [ -e "$m" ] || s='"none"'
  case $s in
    '"none"') [ -n "$q" ] || echo "$l not written: no marketplace named $AUNAME"; return 0 ;;
    '"bad"') echo "$l not written: $m has no source object for $AUNAME" >&2; return 1 ;;
  esac
  f=$(p_realpath "$(leanclaudeenv)") || return 1
  if [ -e "$f" ] && ! leanjson "$f"; then echo "$l not written: $f is not valid JSON" >&2; return 1; fi
  # absent: no autoUpdate in an entry that is an object or absent; on: true; set: any other value; bad: a parent that
  # is not an object. true in the file the record names is Conveyor's own write (setup's install() may have made it).
  t=$({ cat "$f" 2>/dev/null || echo '{}'; } | jq -r --arg n "$AUNAME" '.extraKnownMarketplaces as $x
    | if $x == null then "absent" elif ($x | type) != "object" then "bad" elif $x[$n] == null then "absent"
      elif ($x[$n] | type) != "object" then "bad" elif $x[$n].autoUpdate == true then "on"
      elif $x[$n] | has("autoUpdate") then "set" else "absent" end') || return 1
  [ "$t" != on ] || [ "$(jq -r '.file' "$(aurec)" 2>/dev/null)" != "$f" ] || t=ours
  case $t in
    ours) [ -n "$q" ] || echo "$l on (written to $f)"; return 0 ;;
    on | set) [ -n "$q" ] || echo "$l already set by you"; return 0 ;;
    bad) echo "$l not written: extraKnownMarketplaces.$AUNAME in $f is not an object" >&2; return 1 ;;
  esac
  # The entry's other keys are kept, a source the user wrote too.
  leanwritef "$f" jq --arg n "$AUNAME" --argjson s "$s" '.extraKnownMarketplaces[$n] |= ({source: $s} + (. // {}) + {autoUpdate: true})' \
    <(cat "$f" 2>/dev/null || echo '{}') || { echo "conveyor: the Claude settings $f could not be written" >&2; return 1; }
  r=$(aurec); t=$(mktemp "$r.XXXXXX") && jq -n --arg f "$f" '{file: $f, at: (now | todate)}' > "$t" && mv "$t" "$r" \
    || { rm -f "$t"; echo "conveyor: the auto-update record $r could not be written" >&2; return 1; }
  echo "$l on (written to $f)"
}
# doctor's line: autoUpdate in the file the record names (else the one autoupdate would write), on only when true.
audoctor() {
  local f v l="note: auto-update for the $AUNAME marketplace (extraKnownMarketplaces.$AUNAME.autoUpdate):"
  f=$(jq -r '.file | strings' "$(aurec)" 2>/dev/null) && [ -n "$f" ] || f=$(p_realpath "$(leanclaudeenv)" 2>/dev/null) \
    || { echo "$l not read: the path $(leanclaudeenv) could not be followed"; return 0; }
  if [ ! -e "$f" ]; then echo "$l off, not set: $f is not there"; return 0; fi
  leanjson "$f" || { echo "$l not read: $f is not valid JSON"; return 0; }
  v=$(jq -c --arg n "$AUNAME" 'try .extraKnownMarketplaces[$n].autoUpdate catch null' "$f")
  case $v in
    true) echo "$l on, in $f" ;;
    null) echo "$l off, not set in $f; setup or an engine update writes it" ;;
    *) echo "$l off, $v in $f" ;;
  esac
}
