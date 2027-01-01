# SPDX-License-Identifier: Apache-2.0
"""Self-tests for .conveyor/checks/contracts.sh."""
import os
import sys
import tempfile


def write_fx(root, rel, content):
    full = os.path.join(root, rel)
    os.makedirs(os.path.dirname(full), exist_ok=True)
    with open(full, 'w', encoding='utf-8') as f:
        f.write(content)


def write_term_fixture(d, snippet):
    # Check 1 (F1/E3): SSH_WRAPPER_BASELINE exempts only the exact jq line in _term_expected_remote(),
    # not a bare gh or second jq appended later in the same implicitly concatenated cmd tuple.
    write_fx(d, '.claude/scripts/dashboard_server_term_foreman.py', f'''
def _term_expected_remote(primary_main, target):
    cmd = (
        f'cd {{shlex.quote(primary_main)}} || exit 1; '
        'r=$(jq -r \\'.remote // "origin" | strings\\' .conveyor/project.json 2>/dev/null); '
        'git remote get-url -- "${{r:-origin}}"' {snippet}
    )
    return run_script(['ssh', '-o', 'BatchMode=yes', '--', target, cmd], 10)
''')


def _write_ssh_fixtures(d):
    # Check 1: bare mapfile, jq, gh, portable.sh without p_path, jq before portable_path,
    # and two jq calls on one line must all fail with file:line.
    write_fx(d, '.claude/scripts/dashboard_server_base.py', '''
def portable_path(main):
    return f'. {main}/conveyor/lib/portable.sh && p_path || exit 1; '
''')
    write_fx(d, '.claude/scripts/dashboard_server_bad.py', '''
def bad_mapfile_script(conv):
    return f'mapfile -t a < f && {conv}'

def bad_jq_script(conv):
    return f'{conv} health | jq -r .x'

def bad_gh_script(conv):
    return f'b=$(gh issue view 1 --json body)'

def bad_no_ppath_script(main):
    return f'. {main}/conveyor/lib/portable.sh && jq -r .x f'

def bad_order_script(main):
    return f'jq -r .x f; {portable_path(main)}'

def bad_two_same_line_script(f):
    return f'r=$(jq -r .a {f}); s=$(jq -r .b {f})'
''')
    # Check 1: portable_path prefix, callee helper, and caller-prepended prefix must pass.
    write_fx(d, '.claude/scripts/dashboard_server_good.py', '''
def good_prefix(main):
    return portable_path(main) + 'x=1; '

def good_direct_script(main):
    return portable_path(main) + 'jq -r .x f && gh issue view 1'

def good_callee_script(main):
    return good_prefix(main) + 'jq -e .ok f'

def good_inner_script(card):
    return f'jq -e --arg c {card} .ok f'

def good_caller_script(main, card):
    p = globals()["portable_path"](main)
    return p + good_inner_script(card)
''')
    # Check 1: raw ['ssh', ..., cmd] argv, inline host_argv/plan_host calls (E1), and variable concat.
    write_fx(d, '.claude/scripts/dashboard_server_ssh_e1.py', '''
def bad_raw_ssh(target, p):
    cmd = f'cd {p} && jq -r .remote .conveyor/project.json'
    return run_script(['ssh', '-o', 'BatchMode=yes', '--', target, cmd], 10)

def bad_assign_host_argv(target, f):
    run = g['run_script'](g['host_argv'](target, f'jq -r .x {f}'), 10)
    return run

def bad_return_plan_host(self, h, t, f):
    return self.plan_host(h, t, f'jq -r .x {f}', 10)

def bad_var_concat_ssh(target):
    a = 'jq -r .a f; '
    b = a + 'gh issue view 1'
    return run_script(['ssh', '-o', 'BatchMode=yes', '--', target, b], 10)

def good_assign_host_argv(main, target, f):
    run = g['run_script'](g['host_argv'](target, portable_path(main) + f'jq -r .x {f}'), 10)
    return run

def good_raw_ssh(main, target, p):
    cmd = portable_path(main) + f'cd {p} && jq -r .remote .conveyor/project.json'
    return run_script(['ssh', '-o', 'BatchMode=yes', '--', target, cmd], 10)
''')
    write_term_fixture(d, "'; gh issue view 1; ' '; jq -r .x f; '")
    # Check 1 (F1/E3): a bare 'gh issue view 1; ' added on its own line inside cmd also fails on its line.
    write_fx(d, '.claude/scripts/dashboard_server_term_multiline.py', '''
def term_multiline_extra(primary_main, target):
    cmd = (
        f'cd {shlex.quote(primary_main)} || exit 1; '
        'gh issue view 1; '
        'git remote get-url -- "${r:-origin}"'
    )
    return run_script(['ssh', '-o', 'BatchMode=yes', '--', target, cmd], 10)
''')


def _write_records_fixtures(d):
    # Check 2: direct records[].main local-fs checks in Python (including conveyor_host and records_from_host) and shell must fail.
    write_fx(d, 'conveyor/pylib/bad_rec.py', '''
import os
def bad(host):
    recs = host.get("records")
    for r in recs:
        if os.path.isdir(r["main"]):
            return r["main"]

def bad_conveyor_host(repo):
    host, target, engine, records = g['conveyor_host']()
    if os.path.isdir(records[repo]):
        return records[repo]

def bad_conveyor_host_items():
    _, _, _, records = g['conveyor_host']()
    for repo, m in sorted(records.items()):
        if os.path.isdir(m):
            return m

def bad_records_from_host(cfg):
    for r in records_from_host(cfg):
        if os.path.isdir(r['main']):
            return r['main']
''')
    write_fx(d, 'conveyor/lib/bad_rec.sh', '''
bad_fn() {
  local m
  while IFS= read -r m; do
    [ -d "$m" ] && echo "$m"
  done < <(jq -r '.records[].main' "$HOST")
}
''')
    # Check 2: a NEW check added inside a baselined scope (paths.sh <top>) must still fail (E3).
    write_fx(d, 'conveyor/lib/paths.sh', '''
while IFS= read -r m; do
  [ -d "$m" ] && echo "$m"
done < <(jq -r '.records[].main' "$HOST")
''')
    # Check 2: canonical helpers and pure JSON extraction must pass.
    write_fx(d, 'conveyor/pylib/local_checkout.py', '''
import os
def ok(host):
    recs = host.get("records")
    for r in recs:
        if os.path.isdir(r["main"]):
            return r["main"]
''')
    write_fx(d, 'conveyor/pylib/pure_read.py', '''
def ok(host):
    recs = host.get("records")
    return [(r["repo"], r["main"]) for r in recs]
''')


EXPECTED_HITS = (
    '.claude/scripts/dashboard_server_bad.py:3:',
    '.claude/scripts/dashboard_server_bad.py:6:',
    '.claude/scripts/dashboard_server_bad.py:9:',
    '.claude/scripts/dashboard_server_bad.py:12:',
    '.claude/scripts/dashboard_server_bad.py:15:',
    '.claude/scripts/dashboard_server_ssh_e1.py:3:',
    '.claude/scripts/dashboard_server_ssh_e1.py:7:',
    '.claude/scripts/dashboard_server_ssh_e1.py:11:',
    '.claude/scripts/dashboard_server_ssh_e1.py:14: SSH wrapper bad_var_concat_ssh() invokes "jq"',
    '.claude/scripts/dashboard_server_ssh_e1.py:15: SSH wrapper bad_var_concat_ssh() invokes "gh"',
    '.claude/scripts/dashboard_server_term_foreman.py:6: SSH wrapper _term_expected_remote() invokes "gh"',
    '.claude/scripts/dashboard_server_term_foreman.py:6: SSH wrapper _term_expected_remote() invokes "jq"',
    '.claude/scripts/dashboard_server_term_multiline.py:5: SSH wrapper term_multiline_extra() invokes "gh"',
    'conveyor/pylib/bad_rec.py:6:',
    'conveyor/pylib/bad_rec.py:11:',
    'conveyor/pylib/bad_rec.py:17:',
    'conveyor/pylib/bad_rec.py:22:',
    'conveyor/lib/bad_rec.sh:5:',
    'conveyor/lib/paths.sh:3:',
)

FORBIDDEN_HITS = (
    'dashboard_server_good.py',
    'good_assign_host_argv',
    'good_raw_ssh',
    '.claude/scripts/dashboard_server_term_foreman.py:4:',
    '.claude/scripts/dashboard_server_term_foreman.py:5:',
    'conveyor/pylib/local_checkout.py',
    'conveyor/pylib/pure_read.py',
)


def self_test(scan):
    with tempfile.TemporaryDirectory() as d:
        _write_ssh_fixtures(d)
        _write_records_fixtures(d)
        errs = scan(d)
        joined = '\n'.join(errs)
        for want in EXPECTED_HITS:
            if want not in joined:
                print(f'FAIL [contracts]: self-test expected {want!r} in:\n{joined}', file=sys.stderr)
                return 1
        # Bug F1/E3: two distinct unprefixed jq hits on the same line must both be reported.
        if joined.count('.claude/scripts/dashboard_server_bad.py:18:') != 2:
            print(f'FAIL [contracts]: self-test expected 2 hits on bad_two_same_line_script line 18 in:\n{joined}', file=sys.stderr)
            return 1
        # Bug F1/E3: variable reuse in bad_var_concat_ssh must report jq once, not twice.
        if joined.count('.claude/scripts/dashboard_server_ssh_e1.py:14:') != 1:
            print(f'FAIL [contracts]: self-test expected 1 hit on bad_var_concat_ssh line 14 in:\n{joined}', file=sys.stderr)
            return 1
        for forbid in FORBIDDEN_HITS:
            if forbid in joined:
                print(f'FAIL [contracts]: self-test unexpected hit {forbid!r} in:\n{joined}', file=sys.stderr)
                return 1
    return 0
