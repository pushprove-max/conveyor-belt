# SPDX-License-Identifier: Apache-2.0
# Sourced by lib/prompts.sh, first, so every shell that sources prompts.sh has these.
# One field of the project pack in main's checkout (lib/pack.sh: checked against the schema first). Read when it is
# used, so a pack a card changed counts from the next use. Only an active push can reuse an unreadable pack's last good settings.
# The file is read at every use; the schema is read once, here, as the shell loads its engine code (SCHEMA_OWN), so a
# card goes on with the schema of the code it runs: an engine run from a checkout has main's files under it, and the
# schema of a newer commit can hold a keyword this code's check does not know. A card that switches to new code
# (switchcode(), lib/card.sh) takes the new schema with it (codediff() loads this file again). Only a check that
# passed is kept, keyed on the exact text of both (PACK_OK), so the same text is not checked again and any other
# text, an older copy put back among them, is. A use in a subshell keeps nothing, so packget sets a variable of the
# shell that calls it rather than printing the value. A bash variable cannot hold a NUL byte, so a file with one is
# refused (JSON never holds one) rather than read short.
PACK=$MAIN/.conveyor/project.json
. "$HERE/lib/pack.sh" || exit 1
. "$HERE/lib/pluginpin.sh" || exit 1
PACK_OK=() PACK_NOTICE=''
# SCHEMA_RD: read's status, 1 for the whole text, 0 for a text cut at a NUL byte; empty when the file could not be read.
SCHEMA_OWN='' SCHEMA_RD=''
{ IFS= read -r -d '' SCHEMA_OWN; SCHEMA_RD=$?; } 2>/dev/null <"$SCHEMA"
# shellcheck disable=SC2034 # NAMED: read by names() (lib/prompts.sh), cleared here when the pack's or the schema's text changes
packok() { # PACK_T is the checked copy. PACK_OK keeps the exact file text.
  local a b raw='' checked errors='' strict=''
  [ -f "$PACK" ] || { packunread "no such file"; return; }
  SCHEMA_T=$SCHEMA_OWN b=$SCHEMA_RD
  [ -n "$b" ] || { echo "conveyor pack: the schema $SCHEMA could not be read when the engine's code was loaded" >&2; return 1; }
  { IFS= read -r -d '' raw; a=$?; } <"$PACK" || { packunread "cannot open file"; return; }
  [ "$b" = 1 ] || { echo "conveyor pack: $SCHEMA holds a NUL byte" >&2; return 1; }
  [ "$a" = 1 ] || { packunread "not readable JSON: it holds a NUL byte"; return; }
  case ${CMD_RUN:-} in check.sh|setup.sh) strict=1 ;; esac
  [ "${#PACK_OK[@]}" = 2 ] && [ "$raw" = "${PACK_OK[0]}" ] && [ "$SCHEMA_T" = "${PACK_OK[1]}" ] \
    && { [ -z "$PACK_NOTICE" ] || [ -z "$strict" ]; } && return 0
  checked=$raw
  if ! errors=$(packcheck "$PACK" "$raw" "$SCHEMA_T" 2>&1); then
    if ! jq -es 'length == 1' <<<"$raw" >/dev/null 2>&1; then
      packunread "${errors#conveyor pack: "$PACK": }"; return
    fi
    if [ -n "$strict" ] || ! checked=$(packtrim "$errors" "$raw"); then
      printf '%s\n' "$errors" >&2; packnewer "$errors" >&2; return 1
    fi
    packcheck "$PACK" "$checked" "$SCHEMA_T" || return 1
  fi
  NAMED='' PACK_OK=() PACK_T=$checked PACK_NOTICE=$errors
  packall || return 1
  PACK_OK=("$raw" "$SCHEMA_T")
}
packunread() {
  echo "conveyor pack: $PACK: $1" >&2
  [ -n "${activepush:-}" ] && [ "${#PACK_OK[@]}" = 2 ] && [ "${PACK_OK[1]}" = "$SCHEMA_OWN" ] || return 1
  echo "conveyor: finishing the push with the last valid pack" >&2
}
# Match diagnostics to actual JSON paths: a model name can itself contain dots.
packtrim() { # <packcheck errors> <text> [proposed schema] [previous pack]
  [[ $1 == *': not a field of the schema' ]] || return 1
  jq -ce --slurpfile newer "${3:-/dev/null}" --slurpfile old "${4:-/dev/null}" \
    --arg prefix "conveyor pack: $PACK: " --rawfile errors <(printf %s "$1") '
    def field: map(if type == "number" then "[\(.)]" else ".\(.)" end) | join("");
    def declared:
      . as $path | reduce $path[:-1][] as $k ($newer[0];
        if ($k | type) == "number" then .items else .properties[$k] // .additionalProperties end)
      | (.properties[$path[-1]] | type) == "object";
    (reduce paths as $p ({}; .[$prefix + ($p | field) + ": not a field of the schema"] += [$p])) as $index
    | ($errors | split("\n") | map($index[.])) as $matches
    | select(all($matches[]; length == 1))
    | ($matches | map(.[0])) as $paths
    | if $old == [] and $newer == [] then delpaths($paths)
      else [$paths[] as $p | select(($old[0] | getpath($p[:-1]) | has($p[-1])) != true
          or ($old[0] | getpath($p)) != getpath($p)) | $p] as $changed
      | select($changed == [] or (($newer | length) == 1 and all($changed[]; declared)))
      | {checked: delpaths($paths), pack: delpaths($changed),
         pending: [$changed[] as $p | {path:$p, value:getpath($p)}]} end' <<<"$2"
}
# The fitted index is private to landone. Keep the deferred values in the same commit as their schema.
packfit() {
  local file=.conveyor/project.json pending=.conveyor/pack-pending.json raw errors split checked prior='[]' blob
  [ "$(git ls-tree "$1" -- "$file" | cut -d' ' -f1)" = 100644 ] || return 1
  raw=$(git show "$1:$file" | jq -Rsej 'if index("\u0000") then error("NUL byte in pack") else . end') || return 1
  errors=$(packcheck "$PACK" "$raw" "$SCHEMA_OWN" 2>&1) && return 0
  local schema=conveyor/schema/pack.schema.json
  split=$(packtrim "$errors" "$raw" <(git cat-file -e "$1:$schema" 2>/dev/null && git show "$1:$schema") <(git show "HEAD:$file")) &&
    checked=$(jq -e '.checked | objects' <<<"$split") &&
    packcheck "$PACK" "$checked" "$SCHEMA_OWN" || { echo "$errors" >&2; return 1; }
  jq -e '.pending == []' <<<"$split" >/dev/null && return 0
  checked=$(jq -e '.pack' <<<"$split") || return 1
  if git cat-file -e "$1:$pending" 2>/dev/null; then
    prior=$(git show "$1:$pending" | jq -ce 'arrays') || return 1
  fi
  blob=$(jq --argjson prior "$prior" '(.pending + $prior) | unique_by(.path)' <<<"$split" | git hash-object -w --stdin) &&
    git update-index --add --cacheinfo "100644,$blob,$pending" || return 1
  if jq -e --slurpfile old <(git show "HEAD:$file") '. == $old[0]' <<<"$checked" >/dev/null; then
    blob=$(git rev-parse "HEAD:$file") || return 1
  else
    blob=$(git hash-object -w --stdin <<<"$checked") || return 1
  fi
  git update-index --cacheinfo "100644,$blob,$file" || return 1
  paths+=("$pending")
}
packapply() { # <pack> <pending fields>
  jq -e --slurpfile q "$2" '
    select(($q | length) == 1 and ($q[0] | type == "array" and length > 0))
    | reduce $q[0][] as $item (.;
        $item.path as $p
        | if ($item | keys) != ["path","value"] or ($p | type != "array" or length == 0)
          or ($p[-1] | type != "string") or (getpath($p[:-1]) | type != "object")
          or (getpath($p[:-1]) | has($p[-1])) and getpath($p) != $item.value
          then error("invalid or conflicting pending pack field \($p)") else setpath($p; $item.value) end)' "$1"
}
# Apply the reviewed values to the committed pack. The landing checks local edits under the records lock.
packfollow() (
  local pending=.conveyor/pack-pending.json file=.conveyor/project.json base updated errors dir wt rc=1
  cd "$MAIN" && base=$(git rev-parse HEAD) || return 1
  [ "$(git ls-tree "$base" -- "$file" "$pending" | cut -d' ' -f1)" = $'100644\n100644' ] || return 1
  updated=$(packapply <(git show "$base:$file") <(git show "$base:$pending")) || return 1
  if ! errors=$(packcheck "$PACK" "$updated" "$SCHEMA_OWN" 2>&1); then
    if packtrim "$errors" "$updated" "$MAIN/conveyor/schema/pack.schema.json" >/dev/null; then return 0; fi
    echo "$errors" >&2; return 1
  fi
  mkdir -p "$CARDS" && dir=$(mktemp -d "$CARDS/pack.XXXXXXXX") || return 1
  wt=$dir/card
  git worktree add -q --detach "$wt" "$base" || { rmdir "$dir"; return 1; }
  if printf '%s\n' "$updated" > "$wt/$file" && git -C "$wt" add -u -- "$file" && git -C "$wt" rm -q "$pending"; then
    landturn pack-follow 0 "$wt" "Apply pending Conveyor pack fields" '{"title":"Apply pending Conveyor pack fields"}'
    rc=$?
  fi
  git worktree remove --force "$wt" && rm -rf "$dir" || return 1
  return "$rc"
)
# The commit the project runs, read as plain JSON, never through this engine's check (a pack for newer Conveyor fails
# that check, and the commit is what names the newer Conveyor), chosen as engine_at() (foreman/lib.sh) chooses: for a
# pack that follows main or the releases, the commit taken (ENGINE); for any other pack, its plugin.commit. Empty for
# a pack with no plugin key (it runs the checkout, so an engine file a `take` left in .git names no commit it runs),
# for one that cannot be read, and when the file read names none.
packruns() {
  local m='' c=''
  pluginpin "$PACK" m c '' '' || return 0
  case $m in
    commit) printf '%s\n' "$c" ;;
    follow) enginecommit "$ENGINE" ;;
  esac
}
packfields() {
  sed -n 's/^conveyor pack: .*: \(\.[^:]*\): not a field of the schema$/\1/p' <<<"$1" | paste -sd, - | sed 's/,/, /g'
}
# The line an engine adds to its check's lines <lines> when they name a pack field its schema does not name: the pack
# may be for newer Conveyor than this one (a service left on an older engine). It names the fields, this engine's
# commit and the commit the project runs (packruns()), which the machine's service should run. Nothing for other
# lines, nor when the project runs this very commit, or names none: the field is then a mistake in the pack.
packnewer() { # <lines>
  local f p
  f=$(packfields "$1")
  [ -n "$f" ] || return 0
  p=$(packruns)
  [ -n "$p" ] && [ "$p" != "$OWN" ] || return 0
  echo "conveyor pack: $PACK: this Conveyor ($([ -n "$OWN" ] && echo "commit $OWN" || echo "the code of $HERE")) does not know $f: the pack is for newer Conveyor, commit $p; run conveyor.sh install-service in $MAIN to start the machine's Conveyor on the project's commit"
}
# Every field the schema names, read from the checked text in one jq run (PACK_V: field to value, as packget gives it),
# so a use of the same text, in this shell or a subshell started after, starts no program for it. A field the schema
# does not name (under additionalProperties), whose read fails (a field under one of another type: checks as an array)
# or whose value holds a NUL (\u0000 in the pack) is read by its own run, as before, failing as it did.
declare -gA PACK_V=()
packall() {
  local x_ i_
  PACK_V=()
  mapfile -d '' -t x_ < <(jq -js '.[0] as $v | .[1] as $s | def fields: (.properties // {}) | to_entries[]
      | .key as $k | select($k | contains(".") | not) | $k, (.value | fields | "\($k).\(.)");
    ($s | fields as $f | try ([('"$GET"')] | first // "") catch empty | select(explode | all(. != 0)) | $f + "\u0000" + . + "\u0000"),
    "end\u0000"' <<<"$PACK_T"$'\n'"$SCHEMA_T") \
    && [ $((${#x_[@]} % 2)) = 1 ] && [ "${x_[-1]}" = end ] || return 1
  for ((i_ = 0; i_ < ${#x_[@]} - 1; i_ += 2)); do PACK_V[${x_[i_]}]=${x_[i_ + 1]}; done
}
# Several fields are read in one jq run (each value ended by a NUL), so a step that needs many starts one program; one
# whose fields are all in PACK_V starts none.
packget() { # <field> <variable> [<field> <variable>]...: sets each variable to its field's value (both texts on jq's input, not as arguments)
  local f_=() v_=() x_=() i_
  while [ $# -ge 2 ]; do f_+=("$1"); v_+=("$2"); shift 2; done
  packok || return 1
  for i_ in "${f_[@]}"; do [[ -v PACK_V[$i_] ]] || break; x_+=("${PACK_V[$i_]}"); done
  [ "${#x_[@]}" = "${#f_[@]}" ] || { x_=(); mapfile -d '' -t x_ < <(jq -js '.[0] as $v | .[1] as $s | $ARGS.positional[] as $f | ([('"$GET"')] | first // "") + "\u0000"' \
      --args "${f_[@]}" <<<"$PACK_T"$'\n'"$SCHEMA_T") && [ "${#x_[@]}" = "${#f_[@]}" ]; } || return 1
  for i_ in "${!v_[@]}"; do printf -v "${v_[i_]}" '%s' "${x_[i_]}"; done
}
# The model prices in force here, a JSON object: the machine's list (the host file's prices, conveyor.sh prices) with the
# pack's over it, and the earlier prices, so a step is priced at those in force when it ran (pylib/hostprices.py
# inforce()). Fails when the pack or the list does not read; the list's why on stderr.
pricesget() { # <variable>
  local pk_ mine_='{}'
  packget prices pk_ 2>/dev/null || return 1
  if [ -e "${HOST:-}" ]; then
    mine_=$(jq -ce 'if (.pricesWas // []) != [] then "merge" else .prices // {} | if type == "object" then . else error("prices is not an object") end end' "$HOST") \
      || { echo "conveyor: the machine's model prices in $HOST could not be read" >&2; return 1; }
  fi
  pk_=${pk_:-"{}"}
  if [ "$mine_" != '"merge"' ] && [ "$pk_" = '{}' ]; then pk_=$mine_
  elif [ "$mine_" != '{}' ]; then
    pk_=$(PYTHONPATH="${CODE:-$HERE}" python3 -S -c "$PYMOD" pylib.hostprices inforce "$HOST" "$MAIN" <<<"$pk_") || return 1
  fi
  printf -v "$1" %s "$pk_"
}
# The pack's lock, held until the file descriptor put in <variable> is closed. Each command that saves the pack
# (packset(), lib/testfiles.sh) or the owner's profile items sent to this host (`auto rulings`, commands/auto.sh) holds
# it for its write, and a review-retry (retryagain(), commands/retry.sh) from its read of them until its card has moved.
packlock() { # <variable>
  local l_
  { exec {l_}>>"${STATE%/*}/pack.lock"; } 2>/dev/null && flock "$l_" && printf -v "$1" %s "$l_"
}

TESTNOTYET='no test ran because the project has no tests yet'
testconfigured() { # <command asking to run tests>
  local tc
  packget test.command tc || return 1
  [ -n "$tc" ] || { echo "conveyor: $1: $TESTNOTYET" >&2; return 2; }
}
