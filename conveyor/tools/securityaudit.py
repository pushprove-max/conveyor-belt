# SPDX-License-Identifier: Apache-2.0
"""Audit code security at a pinned commit, redact judge worktrees, check evidence, or verify fixes."""
import argparse
import json
import os
import re
import sys
from functools import partial

HERE = os.path.dirname(os.path.abspath(__file__))
ENGINE = os.path.dirname(HERE)
if HERE not in sys.path:
    sys.path.insert(0, HERE)
if ENGINE not in sys.path:
    sys.path.insert(0, ENGINE)

import auditcommon
import commitaudit as ca
import securityaudit_scan as scan
import ssotaudit
import ssotaudit_gate as gate
from pylib.snapshot.facts import writeatomic

PAIR_ID_RE = re.compile(
    r'^(untrusted-command|untrusted-query|untrusted-markup|untrusted-path|untrusted-url|'
    r'unsafe-decode|authz-parity|weak-verification|exposed-secret|ci-privilege):[0-9a-f]{16}$'
)
SKIP_CODES = frozenset({'guarded', 'trusted-input', 'unreachable', 'not-production', 'intended'})
_SKIP_FIX_LABEL = 'PARAMETERIZE, CONTAIN-PATH, ALLOWLIST, ADD-CHECK or SAFE-API (optionally with ", LINT-GUARD")'


def parse_security_skip(text):
    """Allow only `<pairId> | <allowlisted code> | <one-line reason>` and reject refusal prose."""
    if not isinstance(text, str):
        raise TypeError('SKIP must be a string')
    parts = text.split('|', 2)
    if len(parts) != 3:
        raise ValueError(
            f'expected <pairId> | <{"|".join(sorted(SKIP_CODES))}> | <one-line reason>'
        )
    pid = auditcommon._unquote_val(parts[0])
    code = auditcommon._unquote_val(parts[1]).lower()
    reason = parts[2].strip()
    if not PAIR_ID_RE.fullmatch(pid):
        raise ValueError(f'invalid security pairId "{pid}"')
    if code not in SKIP_CODES:
        raise ValueError(f'SKIP code "{code}" is not one of {", ".join(sorted(SKIP_CODES))}')
    if not reason or any(c in reason for c in '\r\x00\n'):
        raise ValueError('SKIP reason must be a single non-empty line')
    if auditcommon.is_refusal_prose(reason) or auditcommon.is_refusal_prose(text):
        raise ValueError('SKIP reason contains refusal prose')
    return {'pairId': pid, 'why': f'{code}: {reason}', 'skipCode': code}


SPEC = auditcommon.AuditSpec(
    name='security',
    pair_id_re=PAIR_ID_RE,
    kinds=frozenset({'Injection', 'Access control', 'Path or URL', 'Decoding', 'Verification'}),
    conditions=frozenset({'Anyone', 'Signed-in user', 'Local or CI input'}),
    fix_re=re.compile(r'^(PARAMETERIZE|CONTAIN-PATH|ALLOWLIST|ADD-CHECK|SAFE-API)(?:\s*,\s*(LINT-GUARD))?$'),
    fix_description=_SKIP_FIX_LABEL,
    primary='SITE',
    secondary='CONTEXT',
    secondary_optional=True,
    text_fields=(
        ('TRUST BOUNDARY', 'trustBoundary'),
        ('DATAFLOW', 'dataflow'),
        ('CHECKED', 'checked'),
        ('IMPACT', 'impact'),
    ),
    extra_exts=scan.EXTRA_EXTS,
    extra_names=scan.EXTRA_NAMES,
    parse_skip=parse_security_skip,
)


def _bind_security(pid, site, context, locations):
    if len(locations) > 1 and context is None:
        return f'FINDING {pid}: CONTEXT is required when the scanner supplies context locations'
    return gate.bind_sides(pid, site, context, locations, spec=SPEC)


def _build_direct_card(n, finding):
    site = finding['site']
    loc = f'`{site["path"]}:{site["startLine"]}`'
    if finding['detector'] == 'exposed-secret':
        action = 'Remove the hardcoded secret, read it from a secret store or environment variable, and rotate the exposed credential.'
        done = f'- {loc} no longer contains the hardcoded credential, and rotation is noted.'
    else:
        action = 'Restrict the privileged workflow or container configuration so untrusted input cannot execute with elevated privileges.'
        done = f'- {loc} removes the privileged CI/container exposure while preserving the intended workflow.'
    body = (
        f'## Cause\n{finding["dataflow"]}\n\n'
        f'## Design\n{action}\n\n'
        f'Trust boundary: {finding["trustBoundary"]}\n'
        f'Checked: {finding["checked"]}\n'
        f'Impact: {finding["impact"]}\n\n'
        f'Evidence ({finding["cwe"]}):\n```\n{site["quote"]}\n```\n\n'
        f'## Done when\n{done}'
    )
    return {
        'n': n,
        'title': scan.redact_secrets(finding['summary'])[:200],
        'pairId': finding['pairId'],
        'kind': finding['kind'],
        'condition': finding['condition'],
        'fix': finding['fix'],
        'lintGuard': False,
        'direct': True,
        'forceHeld': False,
        'body': scan.redact_secrets(body),
    }


def _redact_candidate(cand):
    """Strip any raw secret text from a candidate dict before writing batch dossiers."""
    out = dict(cand)
    for k in ('key',):
        if isinstance(out.get(k), str):
            out[k] = scan.redact_secrets(out[k])
    return out


_LAST_DIRECT = {'direct': [], 'directCards': []}


def scan_candidates(root, sha, project, area, exclude_ids, fingerprints):
    project = project or os.path.basename(root) or 'repo'
    corpus, skipped = auditcommon.load_corpus(
        root, sha, extra_exts=scan.EXTRA_EXTS, extra_names=scan.EXTRA_NAMES,
    )
    result = scan.scan(corpus, project, area=area, exclude_ids=exclude_ids, fingerprints=fingerprints)
    cov = result['coverage']
    skipped['parseErrors'] += cov.pop('parseErrors')
    direct = result['direct']
    direct_cards = [_build_direct_card(i, f) for i, f in enumerate(direct, 1)]
    _LAST_DIRECT['direct'] = direct
    _LAST_DIRECT['directCards'] = direct_cards
    meta = {
        'version': ssotaudit.VERSION,
        'project': project,
        'sha': sha,
        'area': area,
        'skipped': skipped,
        **cov,
    }
    actionable = [_redact_candidate(c) for c in result['candidates']]
    return meta, actionable


def scan_repo(repo, sha_ref='HEAD', project=None, area=None, max_groups=ssotaudit.MAX_GROUPS,
              max_bytes=ssotaudit.MAX_BYTES, exclude_ids=None, batches_dir=None,
              max_batches=ssotaudit.MAX_BATCHES, fingerprints=None):
    """Scan repo at pinned SHA; keep direct findings in the manifest only, never in batch-*.json."""
    _LAST_DIRECT['direct'] = []
    _LAST_DIRECT['directCards'] = []
    text = ssotaudit.scan_repo(
        repo, sha_ref, project, area, max_groups, max_bytes,
        exclude_ids=exclude_ids, batches_dir=batches_dir, max_batches=max_batches,
        fingerprints=fingerprints, scanner=scan_candidates,
    )
    doc = json.loads(text)
    doc['direct'] = _LAST_DIRECT['direct']
    doc['directCards'] = _LAST_DIRECT['directCards']
    return auditcommon._serialize(doc)


def redact_worktree(wt_dir):
    """Overwrite secret spans in regular non-binary files of the detached judge worktree."""
    if not os.path.isdir(wt_dir) or os.path.islink(wt_dir):
        raise ValueError(f'--redact-worktree {wt_dir!r} is not a directory')
    redacted_files = 0
    for dirpath, dirnames, filenames in os.walk(wt_dir, followlinks=False):
        dirnames[:] = [d for d in dirnames if d != '.git' and not os.path.islink(os.path.join(dirpath, d))]
        for name in filenames:
            path = os.path.join(dirpath, name)
            if os.path.islink(path) or not os.path.isfile(path):
                continue
            with open(path, 'rb') as fh:
                raw = fh.read()
            if auditcommon.is_binary_bytes(raw):
                continue
            try:
                text = raw.decode('utf-8')
                errors = 'strict'
            except UnicodeDecodeError:
                text = raw.decode('utf-8', 'surrogateescape')
                errors = 'surrogateescape'
            masked = scan.redact_worktree_text(text)
            if masked != text:
                with open(path, 'wb') as fh:
                    fh.write(masked.encode('utf-8', errors))
                redacted_files += 1
    return redacted_files


check_judge_output = partial(gate.check_judge_output, spec=SPEC, bind=_bind_security)


def _check_path_state(root, sha, path):
    """Return None if path is a readable, regular, non-binary blob at sha, else a reason string."""
    if not path or not auditcommon._valid_repo_path(path):
        return 'missing or invalid path'
    entries = auditcommon.list_tree(root, sha, path)
    exact = [e for e in entries if e[4] == path]
    if not exact:
        return f'{path} is deleted or moved'
    mode, typ, oid, size, _ = exact[0]
    if mode == '120000':
        return f'{path} is a symlink'
    if mode not in ('100644', '100755') or typ != 'blob':
        return f'{path} is not a regular file'
    if size > auditcommon.MAX_BLOB_BYTES:
        return f'{path} exceeds max readable size'
    blobs = auditcommon.batch_read_blobs(root, [oid])
    raw = blobs.get(oid)
    if raw is None:
        return f'{path} could not be read'
    if auditcommon.is_binary_bytes(raw):
        return f'{path} is binary'
    return None


def verify_finding(repo, sha_ref, project, pair_id, site_path='', context_path='', area=None,
                   site_symbol=None, context_symbol=None):
    """Conservatively verify a stored security finding against original scanSha and head."""
    root = ca.git(repo, 'rev-parse', '--show-toplevel')
    sha = ca.revision(root, sha_ref, '--sha')

    def result(status, reason):
        return json.dumps({'status': status, 'sha': sha, 'reason': f'{reason} at {sha[:12]}'}) + '\n'

    if not PAIR_ID_RE.fullmatch(pair_id):
        return result('Could not verify', f'invalid pair ID {pair_id}')
    raw_in = sys.stdin.read()
    if not raw_in.strip():
        return result('Could not verify', 'missing stored finding JSON on stdin')
    try:
        finding = json.loads(raw_in)
    except json.JSONDecodeError as exc:
        return result('Could not verify', f'invalid finding JSON on stdin: {exc.msg}')
    if not isinstance(finding, dict) or finding.get('pairId') != pair_id:
        return result('Could not verify', 'missing or mismatched stored security finding')
    scan_sha_ref = finding.get('scanSha')
    if not isinstance(scan_sha_ref, str) or not scan_sha_ref.strip():
        return result('Could not verify', 'missing scanSha on stored finding')
    try:
        scan_sha = ca.revision(root, scan_sha_ref, '--sha')
    except ValueError as exc:
        return result('Could not verify', f'invalid scanSha: {exc}')

    f_site = finding.get('site') if isinstance(finding.get('site'), dict) else {}
    f_ctx = finding.get('context') if isinstance(finding.get('context'), dict) else {}
    target_path = site_path or f_site.get('path', '')
    ctx_path = context_path or f_ctx.get('path', '')
    proj = project or os.path.basename(root) or 'repo'

    # Confirm the target file was readable and the finding existed at scanSha.
    orig_err = _check_path_state(root, scan_sha, target_path)
    if orig_err:
        return result('Could not verify', f'original {orig_err}')
    orig_corpus, _ = auditcommon.load_corpus(
        root, scan_sha, extra_exts=scan.EXTRA_EXTS, extra_names=scan.EXTRA_NAMES,
    )
    orig_res = scan.scan(orig_corpus, proj, area=area, unbounded=True)
    orig_ids = {c['id'] for c in orig_res['candidates']} | {d['pairId'] for d in orig_res['direct']}
    if pair_id not in orig_ids:
        return result('Could not verify', f'finding {pair_id} not reproducible at scan commit {scan_sha[:12]}')

    # Check target (and context, if present) readability at head.
    for path in (target_path, ctx_path):
        if not path:
            continue
        err = _check_path_state(root, sha, path)
        if err:
            return result('Could not verify', err)

    head_corpus, _ = auditcommon.load_corpus(
        root, sha, extra_exts=scan.EXTRA_EXTS, extra_names=scan.EXTRA_NAMES,
    )
    head_files = [sf for sf in head_corpus if sf.path == target_path]
    if not head_files:
        return result('Could not verify', f'{target_path} was skipped by the scanner corpus')
    if ctx_path and not any(sf.path == ctx_path for sf in head_corpus):
        return result('Could not verify', f'{ctx_path} was skipped by the scanner corpus')
    if not scan._is_security_prod(head_files[0]):
        return result('Could not verify', f'{target_path} is no longer scanned as a production file')
    if head_files[0].lang == 'python':
        import ast
        try:
            ast.parse(head_files[0].text, filename=target_path)
        except SyntaxError:
            return result('Could not verify', f'{target_path} has a parse error')

    head_res = scan.scan(head_corpus, proj, area=area, unbounded=True)
    head_ids = {c['id'] for c in head_res['candidates']} | {d['pairId'] for d in head_res['direct']}
    if pair_id in head_ids:
        return result('Still present', f'pair {pair_id} is still detected')
    if pair_id.startswith('exposed-secret:'):
        return result(
            'Verified',
            f'secret removed from {target_path}; rotate the exposed credential and check history for reuse',
        )
    return result('Verified', f'pair {pair_id} is no longer detected')


def main(argv=None):
    args = sys.argv[1:] if argv is None else list(argv)
    if len(args) >= 1 and args[0] == '--redact-worktree':
        p = argparse.ArgumentParser(description='Redact secrets in a detached judge worktree.')
        p.add_argument('--redact-worktree', required=True)
        a = p.parse_args(args)
        try:
            redact_worktree(a.redact_worktree)
            return 0
        except (ValueError, OSError) as exc:
            print(f'{p.prog}: {exc}', file=sys.stderr)
            return 1
    if '--check-judge' not in args and '--verify-finding' not in args:
        p = argparse.ArgumentParser(description='Security audit pre-scanner.')
        p.add_argument('--repo', default='.')
        p.add_argument('--sha', default='HEAD')
        p.add_argument('--project')
        p.add_argument('--area')
        p.add_argument('--max-groups', type=int, default=ssotaudit.MAX_GROUPS)
        p.add_argument('--max-bytes', type=int, default=ssotaudit.MAX_BYTES)
        p.add_argument('--exclude-file')
        p.add_argument('--exclude-fingerprints')
        p.add_argument('--batches-dir')
        p.add_argument('--max-batches', type=int, default=ssotaudit.MAX_BATCHES)
        p.add_argument('--out')
        a = p.parse_args(args)
        a.check_judge = False
        a.verify_finding = None
        ssotaudit._validate_args(p, a)
        try:
            exclude_ids = ssotaudit._load_exclude_file(a.exclude_file) if a.exclude_file else None
            fps = ssotaudit._load_fingerprints(a.exclude_fingerprints, PAIR_ID_RE) if a.exclude_fingerprints else None
            text = scan_repo(
                a.repo, a.sha, a.project, a.area, a.max_groups, a.max_bytes,
                exclude_ids=exclude_ids, batches_dir=a.batches_dir, max_batches=a.max_batches,
                fingerprints=fps,
            )
            if a.out:
                if not writeatomic(a.out, text):
                    raise ValueError(f'{a.out} could not be written')
            else:
                sys.stdout.write(text)
            return 0
        except (ValueError, TypeError, OSError) as exc:
            print(f'{p.prog}: {exc}', file=sys.stderr)
            return 1
    return ssotaudit.main(argv=args, scanner=scan_candidates, gate=sys.modules[__name__])


if __name__ == '__main__':
    sys.exit(main())
