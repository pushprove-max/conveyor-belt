# SPDX-License-Identifier: Apache-2.0
# The lean settings (#1825), on the user's yes to setup's question (`setup --lean-settings yes|no`, commands/setup.md):
# in Claude Code's user settings, ${CLAUDE_CONFIG_DIR:-~/.claude}/settings.json (a link followed to its target),
# prompt suggestions and away summaries off and each skill's description in the skill listing capped (LEANKEYS); in
# Serena's config, ${SERENA_HOME:-~/.serena}/serena_config.yml when it is there, its web dashboard off. Card sessions
# read neither file (they start with --setting-sources "" and Serena's dashboard off on its command line): this is for
# the user's own sessions.
# The record, one per machine (leanrec): {v: 2 (leanpath), answer: yes|no, added: the keys Conveyor wrote in the claude
# file and LEANSERENA when it wrote that, claude and serena: the two files, each link followed (leanput), at: the UTC
# time it was last written}. An older engine on this machine (a project pinned to it) reads and saves that record
# again whole, as its own shape, so the record holds only what such an engine reads. The keys Conveyor wrote in the
# Claude settings of any other Claude Code folder are in a second record that no older engine reads or writes
# (leanprof): {v: 1, claude: {<file, links followed>: [those keys]}}. A key is written in a file only when it is
# absent there and Conveyor never wrote it there, so a key the user set is never changed, and a key the user removed
# after Conveyor wrote it stays removed. Loaded when first needed by install() (lib/install.sh),
# which runs leansettings after it installs a new commit, so each engine update writes again only the keys never
# written, and by setup() and doctor() (lib/setup.sh). The same callers, and a take (taken(), lib/install.sh), run
# auto-update for Conveyor's marketplace, below (autoupdate, aucatchup, audoctor). The same callers run the auto-mode
# allow sentence (autoallow, autoallowdoctor) for Claude Code's auto mode (`setup --auto-allow yes|no`).
LEANKEYS='[{"key": "env.CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION", "path": ["env", "CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION"], "value": "false"},
  {"key": "env.CLAUDE_CODE_ENABLE_AWAY_SUMMARY", "path": ["env", "CLAUDE_CODE_ENABLE_AWAY_SUMMARY"], "value": "0"},
  {"key": "skillListingMaxDescChars", "path": ["skillListingMaxDescChars"], "value": 400}]'
LEANSERENA=serena:web_dashboard
# Serena's web_dashboard line with the value <true|false>, any spaces and a comment after it kept (sed -E: \1 the
# key, \2 what follows the value).
leandash() { echo "^(web_dashboard:[[:space:]]*)$1([[:space:]]*(#.*)?)\$"; }
leanrec() { echo "${XDG_DATA_HOME:-$HOME/.local/share}/conveyor/lean-settings.json"; }
leanprof() { echo "${XDG_DATA_HOME:-$HOME/.local/share}/conveyor/lean-profiles.json"; }
# The one shape of the second record that is taken (jq): each file an absolute path, each list of keys strings.
LEANPROFOK='.v == 1 and (.claude | type == "object" and all(keys[]; startswith("/"))
  and all(.[]; type == "array" and all(.[]; type == "string")))'
# The file the record names as its claude file (jq, $c: the Claude files' keys, $old: the record's claude file, $f: the
# file of the environment's folder): the record's while it names keys there, so an older engine keeps writing the file
# it wrote; else the environment's while it has keys, else the first file with keys, else the environment's.
LEANPRIMARY='def primary($c; $old; $f): if ($c[$old] // []) != [] then $old elif ($c[$f] // []) != [] then $f
  else ([$c | to_entries[] | select(.value != []) | .key] | first) // $f end;'
# The <claude|serena> file. Claude: the one the environment names, so an update writes the profile in use; Serena: the
# record's (the file a link led to when written) while its added names LEANSERENA, so an update, an undo and doctor
# read the file the key was written to whatever SERENA_HOME is then; else the one the environment names. An undo reads
# each Claude file of the two records (leanno): one under another profile would take the user's own value from a file
# Conveyor never wrote.
# A record leanput writes has v 2 and names each file with its links followed; only that shape is taken, and a second
# record only in the shape LEANPROFOK takes. A record an older engine wrote (no v 2) is refused while its added names a key of that file,
# the record and the name in the error: it named a link's own name, or no Serena file, and an older engine's update may
# have saved it again with the file a link led to only after the user pointed the link elsewhere (an older engine's
# install() loads its own lean.sh), so even a name with no link in it now (a link the user since replaced with a file) may be
# a file Conveyor never wrote. Each name the record has for that file is taken only while it still leads to itself:
# when the user has put a link at it (or in a folder of its path), the file Conveyor wrote is gone from that name and
# following the link would change the user's other file.
leanpath() { # <claude|serena>
  local r q k p t src
  r=$(leanrec)
  if [ "$1" = claude ]; then
    q=$(leanprof)
    [ ! -e "$q" ] || jq -e "$LEANPROFOK" "$q" >/dev/null 2>&1 || { leanrefused "$q" "is not a record in the shape that this engine writes"; return 1; }
    k=$(jq -r --arg s "$LEANSERENA" 'select(.v != 2 and any(.added | arrays | .[]; strings | . != $s)) | "old " + (.claude | strings // "")' "$r" 2>/dev/null) || k=''
    p=${k#old }
    [ -z "$k" ] || { leanrefused "$r" "names the claude file as an older engine wrote it (${p:-no file})"; return 1; }
    # Each name read whole (NUL ends it): a folder's name can hold a newline.
    while IFS= read -r -d '' p; do
      case $p in /*) ;; *) leanrefused "$r" "names the claude file as an older engine wrote it (${p:-no file})"; return 1 ;; esac
      t=$(p_realpath "$p") || t=''
      [ "$t" != "$p" ] || continue
      src=$r; [ ! -e "$q" ] || ! jq -e --arg p "$p" '(.claude[$p] // []) != []' "$q" >/dev/null 2>&1 || src=$q
      leanrefused "$src" "names the claude file $p, which is now a link to ${t:-a path that cannot be read}"; return 1
    done < <(leanclaudemap | jq -j 'keys[] + "\u0000"')
    leanclaudeenv; return 0
  fi
  k=$(jq -r --arg s "$LEANSERENA" 'select(.added | arrays | any(.[]; . == $s))
    | (if .v == 2 then "new " else "old " end) + (.serena | strings // "")' "$r" 2>/dev/null) || k=''
  p=${k#* }
  case $k in
    '') echo "${SERENA_HOME:-$HOME/.serena}/serena_config.yml"; return 0 ;;
    'new /'*) t=$(p_realpath "$p") || t=''
      [ "$t" != "$p" ] || { echo "$p"; return 0; }
      k="names the $1 file $p, which is now a link to ${t:-a path that cannot be read}" ;;
    *) k="names the $1 file as an older engine wrote it (${p:-no file})" ;;
  esac
  leanrefused "$r" "$k"
}
# The error of a record leanpath refuses: <record> <what it names>.
leanrefused() {
  local r=$1 k=$2 t
  # The way out names the values Conveyor wrote (LEANKEYS): a setting the user changed since is the user's, as leanno() keeps it.
  t=$(jq -r 'map("\(.key) \(.value | tojson)") | join(", ")' <<<"$LEANKEYS") || t=''
  echo "conveyor: the lean settings' record $r $k: the file that Conveyor wrote is not known, so the lean settings were not changed; to undo them, take away by hand only the settings that the records name (the added list of $(leanrec), and each file's list in $(leanprof)) and that still have the value Conveyor wrote ($t; for serena:web_dashboard, set web_dashboard back to true while it is false) and keep your other changes, then remove $(leanrec) and $(leanprof)" >&2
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
# The keys Conveyor wrote in each Claude settings file, as one JSON object {<file>: [keys]}: a v 2 record's added keys
# but LEANSERENA under its claude file, and each file's keys in the second record (leanprof). {} with neither record.
leanclaudemap() {
  local p; p=$(jq -c '.claude | objects' "$(leanprof)" 2>/dev/null) && [ -n "$p" ] || p='{}'
  { cat "$(leanrec)" 2>/dev/null || echo '{}'; } | jq -c --arg s "$LEANSERENA" --argjson p "$p" '(if .v == 2 then
    [.added | arrays | .[] | strings | select(. != $s)] as $k | if $k == [] then {} else {(.claude | strings // ""): $k} end else {} end)
    | reduce ($p | to_entries[] | select(.value != [])) as $e (.; .[$e.key] = ((.[$e.key] // []) + $e.value | unique))' 2>/dev/null || echo "$p"
}
# The keys the records name as written in the Claude <file> (link followed), as a JSON array.
leanclaudekeys() { leanclaudemap | jq -c --arg f "$1" '.[$f] // []'; }
# The files are named as leanclaudef and leanserenaf name them before this write, each link followed: the files the
# keys were just written to or taken from. A link's own name would let an undo follow the link again after the user
# points it at another file, and take the user's own value from that one. The record (v 2) names one Claude file
# (LEANPRIMARY) and its keys in added, with LEANSERENA of <added>; the second record names each other file with keys,
# and is removed when there is none. The record is written first: a stop between the two writes leaves a file's keys
# in both records, which leanclaudemap reads as one list, never in neither.
leanput() { # <answer> <Claude files' keys, JSON> <added keys, JSON>
  local r q t u s f; r=$(leanrec); q=$(leanprof); f=$(leanclaudef) && s=$(leanserenaf) || return 1
  u=$(jq -c --arg o "$(jq -r '.claude | strings' "$r" 2>/dev/null)" --arg f "$f" "$LEANPRIMARY"'
    (map_values(unique) | with_entries(select(.value != []))) as $c | primary($c; $o; $f) as $p | [$p, ($c[$p] // []), ($c | del(.[$p]))]' <<<"$2") || return 1
  t=$(mktemp "$r.XXXXXX") || return 1
  jq -n --arg a "$1" --argjson u "$u" --argjson k "$3" --arg n "$LEANSERENA" --arg s "$s" '{v: 2, answer: $a,
    added: ($u[1] + ($k | map(select(. == $n))) | unique), claude: $u[0], serena: $s, at: (now | todate)}' > "$t" && mv "$t" "$r" \
    || { rm -f "$t"; echo "conveyor: the lean settings' record $r could not be written" >&2; return 1; }
  if jq -e '.[2] == {}' <<<"$u" >/dev/null; then rm -f "$q"; return; fi
  t=$(mktemp "$q.XXXXXX") && jq -n --argjson u "$u" '{v: 1, claude: $u[2]}' > "$t" && mv "$t" "$q" \
    || { rm -f "$t"; echo "conveyor: the lean settings' record $q could not be written" >&2; return 1; }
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
# Whether the Claude Code CLI is on PATH.
claudepresent() { command -v claude >/dev/null 2>&1; }
# Whether Claude Code settings are relevant on this machine (CLI installed or config folder already present).
claudecfg() { claudepresent || [ -d "${CLAUDE_CONFIG_DIR:-$HOME/.claude}" ]; }
# Whether the Conveyor Claude Code plugin is active in this process or installed in Claude Code's plugin registry.
conveyorplugin() {
  [ -n "${CLAUDE_PLUGIN_ROOT:-}" ] && return 0
  type -P jq >/dev/null || return 1
  jq -e --arg n "$AUNAME@" '.plugins | objects | to_entries | any((.key | startswith($n)) and (.value | type == "array" and length > 0))' \
    "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/plugins/installed_plugins.json" >/dev/null 2>&1
}
# The Claude keys of LEANKEYS that are absent from the settings file (a missing file reads as {}) and not in <added>
# (the keys the record names as written in that file), written; each one written is added to the caller's array w. A
# file that is not a JSON object is left as it is. Skipped cleanly when Claude Code and its config folder are absent.
leanclaude() { # <added keys of the file, JSON>
  local f k
  claudecfg || return 0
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
# no key, or a file name that is now another one) is saved again with no key written. The Claude
# keys are written in the file of the Claude Code folder the environment names now: each such folder gets them once.
leansettings() { [ "$(jq -r '.answer' "$(leanrec)" 2>/dev/null)" != yes ] || leanlocked leanwrite; }
leanwrite() {
  local a c f w=() rc=0
  [ "$(jq -r '.answer' "$(leanrec)" 2>/dev/null)" = yes ] || return 0
  f=$(leanclaudef) && leanserenaf >/dev/null || return 1
  a=$(leanadded); c=$(leanclaudemap); leanclaude "$(leanclaudekeys "$f")" || rc=1; leanserena "$a" || rc=1
  if [ ${#w[@]} != 0 ]; then
    leanput yes "$(jq -c --arg f "$f" --arg s "$LEANSERENA" '.[$f] += [$ARGS.positional[] | select(. != $s)] | with_entries(select(.value != []))' --args "${w[@]}" <<<"$c")" \
      "$(jq -c '. + $ARGS.positional' --args "${w[@]}" <<<"$a")" || rc=1
  elif ! leanfresh; then leanput yes "$c" "$a" || rc=1; fi
  return $rc
}
# Whether the record is leanput's (v 2) and names the Serena file and the Claude file as leanput would name them now
# (the Claude files with keys are named with their links followed when written, and leanpath refuses one that is now
# a link).
leanfresh() {
  local s f; s=$(leanserenaf) && f=$(leanclaudef) || return 1
  jq -e --arg s "$s" --arg f "$f" --argjson c "$(leanclaudemap)" "$LEANPRIMARY"'
    .v == 2 and .serena == $s and .claude == primary($c; .claude | strings // ""; $f)' "$(leanrec)" >/dev/null 2>&1
}
# setup's step (`setup --lean-settings yes|no`): yes saves the answer and writes each key never written; no takes
# away each key the record names that still holds the value Conveyor wrote, in each Claude file it was written in (the
# dashboard line set back to true while it is false), keeps every other, and saves the answer no. No answer changes
# nothing. A Claude file that is missing or not valid JSON keeps its keys in the record.
leanset() { # <yes|no|"">
  case $1 in yes) leanlocked leanyes ;; no) leanlocked leanno ;; *) return 0 ;; esac
}
leanyes() { leanclaudef >/dev/null && leanput yes "$(leanclaudemap)" "$(leanadded)" && echo "conveyor: saved the answer yes to the lean settings in $(leanrec)" && leanwrite; }
leanno() {
  local a c f k left
  leanclaudef >/dev/null && leanserenaf >/dev/null || return 1
  a=$(leanadded); c=$(leanclaudemap); left=$c
  # Each name read whole (NUL ends it): a folder's name can hold a newline.
  while IFS= read -r -d '' f; do
    if [ -e "$f" ] && leanjson "$f"; then
      k=$(jq -c --argjson a "$(jq -c --arg f "$f" '.[$f]' <<<"$c")" --argjson l "$LEANKEYS" '. as $s | [$l[] | select(.key | IN($a[])) | select(. as $k | try ($s | getpath($k.path) == $k.value) catch false)]' "$f") || return 1
      [ "$k" = '[]' ] || { leanwritef "$f" jq --argjson l "$k" 'delpaths([$l[].path])' "$f" \
        && echo "conveyor: took away $(jq -r 'map(.key) | join(", ")' <<<"$k") from the Claude settings $f"; } \
        || { echo "conveyor: the Claude settings $f could not be written" >&2; return 1; }
      left=$(jq -c --arg f "$f" 'del(.[$f])' <<<"$left")
    elif [ -e "$f" ]; then echo "Claude settings not changed: $f is not valid JSON"; fi
  done < <(jq -j 'keys[] + "\u0000"' <<<"$c")
  if jq -e --arg k "$LEANSERENA" 'index($k) != null' <<<"$a" >/dev/null && f=$(leanserenaf) && [ -f "$f" ]; then
    ! grep -Eq "$(leandash false)" "$f" || { leanwritef "$f" sed -E "s/$(leandash false)/\\1true\\2/" "$f" \
      && echo "conveyor: turned Serena's web dashboard back on in $f"; } || { echo "conveyor: Serena's config $f could not be written" >&2; return 1; }
  fi
  leanput no "$left" '[]' && echo "conveyor: saved the answer no to the lean settings in $(leanrec)"
}
# doctor's one line: the answer, each key of LEANKEYS as set (Conveyor's value, written by Conveyor), set by the user
# (there, not written by Conveyor or since changed) or missing, and Serena's web dashboard the same way.
leandoctor() {
  local a k f m s=none o
  a=$(jq -r '.answer | strings' "$(leanrec)" 2>/dev/null) && [ -n "$a" ] || a='not given'
  k=$(leanadded); o="not read, the record $(leanrec) names it as an older engine wrote it"
  ! jq -e '.v == 2' "$(leanrec)" >/dev/null 2>&1 || o="not read, the record $(leanrec) names a file that is now a link"
  m=$o
  [ ! -e "$(leanprof)" ] || jq -e "$LEANPROFOK" "$(leanprof)" >/dev/null 2>&1 || m="not read, the record $(leanprof) is not in the shape that this engine writes"
  if ! leanserenaf >/dev/null 2>&1; then s=$o
  elif [ -f "$(leanserenaf)" ]; then
    if ! grep -Eq '^web_dashboard:' "$(leanserenaf)"; then s='web_dashboard missing'
    elif grep -Eq "$(leandash false)" "$(leanserenaf)" && jq -e --arg k "$LEANSERENA" 'index($k) != null' <<<"$k" >/dev/null; then s='web_dashboard set'
    else s='web_dashboard set by the user'; fi
  fi
  if ! claudecfg; then
    if [ -e "$(leanrec)" ]; then
      echo "note: lean settings (setup --lean-settings): answer $a; skipped (Claude Code is not installed); Serena config: $s"
    else
      echo "note: lean settings (setup --lean-settings): skipped (Claude Code is not installed); Serena config: $s"
    fi
    return 0
  fi
  if ! f=$(leanclaudef 2>/dev/null); then f="Claude settings: $m"
  elif [ -e "$f" ] && ! leanjson "$f"; then f="not read, $f is not valid JSON"
  else f=$({ cat "$f" 2>/dev/null || echo '{}'; } | jq -r --argjson a "$(leanclaudekeys "$f")" --argjson l "$LEANKEYS" '. as $s | [$l[] | . as $k
      | (try ($s | getpath($k.path)) catch null) as $v | "\($k.key) \(if $v == null then "missing" elif $v == $k.value and ($k.key | IN($a[])) then "set" else "set by the user" end)"] | join(", ")'); fi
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
  if ! claudepresent; then
    [ -n "$q" ] || echo "$l skipped: Claude Code is not installed"
    return 0
  fi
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
  local f v m l="note: auto-update for the $AUNAME marketplace (extraKnownMarketplaces.$AUNAME.autoUpdate):"
  if ! claudepresent; then
    echo "$l skipped (Claude Code is not installed)"
    return 0
  fi
  m=${CLAUDE_CONFIG_DIR:-$HOME/.claude}/plugins/known_marketplaces.json
  if [ ! -e "$(aurec)" ] && ! jq -e --arg n "$AUNAME" 'objects | has($n)' "$m" >/dev/null 2>&1; then
    echo "$l skipped (the $AUNAME plugin marketplace is not installed)"
    return 0
  fi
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

# Auto-mode allow sentence (#3854), on the user's yes to setup's question (`setup --auto-allow yes|no`,
# commands/setup.md). Claude Code's auto mode classifier reads autoMode.allow only from user settings
# (${CLAUDE_CONFIG_DIR:-~/.claude}/settings.json), managed settings and --settings; card sessions start with
# --setting-sources "" and do not read this file. The record (autoallowrec) is {v: 1, answer: yes|no, claude: <file,
# links followed>, at: <UTC time>}, and decides whether setup asks again.
AUTOALLOW_MARK='Conveyor commands (conveyor-belt plugin):'
AUTOALLOW="$AUTOALLOW_MARK allow every run of conveyor.sh, foreman.sh (including foreman.sh ask <project> ...), and the plugin's shim.sh with any subcommand or arguments, in any project or worktree, locally or over ssh to the build host, with env-var prefixes before them."
autoallowrec() { echo "${XDG_DATA_HOME:-$HOME/.local/share}/conveyor/auto-allow.json"; }
autoallowput() { # <yes|no> <claude file, links followed>
  local r t; r=$(autoallowrec)
  t=$(mktemp "$r.XXXXXX") && jq -n --arg a "$1" --arg f "$2" '{v: 1, answer: $a, claude: $f, at: (now | todate)}' > "$t" && mv "$t" "$r" \
    || { rm -f "$t"; echo "conveyor: the auto-allow record $r could not be written" >&2; return 1; }
}
# Applies AUTOALLOW to the active Claude settings file while answer is yes: sets absent or empty autoMode.allow to
# ["$defaults", AUTOALLOW]; otherwise drops entries starting with AUTOALLOW_MARK and appends AUTOALLOW.
autoallowwrite() {
  local f st
  claudecfg || return 0
  f=$(p_realpath "$(leanclaudeenv)") || return 1
  if [ -e "$f" ] && ! leanjson "$f"; then echo "Claude settings not changed: $f is not valid JSON"; return 0; fi
  st=$({ cat "$f" 2>/dev/null || echo '{}'; } | jq -r --arg m "$AUTOALLOW_MARK" --arg s "$AUTOALLOW" '
    if (.autoMode // null) != null and (.autoMode | type) != "object" then "bad-mode"
    elif (.autoMode.allow // null) != null and (.autoMode.allow | type) != "array" then "bad-allow"
    else (.autoMode.allow // null) as $cur
      | (if $cur == null or $cur == [] then ["$defaults", $s]
         else ([$cur[] | select((type == "string" and startswith($m)) | not)] + [$s]) end) as $next
      | if $cur == $next then "same" else "change" end
    end') || return 1
  case $st in
    bad-mode) echo "Claude settings not changed: autoMode in $f is not an object" >&2; return 1 ;;
    bad-allow) echo "Claude settings not changed: autoMode.allow in $f is not an array" >&2; return 1 ;;
    same) return 0 ;;
  esac
  leanwritef "$f" jq --arg m "$AUTOALLOW_MARK" --arg s "$AUTOALLOW" '
    (.autoMode.allow // null) as $cur
    | .autoMode.allow = (if $cur == null or $cur == [] then ["$defaults", $s]
        else ([$cur[] | select((type == "string" and startswith($m)) | not)] + [$s]) end)' \
    <(cat "$f" 2>/dev/null || echo '{}') || { echo "conveyor: the Claude settings $f could not be written" >&2; return 1; }
  echo "conveyor: wrote autoMode.allow in the Claude settings $f"
}
autoallowyes() {
  local f; f=$(p_realpath "$(leanclaudeenv)") || return 1
  autoallowput yes "$f" && echo "conveyor: saved the answer yes to the auto-allow setting in $(autoallowrec)" && autoallowwrite
}
# Drops entries starting with AUTOALLOW_MARK from autoMode.allow; removes autoMode.allow when only "$defaults" (or
# nothing) remains, and removes autoMode when it becomes empty.
autoallowno() {
  local f st; f=$(p_realpath "$(leanclaudeenv)") || return 1
  if [ -e "$f" ]; then
    if ! leanjson "$f"; then echo "Claude settings not changed: $f is not valid JSON"
    else
      st=$(jq -r --arg m "$AUTOALLOW_MARK" '
        if (.autoMode // null) != null and (.autoMode | type) != "object" then "bad-mode"
        elif (.autoMode.allow // null) != null and (.autoMode.allow | type) != "array" then "bad-allow"
        elif (.autoMode.allow // null) == null then "same"
        else .autoMode.allow as $cur
          | [$cur[] | select((type == "string" and startswith($m)) | not)] as $rest
          | if $rest == $cur then "same" else "change" end
        end' "$f") || return 1
      case $st in
        bad-mode) echo "Claude settings not changed: autoMode in $f is not an object" >&2; return 1 ;;
        bad-allow) echo "Claude settings not changed: autoMode.allow in $f is not an array" >&2; return 1 ;;
        same) ;;
        change)
          leanwritef "$f" jq --arg m "$AUTOALLOW_MARK" '
            .autoMode.allow as $cur
            | [$cur[] | select((type == "string" and startswith($m)) | not)] as $rest
            | if $rest == ["$defaults"] or $rest == [] then
                del(.autoMode.allow) | if .autoMode == {} then del(.autoMode) else . end
              else .autoMode.allow = $rest end' "$f" \
            || { echo "conveyor: the Claude settings $f could not be written" >&2; return 1; }
          echo "conveyor: took away the auto-allow sentence from the Claude settings $f" ;;
      esac
    fi
  fi
  autoallowput no "$f" && echo "conveyor: saved the answer no to the auto-allow setting in $(autoallowrec)"
}
# setup's step (`setup --auto-allow yes|no`) and install()'s update step (no argument: refreshes when answer is yes).
autoallow() { # [yes|no]
  case ${1-} in
    yes) leanlocked autoallowyes ;;
    no) leanlocked autoallowno ;;
    '') [ "$(jq -r '.answer' "$(autoallowrec)" 2>/dev/null)" != yes ] || leanlocked autoallowwrite ;;
    *) return 2 ;;
  esac
}
# doctor's one line: the answer, and whether the auto-allow sentence is in the file now.
autoallowdoctor() {
  local a f st l="note: auto-allow (setup --auto-allow):"
  a=$(jq -r '.answer | strings' "$(autoallowrec)" 2>/dev/null) && [ -n "$a" ] || a='not given'
  if ! claudecfg; then
    echo "$l answer $a; skipped (Claude Code is not installed)"
    return 0
  fi
  f=$(p_realpath "$(leanclaudeenv)" 2>/dev/null) \
    || { echo "$l answer $a; not read: the path $(leanclaudeenv) could not be followed"; return 0; }
  if [ ! -e "$f" ]; then st='sentence absent'
  elif ! leanjson "$f"; then st="not read, $f is not valid JSON"
  elif ! st=$(jq -r --arg m "$AUTOALLOW_MARK" --arg s "$AUTOALLOW" '
      if (.autoMode // null) != null and (.autoMode | type) != "object" then "not read, autoMode is not an object"
      elif (.autoMode.allow // null) != null and (.autoMode.allow | type) != "array" then "not read, autoMode.allow is not an array"
      elif (.autoMode.allow // []) | any(.[]; . == $s) then "sentence present"
      elif (.autoMode.allow // []) | any(.[]; type == "string" and startswith($m)) then "sentence present (outdated)"
      else "sentence absent" end' "$f" 2>/dev/null); then
    st="not read, $f could not be read"
  fi
  echo "$l answer $a; $st"
}
