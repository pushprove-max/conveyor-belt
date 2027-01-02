# SPDX-License-Identifier: Apache-2.0
"""Tests for conveyor/tools/concurrencyaudit.py and concurrencyaudit_scan.py."""
import io
import json
import os
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

HERE = os.path.dirname(os.path.abspath(__file__))
if HERE not in sys.path:
    sys.path.insert(0, HERE)
import auditcommon
import concurrencyaudit as ca_mod
import concurrencyaudit_scan as scan


def _sf(path, lang, code, production=True):
    return auditcommon.ScannedFile(path, lang, code, tuple(code.splitlines()), production)


def _by_det(res, det):
    return [c for c in res['candidates'] if c['detector'] == det]


def _git_repo(td, files):
    subprocess.run(['git', 'init', '-q', td], check=True)
    subprocess.run(['git', '-C', td, 'config', 'user.email', 'test@example.com'], check=True)
    subprocess.run(['git', '-C', td, 'config', 'user.name', 'Test User'], check=True)
    _commit_files(td, files, 'initial')
    return subprocess.check_output(['git', '-C', td, 'rev-parse', 'HEAD'], text=True).strip()


def _commit_files(td, files, msg):
    for rel, content in files.items():
        full = os.path.join(td, rel)
        os.makedirs(os.path.dirname(full), exist_ok=True)
        with open(full, 'w', encoding='utf-8') as fh:
            fh.write(content)
    subprocess.run(['git', '-C', td, 'add', '.'], check=True)
    subprocess.run(['git', '-C', td, 'commit', '-qm', msg], check=True)
    return subprocess.check_output(['git', '-C', td, 'rev-parse', 'HEAD'], text=True).strip()


def _judge_block(pid, kind, cond, fix, site, cont=None, trigger='A does X, B does Y, Z happens', impact='Races'):
    sp, sl, ssym, sq = site
    out = [
        f'FINDING: {pid}',
        f'KIND: {kind}',
        f'CONDITION: {cond}',
        f'FIX: {fix}',
        f'TRIGGER: {trigger}',
        f'IMPACT: {impact}',
        f'SITE: {sp}:{sl}-{sl} | {ssym}',
        'SITE QUOTE:',
        sq,
        'END QUOTE',
    ]
    if cont:
        cp, cl, csym, cq = cont
        out += [f'CONTENDER: {cp}:{cl}-{cl} | {csym}', 'CONTENDER QUOTE:', cq, 'END QUOTE']
    out += [
        'END FINDING',
        f'CARD: Fix {pid}',
        f'FOR: {pid}',
        '## Cause',
        impact,
        '## Design',
        'Apply fix.',
        '## Done when',
        '- Fixed.',
        'END CARD',
    ]
    return '\n'.join(out) + '\n'


class ConcurrencyDetectorsTest(unittest.TestCase):
    def test_missing_timeout_all_languages_and_exclusions(self):
        # Catches unbounded HTTP/remote-CLI waits missed in server/worker contexts,
        # or false positives on interactive CLIs, local git/jq, httpx, and blocking reqwest.
        files = [
            _sf('svc/api.py', 'python',
                'import requests, subprocess, httpx\n'
                'def handle_req(url):\n'
                '    requests.get(url)\n'
                '    requests.get(url, timeout=5)\n'
                '    httpx.get(url)\n'
                '    subprocess.run(["gh", "pr", "list"])\n'
                '    subprocess.run(["git", "status"])\n'
                '    subprocess.run(["jq", ".", "a.json"])\n'),
            _sf('cli/tool.py', 'python',
                'import argparse, requests\n'
                'def main():\n'
                '    argparse.ArgumentParser()\n'
                '    requests.get("https://example.com")\n'),
            _sf('web/srv.js', 'javascript',
                'const { execSync } = require("child_process");\n'
                'function handleReq(url) {\n'
                '  axios.get(url);\n'
                '  axios.get(url, { timeout: 1000 });\n'
                '  execSync("gh pr list");\n'
                '}\n'
                'server.listen(8080);\n'),
            _sf('scripts/worker.sh', 'shell',
                'run_worker() {\n'
                '  curl https://example.com/data\n'
                '  curl --max-time 5 https://example.com/ok\n'
                '  ssh host uptime\n'
                '  git status\n'
                '}\n'),
            _sf('go/srv.go', 'go',
                'package srv\n'
                'import ("net/http"; "os/exec"; "time"; "context")\n'
                'func handleReq(ctx context.Context) {\n'
                '  http.Get("https://example.com")\n'
                '  c := &http.Client{}\n'
                '  c.Get("https://example.com")\n'
                '  ok := &http.Client{Timeout: 5 * time.Second}\n'
                '  ok.Get("https://example.com")\n'
                '  exec.Command("ssh", "host")\n'
                '  exec.CommandContext(ctx, "ssh", "host")\n'
                '}\n'),
            _sf('rs/worker.rs', 'rust',
                'async fn run_worker() {\n'
                '  let _ = reqwest::get("https://example.com").await;\n'
                '}\n'
                'fn run_worker_blocking() {\n'
                '  let _ = reqwest::blocking::get("https://example.com");\n'
                '}\n'
                'async fn run_worker_bounded() {\n'
                '  let _ = reqwest::Client::new().get("https://example.com").timeout(dur).send().await;\n'
                '}\n'),
        ]
        res = scan.scan(files, 'p')
        mt = _by_det(res, 'missing-timeout')
        got = {(c['path'], c['witness']['target']) for c in mt}
        self.assertIn(('svc/api.py', 'requests.get'), got)
        self.assertIn(('svc/api.py', 'gh'), got)
        self.assertIn(('web/srv.js', 'axios.get'), got)
        self.assertIn(('web/srv.js', 'gh'), got)
        self.assertIn(('scripts/worker.sh', 'curl'), got)
        self.assertIn(('scripts/worker.sh', 'ssh'), got)
        self.assertIn(('go/srv.go', 'http.Get'), got)
        self.assertIn(('go/srv.go', 'http.Client{}'), got)
        self.assertIn(('go/srv.go', 'ssh'), got)
        self.assertIn(('rs/worker.rs', 'reqwest'), got)
        # Negative exclusions
        self.assertNotIn(('cli/tool.py', 'requests.get'), got)
        self.assertNotIn(('svc/api.py', 'git'), got)
        self.assertNotIn(('svc/api.py', 'jq'), got)
        self.assertNotIn(('rs/worker.rs', 'reqwest::blocking'), got)
        self.assertEqual(len([c for c in mt if c['path'] == 'rs/worker.rs']), 1)

    def test_two_hop_outer_timeout_suppression(self):
        # Catches missing-timeout firing when a caller 2 hops up already enforces an outer timeout.
        py = _sf('app/h.py', 'python',
                 'import requests, signal\n'
                 'def leaf(u):\n    return requests.get(u)\n'
                 'def mid(u):\n    return leaf(u)\n'
                 'def handle_bounded(u):\n    signal.alarm(10)\n    x = 1\n    return mid(u)\n')
        py_unbounded = _sf('app/u.py', 'python',
                           'import requests\n'
                           'def leaf(u):\n    return requests.get(u)\n'
                           'def mid(u):\n    return leaf(u)\n'
                           'def handle_unbounded(u):\n    return mid(u)\n')
        sh = _sf('s/h.sh', 'shell',
                 'leaf() {\n  curl https://example.com\n}\n'
                 'mid() {\n  leaf\n}\n'
                 'run_worker() {\n  timeout 10 mid\n}\n')
        go = _sf('g/h.go', 'go',
                 'package g\nimport ("context"; "net/http"; "time")\n'
                 'func leaf() { http.Get("https://example.com") }\n'
                 'func mid() { leaf() }\n'
                 'func handleReq() {\n  ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)\n'
                 '  defer cancel()\n  _ = ctx\n  mid()\n}\n')
        self.assertEqual(_by_det(scan.scan([py], 'p'), 'missing-timeout'), [])
        self.assertEqual(len(_by_det(scan.scan([py_unbounded], 'p'), 'missing-timeout')), 1)
        self.assertEqual(_by_det(scan.scan([sh], 'p'), 'missing-timeout'), [])
        self.assertEqual(_by_det(scan.scan([go], 'p'), 'missing-timeout'), [])

    def test_unsafe_write_torn_vs_lost_update_and_exclusions(self):
        # Catches confusing torn-write (ATOMIC-WRITE) with lost-update RMW (ADD-LOCK),
        # or dropping unlocked RMW when writes use atomic rename, or flagging temp/log/O_EXCL files.
        files = [
            # Torn write in Python: in-place overwrite + second reader
            _sf('py/torn.py', 'python',
                'def write_state(data):\n    open("state.json", "w").write(data)\n'
                'def read_state():\n    return open("state.json", "r").read()\n'),
            # Atomic replace WITHOUT read: clean!
            _sf('py/atomic_ok.py', 'python',
                'import os\n'
                'def write_cfg(data):\n    open("cfg.tmp", "w").write(data)\n'
                '    os.replace("cfg.tmp", "cfg.json")\n'
                'def read_cfg():\n    return open("cfg.json", "r").read()\n'),
            # Atomic replace WITH unlocked same-function RMW: lost-update ONLY (no torn-write)!
            _sf('py/rmw.py', 'python',
                'import os\n'
                'def handle_update():\n    cur = open("counter.json", "r").read()\n'
                '    open("counter.tmp", "w").write(cur + "1")\n'
                '    os.replace("counter.tmp", "counter.json")\n'),
            # Temp, log, and exclusive create exclusions
            _sf('py/safe.py', 'python',
                'def a():\n    open("app.log", "a").write("x")\n    open("lock.pid", "x").write("1")\n'
                'def b():\n    return open("app.log", "r").read()\n'),
            # JS, Shell, Go, Rust torn writes joined to a second reader
            _sf('js/state.js', 'javascript',
                'function save(d) { fs.writeFileSync("js_state.json", d); }\n'
                'function load() { return fs.readFileSync("js_state.json"); }\n'),
            _sf('sh/state.sh', 'shell',
                'save() {\n  echo ok > "$sh_state"\n}\n'
                'load() {\n  cat "$sh_state"\n}\n'),
            # False-positive shell syntax: quoted jq/awk comparisons, arithmetic, [[ ]], >/dev/null), backticks, comments
            _sf('sh/false_pos.sh', 'shell',
                'check_a() {\n'
                '  jq -e \'select(length > 0)\' <<< "$DATA" >/dev/null\n'
                '  x=$(jq -r \'select(length > 0 and .n > 0)\' <<< "$DATA" 2>/dev/null)\n'
                '  y=$(cmd 2>&1 >/dev/null)\n'
                '  w=`other >/dev/null`\n'
                '  if (( a > 0 )); then echo "$(( b > 0 ? 1 : 0 ))"; fi\n'
                '  for (( i = 0; i < 3; i++ )); do :; done\n'
                '  if [[ "$a" > 0 ]]; then echo ok; fi\n'
                '  awk -v t=1 \'$1 > 0 && $2 > t { print }\' <<< "$DATA" >/dev/null\n'
                '  echo hi # > fake_comment\n'
                '  cat <<\'EOF\'\n'
                'echo fake > fake_heredoc\n'
                'EOF\n'
                '}\n'
                'check_b() {\n'
                '  jq -e \'select(length > 0)\' <<< "$OTHER" >/dev/null\n'
                '  z=$(other 2>&1 >/dev/null)\n'
                '  awk \'{ if (d > 0) print t }\' <<< "$OTHER" >/dev/null\n'
                '}\n'),
            # Real shell writes: quoted path, literal file named 0, and real redirect beside comparison / >>
            _sf('sh/real_writes.sh', 'shell',
                'write_quoted() {\n  echo a > "shared state.json"\n}\n'
                'read_quoted() {\n  cat "shared state.json"\n}\n'
                'write_zero() {\n  echo a > 0\n}\n'
                'read_zero() {\n  cat "0"\n}\n'
                'beside_cmp() {\n  echo log >> app.log; jq -r \'select(length > 0)\' "cmp_in.json" > "cmp_out.json"\n}\n'
                'read_beside() {\n  cat "cmp_out.json"\n}\n'),
            # Unrelated private mktemp locals and distinct concrete locals do not contend
            _sf('sh/mktemp_a.sh', 'shell',
                'use_tmp_a() {\n  local t\n  t=$(mktemp) || return 1\n  echo a > "$t"\n  cat "$t"\n  rm -f "$t"\n}\n'
                'use_tmp_init() {\n  local t=\'\'\n  if t=$(mktemp); then\n    echo a > "$t"\n    cat "$t"\n  fi\n}\n'
                'use_tmp_reused() {\n  local t\n  t=$(date)\n  t=$(mktemp) || return 1\n  echo a > "$t"\n  cat "$t"\n}\n'
                'use_tmp_mod_a() {\n  local d\n  d=$(mktemp -d) || return 1\n  echo a > "$d/out"\n  cat "$d/out"\n}\n'
                'distinct_a() {\n  local t="$HOME/one.json"\n  echo a > "$t"\n}\n'),
            _sf('sh/mktemp_b.sh', 'shell',
                'use_tmp_b() {\n  local t\n  t=$(mktemp) || return 1\n  echo b > "$t"\n  cat "$t"\n  rm -f "$t"\n}\n'
                'distinct_b() {\n  local t="$HOME/two.json"\n  cat "$t"\n}\n'),
            # Shared destination reached by different variable names, including unlocked atomic-mv RMW
            _sf('sh/alias_shared.sh', 'shell',
                'STATE="$HOME/.app/shared.json"\n'
                'update_rmw() {\n'
                '  local src="$STATE"\n'
                '  local dst="$HOME/.app/shared.json"\n'
                '  local cur tmp\n'
                '  cur=$(cat "$src")\n'
                '  tmp=$(mktemp) || return 1\n'
                '  echo "$cur+" > "$tmp"\n'
                '  mv "$tmp" "$dst"\n'
                '}\n'
                'write_alias() {\n'
                '  local out="$STATE"\n'
                '  echo x > "$out"\n'
                '}\n'),
            # File descriptor writes (coproc, exec {fd}>, >&"$fd") are not file-state candidates; literal >&file still is
            _sf('sh/fd_a.sh', 'shell',
                'pushstart() {\n  coproc PUSHWORK { pushworker >&2; }\n}\n'
                'pushwake() {\n  echo wake >&"${PUSHWORK[1]}"\n}\n'
                'slot_ask() {\n  local d="$HOME/asks"\n  SLOT_ASK=\'\'\n'
                '  exec {SLOT_ASK}>"$d/a" && printf "tag\\n" >&"$SLOT_ASK"\n}\n'
                'slot_served() {\n  echo served >&"$SLOT_ASK"\n}\n'
                'log_msg() {\n  echo hi >&"${LOGFD:-2}"\n}\n'
                'write_dup_file() {\n  echo x >&dup_out.json\n}\n'),
            _sf('sh/fd_b.sh', 'shell',
                'pushjoin() {\n  local output=${PUSHWORK[1]:-}\n  echo "$1" >&"$output"\n}\n'
                'turnopen() {\n  echo turn >&"${PUSHWORK[1]}"\n}\n'
                'read_dup_file() {\n  cat dup_out.json\n}\n'),
            # Shared file across a real function call pairs caller and callee on the same key
            _sf('sh/call_share.sh', 'shell',
                'relnotes() {\n'
                '  reltrace "$4.raw" "$4"\n'
                '  jq -e \'length > 0\' "${4%.md}.sources.json" >/dev/null\n'
                '}\n'
                'reltrace() {\n'
                '  local raw=$1 f=$2\n'
                '  printf \'%s\\n\' "[]" > "${f%.md}.sources.json"\n'
                '}\n'
                'uncalled_a() {\n  local ua=$1\n  echo x > "$ua"\n}\n'
                'uncalled_b() {\n  local ub=$1\n  cat "$ub"\n}\n'),
            # Sourced shell files share call sites across shift, "$@", and arity-guarded rewrites,
            # and keep every cross-file contender (relnotes AND relrewrite) on the same key.
            _sf('sh/relprep.sh', 'shell',
                '. "$HERE/lib/reltests.sh"\n'
                '. "$HERE/lib/askmodel.sh"\n'
                'relnotes() {\n'
                '  if [ -z "$2" ]; then\n'
                '    t=$(relfix "$3" "$4"); reltested "$1" "$3" "$4"; return\n'
                '  fi\n'
                '  first=$(grep -m 1 -v "^$" "$4.raw")\n'
                '  reltrace "$4.raw" "$4" "$iss" "$hs" "$2"\n'
                '  jq -e \'length > 0\' "${4%.md}.sources.json" >/dev/null\n'
                '  relfix "$3" "$4" "$4.raw" "$iss" "$hs" "$2"\n'
                '  reltested "$1" "$3" "$4" "$4.raw" "$iss" "$hs" "$2"\n'
                '}\n'
                'reltrace() {\n'
                '  local raw=$1 f=$2\n'
                '  grep -m 1 . "$raw" >/dev/null\n'
                '  printf \'%s\' "$keep" > "$raw" && printf \'%s\\n\' "[]" > "${f%.md}.sources.json"\n'
                '}\n'
                'relask() {\n'
                '  local d\n'
                '  d=$(mktemp -d) || return 1\n'
                '  askmodel "$d"\n'
                '}\n'
                'relfix() {\n'
                '  local c=$1 f=$2; shift\n'
                '  relrewrite "p" "h" "out" style "$@"\n'
                '}\n'
                'out=$(relnotes "$v" "$last" "$sha" "$d")\n'),
            _sf('sh/lib/askmodel.sh', 'shell',
                'askmodel() {\n'
                '  local d=$1\n'
                '  echo x > "$d/raw"\n'
                '}\n'),
            _sf('sh/lib/reltests.sh', 'shell',
                'relrewrite() {\n'
                '  local p=$1 h=$2 out=$3 k=$4 f=$5; shift 5\n'
                '  if [ $# = 0 ]; then\n'
                '    return 0\n'
                '  fi\n'
                '  reltrace "$1" "$f" "$2" "$3" "$4"\n'
                '  jq -e \'length > 0\' "${f%.md}.sources.json" >/dev/null\n'
                '}\n'
                'reltested() {\n'
                '  local v=$1 c=$2; shift 2\n'
                '  relrewrite "p" "h" "out" test "$@"\n'
                '}\n'),
            # Sliced "$@" (${@:3}, ${@:3:2}) and $* are not treated as the full argument list
            _sf('sh/hidden_slice.sh', 'shell',
                'hiddenput() {\n'
                '  local n=$1 d=$HIDDEN/$1\n'
                '  printf \'{}\' > "$d/hidden.json"\n'
                '}\n'
                'hiddenlist() {\n'
                '  cat "$HIDDEN/$1/hidden.json"\n'
                '}\n'
                'hiddenput "${@:3}"\n'
                'hiddenlist "$3"\n'),
            # Atomic mv into a directory keeps the destination filename (-t, --target-directory=, trailing /, mkdir)
            _sf('sh/mv_dir.sh', 'shell',
                'cardjoin() {\n'
                '  cat "$moved/$1.patch"\n'
                '  mkdir -p "$moved"\n'
                '  mv "$ST/$k/$1.patch" "$moved/"\n'
                '}\n'
                'read_patch() {\n  cat "$moved/$1.patch"\n}\n'
                'mv_mkdir() {\n  cat "$destdir/report.json"\n  mkdir -p "$destdir"\n  mv "$src/report.json" "$destdir"\n}\n'
                'read_report() {\n  cat "$destdir/report.json"\n}\n'
                'mv_tflag() {\n  cat "$tdir/item.json"\n  mv -t "$tdir" "$src/item.json"\n}\n'
                'read_tflag() {\n  cat "$tdir/item.json"\n}\n'
                'mv_longflag() {\n  cat "$ldir/long.json"\n  mv --target-directory="$ldir" "$src/long.json"\n}\n'
                'read_longflag() {\n  cat "$ldir/long.json"\n}\n'),
            _sf('go/state.go', 'go',
                'package s\nimport "os"\n'
                'func save(b []byte) { os.WriteFile("go_state.json", b, 0644) }\n'
                'func load() { os.ReadFile("go_state.json") }\n'),
            _sf('rs/state.rs', 'rust',
                'fn save(b: &str) { std::fs::write("rs_state.json", b); }\n'
                'fn load() { let _ = std::fs::read_to_string("rs_state.json"); }\n'),
        ]
        uw = _by_det(scan.scan(files, 'p'), 'unsafe-write')
        subkinds = {(c['path'], c['witness']['subkind']) for c in uw}
        self.assertIn(('py/torn.py', 'torn-write'), subkinds)
        self.assertNotIn(('py/atomic_ok.py', 'torn-write'), subkinds)
        self.assertNotIn(('py/atomic_ok.py', 'lost-update'), subkinds)
        self.assertIn(('py/rmw.py', 'lost-update'), subkinds)
        self.assertNotIn(('py/rmw.py', 'torn-write'), subkinds)
        self.assertFalse(any(p == 'py/safe.py' for p, _ in subkinds))
        for path in ('js/state.js', 'sh/state.sh', 'go/state.go', 'rs/state.rs'):
            self.assertIn((path, 'torn-write'), subkinds)
        # Shell false positives from quoted jq/awk comparisons, arithmetic, [[ ]], >/dev/null), comments, heredocs
        self.assertFalse(any(c['path'] == 'sh/false_pos.sh' for c in uw),
                         [c['key'] for c in uw if c['path'] == 'sh/false_pos.sh'])
        # Real shell writes to quoted path, literal 0, and redirect beside comparison / >>
        real_hits = {(c['symbol'], c['witness']['target'], c['witness']['subkind'])
                     for c in uw if c['path'] == 'sh/real_writes.sh'}
        self.assertEqual(real_hits, {
            ('write_quoted', 'shared_state_json', 'torn-write'),
            ('write_zero', '0', 'torn-write'),
            ('beside_cmp', 'cmp_out_json', 'torn-write'),
        })
        # Unaffected IDs remain stable
        sh_cand = next(c for c in uw if c['path'] == 'sh/state.sh')
        self.assertEqual(sh_cand['id'], scan.target_pair_id('p', 'unsafe-write', 'sh/state.sh', 'save', 'sh_state', 0))
        py_cand = next(c for c in uw if c['path'] == 'py/torn.py')
        self.assertEqual(py_cand['id'], scan.target_pair_id('p', 'unsafe-write', 'py/torn.py', 'write_state', 'state_json', 0))
        # Unrelated local mktemp variables and distinct concrete locals do not contend
        self.assertFalse(any(c['path'] in ('sh/mktemp_a.sh', 'sh/mktemp_b.sh') for c in uw),
                         [(c['path'], c['key']) for c in uw if c['path'] in ('sh/mktemp_a.sh', 'sh/mktemp_b.sh')])
        # Shared destination reached by different variable names still flags torn-write and lost-update RMW
        alias_hits = {(c['symbol'], c['witness']['subkind']) for c in uw if c['path'] == 'sh/alias_shared.sh'}
        self.assertEqual(alias_hits, {
            ('update_rmw', 'lost-update'),
            ('write_alias', 'torn-write'),
        })
        # FD writes produce no pushwork/slot_ask/logfd candidates; real literal >&file still does
        fd_hits = {(c['symbol'], c['witness']['target']) for c in uw if c['path'] in ('sh/fd_a.sh', 'sh/fd_b.sh')}
        self.assertEqual(fd_hits, {('write_dup_file', 'dup_out_json')})
        # Shared file across a real function call pairs caller and callee; uncalled locals do not collapse
        call_hits = {(c['symbol'], c['witness']['target']) for c in uw if c['path'] == 'sh/call_share.sh'}
        self.assertEqual(call_hits, {('reltrace', '4_sources_json')})
        # Sourced files keep both relnotes and relrewrite as contenders for d_sources_json,
        # and arity-guarded short calls do not break d_raw pairing between reltrace and relnotes.
        sourced_by_tgt = {
            (c['symbol'], c['witness']['target']): (
                {(loc['path'], loc['symbol']) for loc in c['locations'][1:]},
                {ref.rsplit(':', 1)[0] for ref in c['witness']['callers']},
            )
            for c in uw if c['path'] == 'sh/relprep.sh'
        }
        self.assertEqual(set(sourced_by_tgt), {('reltrace', 'd_raw'), ('reltrace', 'd_raw:rmw'), ('reltrace', 'd_sources_json')})
        expected_src_conts = {('sh/relprep.sh', 'relnotes'), ('sh/lib/reltests.sh', 'relrewrite')}
        self.assertEqual(sourced_by_tgt[('reltrace', 'd_sources_json')][0], expected_src_conts)
        self.assertEqual(sourced_by_tgt[('reltrace', 'd_sources_json')][1],
                         {'sh/relprep.sh:relnotes', 'sh/lib/reltests.sh:relrewrite'})
        # "$d/raw" inside askmodel must not collide with "$d.raw" in torn-write or lost-update candidates.
        self.assertEqual(sourced_by_tgt[('reltrace', 'd_raw')][0], {('sh/relprep.sh', 'relnotes')})
        self.assertEqual(sourced_by_tgt[('reltrace', 'd_raw:rmw')][0], {('sh/relprep.sh', 'relnotes')})
        self.assertFalse(any(c['path'] == 'sh/lib/askmodel.sh' for c in uw))
        # "${@:3}" slice does not alias hiddenput's $1 to the outer $1
        slice_targets = {c['witness']['target'] for c in uw if c['path'] == 'sh/hidden_slice.sh'}
        self.assertNotIn('hidden__1_hidden_json', slice_targets)
        self.assertFalse(any(c['path'] == 'sh/hidden_slice.sh' for c in uw), slice_targets)
        # Atomic mv into a directory keeps the destination filename (atomic write + RMW => lost-update only)
        mv_hits = {(c['symbol'], c['witness']['target'], c['witness']['subkind']) for c in uw if c['path'] == 'sh/mv_dir.sh'}
        self.assertEqual(mv_hits, {
            ('cardjoin', 'moved__1_patch:rmw', 'lost-update'),
            ('mv_mkdir', 'destdir_report_json:rmw', 'lost-update'),
            ('mv_tflag', 'tdir_item_json:rmw', 'lost-update'),
            ('mv_longflag', 'ldir_long_json:rmw', 'lost-update'),
        })

    def test_blocking_lock_all_languages_helper_hop_and_offload(self):
        # Catches blocking calls inside async loops or shared locks (including 1-hop helper),
        # Rust MutexGuard held across .await, and false positives on single-acquirer locks or offloads.
        files = [
            _sf('py/blk.py', 'python',
                'import asyncio, time, requests\n'
                'def slow_helper():\n    time.sleep(1)\n'
                'def writer(lock):\n    with lock:\n        slow_helper()\n'
                'def other(lock):\n    with lock:\n        pass\n'
                'def solo(solo_lock):\n    with solo_lock:\n        time.sleep(1)\n'
                'async def bad_async():\n    requests.get("https://example.com", timeout=5)\n'
                'async def good_async():\n    await asyncio.to_thread(requests.get, "https://example.com", timeout=5)\n'),
            _sf('js/blk.js', 'javascript',
                'async function badAsync() {\n  execSync("ls");\n}\n'
                'function w1() { mutex.acquire(); Atomics.wait(buf, 0, 0); }\n'
                'function w2() { mutex.acquire(); return 1; }\n'),
            _sf('sh/blk.sh', 'shell',
                'w1() {\n  flock /tmp/l\n  curl --max-time 5 https://example.com\n}\n'
                'w2() {\n  flock /tmp/l\n  echo hi\n}\n'),
            _sf('go/blk.go', 'go',
                'package b\nimport ("net/http"; "sync")\n'
                'func w1(mu *sync.Mutex) {\n  mu.Lock()\n  http.Get("https://example.com")\n}\n'
                'func w2(mu *sync.Mutex) {\n  mu.Lock()\n}\n'),
            _sf('rs/blk.rs', 'rust',
                'async fn bad_guard(mu: &Mutex<i32>) {\n'
                '  let g = mu.lock().unwrap();\n'
                '  do_io().await;\n'
                '}\n'
                'async fn good_guard(mu: &Mutex<i32>) {\n'
                '  let g = mu.lock().unwrap();\n'
                '  drop(g);\n'
                '  do_io().await;\n'
                '}\n'
                'async fn bad_sleep() {\n'
                '  std::thread::sleep(dur);\n'
                '}\n'
                'async fn good_sleep() {\n'
                '  tokio::task::spawn_blocking(|| std::thread::sleep(dur)).await;\n'
                '}\n'),
        ]
        bl = _by_det(scan.scan(files, 'p'), 'blocking-lock')
        got = {(c['path'], c['symbol'], c['witness']['subkind']) for c in bl}
        self.assertIn(('py/blk.py', 'writer', 'held-lock-helper-blocking'), got)
        self.assertNotIn(('py/blk.py', 'solo', 'held-lock-blocking'), got)
        self.assertIn(('py/blk.py', 'bad_async', 'async-blocking'), got)
        self.assertNotIn(('py/blk.py', 'good_async', 'async-blocking'), got)
        self.assertIn(('js/blk.js', 'badAsync', 'async-blocking'), got)
        self.assertIn(('js/blk.js', 'w1', 'held-lock-blocking'), got)
        self.assertIn(('sh/blk.sh', 'w1', 'held-lock-blocking'), got)
        self.assertIn(('go/blk.go', 'w1', 'held-lock-blocking'), got)
        self.assertIn(('rs/blk.rs', 'bad_guard', 'mutex-across-await'), got)
        self.assertNotIn(('rs/blk.rs', 'good_guard', 'mutex-across-await'), got)
        self.assertIn(('rs/blk.rs', 'bad_sleep', 'async-blocking'), got)
        self.assertNotIn(('rs/blk.rs', 'good_sleep', 'async-blocking'), got)

    def test_stale_async_corpus_precision_gate(self):
        # Catches stale-async shipping enabled in production when precision falls below 50%,
        # or STALE_GUARD_RE failing on space-separated ===/!== and ctx.Err()/ctx.Done() guards.
        default_metrics = scan.measure_stale_async_precision()
        self.assertEqual(default_metrics['fp'], 0)
        self.assertEqual(default_metrics['precision'], 1.0)
        self.assertGreaterEqual(default_metrics['precision'], scan.STALE_ASYNC_MIN_PRECISION)
        self.assertTrue(default_metrics['enabled'])
        for guarded in ('if (state.selected === id)', 'if (a !== b)', 'if (ctx.Err() != nil)', 'case <-ctx.Done():'):
            self.assertIsNotNone(scan.STALE_GUARD_RE.search(guarded), guarded)
        self.assertIsNotNone(scan.OUTER_TIMEOUT_RE.search('curl --max-time 5 https://example.com'))
        self.assertIsNotNone(scan.OUTER_TIMEOUT_RE.search('client.timeout(dur)'))
        self.assertIsNotNone(scan.OUTER_TIMEOUT_RE.search('timeout = 5'))
        self.assertIsNotNone(scan.UNATTENDED_BODY_RE.search('@app.route("/x")'))
        self.assertIsNotNone(scan.UNATTENDED_BODY_RE.search('go func() { work() }()'))

        pos = _sf('ui/a.js', 'javascript',
                  'async function loadSearch(q) {\n  const r = await fetch(`/q=${q}`);\n'
                  '  el.innerHTML = await r.text();\n}\n')
        res_on = scan.scan([pos], 'p')
        self.assertTrue(res_on['coverage']['staleAsyncEnabled'])
        self.assertEqual(len(_by_det(res_on, 'stale-async')), 1)

        low_corpus = (
            ('tp1', 'javascript', 'ui/p.js', pos.text, True),
            ('fp1', 'javascript', 'ui/f1.js', pos.text, False),
            ('fp2', 'javascript', 'ui/f2.js', pos.text, False),
        )
        low_metrics = scan.measure_stale_async_precision(low_corpus)
        self.assertLess(low_metrics['precision'], 0.50)
        self.assertFalse(low_metrics['enabled'])
        res_off = scan.scan([pos], 'p', stale_async_corpus=low_corpus)
        self.assertFalse(res_off['coverage']['staleAsyncEnabled'])
        self.assertEqual(_by_det(res_off, 'stale-async'), [])

    def test_nested_python_scope_no_duplicate_attribution(self):
        # Catches ast.walk descending into nested Python defs and attributing one line to both outer
        # and inner owners, fabricating self-contending unsafe-write/blocking-lock and duplicate missing-timeout.
        files = [
            _sf('py/nested_rw.py', 'python',
                'def outer():\n'
                '    def inner():\n'
                '        open("state.json", "w").write("x")\n'
                '    inner()\n'),
            _sf('py/nested_lock.py', 'python',
                'import time\n'
                'def outer(solo_lock):\n'
                '    def inner():\n'
                '        with solo_lock:\n'
                '            time.sleep(1)\n'
                '    inner()\n'),
            _sf('py/nested_mt.py', 'python',
                'import requests\n'
                'def handle_outer(u):\n'
                '    def inner():\n'
                '        return requests.get(u)\n'
                '    return inner()\n'),
        ]
        res = scan.scan(files, 'p')
        self.assertEqual(_by_det(res, 'unsafe-write'), [])
        self.assertEqual(_by_det(res, 'blocking-lock'), [])
        mt = _by_det(res, 'missing-timeout')
        self.assertEqual([(c['path'], c['symbol']) for c in mt], [('py/nested_mt.py', 'inner')])

    def test_js_stream_write_does_not_hide_lock(self):
        # Catches LOCK_ACQUIRE_RE.search stopping at res.write() and hiding a later mutex.acquire().
        sf = _sf('js/stream_lock.js', 'javascript',
                 'function w1(res) { res.write("a"); mutex.acquire(); Atomics.wait(buf, 0, 0); }\n'
                 'function w2() { mutex.acquire(); }\n')
        bl = _by_det(scan.scan([sf], 'p'), 'blocking-lock')
        self.assertEqual([(c['symbol'], c['contender']['symbol']) for c in bl], [('w1', 'w2')])

    def test_all_groups_stable_ids_and_evidence_fingerprints(self):
        # Catches dropped timeouts, unstable sibling IDs, or fingerprints omitting contenders.
        many_files = []
        for i in range(6):
            body = 'import requests\ndef handle_req(u):\n' + ''.join(
                f'    requests.get(u + "{j}")\n' for j in range(6)
            )
            many_files.append(_sf(f'svc/f{i}.py', 'python', body))
        report = scan.scan(many_files, 'p')
        items = _by_det(report, 'missing-timeout')
        self.assertEqual(len({c['id'] for c in items}), 36)
        self.assertCountEqual([c['path'] for c in items], [f'svc/f{i}.py' for i in range(6) for _ in range(6)])
        self.assertEqual(report['coverage']['quotaDropped'], 0)

        # Target-based ID stability when one sibling is fixed
        a = _sf('svc/s.py', 'python',
                'import requests, subprocess\n'
                'def handle_req(u):\n    requests.get(u)\n    subprocess.run(["gh", "pr", "list"])\n')
        b = _sf('svc/s.py', 'python',
                'import requests, subprocess\n'
                'def handle_req(u):\n    requests.get(u, timeout=5)\n    subprocess.run(["gh", "pr", "list"])\n')
        gh_id_a = next(c['id'] for c in scan.scan([a], 'p')['candidates'] if c['witness']['target'] == 'gh')
        gh_id_b = next(c['id'] for c in scan.scan([b], 'p')['candidates'] if c['witness']['target'] == 'gh')
        self.assertEqual(gh_id_a, gh_id_b)

        # Evidence fingerprint changes when contender changes
        w1 = _sf('w.py', 'python',
                 'def save(d):\n    open("state.json", "w").write(d)\n'
                 'def reader_a():\n    return open("state.json", "r").read()\n')
        w2 = _sf('w.py', 'python',
                 'def save(d):\n    open("state.json", "w").write(d)\n'
                 'def reader_b():\n    return open("state.json", "r").read()\n')
        fp1 = _by_det(scan.scan([w1], 'p'), 'unsafe-write')[0]['evidenceFingerprint']
        fp2 = _by_det(scan.scan([w2], 'p'), 'unsafe-write')[0]['evidenceFingerprint']
        self.assertNotEqual(fp1, fp2)


class ConcurrencyGateAndVerifyTest(unittest.TestCase):
    def test_legal_fix_matrix_and_contender_requirement(self):
        # Catches illegal (detector, fix) pairs or non-ADD-TIMEOUT fixes accepted without CONTENDER.
        with tempfile.TemporaryDirectory() as td:
            src_mt = (
                'import requests\n'
                'def handle_req(u):\n'
                '    requests.get(u)\n'
            )
            src_uw = (
                'def save(d):\n'
                '    open("state.json", "w").write(d)\n'
                'def load():\n'
                '    return open("state.json", "r").read()\n'
            )
            sha = _git_repo(td, {'app/mt.py': src_mt, 'app/uw.py': src_uw})
            dossier_text = ca_mod.ssotaudit.scan_repo(td, sha, 'proj', scanner=ca_mod.scan_candidates)
            dpath = os.path.join(td, 'dossier.json')
            with open(dpath, 'w', encoding='utf-8') as fh:
                fh.write(dossier_text)
            cands = json.loads(dossier_text)['candidates']
            mt_id = next(c['id'] for c in cands if c['detector'] == 'missing-timeout')
            uw_id = next(c['id'] for c in cands if c['detector'] == 'unsafe-write')

            # 1. Illegal fix for missing-timeout (ATOMIC-WRITE) must be rejected.
            t1 = os.path.join(td, 'j1.txt')
            with open(t1, 'w', encoding='utf-8') as fh:
                fh.write(_judge_block(mt_id, 'Network/DB', 'Hangs forever', 'ATOMIC-WRITE',
                                      ('app/mt.py', 3, 'handle_req', '    requests.get(u)')))
            out1 = json.loads(ca_mod.check_judge_output(td, sha, dpath, t1))
            self.assertEqual(out1['findings'], [])
            self.assertTrue(any('ATOMIC-WRITE is not allowed for detector missing-timeout' in s['why']
                                for s in out1['skipped']))

            # 2. ADD-TIMEOUT without CONTENDER is allowed.
            t2 = os.path.join(td, 'j2.txt')
            with open(t2, 'w', encoding='utf-8') as fh:
                fh.write(_judge_block(mt_id, 'Network/DB', 'Hangs forever', 'ADD-TIMEOUT',
                                      ('app/mt.py', 3, 'handle_req', '    requests.get(u)')))
            out2 = json.loads(ca_mod.check_judge_output(td, sha, dpath, t2))
            self.assertEqual(len(out2['findings']), 1)

            # 3. ATOMIC-WRITE without CONTENDER must be rejected.
            t3 = os.path.join(td, 'j3.txt')
            with open(t3, 'w', encoding='utf-8') as fh:
                fh.write(_judge_block(uw_id, 'File state', 'Corrupts state', 'ATOMIC-WRITE',
                                      ('app/uw.py', 2, 'save', '    open("state.json", "w").write(d)')))
            out3 = json.loads(ca_mod.check_judge_output(td, sha, dpath, t3))
            self.assertEqual(out3['findings'], [])
            self.assertTrue(any('CONTENDER is required for fix ATOMIC-WRITE' in s['why']
                                for s in out3['skipped']))

            # 4. ATOMIC-WRITE WITH CONTENDER is accepted.
            t4 = os.path.join(td, 'j4.txt')
            with open(t4, 'w', encoding='utf-8') as fh:
                fh.write(_judge_block(uw_id, 'File state', 'Corrupts state', 'ATOMIC-WRITE',
                                      ('app/uw.py', 2, 'save', '    open("state.json", "w").write(d)'),
                                      ('app/uw.py', 4, 'load', '    return open("state.json", "r").read()')))
            out4 = json.loads(ca_mod.check_judge_output(td, sha, dpath, t4))
            self.assertEqual(len(out4['findings']), 1)

    def test_verify_finding_uncapped_missing_and_moved(self):
        # Catches verify_finding capping results, falsely verifying deleted files/symbols,
        # or falsely verifying code moved to a new ID under the same detector, path, and owner.
        with tempfile.TemporaryDirectory() as td:
            many = 'import requests\ndef handle_req(u):\n' + ''.join(
                f'    requests.get(u + "{i}")\n' for i in range(6)
            )
            scan_sha = _git_repo(td, {'app/s.py': many})
            files_orig, _ = auditcommon.load_files(td, scan_sha, None)
            all_orig = scan.scan(files_orig, 'proj')['candidates']
            # Pick the 6th candidate to check replay of late matches.
            last = all_orig[-1]
            stored = json.dumps({
                'pairId': last['id'],
                'scanSha': scan_sha,
                'site': last['site'],
                'contender': last['contender'],
            })

            def _run_verify(head_sha, payload=stored, pid=last['id'], sp='app/s.py', sym='handle_req'):
                with patch.object(sys, 'stdin', io.StringIO(payload)):
                    return json.loads(ca_mod.verify_finding(td, head_sha, 'proj', pid, sp, '', None, sym, None))

            # Unchanged -> Still present
            self.assertEqual(_run_verify(scan_sha)['status'], 'Still present')

            # Fixed properly -> Verified
            fixed = 'import requests\ndef handle_req(u):\n    requests.get(u, timeout=5)\n'
            fix_sha = _commit_files(td, {'app/s.py': fixed}, 'add timeouts')
            self.assertEqual(_run_verify(fix_sha)['status'], 'Verified')

            # Same detector, path, and owner gains a NEW ID -> Could not verify (moved code)
            moved = 'import subprocess\ndef handle_req(u):\n    subprocess.run(["gh", "pr", "list"])\n'
            moved_sha = _commit_files(td, {'app/s.py': moved}, 'replace with new unbounded call')
            res_moved = _run_verify(moved_sha)
            self.assertEqual(res_moved['status'], 'Could not verify')
            self.assertIn('gained new ID', res_moved['reason'])

            # Symbol disappears -> Could not verify
            renamed = 'import requests\ndef handle_other(u):\n    requests.get(u, timeout=5)\n'
            ren_sha = _commit_files(td, {'app/s.py': renamed}, 'rename symbol')
            self.assertEqual(_run_verify(ren_sha)['status'], 'Could not verify')

            # File deleted -> Could not verify
            subprocess.run(['git', '-C', td, 'rm', '-q', 'app/s.py'], check=True)
            subprocess.run(['git', '-C', td, 'commit', '-qm', 'delete file'], check=True)
            del_sha = subprocess.check_output(['git', '-C', td, 'rev-parse', 'HEAD'], text=True).strip()
            self.assertEqual(_run_verify(del_sha)['status'], 'Could not verify')

    def test_verify_finding_unparseable_or_generated_contender(self):
        # Catches verify_finding failing open to Verified when a cross-file contender has a syntax error
        # or is skipped as @generated at HEAD.
        with tempfile.TemporaryDirectory() as td:
            writer = 'def save(d):\n    open("state.json", "w").write(d)\n'
            reader = 'def load():\n    return open("state.json", "r").read()\n'
            scan_sha = _git_repo(td, {'app/writer.py': writer, 'app/reader.py': reader})
            files_orig, _ = auditcommon.load_files(td, scan_sha, None)
            uw = _by_det(scan.scan(files_orig, 'proj'), 'unsafe-write')[0]
            self.assertEqual(uw['contender']['path'], 'app/reader.py')
            stored = json.dumps({
                'pairId': uw['id'],
                'scanSha': scan_sha,
                'site': uw['site'],
                'contender': uw['contender'],
            })

            def _run_verify(head_sha):
                with patch.object(sys, 'stdin', io.StringIO(stored)):
                    return json.loads(ca_mod.verify_finding(
                        td, head_sha, 'proj', uw['id'], 'app/writer.py', 'app/reader.py', None, 'save', 'load',
                    ))

            self.assertEqual(_run_verify(scan_sha)['status'], 'Still present')

            bad_sha = _commit_files(td, {'app/reader.py': 'def load(:\n'}, 'syntax error in contender')
            res_bad = _run_verify(bad_sha)
            self.assertEqual(res_bad['status'], 'Could not verify')
            self.assertIn('parse error', res_bad['reason'])

            gen_sha = _commit_files(td, {'app/reader.py': '# @generated\n' + reader}, 'generated contender')
            res_gen = _run_verify(gen_sha)
            self.assertEqual(res_gen['status'], 'Could not verify')
            self.assertIn('skipped', res_gen['reason'])


if __name__ == '__main__':
    unittest.main()
