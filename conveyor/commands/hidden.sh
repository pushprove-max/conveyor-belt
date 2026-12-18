# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh hidden put <issue> <path> <file> --says <sentence> | hidden list <issue> | hidden drop <issue> [--false-positive]`
# (docs/commands.md): the store of an issue's hidden test files, test files written apart from the card's builder.
# $HIDDEN/<issue>/hidden.json is {files: [{path, says, sha256}]}: path, the place in the repository the file is put for
# a run; says, one sentence of the behaviour it checks; sha256, of the stored file, which is $HIDDEN/<issue>/files/<path>.
# put is the store's one writer. It runs the file once on the head of main, in a worktree of its own, and stores it
# only when it fails there: a file that passes on main checks nothing the issue changes. Refused, with a reason line,
# exit 1 and nothing stored: a --says text that is empty, over HIDDENSAYS characters or of more than one line; a path
# that is not relative and inside the repository, or has a character outside ASCII; a file that cannot be read or is
# over HIDDENMAX bytes; a path the pack's test patterns do not fit (testpaths(), lib/issues.sh); a path that clashes
# (HIDDENCLASH: the same path with case left out, or a file and a folder of it) with a path on main or with another
# stored path; a sixth file for one issue (HIDDENFILES; a second put of a stored path replaces its file and entry); a
# path through a link in the copy of main (as node_modules); a run on main that gave no result; a file that passes on
# main; a failure that an empty file at the path gives too. list prints each stored file as `<path>: <says>`; drop
# deletes the issue's store. The store's
# writes (put's write, drop) hold the lock $HIDDEN/.lock, so two puts at once cannot pass HIDDENFILES.
. "$HERE/lib/hidden.sh" || exit 1 # HIDDEN, HIDDENFILES, HIDDENSAYS, and the parts the Test step's run shares: hiddenpath(), hiddenlinked(), hiddenone()
HIDDENMAX=$((1024 * 1024)) # the largest file put stores, in bytes (1 MB)
hiddenusage() { echo "usage: conveyor.sh hidden put <issue> <path> <file> --says <sentence> | hidden list <issue> | hidden drop <issue> [--false-positive]" >&2; exit 2; }
hiddenno() { echo "conveyor: hidden put: $1: nothing stored" >&2; return 1; } # <reason>
# The one rule of where a new path can go (jq): an entry {path, file} clashes with the path $p when, with case left out
# (a filesystem that ignores case, as macOS's, takes both as one), they are the same path, or the entry is a file and
# $p is in a folder of that name, or the entry is in a folder named $p. put checks it against main's tree and the
# store; a path with a character outside ASCII is refused before, so ascii_downcase folds each case a filesystem does.
HIDDENCLASH='def clash($p): (.path | ascii_downcase) as $e | ($p | ascii_downcase) as $q
  | $e == $q or (.file and ($q | startswith($e + "/"))) or ($e | startswith($q + "/"));'
# Why <path> cannot be added to an issue's store whose hidden.json is <json>: the issue has HIDDENFILES files and
# <path> is not one of them, or a stored path other than <path> clashes with it (HIDDENCLASH; each is a file under
# files/). Fails when there is room.
hiddenroom() { # <json> <issue> <path>
  jq -er --arg p "$3" --argjson m "$HIDDENFILES" --arg n "$2" "$HIDDENCLASH"' [.files[].path] as $s
    | if (($s | length) >= $m and ((IN($s[]; $p)) | not)) then "issue \($n) has \($m) hidden test files already, the most one issue holds"
      else first($s[] | select(. != $p and ({path: ., file: true} | clash($p))))
        | "\($p) and the stored \(.) clash: they are one path when case is left out, or one is in a folder of the other" // empty end' <<<"$1"
}
# The first path in main's tree at <sha> that clashes with <path> (HIDDENCLASH). Fails when there is none.
hiddenonmain() { # <sha> <path>
  git -C "$MAIN" ls-tree -r -t -z "$1" | jq -Rrse --arg p "$2" "$HIDDENCLASH"' first(split("\u0000")[] | select(. != "")
    | capture("^[0-7]+ (?<t>[a-z]+) [0-9a-f]+\t(?<path>.*)$"; "s") | {path, file: (.t != "tree")} | select(clash($p)) | .path)'
}
# Clears what a failed or stopped write left on <path> in the files folder <files>: put moves a file in before it
# writes hidden.json, so a write of a new path that fails there leaves a file and its folders with no entry (one that
# fails on a stored path leaves its old entry, with the new bytes in its file). Run under the store's
# lock once hiddenroom() has passed, so no stored path is on it (HIDDENCLASH): a file or link at a folder of <path> and
# a folder at <path> are such leftovers. Fails when one cannot be deleted.
hiddenclear() { # <files> <path>
  local q=$1 c parts=(); IFS=/ read -ra parts <<<"$2"
  for c in "${parts[@]::${#parts[@]}-1}"; do q=$q/$c; [ ! -L "$q" ] && { [ ! -e "$q" ] || [ -d "$q" ]; } || rm -f -- "$q" || return; done
  [ -L "$1/$2" ] || [ ! -d "$1/$2" ] || rm -rf -- "${1:?}/$2"
}
# The run of <file> (a copy put has read) as <path> on main's commit <sha>, in a worktree of its own ($CARDS/hiddenrun/,
# removed at the end). Exit 0 when it failed there; 1, printing why, when it passed, gave no result or could not run.
# A failure that an empty file at <path> gives too, with the same output, is the runner's, not the file's (a runner
# that refuses a kind of file it does not know, with no test run, as .conveyor/test-file.sh does with exit 2): a
# second run, of an empty file, tells them apart. The run's exit cannot: a run that failed exits 1 whatever the file's.
hiddenrun() { # <issue> <path> <file> <sha>
  local wt o out hr_rc hr_why hr_out
  wt=$CARDS/hiddenrun/$1.$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n')
  if ! mkdir -p "${wt%/*}" || ! o=$({ git -C "$MAIN" worktree add -q --detach "$wt" "$4" && deps "$wt"; } 2>&1 < /dev/null); then
    tadrop "$wt"; rm -rf "$wt".*; echo "the copy of $BRANCH to run it in could not be made: ${o:0:300}"; return 1
  fi
  if o=$(hiddenlinked "$wt" "$2"); then o="$o is a link in a copy of $BRANCH, to a place outside it, so a file put there is not the copy's own"
  elif ! o=$({ mkdir -p "$(dirname "$wt/$2")" && cp -- "$3" "$wt/$2"; } 2>&1); then o="it could not be put in a copy of $BRANCH: ${o:0:300}"
  elif ! hiddenone "$wt" "$2"; then o="on $BRANCH, $hr_why"
  elif [ "$hr_rc" = 0 ]; then o="it passes on $BRANCH at ${4:0:12}; a hidden test file must fail there, so that it checks what the issue changes"
  else
    out=$hr_out
    if ! : > "$wt/$2"; then o="it could not be emptied in a copy of $BRANCH"
    elif ! hiddenone "$wt" "$2"; then o="an empty file in its place: $hr_why"
    elif [ "$hr_rc" != 0 ] && [ "$hr_out" = "$out" ]; then o="an empty file in its place fails on $BRANCH with the same output, so the failure is the test runner's, not a test's"
    else o=''; fi
  fi
  tadrop "$wt"; rm -rf "$wt".*
  [ -z "$o" ] || { printf '%s\n' "${o:0:400}"; return 1; }
}
hiddenput() { # <issue> <path> <file> --says <sentence>
  [ $# = 5 ] && [ "$4" = --says ] && [[ $1 =~ ^[1-9][0-9]{0,8}$ ]] || hiddenusage
  local n=$1 p=$2 f=$3 says=$5 d=$HIDDEN/$1 sha tmp o j rc nw
  # The libs of a run of one file, as commands/tests.sh sources them for `tests run`; names() for testpaths() too.
  . "$HERE/lib/prompts.sh" && . "$HERE/lib/control.sh" && . "$HERE/lib/testlist.sh" || exit 1
  . "$HERE/lib/slots.sh" && . "$HERE/lib/issues.sh" && . "$HERE/lib/pick.sh" && . "$HERE/lib/session.sh" || exit 1
  . "$HERE/lib/testrun.sh" && . "$HERE/lib/push.sh" && . "$HERE/lib/followups.sh" && . "$HERE/lib/flaky.sh" || exit 1
  . "$HERE/lib/testfiles.sh" && . "$HERE/lib/fulltest.sh" && . "$HERE/lib/testaction.sh" || exit 1
  . "$HERE/lib/run.sh" && . "$HERE/lib/machine.sh" && . "$HERE/lib/install.sh" || exit 1
  names || exit 1
  [ -n "${says//[[:space:]]/}" ] || { hiddenno "the --says text is empty"; return; }
  [ "${#says}" -le "$HIDDENSAYS" ] || { hiddenno "the --says text is ${#says} characters, over $HIDDENSAYS"; return; }
  [[ $says != *$'\n'* ]] || { hiddenno "the --says text is more than one line"; return; }
  hiddenpath "$p" || { hiddenno "$p is not a path inside the repository (relative, of ASCII characters, with no . or .. part)"; return; }
  o=$(printf '%s\n' "$p" | testpaths) || { hiddenno "the pack's test patterns could not be read"; return; }
  [ "$o" = "$p" ] || { hiddenno "$p is outside the pack's test patterns (tests.patterns), so no test run takes it as a test file"; return; }
  sha=$(git -C "$MAIN" rev-parse -q --verify "refs/heads/$BRANCH^{commit}" 2>/dev/null) || { hiddenno "$BRANCH has no commit"; return; }
  if o=$(hiddenonmain "$sha" "$p"); then
    [ "$o" = "$p" ] && o="$p exists" || o="$p clashes with $o, which exists (one path when case is left out, or one is in a folder of the other),"
    hiddenno "$o on $BRANCH at ${sha:0:12}; a hidden test file is a new file"; return
  fi
  if [ -e "$d/hidden.json" ]; then
    j=$(jq -ce 'select(.files | type == "array")' "$d/hidden.json" 2>/dev/null) || { hiddenno "$d/hidden.json could not be read"; return; }
    ! o=$(hiddenroom "$j" "$n" "$p") || { hiddenno "$o"; return; }
  fi
  # conveyor.sh has moved to the main checkout by now: a relative path is of the folder it was called from (CALLED).
  [[ $f == /* ]] || f=$CALLED/$f
  [ -f "$f" ] && [ -r "$f" ] || { hiddenno "$3 is not a file that can be read"; return; }
  # One byte over the limit is read, so a larger file shows as larger without reading all of it. The run and the store
  # take this one copy, so the file stored is the file that failed.
  tmp=$(mktemp) && head -c $((HIDDENMAX + 1)) -- "$f" > "$tmp" || { rm -f "$tmp"; hiddenno "$3 could not be read"; return; }
  o=$(wc -c < "$tmp") o=${o//[[:space:]]/}
  [ "$o" -le "$HIDDENMAX" ] || { rm -f "$tmp"; hiddenno "$3 is larger than $HIDDENMAX bytes (1 MB)"; return; }
  o=$(hiddenrun "$n" "$p" "$tmp" "$sha") || { rm -f "$tmp"; hiddenno "$p: $o"; return; }
  # The write, under the store's lock: the count read again there, the file before the entry that names it.
  mkdir -p "$HIDDEN" && o=$( (
    flock 9 || exit 1
    j='{"files":[]}'
    if [ -e "$d/hidden.json" ]; then j=$(jq -ce 'select(.files | type == "array")' "$d/hidden.json" 2>/dev/null) || { echo "$d/hidden.json could not be read"; exit 1; }; fi
    ! hiddenroom "$j" "$n" "$p" || exit 1
    # The new file is written beside files/, so its name can be no stored path. hiddenroom() and hiddenclear() keep
    # files/<path> a file or nothing: no stored path is in a folder named <path>, with case left out, and no leftover is.
    hiddenclear "$d/files" "$p" && mkdir -p "$(dirname "$d/files/$p")" && nw=$(mktemp "$d/.put.XXXXXX") && cp -- "$tmp" "$nw" && mv -f "$nw" "$d/files/$p" \
      && jq --arg p "$p" --arg s "$says" --arg h "$(p_sha256 < "$tmp")" '.files = [(.files[] | select(.path != $p)), {path: $p, says: $s, sha256: $h}]' <<<"$j" > "$d/hidden.json.new" \
      && mv -f "$d/hidden.json.new" "$d/hidden.json" || { rm -f "${nw:-}" "$d/hidden.json.new"; echo "$d could not be written"; exit 1; }
  ) 9>>"$HIDDEN/.lock" ); rc=$?
  rm -f "$tmp"
  [ "$rc" = 0 ] || { hiddenno "${o:-$HIDDEN/.lock could not be taken}"; return; }
  echo "conveyor: hidden put: $p is stored for issue $n: it fails on $BRANCH at ${sha:0:12}"
}
hiddenlist() { # <issue>
  [ -e "$HIDDEN/$1/hidden.json" ] || { echo "conveyor: issue $1 has no hidden test files"; return 0; }
  jq -r 'if (.files | type) == "array" then .files[] | "\(.path): \(.says)" else error("no files list") end' "$HIDDEN/$1/hidden.json" 2>/dev/null \
    || { echo "conveyor: hidden list: $HIDDEN/$1/hidden.json could not be read" >&2; return 1; }
}
hiddendrop() { # <issue> [--false-positive]
  local n=$1 fp=${2:-}
  [ -e "$HIDDEN/$n" ] || { echo "conveyor: issue $n has no hidden test files; nothing dropped"; return 0; }
  (
    flock 9 || exit 1
    if [ "$fp" = --false-positive ] && [ -e "$HIDDEN/$n/hidden.json" ]; then
      local j
      j=$(jq -ce 'select(type == "object" and (.files | type) == "array") | .files' "$HIDDEN/$n/hidden.json" 2>/dev/null) \
        || { echo "conveyor: hidden drop: $HIDDEN/$n/hidden.json could not be read" >&2; exit 1; }
      hiddenauthormark "$n" "$j" fp || exit 1
    fi
    rm -rf "${HIDDEN:?}/$n"
  ) 9>>"$HIDDEN/.lock" || { echo "conveyor: hidden drop: $HIDDEN/$n could not be deleted" >&2; return 1; }
  echo "conveyor: the hidden test files of issue $n are deleted"
}
case ${2:-} in
  put) hiddenput "${@:3}" ;;
  list) [ $# = 3 ] && [[ $3 =~ ^[1-9][0-9]{0,8}$ ]] || hiddenusage; hiddenlist "$3" ;;
  drop)
    if [ $# = 3 ]; then [[ $3 =~ ^[1-9][0-9]{0,8}$ ]] || hiddenusage; hiddendrop "$3"
    elif [ $# = 4 ] && [ "$4" = --false-positive ]; then [[ $3 =~ ^[1-9][0-9]{0,8}$ ]] || hiddenusage; hiddendrop "$3" --false-positive
    else hiddenusage; fi ;;
  *) hiddenusage ;;
esac
exit
