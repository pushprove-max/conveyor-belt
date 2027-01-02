# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh history diff <card id>` (commands/history.sh): returns one card's unified diff as compact JSON
# `{card, source, files: [{path, added, removed}], diff, truncated, totalBytes, patchSha}`, read-only.
# Priority order: live worktree `$CARDS/<card>`, regular non-symlink kept patch `$ST/kept/<card>/<card>.patch`,
# landed commit `.sha` in `$MAIN`, else `source: "none"`.
CARDDIFF_CAP=262144 # 256 KiB

# Decode <in> as UTF-8 (replacing invalid bytes with U+FFFD) and truncate to at most <cap> UTF-8 bytes on a line
# boundary (UTF-8 boundary if one line exceeds <cap>), writing <out> and printing true|false for truncated.
# Every raw byte encodes to at least one UTF-8 byte, so reading at most <cap> raw bytes always suffices.
carddiff_cut() { # <in file> <out file> <cap> <total raw bytes>
  python3 -IS -c '
import sys
in_path, out_path, cap, total = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4])
with open(in_path, "rb") as f:
    raw = f.read(cap)
data = raw.decode("utf-8", "replace").encode("utf-8")
trunc = total > cap or len(data) > cap
if len(data) > cap:
    data = data[:cap]
if trunc and not data.endswith(b"\n"):
    nl = data.rfind(b"\n")
    if nl >= 0:
        data = data[:nl + 1]
    else:
        while data:
            try:
                data.decode("utf-8")
                break
            except UnicodeDecodeError as e:
                data = data[:e.start]
with open(out_path, "wb") as out:
    out.write(data)
print("true" if trunc else "false")
' "$1" "$2" "$3" "$4"
}

# Read regular non-symlink kept patch `$ST/kept/<card>/<card>.patch` via pylib.nofollow (dir_fd + O_NOFOLLOW |
# O_NONBLOCK from `$ST` down), so a symlink swapped in cannot escape and a FIFO cannot block. Writes full numstat to
# <numstat file> and at most CARDDIFF_CAP raw bytes of the patch to <diff file>, printing "<totalBytes> <patchSha>"
# where patchSha is the full pre-truncation Git blob digest (matching lib/push.sh).
# Exit 0 ok, 3 symlink component, 4 absent or empty regular file, 5 non-regular/FIFO/non-dir, 6 invalid patch.
carddiff_kept() { # <card> <numstat file> <diff file>
  python3 -IS -c '
import os, subprocess, sys
sys.path.insert(0, sys.argv[1])
from pylib import nofollow
cap, st_dir, card, nspath, dpath, main_dir = int(sys.argv[2]), sys.argv[3], sys.argv[4], sys.argv[5], sys.argv[6], sys.argv[7]
fd_p = None
try:
    try:
        with nofollow.directory(st_dir, "kept/" + card) as fd_card:
            fd_p = nofollow.open_regular(fd_card, card + ".patch", single_link=False, label="kept patch")
    except FileNotFoundError:
        sys.exit(4)
    except ValueError as e:
        msg = str(e)
        if msg.endswith(": symlink"):
            sys.exit(3)
        if msg.endswith((": not a directory", ": not a regular file", ": not a regular file (directory)", ": FIFO (not a regular file)")):
            sys.exit(5)
        sys.stderr.write(msg + "\n")
        sys.exit(1)
    total = os.fstat(fd_p).st_size
    if total == 0:
        sys.exit(4)
    os.lseek(fd_p, 0, os.SEEK_SET)
    res = subprocess.run(["git", "--no-optional-locks", "apply", "--numstat", "-z"], stdin=fd_p, capture_output=True)
    if res.returncode != 0:
        sys.stderr.buffer.write(res.stderr)
        sys.exit(6)
    with open(nspath, "wb") as nf:
        nf.write(res.stdout)
    os.lseek(fd_p, 0, os.SEEK_SET)
    hres = subprocess.run(["git", "--no-optional-locks", "-C", main_dir, "hash-object", "--stdin"], stdin=fd_p, capture_output=True, text=True)
    if hres.returncode != 0:
        sys.stderr.write(hres.stderr)
        sys.exit(1)
    patch_sha = hres.stdout.strip()
    os.lseek(fd_p, 0, os.SEEK_SET)
    rem = cap if total > cap else total
    with open(dpath, "wb") as df:
        while rem > 0:
            chunk = os.read(fd_p, min(65536, rem))
            if not chunk:
                break
            df.write(chunk)
            rem -= len(chunk)
    print(f"{total} {patch_sha}")
finally:
    if fd_p is not None:
        os.close(fd_p)
' "${CODE:-$HERE}" "$CARDDIFF_CAP" "$ST" "$1" "$2" "$3" "$MAIN"
}

# Resolve base commit for a clean live worktree: last valid .base in cardlines, regular non-symlink kept .base, else
# merge-base with refs/heads/$BRANCH when present.
carddiff_base() { # <card> <worktree>
  local b=''
  b=$(cardlines "$1" 2>/dev/null | jq -rR --arg c "$1" 'fromjson? | objects | select(.card == $c) | .base | strings | select(test("^[0-9a-f]{7,64}$"))' | tail -n 1) || b=''
  if [ -z "$b" ]; then
    b=$(python3 -IS -c '
import os, re, sys
sys.path.insert(0, sys.argv[1])
from pylib import nofollow
st_dir, card = sys.argv[2], sys.argv[3]
try:
    with nofollow.directory(st_dir, "kept/" + card) as fd_card:
        fd = nofollow.open_regular(fd_card, card + ".base", single_link=False, label="kept base")
        with os.fdopen(fd, "rb") as f:
            raw = f.read(65)
except (FileNotFoundError, ValueError):
    sys.exit(0)
line = raw.splitlines()[0].decode("ascii", "ignore") if raw else ""
if re.fullmatch(r"[0-9a-f]{7,64}", line):
    print(line)
' "${CODE:-$HERE}" "$ST" "$1" 2>/dev/null) || b=''
  fi
  if [ -z "$b" ] && git --no-optional-locks -C "$MAIN" rev-parse -q --verify "refs/heads/$BRANCH^{commit}" >/dev/null 2>&1; then
    b=$(git --no-optional-locks -C "$2" merge-base HEAD "refs/heads/$BRANCH" 2>/dev/null) || b=''
  fi
  [ -n "$b" ] && git --no-optional-locks -C "$2" cat-file -e "${b}^{commit}" 2>/dev/null && printf '%s\n' "$b"
}

# Append untracked file summary to <diff file> and numstat entries to <numstat file> from NUL-delimited <list file>.
carddiff_untracked() { # <worktree> <list file> <diff file> <numstat file>
  local wt=$1 u sz added
  [ -s "$2" ] || return 0
  [ ! -s "$3" ] || printf '\n' >> "$3"
  printf 'Untracked files:\n' >> "$3"
  while IFS= read -r -d '' u; do
    printf -- '- %s\n' "$u" >> "$3"
    added=0
    if [ ! -L "$wt/$u" ] && [ -f "$wt/$u" ] && [ -s "$wt/$u" ]; then
      sz=$(p_stat "$wt/$u") && sz=${sz%% *} || sz=''
      if [[ $sz =~ ^[0-9]+$ ]] && [ "$sz" -le 1048576 ] && LC_ALL=C grep -Iq . "$wt/$u" 2>/dev/null; then
        added=$(awk 'END { print NR + 0 }' "$wt/$u" 2>/dev/null) || added=0
      fi
    fi
    printf '%s\t0\t%s\0' "$added" "$u" >> "$4"
  done < "$2"
}

# Parse NUL-delimited git numstat output and emit compact JSON payload.
carddiff_emit() { # <card> <source> <numstat file> <diff file> <total bytes> <truncated: true|false> <patchSha>
  jq -Rsc '
    split("\u0000")
    | reduce .[] as $rec ({out: [], skip: 0, pend: null};
        if .skip > 0 then
          if .skip == 2 then .skip = 1
          else .out += [{path: $rec, added: .pend.a, removed: .pend.r}] | .skip = 0 | .pend = null end
        elif $rec == "" then .
        else ($rec | split("\t")) as $p
          | if ($p | length) < 3 then .
            else (if $p[0] == "-" then 0 else ($p[0] | tonumber? // 0) end) as $a
              | (if $p[1] == "-" then 0 else ($p[1] | tonumber? // 0) end) as $r
              | ($p[2:] | join("\t")) as $path
              | if $path == "" then .skip = 2 | .pend = {a: $a, r: $r}
                else .out += [{path: $path, added: $a, removed: $r}] end
            end
        end)
    | .out' "$3" > "$3.json" || return 1
  jq -cn --arg card "$1" --arg source "$2" --slurpfile files "$3.json" --rawfile diff "$4" \
    --argjson truncated "$6" --argjson totalBytes "$5" --arg patchSha "$7" \
    '{card: $card, source: $source, files: $files[0], diff: $diff, truncated: $truncated, totalBytes: $totalBytes, patchSha: $patchSha}'
}

# Return 0 if live worktree produced a diff, 1 to fall through, 2 on hard error.
carddiff_worktree() { # <card> <worktree> <diff file> <numstat file> <untracked file>
  local c=$1 wt=$2 base
  [ ! -L "$wt" ] && [ -d "$wt" ] && [ -e "$wt/.git" ] || return 1
  git --no-optional-locks -C "$wt" diff --no-color --no-ext-diff HEAD > "$3" 2>/dev/null \
    || { echo "conveyor: history diff: git diff HEAD failed for $c" >&2; return 2; }
  git --no-optional-locks -C "$wt" ls-files --others --exclude-standard -z > "$5" 2>/dev/null \
    || { echo "conveyor: history diff: git ls-files failed for $c" >&2; return 2; }
  if [ -s "$3" ] || [ -s "$5" ]; then
    git --no-optional-locks -C "$wt" diff --no-color --no-ext-diff --no-renames -z --numstat HEAD > "$4" 2>/dev/null \
      || { echo "conveyor: history diff: git diff --numstat failed for $c" >&2; return 2; }
    carddiff_untracked "$wt" "$5" "$3" "$4" || return 2
    return 0
  fi
  base=$(carddiff_base "$c" "$wt") || return 1
  [ -n "$base" ] || return 1
  git --no-optional-locks -C "$wt" diff --no-color --no-ext-diff "$base..HEAD" > "$3" 2>/dev/null \
    || { echo "conveyor: history diff: git diff $base..HEAD failed for $c" >&2; return 2; }
  [ -s "$3" ] || return 1
  git --no-optional-locks -C "$wt" diff --no-color --no-ext-diff --no-renames -z --numstat "$base..HEAD" > "$4" 2>/dev/null \
    || { echo "conveyor: history diff: git diff --numstat $base..HEAD failed for $c" >&2; return 2; }
}

# `conveyor.sh history diff <card id>`
carddiff() { # <card id>
  local c=${1:-} work src=none total=0 trunc=false sha='' psha='' kout='' krc=0
  [[ $c =~ $CARDIDRE ]] || { echo "conveyor: history diff: invalid card id: $c" >&2; return 2; }
  work=$(mktemp -d "${TMPDIR:-/tmp}/conveyor-diff.XXXXXX") || return 1
  local raw=$work/raw cut=$work/cut ns=$work/ns ut=$work/ut
  : > "$raw"; : > "$ns"; : > "$ut"
  carddiff_worktree "$c" "$CARDS/$c" "$raw" "$ns" "$ut"; krc=$?
  if [ "$krc" = 0 ]; then
    src=worktree
  elif [ "$krc" = 2 ]; then
    rm -rf "$work"; return 1
  else
    kout=$(carddiff_kept "$c" "$ns" "$raw"); krc=$?
    case $krc in
      0) read -r total psha <<<"$kout"; src=kept ;;
      4) total=0 ;;
      3) echo "conveyor: history diff: refusing symlink kept patch: $ST/kept/$c/$c.patch" >&2; rm -rf "$work"; return 1 ;;
      5) echo "conveyor: history diff: refusing non-regular kept patch: $ST/kept/$c/$c.patch" >&2; rm -rf "$work"; return 1 ;;
      6) echo "conveyor: history diff: kept patch is not valid: $ST/kept/$c/$c.patch" >&2; rm -rf "$work"; return 1 ;;
      *) echo "conveyor: history diff: could not read kept patch: $ST/kept/$c/$c.patch" >&2; rm -rf "$work"; return 1 ;;
    esac
  fi
  if [ "$src" = none ]; then
    if ! sha=$(set -o pipefail
      { cardarch "$c" && olds && recs; } 2>/dev/null \
        | jq -rnR --arg c "$c" 'reduce (inputs | fromjson? | objects | select(.card == $c and .step == "landed") | .sha | strings | select(test("^[0-9a-f]{7,64}$"))) as $s (""; $s)' 2>/dev/null); then
      echo "conveyor: history diff: could not read the card records for $c" >&2
      rm -rf "$work"; return 1
    fi
    if [ -n "$sha" ] && git --no-optional-locks -C "$MAIN" cat-file -e "${sha}^{commit}" 2>/dev/null; then
      git --no-optional-locks -C "$MAIN" show --no-color --no-ext-diff --format= --patch "$sha" > "$raw" 2>/dev/null \
        || { echo "conveyor: history diff: git show failed for $sha" >&2; rm -rf "$work"; return 1; }
      git --no-optional-locks -C "$MAIN" show --no-color --no-ext-diff --format= --numstat -z --no-renames "$sha" > "$ns" 2>/dev/null \
        || { echo "conveyor: history diff: git show --numstat failed for $sha" >&2; rm -rf "$work"; return 1; }
      src=landed
    fi
  fi
  if [ "$src" = none ]; then
    rm -rf "$work"
    jq -cn --arg card "$c" '{card: $card, source: "none", files: [], diff: "", truncated: false, totalBytes: 0, patchSha: ""}'
    return 0
  fi
  if [ "$src" != kept ]; then
    total=$(p_stat "$raw") && total=${total%% *} || { echo "conveyor: history diff: could not stat diff" >&2; rm -rf "$work"; return 1; }
    psha=$(git --no-optional-locks -C "$MAIN" hash-object --stdin < "$raw") \
      || { echo "conveyor: history diff: could not hash diff" >&2; rm -rf "$work"; return 1; }
  fi
  trunc=$(carddiff_cut "$raw" "$cut" "$CARDDIFF_CAP" "$total") || { rm -rf "$work"; return 1; }
  carddiff_emit "$c" "$src" "$ns" "$cut" "$total" "$trunc" "$psha"; krc=$?
  rm -rf "$work"
  return "$krc"
}
