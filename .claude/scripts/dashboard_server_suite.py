# SPDX-License-Identifier: Apache-2.0
# Suite machine validation and workflow command scripts shared by dashboard_server_control.py.
import re
import shlex

import dashboard_server_base as _base

WORKFLOW_BRANCH = 'conveyor/suite-workflow'
WORKFLOW_PATH = '.github/workflows/conveyor-suite.yml'
WORKFLOW_PR_NUM = re.compile(r'[1-9][0-9]{0,8}')
ACTIONS_MACHINES = re.compile(r'[1-9]|[1-9][0-9]|1[0-9]{2}|2[0-4][0-9]|25[0-6]')


def suite_word(x, first, extra, longest):
    """Whether x is one word of control suite-machine: ASCII letters and digits and the characters extra, the first
    of them a letter, a digit or one of first, at most longest long."""
    def alnum(c):
        return c.isascii() and c.isalnum()
    return 0 < len(x) <= longest and (alnum(x[0]) or x[0] in first) and all(alnum(c) or c in extra for c in x)


def suite_dir_ok(x):
    """Whether x is a folder control suite-machine --dir takes: ~, a folder under ~/ or a full path."""
    rest = x.removeprefix('~')
    return x == '~' or (len(x) <= 256 and rest.startswith('/') and all((c.isascii() and c.isalnum()) or c in '._/@+-' for c in rest))


def setup_at_ok(x):
    """Whether x is a devbox's set-up time, as control suite-machine reads it: 2026-11-20T15:04:00Z (digits and colons)."""
    digits = '0123456789'
    return (len(x) == 20 and x[4] == x[7] == '-' and x[10] == 'T' and x[19] == 'Z'
            and all(c in digits for c in x[:4] + x[5:7] + x[8:10]) and all(c in digits + ':' for c in x[11:19]))


def suite_ok(a, v):
    n = len(v)
    if a == 'atonce':  # the test files a parallel release suite runs at once
        return n == 1 and v[0].isascii() and v[0].isdigit() and v[0][0] != '0' and len(v[0]) <= 3
    if a == 'suite-mode':  # how a release's suite runs its test files when the press names no mode
        return v in (['serial'], ['parallel'])
    if a == 'suite-machine':  # where a release's suite runs, as `control suite-machine` takes it (the host checks again)
        if v in (['local'], ['devbox'], ['actions']):
            return True
        if v[:1] == ['actions']:
            return n == 3 and v[1] == '--machines' and ACTIONS_MACHINES.fullmatch(v[2]) is not None
        if v[:1] == ['devbox'] and n % 2 == 1 and n > 1:
            # --size <size> (such as 4x8), --box <a devbox the account has> and --setup-at <time> (the Board's Undo putting the
            # box's set-up time back), each once; the host checks the rest
            o = v[1::2]
            ok = {'--size': lambda x: suite_word(x, '', '._-', 20), '--box': lambda x: suite_word(x, '', '._-', 128), '--setup-at': setup_at_ok}
            return len(set(o)) == len(o) and all(k in ok and ok[k](x) for k, x in zip(o, v[2::2])) and ('--setup-at' not in o or '--size' in o)
        # An ssh target is user@host or a host, never one ssh reads as an option: it does not start with a dash.
        return v[:1] == ['ssh'] and n in (2, 4) and suite_word(v[1], '._', '._@-', 128) and (n == 2 or (v[2] == '--dir' and suite_dir_ok(v[3])))
    if a == 'suite-machine-check':
        return v in ([], ['--no-create'], ['--actions'], ['--actions', '--no-create'], ['--no-create', '--actions'])
    if a in ('suite-workflow-show', 'suite-workflow-add'):
        return v == []
    if a == 'suite-workflow-merge':
        return n == 1 and WORKFLOW_PR_NUM.fullmatch(v[0]) is not None
    return None


def suite_workflow_script(action, args, conv, main, record=''):
    if action == 'suite-workflow-show':
        return f'{conv} suite-machine workflow show'
    if action == 'suite-workflow-add':
        return f'{conv} suite-machine workflow add'
    pr = shlex.quote(args[0])
    branch = shlex.quote(WORKFLOW_BRANCH)
    wf_path = shlex.quote(WORKFLOW_PATH)
    rec = shlex.quote(record or main)
    code = shlex.quote(main + '/conveyor')
    tracker_sh = shlex.quote(main + '/conveyor/lib/tracker.sh')
    # Verify via the engine's own read-only check that this PR is the one workflow add opened,
    # authenticate API reads through gh_run() (tracker.authRef), verify the PR changes only the workflow
    # file matching `suite-machine workflow show`, and merge with --match-head-commit.
    return (
        f'{_base.portable_path(main)}'
        f'MAIN={rec} CODE={code}\n'
        f'. {tracker_sh} || {{ echo "conveyor: suite-workflow merge: could not load tracker helper; nothing merged" >&2; exit 1; }}\n'
        f'n={pr}\n'
        f'wf_path={wf_path}\n'
        f'o=$({conv} suite-machine check --json --no-create --actions) || [ $? = 1 ]; '
        '[ -n "$o" ] || { echo "conveyor: suite-workflow merge: could not check the workflow pull request; nothing merged" >&2; exit 1; }\n'
        'wf_state=$(jq -r \'.workflow.state // ""\' <<<"$o" 2>/dev/null) || { echo "conveyor: suite-workflow merge: invalid check output; nothing merged" >&2; exit 1; }\n'
        'wf_pr=$(jq -r \'.workflow.pr // ""\' <<<"$o" 2>/dev/null)\n'
        'wf_url=$(jq -r \'.workflow.url // ""\' <<<"$o" 2>/dev/null)\n'
        'if [ "$wf_state" != "in_pr" ] || [ "$wf_pr" != "$n" ]; then\n'
        '  echo "conveyor: suite-workflow merge: pull request #$n is not the open pull request that workflow add opened; nothing merged" >&2\n'
        '  exit 2\n'
        'fi\n'
        'if ! [[ $wf_url =~ ^https://([^/]+)/([^/]+/[^/]+)/pull/([1-9][0-9]*)$ ]] || [ "${BASH_REMATCH[3]}" != "$n" ]; then\n'
        '  echo "conveyor: suite-workflow merge: pull request #$n has no valid GitHub URL from the check; nothing merged" >&2\n'
        '  exit 2\n'
        'fi\n'
        'gh_host=${BASH_REMATCH[1]}; slug=${BASH_REMATCH[2]}\n'
        'repo_json=$(GH_HOST="$gh_host" gh_run --timeout 20 api "repos/$slug" 2>&1) || { echo "conveyor: suite-workflow merge: could not read repository $slug; nothing merged" >&2; exit 1; }\n'
        'base=$(jq -er \'.default_branch | strings | select(length > 0)\' <<<"$repo_json" 2>/dev/null) || { echo "conveyor: suite-workflow merge: repository $slug has no default branch; nothing merged" >&2; exit 1; }\n'
        'pr_json=$(GH_HOST="$gh_host" gh_run --timeout 20 api "repos/$slug/pulls/$n" 2>&1) || { echo "conveyor: suite-workflow merge: could not read pull request #$n; nothing merged" >&2; exit 1; }\n'
        f'head_sha=$(jq -er --argjson n "$n" --arg b {branch} --arg s "$slug" --arg base "$base" '
        '\'select(.number == $n and .state == "open" and .head.ref == $b and ((.head.repo.full_name // "") | ascii_downcase) == ($s | ascii_downcase) and .base.ref == $base and .changed_files == 1) '
        '| .head.sha | strings | select(test("^[0-9a-fA-F]{4,64}$"))\' <<<"$pr_json" 2>/dev/null) '
        '|| { echo "conveyor: suite-workflow merge: pull request #$n does not match the open workflow branch with one changed file; nothing merged" >&2; exit 2; }\n'
        'files_json=$(GH_HOST="$gh_host" gh_run --timeout 20 api "repos/$slug/pulls/$n/files?per_page=2" 2>&1) || { echo "conveyor: suite-workflow merge: could not read files of pull request #$n; nothing merged" >&2; exit 1; }\n'
        'jq -e --arg p "$wf_path" \'arrays | length == 1 and .[0].filename == $p and (.[0].status == "added" or .[0].status == "modified") and ((.[0].previous_filename // null) == null)\' <<<"$files_json" >/dev/null 2>&1 '
        '|| { echo "conveyor: suite-workflow merge: pull request #$n must change only $wf_path; nothing merged" >&2; exit 2; }\n'
        f'expected=$({conv} suite-machine workflow show) || {{ echo "conveyor: suite-workflow merge: could not render expected workflow file; nothing merged" >&2; exit 1; }}\n'
        'exp_cmp=$(printf \'%s\' "$expected" | jq -Rrs \'sub("\\n+$"; "")\') || { echo "conveyor: suite-workflow merge: could not read expected workflow file; nothing merged" >&2; exit 1; }\n'
        'wf_json=$(GH_HOST="$gh_host" gh_run --timeout 20 api "repos/$slug/contents/$wf_path?ref=$head_sha" 2>&1) || { echo "conveyor: suite-workflow merge: could not read $wf_path on pull request #$n; nothing merged" >&2; exit 1; }\n'
        'wf_b64=$(jq -er --arg p "$wf_path" \'select(.type == "file" and .encoding == "base64" and .path == $p) | .content | strings | select(length > 0)\' <<<"$wf_json" 2>/dev/null) '
        '|| { echo "conveyor: suite-workflow merge: pull request #$n has no readable base64 workflow file at $wf_path; nothing merged" >&2; exit 2; }\n'
        'wf_b64=${wf_b64//[$' + r"'\n\r'" + ']/}\n'
        'wf_tmp=$(mktemp) || { echo "conveyor: suite-workflow merge: could not create temp file; nothing merged" >&2; exit 1; }\n'
        'trap \'rm -f "$wf_tmp"\' EXIT\n'
        'if ! printf \'%s\' "$wf_b64" | base64 -d >"$wf_tmp" 2>/dev/null && ! printf \'%s\' "$wf_b64" | base64 -D >"$wf_tmp" 2>/dev/null; then\n'
        '  echo "conveyor: suite-workflow merge: could not decode $wf_path on pull request #$n; nothing merged" >&2\n'
        '  exit 2\n'
        'fi\n'
        'wf_cmp=$(jq -Rrs \'sub("\\n+$"; "")\' "$wf_tmp" 2>/dev/null) || { echo "conveyor: suite-workflow merge: could not read decoded workflow file; nothing merged" >&2; exit 2; }\n'
        'if [ "$wf_cmp" != "$exp_cmp" ]; then\n'
        '  echo "conveyor: suite-workflow merge: $wf_path on pull request #$n does not match the workflow template; nothing merged" >&2\n'
        '  exit 2\n'
        'fi\n'
        f'GH_HOST="$gh_host" {conv} gh-write pr merge "$n" --repo "$slug" --merge --match-head-commit "$head_sha"\n'
    )
