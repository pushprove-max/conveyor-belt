# SPDX-License-Identifier: Apache-2.0
# One test slot's Zygote (tests/lib.sh zyg_up() starts it, once a run for each slot a case runs on), started as
#   bash -c '. "$0"' <this file> <sock> <owner pid> <ready file> <engine folder> <room>
# in a bash that has loaded the builtins (tools/sh-accel/load.sh, through BASH_ENV), in a process group of its own and
# pinned to the slot's core, as the worker that starts it is. It is sourced, not run as a script: bash then holds no
# descriptor of this file, whose read offset each fork would share. It makes itself the subreaper of what it starts,
# once; starts the slot's state daemon (pylib.state --daemon on <sock>.stdb, its pid in <sock>.stdb.pid); preloads the
# engine's library functions once (read-only in $ZYG_PRELOAD_DIR when set, built once under lock in a private folder
# and renamed into place; else per-slot at <sock>.preload; symlinked at <sock>.preload when shared)
# so fx_in and loop forks skip reading unchanged function-only
# libraries and function bodies; writes 0 to <ready file> once it listens
# (anything else: it did not start, and its error output says why); and serves zygote_call on <sock>
# (tools/sh-accel/conveyor_builtins.c) until <owner pid>, the runner, has ended. <room> is room alone: a fork shows its
# caller's command line in the space this shell's own takes.
# Each call runs in a fork, from the line after zygote_serve on: with each variable this shell exported unset, no trap,
# a new $RANDOM and SECONDS, it keeps the preloaded functions for `# zyg:fx` and `# zyg:loop` calls (unsetting them for
# other calls so `declare -F` matches a fresh bash), sources the call's file (ZYG_REQ) and exits with what that
# returns. A fork is a copy: nothing a call sets reaches this shell or the next call.
zy_s=$1 zy_o=$2 zy_r=$3 zy_e=$4 zy_pd=${ZYG_PRELOAD_DIR:-}
zy_pd=${zy_pd%/}
unset ZYG_PRELOAD_DIR
{ type zygote_serve > /dev/null 2>&1 && subreaper; } \
  || { echo "zygote: the builtins are not loaded, or this shell could not be made the subreaper" >&2; echo 1 > "$zy_r"; exit 1; }
# The daemon's first line says it listens. Its pipe stays open: a daemon that writes to its stdout later is not ended
# by a closed pipe. A fork does not hold it (zygote_call closes each descriptor that is not the caller's).
# It runs in the engine folder: -m puts the folder it runs in first on the path, so a pylib/ elsewhere is never run.
exec {zy_d}< <(cd "$zy_e" && PYTHONPATH="$zy_e" exec python3 -S -m pylib.state --daemon "$zy_s.stdb")
zy_p=$!
# Its pid, for the CPU time of each case (tests/zygcall.sh zyg_ticks).
{ read -r -u "$zy_d" zy_v && [ "$zy_v" = ready ] && echo "$zy_p" > "$zy_s.stdb.pid"; } \
  || { echo "zygote: the state daemon did not start" >&2; echo 1 > "$zy_r"; exit 1; }

# Preload the engine's library functions once before zygote_serve. Pure function-only libraries are skipped completely
# in forks; mixed libraries run only their top-level code in each fork so paths.sh, records.sh and control.sh see the
# fork's CONVEYOR_MAIN, HOME, XDG_CONFIG_HOME and pack. Files whose functions reference BASH_SOURCE are sourced from
# $zy_e/lib during preload so BASH_SOURCE[0] keeps its real path; files the splitter cannot split cleanly or whose
# stripped top-level code fails `bash -n` fall back to symlinks (loaded in full in each fork).
# In shared mode ($zy_pd non-empty), the first slot builds the split in a private folder under lock, marks it read-only
# and renames it into place; other slots wait on the lock and load it read-only with their own temp folder and Git repo.
zy_preload_src='' zy_preload_dir='' zy_pf=()
zy_preload_ok() { # <dir>
  [ -d "$1" ] && [ -d "$1/lib" ] && [ -d "$1/commands" ] \
    && [ -s "$1/all-fns.sh" ] && [ -s "$1/run-top.sh" ] && [ -f "$1/bs-files" ] && [ -s "$1/fns" ]
}
zy_preload_rm() { # <dir or symlink>
  [ -e "$1" ] || [ -L "$1" ] || return 0
  if [ -L "$1" ]; then rm -f "$1"
  else find "$1" -type d -exec chmod u+w {} + 2>/dev/null || :; rm -rf "$1"; fi
}
zy_preload_split() { # <build dir> <final dir>
  python3 -S - "$zy_e" "$1" "$2" "${BASH_SOURCE[0]%/*}/zygcall.sh" <<'PY'
import os, re, shlex, subprocess, sys

src, pd, final_pd, zygcall = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
lib_dir = os.path.join(src, "lib")
pd_lib = os.path.join(pd, "lib")
final_lib = os.path.join(final_pd, "lib")

# Symlink entries of src other than lib, commands and conveyor.sh (each handled separately) and non-.sh files of src/lib.
for entry in os.listdir(src):
    if entry in ("lib", "commands", "conveyor.sh"):
        continue
    dst = os.path.join(pd, entry)
    if not os.path.lexists(dst):
        os.symlink(os.path.join(src, entry), dst)
for entry in os.listdir(lib_dir):
    if not entry.endswith(".sh"):
        dst = os.path.join(pd_lib, entry)
        if not os.path.lexists(dst):
            os.symlink(os.path.join(lib_dir, entry), dst)

texts = {}
def read_lib(name):
    if name not in texts:
        try:
            with open(os.path.join(lib_dir, name)) as fh:
                texts[name] = fh.read()
        except OSError:
            texts[name] = None
    return texts[name]

# Scan only top-level code (not function bodies) so lazily-sourced dependencies like requires.sh are not preloaded.
def find_sourced(text):
    res = []
    for m in re.finditer(r'(?:^|\n|&&|\|\||;|\{)[ \t]*\.[ \t]+"?\$(?:HERE|CODE|\{BASH_SOURCE\[0\]%/\*\})/([^"\s;&|)]+)"?', text):
        rel = m.group(1)
        if "$" in rel:
            continue
        if rel.startswith("lib/"):
            dep = rel[4:]
        elif "/" not in rel:
            dep = rel
        else:
            continue
        if dep.endswith(".sh") and os.path.isfile(os.path.join(lib_dir, dep)):
            res.append(dep)
    return res

def run_sh_libs():
    out = []
    with open(os.path.join(src, "commands", "run.sh")) as fh:
        for line in fh:
            m = re.match(r'^\. "\$HERE/lib/([^"]+)"', line)
            if m and os.path.isfile(os.path.join(lib_dir, m.group(1))):
                out.append(m.group(1))
    return out

def match_heredoc(line, j):
    m = len(line)
    k = j + 2
    strip_tabs = False
    if k < m and line[k] == "-":
        strip_tabs = True
        k += 1
    while k < m and line[k] in " \t":
        k += 1
    delim = []
    while k < m and line[k] not in " \t\r\n;&|()<>":
        if line[k] in "'\"":
            q = line[k]
            k += 1
            while k < m and line[k] != q:
                delim.append(line[k])
                k += 1
            if k < m:
                k += 1
        elif line[k] == "\\" and k + 1 < m:
            delim.append(line[k + 1])
            k += 2
        else:
            delim.append(line[k])
            k += 1
    return "".join(delim), strip_tabs, k

def scan_state(line, st, depth=None):
    # mode stack entries: 'sq', 'dq', 'sub' (for $(...)), 'par' (nested parens inside $(...))
    stack, pending = st
    j = 0
    m = len(line)
    while j < m:
        ch = line[j]
        top = stack[-1] if stack else ""
        if top == "asq":
            if ch == "\\" and j + 1 < m:
                j += 2
                continue
            if ch == "'":
                stack.pop()
            j += 1
            continue
        if top == "sq":
            if ch == "'":
                stack.pop()
            j += 1
            continue
        if top == "dq":
            if ch == "\\" and j + 1 < m:
                j += 2
                continue
            if ch == '"':
                stack.pop()
                j += 1
                continue
            if ch == "$" and j + 1 < m and line[j + 1] == "(":
                stack.append("sub")
                j += 2
                continue
            j += 1
            continue
        if ch == "\\" and j + 1 < m:
            j += 2
            continue
        if ch == "$" and j + 1 < m and line[j + 1] == "'":
            stack.append("asq")
            j += 2
            continue
        if ch == "'":
            stack.append("sq")
            j += 1
            continue
        if ch == '"':
            stack.append("dq")
            j += 1
            continue
        if ch == "$" and j + 1 < m and line[j + 1] == "(":
            stack.append("sub")
            j += 2
            continue
        if top == "sub":
            if ch == "(":
                stack.append("par")
                j += 1
                continue
            if ch == ")":
                stack.pop()
                j += 1
                continue
        elif top == "par":
            if ch == "(":
                stack.append("par")
                j += 1
                continue
            if ch == ")":
                stack.pop()
                j += 1
                continue
        if ch == "#":
            if j == 0 or line[j - 1] in " \t;&|()":
                break
            j += 1
            continue
        if ch == "<" and j + 1 < m and line[j + 1] == "<":
            if j + 2 < m and line[j + 2] == "<":
                j += 3
                continue
            d, strip_t, k = match_heredoc(line, j)
            if d:
                pending.append((d, strip_t))
            j = k
            continue
        if depth is not None and not stack:
            if ch == "{":
                depth += 1
            elif ch == "}":
                depth -= 1
        j += 1
    if depth is None:
        return (stack, pending)
    return (stack, pending), depth

def match_fn(line):
    m = re.match(r'^function[ \t]+([A-Za-z_][A-Za-z0-9_]*)(?:[ \t]*\(\))?[ \t]*([{(])', line)
    if m:
        return m.group(1), m.group(2)
    m = re.match(r'^([A-Za-z_][A-Za-z0-9_]*)[ \t]*\(\)[ \t]*([{(])', line)
    if m:
        return m.group(1), m.group(2)
    return None, None

def one_line_closed(line, opener, closer):
    rest = line.rstrip("\r\n")
    if opener == "{":
        return bool(re.search(r'[;&][ \t]*\}([ \t]*[0-9]*>+[ \t]*[^ \t;&|#]+)*[ \t]*(#.*)?$', rest))
    return bool(re.search(r'\)[ \t]*([0-9]*>+[ \t]*[^ \t;&|#]+)*[ \t]*(#.*)?$', rest)) and not re.search(r'\(\)[ \t]*\([ \t]*(#.*)?$', rest)

def split_bash(text):
    lines = text.splitlines(keepends=True)
    n = len(lines)
    i = 0
    funcs = []
    top = []
    seen = set()
    while i < n:
        line = lines[i]
        name, opener = match_fn(line)
        if name is None:
            top.append(line)
            st = scan_state(line, ([], []))
            i += 1
            while i < n and (st[0] or st[1]):
                ln = lines[i]
                top.append(ln)
                if st[1] and not st[0]:
                    d, strip_t = st[1][0]
                    if (ln.lstrip("\t") if strip_t else ln).rstrip("\r\n") == d:
                        st[1].pop(0)
                    i += 1
                    continue
                st = scan_state(ln, st)
                i += 1
            continue
        if name in seen:
            return None, None, False
        seen.add(name)
        closer = "}" if opener == "{" else ")"
        body = [line]
        if opener == "{":
            st, depth = scan_state(line, ([], []), 0)
            i += 1
            closed = (not st[0] and not st[1] and depth == 0)
            while i < n and not closed:
                ln = lines[i]
                body.append(ln)
                if st[1] and not st[0]:
                    d, strip_t = st[1][0]
                    if (ln.lstrip("\t") if strip_t else ln).rstrip("\r\n") == d:
                        st[1].pop(0)
                    i += 1
                    continue
                if not st[0] and ln.startswith(closer):
                    closed = True
                    i += 1
                    break
                st, depth = scan_state(ln, st, depth)
                i += 1
                if not st[0] and not st[1] and depth == 0 and one_line_closed(ln, opener, closer):
                    closed = True
                    break
        else:
            st = scan_state(line, ([], []))
            i += 1
            closed = (not st[0] and not st[1] and one_line_closed(line, opener, closer))
            while i < n and not closed:
                ln = lines[i]
                body.append(ln)
                if st[1] and not st[0]:
                    d, strip_t = st[1][0]
                    if (ln.lstrip("\t") if strip_t else ln).rstrip("\r\n") == d:
                        st[1].pop(0)
                    i += 1
                    continue
                if not st[0] and ln.startswith(closer):
                    closed = True
                    i += 1
                    break
                st = scan_state(ln, st)
                i += 1
        if not closed:
            return None, None, False
        funcs.append((name, "".join(body)))
    return funcs, "".join(top), True

run_libs = run_sh_libs()
roots = [x for x in ("portable.sh", "nofsmonitor.sh", "paths.sh", "records.sh") if os.path.isfile(os.path.join(lib_dir, x))]
roots.extend(run_libs)
reachable = []
seen_r = set()
parsed = {}
unsplit = set()
fn_only = set()
bs_files = []
q = list(roots)
while q:
    name = q.pop(0)
    if name in seen_r:
        continue
    seen_r.add(name)
    reachable.append(name)
    txt = read_lib(name)
    if txt is None:
        unsplit.add(name)
        continue
    funcs, top, ok = split_bash(txt)
    if not ok:
        unsplit.add(name)
        continue
    parsed[name] = (funcs, top)
    exec_lines = [l for l in top.splitlines() if l.strip() and not l.lstrip().startswith("#")]
    if not exec_lines:
        fn_only.add(name)
    for dep in find_sourced(top):
        if dep not in seen_r:
            q.append(dep)

# Symlink any lib/*.sh not reachable (e.g. pack.sh called via bash "$SLOT_LIB/pack.sh", or lazy libs like requires.sh).
for entry in os.listdir(lib_dir):
    if entry.endswith(".sh") and entry not in seen_r:
        dst = os.path.join(pd_lib, entry)
        if not os.path.lexists(dst):
            os.symlink(os.path.join(lib_dir, entry), dst)

# Rewrite top-level source lines: skip fn_only libs, strip declare -F guards on mixed libs so their top-level code runs.
decl_src_re = re.compile(
    r'(\bdeclare\s+-F\s+[A-Za-z_][A-Za-z0-9_]*\s*(?:>\s*/dev/null(?:\s+2>&1)?|&>/dev/null)?\s*\|\|\s*)(\.\s+"?(?:\$HERE|\$CODE|\$\{BASH_SOURCE\[0\]%/\*\})/(?:lib/)?([A-Za-z0-9_.-]+\.sh)"?)'
)
plain_src_re = re.compile(
    r'(^|[;&|]\s*|\|\|\s*|&&\s*)(\.\s+"?(?:\$HERE|\$CODE|\$\{BASH_SOURCE\[0\]%/\*\})/(?:lib/)?([A-Za-z0-9_.-]+\.sh)"?)'
)

def repl_decl(m):
    tgt = m.group(3)
    if tgt in fn_only:
        return ":"
    if tgt in seen_r:
        return f". {shlex.quote(os.path.join(final_lib, tgt))}"
    return m.group(2)

def rewrite_top(name, top):
    out = []
    key = name.replace("'", "")
    for line in top.splitlines(keepends=True):
        s = line.lstrip()
        if not s or s.startswith("#"):
            continue
        if decl_src_re.search(line):
            line = decl_src_re.sub(repl_decl, line)
        if plain_src_re.search(line) and line[0] not in " \t":
            def repl_plain(m):
                tgt = m.group(3)
                if tgt in fn_only:
                    return m.group(1) + ":"
                if tgt in seen_r:
                    return f"{m.group(1)}. {shlex.quote(os.path.join(final_lib, tgt))}"
                return m.group(0)
            line = plain_src_re.sub(repl_plain, line)
        out.append(line)
    body = "".join(out)
    if not body.strip():
        return ""
    if name in ("portable.sh", "nofsmonitor.sh", "paths.sh", "records.sh"):
        return body
    return f"[[ ${{_zt[{shlex.quote(key)}]:-}} ]] && return 0\n_zt[{shlex.quote(key)}]=1\n" + body

to_check = []
for name in reachable:
    dst = os.path.join(pd_lib, name)
    if name in unsplit:
        os.symlink(os.path.join(lib_dir, name), dst)
        continue
    funcs, top = parsed[name]
    if name in fn_only:
        with open(dst, "w") as out:
            out.write("")
        continue
    rewritten = rewrite_top(name, top)
    if not rewritten.strip():
        fn_only.add(name)
        with open(dst, "w") as out:
            out.write("")
        continue
    with open(dst, "w") as out:
        out.write(rewritten)
    to_check.append((name, dst))

if to_check:
    chk = subprocess.run(
        ["bash", "-c", 'for f in "$@"; do bash -n "$f" 2>/dev/null || printf "%s\\n" "$f"; done', "_"] + [d for _, d in to_check],
        stdout=subprocess.PIPE, text=True
    )
    bad_dsts = set(chk.stdout.splitlines())
    for name, dst in to_check:
        if dst in bad_dsts:
            os.unlink(dst)
            os.symlink(os.path.join(lib_dir, name), dst)
            unsplit.add(name)

# Files without BASH_SOURCE inside any function go into all-fns.sh (1 open total per file);
# files with BASH_SOURCE inside any function are sourced directly from src/lib during preload.
all_fns_chunks = []
for name in reachable:
    if name in unsplit:
        continue
    funcs, _ = parsed[name]
    if any("BASH_SOURCE" in b for _, b in funcs):
        bs_files.append(name)
    else:
        for _, b in funcs:
            all_fns_chunks.append(b if b.endswith("\n") else b + "\n")

with open(os.path.join(pd, "all-fns.sh"), "w") as out:
    out.write("".join(all_fns_chunks))

# Extract git() and envof() from conveyor.sh so preloaded forks reuse the engine's own definitions without copying them.
c_envof = ""
with open(os.path.join(src, "conveyor.sh")) as fh:
    c_text = fh.read()
c_funcs, _, c_ok = split_bash(c_text)
if not c_ok:
    raise SystemExit("conveyor.sh could not be split")
for fn_name, body in c_funcs:
    if fn_name == "git":
        with open(os.path.join(pd, "all-fns.sh"), "a") as out:
            out.write(body if body.endswith("\n") else body + "\n")
    elif fn_name == "envof":
        c_envof = body if body.endswith("\n") else body + "\n"
if not c_envof:
    raise SystemExit("envof() not found in conveyor.sh")

# Rewrite conveyor.sh and the Zygote-safe command scripts into pd so `loop` calls keep preloaded functions too.
src_lib_re = re.compile(r'(^|[;&| \t{])(\.[ \t]+"?\$HERE/lib/([A-Za-z0-9_.-]+\.sh)"?)')
cmd_dir = os.path.join(src, "commands")
pd_cmd = os.path.join(pd, "commands")
final_cmd = os.path.join(final_pd, "commands")
os.makedirs(pd_cmd, exist_ok=True)
# Derive loop_cmds from ZYG_LOOP (tests/zygcall.sh) and the cmd table in conveyor.sh, plus snapshot-inputs.sh.
with open(zygcall) as fh:
    zy_m = re.search(r"^ZYG_LOOP='([^']*)'\s*$", fh.read(), re.M)
if not zy_m:
    raise SystemExit(f"ZYG_LOOP not found in {zygcall}")
cmd_map = {}
for m in re.finditer(r"^cmd\s+(\S+)\s+(\S+)\s", c_text, re.M):
    cmd_map[m.group(1)] = m.group(2)
loop_cmds = set()
for name in zy_m.group(1).split():
    if name not in cmd_map:
        raise SystemExit(f"ZYG_LOOP command {name!r} not found in conveyor.sh")
    loop_cmds.add(cmd_map[name])
if "snapshot.sh" in loop_cmds:
    snap_path = os.path.join(cmd_dir, "snapshot.sh")
    if os.path.isfile(snap_path):
        with open(snap_path) as fh:
            if '. "$HERE/commands/snapshot-inputs.sh"' in fh.read():
                loop_cmds.add("snapshot-inputs.sh")

def rewrite_cmd_lines(text, is_snapshot=False):
    out = []
    for line in text.splitlines(keepends=True):
        s = line.lstrip()
        if not s or s.startswith("#"):
            out.append(line)
            continue
        if decl_src_re.search(line):
            line = decl_src_re.sub(repl_decl, line)
        def repl_lib(m):
            tgt = m.group(3)
            if tgt in fn_only:
                return m.group(1) + ":"
            return f"{m.group(1)}. {shlex.quote(os.path.join(final_lib, tgt))}"
        line = src_lib_re.sub(repl_lib, line)
        if is_snapshot:
            line = line.replace(
                '. "$HERE/commands/snapshot-inputs.sh"',
                f'. {shlex.quote(os.path.join(final_cmd, "snapshot-inputs.sh"))}',
            )
            line = line.replace(
                '. "$HERE/lib/$l.sh"',
                f'. {shlex.quote(final_lib)}/"$l.sh"',
            )
        out.append(line)
    return "".join(out)

cmd_checks = []
for entry in os.listdir(cmd_dir):
    src_e = os.path.join(cmd_dir, entry)
    dst_e = os.path.join(pd_cmd, entry)
    if entry not in loop_cmds or not os.path.isfile(src_e):
        if not os.path.lexists(dst_e):
            os.symlink(src_e, dst_e)
        continue
    with open(src_e) as fh:
        rew = rewrite_cmd_lines(fh.read(), is_snapshot=(entry == "snapshot.sh"))
    if entry == "run.sh":
        rew = rew.replace('\nrun "${2:-}"', '\nunset _zt\nrun "${2:-}"')
    with open(dst_e, "w") as out:
        out.write(rew)
    cmd_checks.append((dst_e, src_e))

# Build pd/conveyor.sh: keeps HERE pointing at src, initializes _zt, routes lib/ and ZYG_LOOP command sources through pd.
c_out = []
here_re = re.compile(r'^HERE=\.; \[\[ \$\{BASH_SOURCE\[0\]\} != \*/\* \]\] \|\| HERE=\$\{BASH_SOURCE\[0\]%/\*\}; HERE=\$\(cd "\$HERE" && pwd -P\)\s*$')
for line in c_text.splitlines(keepends=True):
    if here_re.match(line):
        c_out.append(f"HERE={shlex.quote(src)}\ndeclare -A _zt=()\n")
        continue
    s = line.lstrip()
    if s and not s.startswith("#"):
        def repl_c_lib(m):
            tgt = m.group(3)
            if tgt in fn_only:
                return m.group(1) + ":"
            return f"{m.group(1)}. {shlex.quote(os.path.join(final_lib, tgt))}"
        line = src_lib_re.sub(repl_c_lib, line)
        if line.strip() == '. "$HERE/commands/$CMD_RUN"':
            c_out.append(f"P_DIR={shlex.quote(lib_dir)} _LANENOTE_DIR={shlex.quote(lib_dir)} SLOT_LIB={shlex.quote(lib_dir)}\n")
            c_out.append(f'. {shlex.quote(final_cmd)}/"$CMD_RUN"\n')
            continue
    c_out.append(line)
pd_conveyor = os.path.join(pd, "conveyor.sh")
if os.path.islink(pd_conveyor):
    os.unlink(pd_conveyor)
with open(pd_conveyor, "w") as out:
    out.write("".join(c_out))
cmd_checks.append((pd_conveyor, None))

if cmd_checks:
    chk = subprocess.run(
        ["bash", "-c", 'for f in "$@"; do bash -n "$f" 2>/dev/null || printf "%s\\n" "$f"; done', "_"] + [d for d, _ in cmd_checks],
        stdout=subprocess.PIPE, text=True
    )
    bad_cmds = set(chk.stdout.splitlines())
    for dst_e, orig_e in cmd_checks:
        if dst_e in bad_cmds:
            os.unlink(dst_e)
            if orig_e is not None:
                os.symlink(orig_e, dst_e)

# Build run-top.sh: runs top-level code only, skipping pure function-only libs.
lines = [
    "set -uo pipefail",
    c_envof.rstrip("\n"),
    "envof < <(env -0)",
    f"HERE={shlex.quote(src)}",
    "exec {LOGFD}>&2",
    "declare -A _zt=()",
]
if os.path.isfile(os.path.join(lib_dir, "portable.sh")):
    if "portable.sh" not in fn_only:
        lines.append(f". {shlex.quote(os.path.join(final_lib, 'portable.sh'))} || exit 1")
    lines.append("p_path && p_tools || exit 1")
if os.path.isfile(os.path.join(lib_dir, "nofsmonitor.sh")):
    if "nofsmonitor.sh" not in fn_only:
        lines.append(f". {shlex.quote(os.path.join(final_lib, 'nofsmonitor.sh'))} || exit 1")
    lines.append('nofsmonitor || { echo "conveyor: GIT_CONFIG_COUNT=$GIT_CONFIG_COUNT is not a count" >&2; exit 1; }')
if os.path.isfile(os.path.join(lib_dir, "paths.sh")):
    lines.append(f'. {shlex.quote(os.path.join(final_lib, "paths.sh"))} "$@" || exit 1')
lines.append("unset ASKRESUME ASKSEAT")
if os.path.isfile(os.path.join(lib_dir, "records.sh")):
    lines.append(f'. {shlex.quote(os.path.join(final_lib, "records.sh"))} "$@" || exit 1')
for name in run_libs:
    if name in fn_only:
        continue
    lines.append(f". {shlex.quote(os.path.join(final_lib, name))} || exit 1")
lines.append("unset _zt")
lines.append(f"P_DIR={shlex.quote(lib_dir)} _LANENOTE_DIR={shlex.quote(lib_dir)} SLOT_LIB={shlex.quote(lib_dir)}")

with open(os.path.join(pd, "run-top.sh"), "w") as out:
    out.write("\n".join(lines) + "\n")

for name in bs_files:
    print(name)
PY
}
zy_preload() {
  local pd=${zy_pd:-$zy_s.preload} pdir lf='' tmp='' init_d='' built='' src_pd='' bs=() _pf=() f v base=() rc=0
  local -A bset=()
  [ -f "$zy_e/conveyor.sh" ] && [ -f "$zy_e/commands/run.sh" ] && [ -d "$zy_e/lib" ] || return 0
  [[ $pd == */* ]] && pdir=${pd%/*} || pdir=.
  mkdir -p "$pdir" || { echo "zygote: could not create preload parent $pdir; forks will load in full" >&2; return 1; }
  if [ -n "$zy_pd" ]; then
    exec {lf}>> "$pd.lock" && flock "$lf" \
      || { echo "zygote: could not lock preload dir $pd; forks will load in full" >&2; return 1; }
    if [ -e "$pd" ] || [ -L "$pd" ]; then
      if ! zy_preload_ok "$pd"; then
        exec {lf}>&-
        echo "zygote: preload dir $pd is incomplete; forks will load in full" >&2
        return 1
      fi
      exec {lf}>&-
    else
      # Remove any leftover build dir from a crashed slot while holding the lock.
      for f in "$pd".build.*; do [ ! -e "$f" ] && [ ! -L "$f" ] || zy_preload_rm "$f"; done
      built=1
    fi
  else
    # Private per-slot dir: replace any leftover from an earlier Zygote on this socket.
    zy_preload_rm "$pd"
    built=1
  fi
  if [ -n "$built" ]; then
    tmp=$(mktemp -d "$pd.build.XXXXXX") \
      || { [ -z "$lf" ] || exec {lf}>&-; echo "zygote: could not create build dir for $pd; forks will load in full" >&2; return 1; }
    mkdir -p "$tmp/lib" || { zy_preload_rm "$tmp"; [ -z "$lf" ] || exec {lf}>&-; return 1; }
    zy_preload_split "$tmp" "$pd" > "$tmp/bs-files" || {
      rc=$?
      echo "zygote: preload split failed (exit $rc); forks will load in full" >&2
      zy_preload_rm "$tmp"
      [ -z "$lf" ] || exec {lf}>&-
      return "$rc"
    }
  fi
  src_pd=${tmp:-$pd}
  if ! mapfile -t bs < "$src_pd/bs-files"; then
    echo "zygote: could not read $src_pd/bs-files; forks will load in full" >&2
    [ -z "$tmp" ] || zy_preload_rm "$tmp"
    [ -z "$lf" ] || exec {lf}>&-
    return 1
  fi
  mapfile -t base < <(compgen -v)
  # Per-slot temp folder and throwaway git repo, deleted right after sourcing.
  init_d=$(mktemp -d "$pdir/init.XXXXXX") && mkdir -p "$init_d/main" "$init_d/cards" "$init_d/home" "$init_d/cfg" \
    || {
      echo "zygote: could not create preload init dir under $pdir; forks will load in full" >&2
      [ -z "$tmp" ] || zy_preload_rm "$tmp"
      [ -z "$lf" ] || exec {lf}>&-
      return 1
    }
  local oldpwd=$PWD errf=$init_d/err
  if ! ( git init -q "$init_d/main" ); then
    echo "zygote: preload init repo failed; forks will load in full" >&2
    rm -rf "$init_d"
    [ -z "$tmp" ] || zy_preload_rm "$tmp"
    [ -z "$lf" ] || exec {lf}>&-
    return 1
  fi
  if ! {
    HERE=$zy_e CODE=$zy_e
    export CONVEYOR_MAIN=$init_d/main CONVEYOR_CARDS=$init_d/cards HOME=$init_d/home XDG_CONFIG_HOME=$init_d/cfg
    . "$src_pd/all-fns.sh" || return 1
    ! declare -F p_path >/dev/null || { p_path && p_tools; } || return 1
    for f in "${bs[@]}"; do
      [ -n "$f" ] || continue
      . "$zy_e/lib/$f" state-dir > /dev/null || { echo "failed sourcing lib/$f" >&2; return 1; }
    done
  } 2> "$errf"; then
    echo "zygote: preload source failed ($(tail -n 3 "$errf" | tr '\n' ' ')); forks will load in full" >&2
    cd "$oldpwd" 2>/dev/null || :
    rm -rf "$init_d"
    [ -z "$tmp" ] || zy_preload_rm "$tmp"
    [ -z "$lf" ] || exec {lf}>&-
    return 1
  fi
  cd "$oldpwd" 2>/dev/null || :
  # Close LOGFD if preload opened one, remove temp repo, and unset every variable preload added.
  [ -z "${LOGFD:-}" ] || [ "$LOGFD" -le 2 ] 2>/dev/null || eval "exec ${LOGFD}>&-" 2>/dev/null || :
  rm -rf "$init_d"
  for v in "${base[@]}"; do bset[$v]=1; done
  for v in $(compgen -v); do
    [[ $v == zy_* || -n ${bset[$v]+x} ]] || unset "$v" 2>/dev/null || :
  done
  # Record all preloaded engine function names (excluding preload helpers) so zyg_fx keeps them winning over
  # colliding case functions.
  unset -f zy_preload zy_preload_split
  mapfile -t zy_pf < <(compgen -A function)
  for f in "${zy_pf[@]}"; do [[ $f == zy_preload_* ]] || _pf+=("$f"); done
  zy_pf=("${_pf[@]}")
  if [ -n "$tmp" ]; then
    if ! printf '%s\n' "${zy_pf[@]}" > "$tmp/fns"; then
      echo "zygote: could not write $tmp/fns; forks will load in full" >&2
      zy_preload_rm "$tmp"
      [ -z "$lf" ] || exec {lf}>&-
      return 1
    fi
    if ! zy_preload_ok "$tmp"; then
      echo "zygote: preload build for $pd is incomplete; forks will load in full" >&2
      zy_preload_rm "$tmp"
      [ -z "$lf" ] || exec {lf}>&-
      return 1
    fi
    if ! { find "$tmp" -type f -exec chmod a-w {} + && find "$tmp" -type d -exec chmod a-w {} + && mv "$tmp" "$pd"; }; then
      echo "zygote: could not publish preload dir $pd; forks will load in full" >&2
      zy_preload_rm "$tmp"
      [ -z "$lf" ] || exec {lf}>&-
      return 1
    fi
    [ -z "$lf" ] || exec {lf}>&-
  fi
  unset -f zy_preload_ok zy_preload_rm
  if [ "$pd" != "$zy_s.preload" ]; then
    ln -sfn "$pd" "$zy_s.preload" || { echo "zygote: could not link $zy_s.preload to $pd; forks will load in full" >&2; return 1; }
  fi
  zy_preload_src=$zy_e zy_preload_dir=$pd
}
[ -z "$zy_pd" ] || [ ! -L "$zy_s.preload" ] || rm -f "$zy_s.preload"
zy_preload || { unset -f zy_preload zy_preload_ok zy_preload_rm zy_preload_split 2>/dev/null || :; zy_preload_src='' zy_preload_dir=''; }
# Load shared Zygote helpers once after zy_preload so zy_pf holds only engine functions.
zy_bash=$(type -P bash) zy_py=$(type -P python3) zy_src=$zy_e
# shellcheck source=zygcall.sh
. "${BASH_SOURCE[0]%/*}/zygcall.sh" --lib

zygote_serve "$zy_s" "$zy_o" ZYG_REQ "$zy_p" "$zy_r"; zy_v=$?
if [ "$zy_v" != 0 ]; then
  # On normal exit (owner died or stop signal: rc 3), clean up socket sidecars and an empty /tmp/zyg.* dir.
  # Leave shared $zy_pd in place for other slots; the runner's EXIT trap removes it after chmod u+w.
  if [ "$zy_v" = 3 ]; then
    if [ -L "$zy_s.preload" ]; then rm -f "$zy_s.preload"
    elif [ -e "$zy_s.preload" ]; then find "$zy_s.preload" -type d -exec chmod u+w {} + 2>/dev/null || :; rm -rf "$zy_s.preload"; fi
    rm -f "$zy_s.pid" "$zy_s.stdb" "$zy_s.stdb.pid" "$zy_s.ready" "$zy_s.log"
    case ${zy_s%/*} in /tmp/zyg.*) rmdir "${zy_s%/*}" 2>/dev/null || : ;; esac
  fi
  exit "$zy_v"
fi
# A call's fork, from here on.
for zy_v in $(compgen -e); do unset "$zy_v"; done 2> /dev/null
trap - EXIT INT TERM HUP QUIT
SECONDS=0 RANDOM=$BASHPID
zy_h=''
read -r zy_h < "$ZYG_REQ" 2>/dev/null || :
if { [ "$zy_h" != '# zyg:fx' ] && [ "$zy_h" != '# zyg:loop' ]; } || [ -z "$zy_preload_src" ]; then
  [ "${#zy_pf[@]}" = 0 ] || unset -f "${zy_pf[@]}" 2>/dev/null || :
fi
# Intercept engine child calls to `bash "$HERE/conveyor.sh" <cmd>` in Zygote calls when allowed by ZYG_LOOP, zyg_ok,
# and no custom bash sits earlier on PATH; unset the helpers for other hand-written requests so declare -F matches bash.
if [ "$zy_h" = '# zyg:fx' ] || [ "$zy_h" = '# zyg:loop' ] || [ "$zy_h" = '# zyg:full' ]; then
  ZYG_SRC=$zy_src ZYG_PY=$zy_py ZYG_BASH=$zy_bash
  bash() {
    if [ "$#" -ge 2 ] && [ "$1" = "${ZYG_SRC:-}/conveyor.sh" ] \
      && [[ $2 =~ ^[a-z0-9-]+$ ]] && [[ ${ZYG_LOOP-} == *" $2 "* ]] \
      && [ -n "${ZYG_BASH:-}" ] && [ "$(type -P bash)" = "$ZYG_BASH" ] \
      && zyg_ok; then
      shift
      zyg_send 1 "$ZYG_SRC" "$@"
      return
    fi
    command bash "$@"
  }
else
  unset -f zyg_up zyg_ok zyg_stdb zyg_end zyg_ticks zyg_load_pf zyg_send zyg_loop zyg_fx 2>/dev/null || :
  unset ZYG_LOOP ZYG_PF ZYG_PF_SOCK
fi
unset zy_s zy_o zy_r zy_d zy_p zy_v zy_e zy_h zy_pd zy_preload_src zy_preload_dir zy_pf zy_bash zy_py zy_src
# shellcheck disable=SC1090 # the call's file, written by its caller (tests/lib.sh loop() and fx_in())
. "$ZYG_REQ"
exit
