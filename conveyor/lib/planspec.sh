# SPDX-License-Identifier: Apache-2.0
# Spec artifact validation, attachment, update and readback, and a new plan made from a spec (`conveyor.sh plan seed | spec |
# read-spec` and `plan artifact ... spec`). Sourced by lib/planrun.sh.
PLANSPECBYTES=300000 # the largest spec artifact accepted (planspecpy(), planspecread()), so the largest one a prompt gives

# Shared reader and validator for spec artifacts, over the no-follow opener of pylib/nofollow.py.
#   validate <raw> <path|-> <out> <has_n> <name> <has_sp> <sp> <has_ss> <ss>  -> writes exact bytes to <out>; prints meta JSON
#   sha      <id>  <plan folder>                                               -> prints the sha256 of spec.md, nothing with none
#   read     <id>  <plan folder>                                               -> prints {name, sha256, bytes, updatedAt, sourcePath, sourceSessionId, markdown}
#   text     <id>  <plan folder>                                               -> prints the bytes of spec.md, not checked against its record
#   manifest <artifacts folder>                                              -> prints {artifact (spec/<name>), sha256} of each spec, one a line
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

def spec_dir(plan, base="artifacts"):
    # The state folder can be a relative path (stateDir in the host file), and the opener takes only an absolute one.
    return nofollow.directory(os.path.realpath(plan), f"{base}/spec")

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
            size = len(data) + sum(len(x) for x in iter(lambda: sys.stdin.buffer.read(1 << 16), b""))
            die(f"spec is {size} bytes, over the {limit} byte limit; nothing changed")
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
        with spec_dir(plan) as dir_fd:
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
elif mode == "sha":
    pid, plan = sys.argv[4:]
    try:
        with spec_dir(plan) as dir_fd:
            with os.fdopen(nofollow.open_regular(dir_fd, "spec.md", single_link=False, label="spec artifact"), "rb") as f:
                # One byte over the limit is enough: no stored spec is that long, so the hash of a longer file matches none.
                print(hashlib.sha256(f.read(limit + 1)).hexdigest())
    except FileNotFoundError:
        pass  # no spec.md in place: the caller reads the empty output as that
    except (OSError, ValueError) as e:
        die(f"the last change of the spec of plan {pid} is not finished, and its spec cannot be read: {e}. Put the real artifacts/spec/spec.md back")
elif mode == "text":
    pid, plan = sys.argv[4:]
    try:
        with spec_dir(plan) as dir_fd:
            sys.stdout.buffer.write(read_spec(dir_fd, "spec.md", "spec artifact"))
    except (OSError, ValueError) as e:
        die(f"the spec of plan {pid} cannot be read for its title: {e}. Put the real artifacts/spec/spec.md back")
elif mode == "manifest":
    parent, base = os.path.split(sys.argv[4])
    try:
        with spec_dir(parent, base) as dir_fd:
            for name in sorted(os.listdir(dir_fd)):
                if not name.startswith("."):  # a staged write of planspecstore() starts with a dot
                    sha = hashlib.sha256(read_spec(dir_fd, name, "spec artifact")).hexdigest()
                    print(json.dumps({"artifact": f"spec/{name}", "sha256": sha}))
    except (OSError, ValueError) as e:
        die(f"the specs in {parent}/{base}/spec cannot be read: {e}. Put the real files back")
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

# <id>: the sha256 of the spec.md in place while its replacement is not finished, nothing when there is none. Exit 2, with why,
# when it is behind a link or is no regular file. One no-follow open both checks and reads. Bug: a folder swapped for a link
# after a check of its own still gave the hash of a file outside the plan.
planspecsha() { planspecpy sha "$1" "$PLANS/$1"; }

# <id>: end a replacement of spec.md that stopped part way: the record has specWas only while one is not finished. With the new
# bytes in place the review is stale (the bytes can be in place before it is: spec.md changed by hand to the file given) and
# specWas goes; without them the spec before is the record's spec again. The caller holds the plan's lock: planlocked() runs
# this before each command, so .spec is always the last spec stored. Bug: with specWas kept after a finished replacement,
# that spec put back by hand and attached again was "unchanged", and the newer spec's draft and review stayed fresh.
# A link on the way to spec.md is refused with the record as it was. Bug: the hash of a file outside the plan settled it.
planspecsettle() {
  local r=$PLANS/$1/plan.json rev sha
  [ -f "$r" ] || return 0
  rev=$(jq -r 'if has("specWas") then .planRev else empty end' "$r") || return 1
  [ -n "$rev" ] || return 0
  sha=$(planspecsha "$1") || return
  if jq -e --arg sha "$sha" '.spec.sha256 == $sha' "$r" > /dev/null; then
    prvstale "$1" "the spec spec.md changed: planRev $rev" && planwrite "$1" 'del(.specWas)'
  else
    planwrite "$1" 'if .specWas == null then del(.spec) else .spec = .specWas end | del(.specWas)'
  fi
}

# <id> <name> <validated tmp file> <meta json>: store spec bytes, for plan spec and plan artifact, on an idle plan that has
# not started filing. Only spec.md, which read-spec reads, has metadata in the record. The caller holds the plan's lock.
# Byte-identical content leaves batchFresh and review status untouched, and planRev too, unless a new source is given with it:
# that replaces the name and source in the record, one planRev more. spec.md changed by hand since it was stored counts as a change. The new bytes are staged first and
# renamed into place last. So a write that fails before the record is saved changes nothing. One that fails after it leaves
# the old bytes, which planspecsettle() gives their metadata again, and the draft stale (batchStale, in the same write), and
# the same command again finishes the update.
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
    # Bug: the same text sent with a source was "unchanged" and its source was lost, so a later sync had no file to read.
    # Bug: a new source kept planRev, so an update based on the plan as it was before replaced that source with no refusal.
    if [ "$name" = spec.md ] && jq -e --argjson m "$meta" '($m | has("sourcePath") or has("sourceSessionId"))
      and $m != (.spec | del(.sha256, .bytes, .updatedAt))' "$d/plan.json" > /dev/null; then
      plansave "$id" '.spec = ($m + (.spec | {sha256, bytes, updatedAt}))' --argjson m "$meta" \
        || { plandie "the source of the spec of plan $id could not be saved; nothing changed" 1; return; }
      echo "Spec source updated · rev $((rev + 1))"
      return 0
    fi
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

# <id>: the text of its spec.md as it is now, for the title in plan list. Exit 2, with why, when the reader refuses it.
planspectext() { planspecpy text "$1" "$PLANS/$1"; }

# <id>: the path of the plan's spec when it is a regular file with bytes in it, no link and in no linked folder of the plan;
# else nothing, exit 1.
planspecfile() {
  local a=${planlistroot:-$PLANS/$1/artifacts}
  local f=$a/spec/spec.md
  [ ! -L "$a" ] && [ ! -L "${f%/*}" ] && [ ! -L "$f" ] && [ -f "$f" ] && [ -s "$f" ] && printf '%s\n' "$f"
}

# [--title <text>] [--name <filename.md>] [--source-path <path>] [--source-session <id>] [--cli <cli> --model <model>
# --effort <effort>] [--usd <dollars>] [--mockup <file.html>] [--shot <name> <file>]... <spec.md | ->: a new plan of state
# seeded with the spec attached; prints its id. No run starts and no ledger line is written: the first turn is a later
# plan step or plan draft (plango()). Each refusal exits 2 with no plan made.
planseed() {
  local -A o=()
  local -a shots=()
  local tmp meta title='' rc=0
  while [ $# -gt 1 ]; do
    case $1 in
      --title | --name | --source-path | --source-session | --cli | --model | --effort | --usd | --mockup)
        [ $# -ge 3 ] && [ -z "${o[$1]+x}" ] || { plandie "plan seed takes one $1 with a value, then <spec.md> or - at its end; nothing created"; return; }
        o[$1]=$2 ;;
      --shot) [ $# -ge 4 ] || { plandie "plan seed takes --shot with a name and a file, then <spec.md> or - at its end; nothing created"; return; }
        shots+=("$2" "$3"); shift ;;
      *) plandie "plan seed takes --title, --name, --source-path, --source-session, --cli, --model, --effort, --usd, --mockup and --shot, then <spec.md | ->, not $1; nothing created"; return ;;
    esac
    shift 2
  done
  [ $# = 1 ] && [ -n "$1" ] && { [ "$1" = - ] || [[ $1 != -* ]]; } \
    || { plandie "plan seed needs <spec.md> or - at its end; nothing created"; return; }
  [ -z "${o[--title]+x}" ] || title=$(printf '%s' "${o[--title]}" | plannameread) || return 2
  planusdok "${o[--usd]-$PLANUSD0}" || return
  [ -z "${o[--cli]+x}${o[--model]+x}${o[--effort]+x}" ] || planseat "${o[--cli]-}" "${o[--model]-}" "${o[--effort]-}" || return
  tmp=$(mktemp "${TMPDIR:-/tmp}/conveyor-spec.XXXXXX") || return 1
  if meta=$(planspecval "$1" "$tmp" "${o[--name]+1}" "${o[--name]-}" "${o[--source-path]+1}" "${o[--source-path]-}" \
    "${o[--source-session]+1}" "${o[--source-session]-}"); then planseedsave || rc=$?
  else rc=2; fi
  rm -f "$tmp"; return "$rc"
}

# The last part of planseed(), with its locals. The plan is made whole in a hidden folder that no reader lists, by the same
# functions that change a plan, then moved to its id under the index lock. So a refused mockup or screenshot leaves no plan.
planseedsave() (
  local stage sid id why f=${o[--mockup]-}
  planhome || return 1
  umask 077
  stage=$(mktemp -d "$PLANS/.seed.XXXXXXXX") || return 1
  trap 'rm -rf "$stage"' EXIT
  sid=${stage##*/}
  id=$(plannewid) && [[ $id =~ ^[0-9a-f]{12}$ ]] || { plandie "could not get a new plan id; nothing created" 1; return; }
  jq -nc --arg id "$id" --arg title "$title" --arg c "${o[--cli]-}" --arg m "${o[--model]-}" --arg e "${o[--effort]-}" \
    --argjson u "${o[--usd]-$PLANUSD0}" --arg now "$(clock)" \
    '{id: $id, planRev: 0, planusd: $u, state: "seeded", run: 0, pid: null, pstart: null, ground: "pending", created: $now, updated: $now, reason: null}
     + (if $title == "" then {} else {name: $title} end) + (if $c == "" then {} else {cli: $c, model: $m, effort: $e} end)' \
    > "$stage/plan.json" || return 1
  planspecstore "$sid" spec.md "$tmp" "$meta" > /dev/null || return
  if [ -n "${o[--mockup]+x}" ]; then
    declare -F mockupnot > /dev/null || . "$HERE/commands/mockup.sh" '' || return 1
    [[ $f == /* ]] || f=$CALLED/$f
    [[ -f $f && ! -L $f ]] || { plandie "the mockup ${o[--mockup]} must be a regular file and not a link; nothing created"; return; }
    # One byte over the limit is read, so a larger file shows as larger (as mockupput()).
    mkdir -p "$stage/artifacts/mockup" && head -c "$((MOCKUP_MAX + 1))" -- "$f" > "$stage/artifacts/mockup/v1" \
      || { plandie "the mockup ${o[--mockup]} could not be read; nothing created"; return; }
    why=$(mockupnot "$stage/artifacts/mockup/v1") || { plandie "the mockup ${o[--mockup]} $why; nothing created"; return; }
  fi
  while [ ${#shots[@]} -gt 0 ]; do
    planshotchange add "$sid" "${shots[0]}" "${shots[1]}" > /dev/null || return
    shots=("${shots[@]:2}")
  done
  # The new plan starts at revision 1, with no batch that its spec could make stale.
  planmoveshots "$stage" "$PLANS/$id" && planwrite "$sid" '.planRev = 1 | del(.batchStale)' || return 1
  exec {PIX}>>"$PLANS/index.lock" && flock "$PIX" && [ ! -e "$PLANS/$id" ] && [ ! -L "$PLANS/$id" ] && mv "$stage" "$PLANS/$id" \
    || { plandie "the plan's folder could not be made; nothing created" 1; return; }
  echo "$id"
)
