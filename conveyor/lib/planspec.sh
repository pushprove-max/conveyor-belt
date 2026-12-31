# SPDX-License-Identifier: Apache-2.0
# Spec artifact validation, attachment, update and readback (`conveyor.sh plan spec | read-spec` and `plan artifact ... spec`).
# Sourced by lib/planrun.sh.
PLANSPECBYTES=300000 # the largest spec artifact accepted (planspecpy(), planspecread())

# Shared reader and validator for spec artifacts, over the no-follow opener of pylib/nofollow.py.
#   validate <raw> <path|-> <out> <has_n> <name> <has_sp> <sp> <has_ss> <ss>  -> writes exact bytes to <out>; prints meta JSON
#   read     <id>  <plan folder>                                               -> prints {name, sha256, bytes, updatedAt, sourcePath, sourceSessionId, markdown}
read -r -d '' PLANSPECPY <<'PY' || true
import hashlib, json, os, sys

sys.path.insert(0, sys.argv[1])
from pylib import nofollow

limit = int(sys.argv[2])
mode = sys.argv[3]

def die(msg):
    print(f"conveyor: {msg}", file=sys.stderr)
    sys.exit(2)

def bad_ctrl(s):
    return any(ord(c) < 32 or ord(c) == 127 or c in "\u2028\u2029" for c in s)

def read_spec(dir_fd, name, label):
    # No max_bytes: the opener's refusal does not give the file's size, which the owner needs to cut the spec.
    with os.fdopen(nofollow.open_regular(dir_fd, name, single_link=False, label=label), "rb") as f:
        size = os.fstat(f.fileno()).st_size
        data = f.read(limit + 1)
    size = max(size, len(data))
    if size > limit:
        raise ValueError(f"{label} {name!r} is {size} bytes, over the {limit} byte limit")
    return data

def check_text(data, label, why_suffix):
    if b"\x00" in data:
        die(f"{label} contains a NUL byte{why_suffix}")
    try:
        text = data.decode("utf-8", "strict")
    except UnicodeDecodeError:
        die(f"{label} is not valid UTF-8{why_suffix}")
    if not text.strip():
        die(f"{label} is empty{why_suffix}")
    return text

if mode == "validate":
    raw, path, out_path, has_n, nm, has_sp, sp, has_ss, ss = sys.argv[4:]
    if not has_n:
        nm = "spec.md" if raw == "-" else os.path.basename(raw)
    if not nm or not nm.strip() or len(nm) > 128 or "/" in nm or "\\" in nm or nm in (".", "..") or bad_ctrl(nm):
        die(f'"{nm}" is no valid spec name; nothing changed')
    meta = {"name": nm}
    for flag, has, val in (("--source-path", has_sp, sp), ("--source-session", has_ss, ss)):
        if has:
            if not val or not val.strip() or bad_ctrl(val):
                die(f"{flag} must be non-blank single-line text without control characters; nothing changed")
            meta["sourcePath" if flag == "--source-path" else "sourceSessionId"] = val
    if raw == "-":
        data = sys.stdin.buffer.read(limit + 1)
        if len(data) > limit:
            die(f"spec is over the {limit} byte limit (at least {len(data)} bytes); nothing changed")
    else:
        parent, base = os.path.split(path)
        try:
            data = read_spec(os.open(parent, os.O_RDONLY | os.O_DIRECTORY), base, "spec file")
        except OSError as e:
            die(f"spec file {raw} cannot be read: {e.strerror}; nothing changed")
        except ValueError as e:
            die(f"{e}; nothing changed")
    check_text(data, "spec", "; nothing changed")
    with open(out_path, "wb") as out:
        out.write(data)
    print(json.dumps(meta, ensure_ascii=False))
elif mode == "read":
    pid, plan = sys.argv[4:]
    try:
        with nofollow.directory(plan, "artifacts/spec") as dir_fd:
            data = read_spec(dir_fd, "spec.md", "spec artifact")
    except FileNotFoundError:
        die(f"plan {pid} has no attached spec")
    except (OSError, ValueError) as e:
        die(f"{e}; refusing to read")
    text = check_text(data, "spec artifact", "; refusing to read")
    with open(os.path.join(plan, "plan.json"), encoding="utf-8") as rf:
        rec = json.load(rf)
    sha = hashlib.sha256(data).hexdigest()
    spec = rec.get("spec")
    if spec is None or spec["sha256"] != sha:
        die(f"the spec of plan {pid} does not match its record: spec.md was changed by hand. Run plan spec {pid} with the spec again")
    print(json.dumps({
        "name": spec["name"],
        "sha256": sha,
        "bytes": len(data),
        "updatedAt": spec["updatedAt"],
        "sourcePath": spec.get("sourcePath"),
        "sourceSessionId": spec.get("sourceSessionId"),
        "markdown": text,
    }, ensure_ascii=False))
else:
    die(f"unknown spec mode: {mode}")
PY

planspecpy() {
  python3 -I -S -c "$PLANSPECPY" "${CODE:-$HERE}" "$PLANSPECBYTES" "$@"
}

# <file | -> <out file> <has_name> <name> <has_sp> <sp> <has_ss> <ss>: validate raw spec bytes and the metadata flags
# (each has_ empty when its flag is not given); prints the metadata as JSON.
planspecval() {
  local raw=$1 f=$1 out=$2
  [[ $f == /* || $f == - ]] || f=$CALLED/$f
  shift 2
  planspecpy validate "$raw" "$f" "$out" "$@"
}

# <id>: end a replacement of spec.md that stopped part way: the record has specWas only while one is not finished. With the new
# bytes in place the review is stale (the bytes can be in place before it is: spec.md changed by hand to the file given) and
# specWas goes; without them the spec before is the record's spec again. The caller holds the plan's lock: planlocked() runs
# this before each command, so .spec is always the last spec stored. Bug: with specWas kept after a finished replacement,
# that spec put back by hand and attached again was "unchanged", and the newer spec's draft and review stayed fresh.
planspecsettle() {
  local f=$PLANS/$1/artifacts/spec/spec.md r=$PLANS/$1/plan.json rev sha=''
  [ -f "$r" ] || return 0
  rev=$(jq -r 'if has("specWas") then .planRev else empty end' "$r") || return 1
  [ -n "$rev" ] || return 0
  if [ -f "$f" ] && [ ! -L "$f" ]; then sha=$(p_sha256 < "$f") || return 1; fi
  if jq -e --arg sha "$sha" '.spec.sha256 == $sha' "$r" > /dev/null; then
    prvstale "$1" "the spec spec.md changed: planRev $rev" && planwrite "$1" 'del(.specWas)'
  else
    planwrite "$1" 'if .specWas == null then del(.spec) else .spec = .specWas end | del(.specWas)'
  fi
}

# <id> <name> <validated tmp file> <meta json>: store spec bytes, for plan spec and plan artifact, on an idle plan that has
# not started filing. Only spec.md, which read-spec reads, has metadata in the record. The caller holds the plan's lock.
# Byte-identical content leaves planRev, batchFresh and review status untouched; spec.md changed by hand since it was stored
# counts as a change. The new bytes are staged first and renamed into place last. So a write that fails before the record is
# saved changes nothing. One that fails after it leaves the old bytes, which planspecsettle() gives their metadata again, and
# the draft stale (batchStale, in the same write), and the same command again finishes the update.
planspecstore() {
  local id=$1 name=$2 tmp=$3 meta=$4 d=$PLANS/$1 f t rev sha bytes filt='.batchStale = true' saved old=''
  f=$d/artifacts/spec/$name
  t=$d/artifacts/spec/.$name.$BASHPID
  planidle "$id" || return
  [ ! -e "$d/filing" ] && [ ! -L "$d/filing" ] || { plandie "plan $id has started filing; nothing changed"; return; }
  [ ! -L "$d/artifacts" ] && [ ! -L "$d/artifacts/spec" ] && [ ! -L "$f" ] \
    || { plandie "cannot write spec through a link; nothing changed"; return; }
  [ ! -e "$f" ] || [ -f "$f" ] || { plandie "existing spec $name is not a regular file; nothing changed"; return; }
  sha=$(p_sha256 < "$tmp") && bytes=$(wc -c < "$tmp") && bytes=${bytes//[[:space:]]/} \
    && rev=$(jq -r '.planRev' "$d/plan.json") && saved=$(jq -r '.spec.sha256 // ""' "$d/plan.json") || return 1
  [ ! -f "$f" ] || old=$(p_sha256 < "$f") || return 1
  if [ "$name" = spec.md ]; then
    filt+=' | .specWas = .spec | .spec = ($m + {sha256: $sha, bytes: $bytes, updatedAt: $now})'
  else saved=$sha; fi
  if [ "$old" = "$sha" ] && [ "$saved" = "$sha" ]; then
    echo "Spec unchanged · rev $rev"
    return 0
  fi
  # A settle that fails here too is run again by the next command (planlocked()).
  mkdir -p "$d/artifacts/spec" && cp "$tmp" "$t" \
    && plansave "$id" "$filt" --argjson m "$meta" --arg sha "$sha" --argjson bytes "$bytes" \
    && rev=$(jq -r '.planRev' "$d/plan.json") \
    && prvstale "$id" "the spec $name changed: planRev $rev" \
    && mv -f "$t" "$f" && planspecsettle "$id" \
    || { rm -f "$t"; planspecsettle "$id"; plandie "the spec $name of plan $id could not be saved. Run the same command again, with the planRev that plan list gives" 1; return; }
  echo "Spec updated · rev $rev"
}

# <id> [--rev <planRev>] [--name <filename.md>] [--source-path <path>] [--source-session <id>] <spec.md | ->
planspecset() {
  local id=$1 rev='' has_rev='' has_n='' nm='' has_sp='' sp='' has_ss='' ss='' tmp meta rc=0
  shift
  while [ $# -gt 1 ]; do
    case $1 in
      --rev) [ $# -ge 3 ] && [ -z "$has_rev" ] && [[ $2 =~ ^(0|[1-9][0-9]{0,8})$ ]] \
        || { plandie "plan spec takes one --rev <planRev>; nothing changed"; return; }; has_rev=1 rev=$2 ;;
      --name) [ $# -ge 3 ] && [ -z "$has_n" ] || { plandie "plan spec takes one --name <filename.md>; nothing changed"; return; }; has_n=1 nm=$2 ;;
      --source-path) [ $# -ge 3 ] && [ -z "$has_sp" ] || { plandie "plan spec takes one --source-path <path>; nothing changed"; return; }; has_sp=1 sp=$2 ;;
      --source-session) [ $# -ge 3 ] && [ -z "$has_ss" ] || { plandie "plan spec takes one --source-session <id>; nothing changed"; return; }; has_ss=1 ss=$2 ;;
      *) plandie "plan spec takes <id> [--rev <planRev>] [--name <filename.md>] [--source-path <path>] [--source-session <id>] <spec.md | ->, not: $*; nothing changed"; return ;;
    esac
    shift 2
  done
  [ $# = 1 ] && [ -n "$1" ] && { [ "$1" = - ] || [[ $1 != -* ]]; } \
    || { plandie "plan spec needs <spec.md> or - at its end; nothing changed"; return; }
  tmp=$(mktemp "${TMPDIR:-/tmp}/conveyor-spec.XXXXXX") || return 1
  meta=$(planspecval "$1" "$tmp" "$has_n" "$nm" "$has_sp" "$sp" "$has_ss" "$ss") || { rm -f "$tmp"; return 2; }
  planlocked "$id" planat "$id" "$rev" planspecstore "$id" spec.md "$tmp" "$meta"|| rc=$?
  rm -f "$tmp"; return "$rc"
}

# <id>: return JSON {name, sha256, bytes, updatedAt, sourcePath, sourceSessionId, markdown} for artifacts/spec/spec.md.
planspecread() { planspecpy read "$1" "$PLANS/$1"; }
