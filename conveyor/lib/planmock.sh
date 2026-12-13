# SPDX-License-Identifier: Apache-2.0
PLANMOCKUPS=10           # the mockup versions a plan keeps (planmocksave())

# Keep draining the CLI pipe even if the preview process exits early.
planpreview() {
  . "$HERE/commands/mockup.sh" || { cat; return; }
  PYTHONPATH="$CODE" python3 -S -c "$PYMOD" pylib.planpreview "$1" "$MOCKUP_MAX" || :
  cat
}

# Run numbers are never reused. Check the record after finding each file.
planpreviewclean() {
  local f d n r pid ps
  for f in "$ST"/plans/*/runs/*.preview.{html,json}*; do
    [ -f "$f" ] || continue
    d=${f%/runs/*}
    n=${f##*/}
    n=${n%%.*}
    [[ ${f##*/} =~ ^[0-9]+\.preview\.(html|json)(\.[0-9]+)?$ ]] || continue
    if r=$(jq -ce --argjson n "$n" 'select(.state == "running" and .run == $n)' "$d/plan.json" 2>/dev/null) &&
      jqget "$r" pid pid pstart ps && p_alive "$pid" "$ps"; then continue; fi
    rm -f "$f" || :
  done
}

# Keep all parts of the answer after the last tool call. Earlier progress can itself mention HTML.
planmocktext() {
  jq -Rnrj 'reduce inputs as $line ([];
    ($line | (fromjson? | objects) // {}) as $e |
    if ($e.type == "assistant" and any($e.message.content[]?; .type == "tool_use"))
      or ($e.type == "item.completed" and $e.item.type == "command_execution")
      or $e.type == "tool_use" or ($e.event == "step_update" and $e.step_update.step_type == "tool")
    then [] else . + [$line | '"$TATEXT"'] end)[]' "$1"
}

# <checkout> <run output>: check this attempt alone, before its worktree goes away.
planmockcheck() {
  planmocktext "$2" | python3 -I -S -c 'import itertools, json, pathlib, re, shlex, sys
root = pathlib.Path(sys.argv[1]).resolve()

def inside(name, search=False):
    if not isinstance(name, str) or not name or "\0" in name:
        return False
    try:
        path = (root / name).resolve()
        return (path == root or root in path.parents) and (path.is_file() or search and path.is_dir())
    except (OSError, RuntimeError):
        return False

def shell(cmd):
    # One command line can hold several simple commands (cd dir; sed ... file; rg ...): each is judged, and a path
    # is read from the folder the last cd went to. Bug: only the first word of the whole line was judged, so
    # `cd .claude/dashboard && sed -n 1,9p parts/page.js` counted as no read and the turn was refused.
    try:
        args = shlex.split(cmd)
        if len(args) >= 3 and pathlib.Path(args[0]).name in ("bash", "sh", "zsh") and args[1] in ("-c", "-lc"):
            cmd = args[2]
        lex = shlex.shlex(cmd, posix=True, punctuation_chars=";&|\n")
        lex.whitespace = " \t\r"
        lex.whitespace_split = True
        words = list(lex)
    except ValueError:
        return False
    here = root

    def at(a):
        if not a or a.startswith("/"):
            return a
        return str(here / a) if here is not None else None

    for separator, group in itertools.groupby(words, lambda w: bool(w) and not w.strip(";&|\n")):
        if separator:
            continue
        args = list(group)
        tool = pathlib.Path(args[0]).name
        if tool == "cd":
            dest = at(args[1]) if len(args) == 2 and not args[1].startswith(("-", "~")) else None
            here = pathlib.Path(dest) if inside(dest, True) and pathlib.Path(dest).is_dir() else None
            continue
        if tool in ("rg", "grep") or args[0:2] == ["git", "grep"]:
            if here is not None and len(args) > 1 and not any((a.startswith("/") or ".." in pathlib.Path(a).parts) and not inside(at(a), True) for a in args[1:]):
                return True
        elif tool in ("cat", "head", "tail", "sed", "awk", "nl", "less", "more", "cut", "wc") and any(inside(at(a)) for a in args[1:]):
            return True
    return False

def read(event):
    kind = event.get("type")
    if kind == "item.completed":
        item = event.get("item") or {}
        return item.get("type") == "command_execution" and item.get("exit_code", 0) == 0 and item.get("status") != "failed" and shell(item.get("command") or "")
    if kind == "assistant":
        return any(read(t) for t in event["message"]["content"] if isinstance(t, dict) and t.get("type") == "tool_use")
    if event.get("event") == "step_update":
        step = event["step_update"]
        if step.get("step_type") != "tool" or step.get("state") != "DONE":
            return False
        event = {"name": step["tool_name"], "args": step.get("args")}
    elif kind != "tool_use":
        return False
    part = event.get("part") or event
    if (part.get("state") or {}).get("status") == "error":
        return False
    name = (part.get("tool") or part.get("name") or "").lower()
    data = (part.get("state") or part).get("input") or part.get("args") or {}
    if name in ("read", "view_file", "read_file"):
        return inside(data.get("file_path") or data.get("filePath") or data.get("AbsolutePath") or data.get("Path") or data.get("path"))
    if name in ("grep", "glob", "grep_search", "find_by_name"):
        return inside(data.get("path") or data.get("SearchPath") or ".", True)
    return name in ("bash", "shell", "run_command") and shell(data.get("command") or data.get("CommandLine") or "")

def reads():
    with open(sys.argv[2], "rb") as events:
        for line in events:
            try:
                event = json.loads(line)
                if isinstance(event, dict) and read(event):
                    return True
            except (ValueError, AttributeError, KeyError, TypeError):
                continue
    return False

text = sys.stdin.read()
if not re.search(r"(?:<!doctype html|<html).*</html>", text, re.I | re.S):
    print("[]")  # planfinish reports the missing document
elif not reads():
    print("the mockup turn read no file of the project")
else:
    match = re.match(r"\s*<!--\s*From:\s*((?:(?!-->).)*)-->\s*(?=<!doctype html|<html)", text, re.I | re.S)
    names = [s.strip() for s in match[1].split(",")] if match else []
    paths = list(dict.fromkeys(s for s in names if s != "nearest page" and not s.startswith("/") and inside(s)))
    print(json.dumps(paths) if paths else "the mockup names no file it started from")' "$1" "$2"
}

# <plan folder>: the numbers of its mockup versions (artifacts/mockup/v<n>), lowest first, one a line.
planmockvs() {
  local f
  for f in "$1"/artifacts/mockup/v*; do
    [[ -f $f && ${f##*/} =~ ^v[1-9][0-9]*$ ]] && printf '%s\n' "${f##*/v}"
  done | sort -n
}
# <id> <run> <answer> <usd of the run, JSON> <sources, JSON>: the HTML document of a mockup turn's answer, from its first `<!doctype html` or `<html` (any
# case) to its last `</html>`, saved (prvput(), lib/planreview.sh) as mockup/v<n>, n one more than the plan's highest
# version, and the lowest versions removed past PLANMOCKUPS; then the talk line: the text after the document and
# "[mockup v<n> saved]", with that usd and mockup v<n> (planline()). An artifact of another name (`mockup`, from before the versions) is left as it is. Exit 3,
# with nothing saved, when the answer has no such document. Return 1 for an empty source list or a save error.
# The caller holds the plan's lock.
planmocksave() {
  local d=$PLANS/$1 h=() vs v t k sha
  mapfile -d '' -t h < <(printf '%s' "$3" | python3 -I -S -c 'import re, sys
t = sys.stdin.buffer.read().decode("utf-8", "surrogateescape")
s = re.search(r"<!doctype html|<html", t, re.I)
e = s and re.search(r".*</html>", t[s.start():], re.I | re.S)
if e:
    a, b = s.start(), s.start() + e.end()
    o = t[b:].lstrip()
    sys.stdout.buffer.write((t[a:b] + "\0" + o + "\0").encode("utf-8", "surrogateescape"))') && wait "$!" || return 1
  [ "${#h[@]}" = 2 ] || return 3
  [ -n "$5" ] && [ "$5" != '[]' ] || return 1
  mapfile -t vs < <(planmockvs "$d")
  v=1; [ "${#vs[@]}" = 0 ] || v=$((vs[${#vs[@]} - 1] + 1))
  prvput "$1" mockup "v$v" "${h[0]}" > /dev/null || return 1
  for ((k = 0; k < ${#vs[@]} + 1 - PLANMOCKUPS; k++)); do rm -f "$d/artifacts/mockup/v${vs[k]}" || return 1; done
  t=${h[1]}; [ -z "$t" ] || t+=$'\n\n'
  sha=$(p_sha256 < "$d/artifacts/mockup/v$v") || return 1
  planline "$2" assistant "${t}[mockup v$v saved]" "{\"usd\": $4, \"mockup\": \"v$v\", \"sha256\": \"$sha\", \"from\": $5}" >> "$d/messages.jsonl"
}
