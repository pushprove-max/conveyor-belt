# SPDX-License-Identifier: Apache-2.0
"""ssotaudit.py [--repo <checkout>] [--sha <commit>] [--project <name>] [--area <path>]
[--max-groups <n>] [--max-bytes <n>] [--exclude-file <file>] [--exclude-fingerprints <file>]
[--batches-dir <dir>] [--max-batches <n>]
[--out <file>]: deterministic SSOT drift pre-scanner.

Reads tracked regular files directly from Git blobs at a pinned commit SHA (`git ls-tree` /
`git cat-file --batch`, skipping symlinks, non-regular entries, untracked files, vendored code,
generated files, binary blobs, fixtures, and non-source docs) and emits either one bounded,
reproducible JSON candidate dossier (`<= 40` groups, `<= 128 KiB`) or sequential bounded batch
dossiers under `--batches-dir` with a summary manifest, stable pair identities, handled-group
exclusion, and explicit coverage/truncation metadata. Uses Python 3 standard library only (with
optional read-only `ast-grep` stdin refinement when available, never required)."""
import argparse
import json
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ENGINE = os.path.dirname(HERE)
if HERE not in sys.path:
    sys.path.insert(0, HERE)
if ENGINE not in sys.path:
    sys.path.insert(0, ENGINE)
import auditcommon
import commitaudit as ca
import ssotaudit_scan as scan
from auditcommon import cap_dossier, filter_handled, load_files, partition_batches
from pylib.snapshot.facts import writeatomic

MAX_BLOB_BYTES = auditcommon.MAX_BLOB_BYTES
VENDOR_DIRS = auditcommon.VENDOR_DIRS
LOCK_FILES = auditcommon.LOCK_FILES
GENERATED_SUFFIXES = auditcommon.GENERATED_SUFFIXES
BINARY_EXTS = auditcommon.BINARY_EXTS
FIXTURE_DIRS = auditcommon.FIXTURE_DIRS
TEST_DIRS = auditcommon.TEST_DIRS
NON_PROD_DIRS = auditcommon.NON_PROD_DIRS
LANG_BY_EXT = auditcommon.LANG_BY_EXT
GEN_MARKER = auditcommon.GEN_MARKER
COMMENT_START = auditcommon.COMMENT_START
TEST_NAME = auditcommon.TEST_NAME
FIXTURE_NAME = auditcommon.FIXTURE_NAME
ScannedFile = auditcommon.ScannedFile
is_non_prod_path = auditcommon.is_non_prod_path
skip_reason_path = auditcommon.skip_reason_path
is_binary_bytes = auditcommon.is_binary_bytes
detect_lang = auditcommon.detect_lang
is_generated_text = auditcommon.is_generated_text
list_tree = auditcommon.list_tree
batch_read_blobs = auditcommon.batch_read_blobs
_decode_blobs = auditcommon._decode_blobs
_serialize = auditcommon._serialize

VERSION = 1
MAX_GROUPS = 40
MAX_BYTES = ca.MAXBYTES
MAX_BATCHES = 3
PAIR_ID_RE = re.compile(r'^(?:duplicate-helper|diverged-contract|wrapper-bypass):[0-9a-f]{16}$')
FINGERPRINT_RE = re.compile(r'[0-9a-f]{64}')
MAX_BATCHES_CAP = 100
MIN_BYTES = 256


def _load_exclude_file(path):
    with open(path, encoding='utf-8') as fh:
        data = json.load(fh)
    if not isinstance(data, list) or any(not isinstance(x, str) for x in data):
        raise ValueError(f'--exclude-file {path} must be a JSON array of pairId strings')
    return frozenset(data)


def _load_fingerprints(path, pair_re=PAIR_ID_RE):
    with open(path, encoding='utf-8') as fh:
        data = json.load(fh)
    if not isinstance(data, dict) or any(
            not pair_re.fullmatch(pid) or not isinstance(fp, str) or not FINGERPRINT_RE.fullmatch(fp)
            for pid, fp in data.items()):
        raise ValueError(f'--exclude-fingerprints {path} must map pairIds to SHA-256 fingerprints')
    return data


def scan_candidates(root, sha, project=None, area=None, exclude_ids=None, fingerprints=None):
    """Run deterministic SSOT drift detectors at pinned SHA; return (doc_meta, actionable)."""
    proj = project or os.path.basename(root) or 'repo'
    files, skipped = load_files(root, sha, area)
    prepared, parse_errors = scan.prepare_files(files)
    skipped['parseErrors'] += parse_errors
    funcs, spans_by_path = scan.extract_all_funcs(prepared)
    candidates = (scan.detect_duplicate_helpers(funcs, proj)[0]
                  + scan.detect_wrapper_bypasses(prepared, spans_by_path, proj)[0])
    lines = {f.path: f.lines for f in files}
    for cand in candidates:
        evidence = []
        for loc in cand['locations']:
            path = loc['path']
            source = lines[path]
            if cand['kind'] == 'wrapper-bypass':
                # Keep the call site for proof, but hash its enclosing function or module.
                span = scan.enclosing_span(spans_by_path.get(path, ()), loc['line'])
                if span:
                    source = source[span.line - 1:span.end_line]
            else:
                source = source[loc['line'] - 1:loc['endLine']]
            evidence.append((path, loc['symbol'], source))
        cand['evidenceFingerprint'] = scan.evidence_digest(evidence)
    candidates.extend(scan.detect_diverged_contracts(prepared, proj)[0])
    candidates.sort(key=lambda c: (-c['score'], c['kind'], c['key'], c['id']))
    total = len(candidates)
    actionable, handled_groups = filter_handled(candidates, exclude_ids or frozenset(), fingerprints)
    meta = {
        'version': VERSION,
        'project': proj,
        'sha': sha,
        'area': area,
        'scannedFiles': len(prepared),
        'skipped': skipped,
        'candidateGroupsTotal': total,
        'handledGroups': handled_groups,
    }
    return meta, actionable


def scan_repo(repo, sha_ref='HEAD', project=None, area=None, max_groups=MAX_GROUPS, max_bytes=MAX_BYTES,
              exclude_ids=None, batches_dir=None, max_batches=MAX_BATCHES, fingerprints=None, scanner=scan_candidates,
              single_window=False):
    """Run the selected audit at pinned SHA and return compact JSON."""
    root = ca.git(repo, 'rev-parse', '--show-toplevel')
    sha = ca.revision(root, sha_ref, '--sha')
    meta, actionable = scanner(root, sha, project, area, exclude_ids, fingerprints)
    total = meta['candidateGroupsTotal']
    handled_groups = meta['handledGroups']
    doc = {
        **meta,
        'includedGroups': 0,
        'truncated': False,
        'truncationReason': None,
        'limits': {'maxGroups': max_groups, 'maxBytes': max_bytes},
        'candidates': [],
    }
    if batches_dir is not None:
        return partition_batches(doc, actionable, total, handled_groups, max_groups, max_bytes, max_batches,
                                 batches_dir, single_window=single_window)
    return cap_dossier(doc, actionable, max_groups, max_bytes, total=total, handled_groups=handled_groups)


def _validate_args(p, a):
    if a.area is not None:
        if not a.area.strip('/') or a.area.startswith(('-', '/')) or '..' in a.area.split('/'):
            p.error(f'--area {a.area!r} is not a relative path in the repository')
        a.area = a.area.rstrip('/')
    if not (1 <= a.max_groups <= MAX_GROUPS):
        p.error(f'--max-groups must be between 1 and {MAX_GROUPS}, got {a.max_groups}')
    if not (MIN_BYTES <= a.max_bytes <= MAX_BYTES):
        p.error(f'--max-bytes must be between {MIN_BYTES} and {MAX_BYTES}, got {a.max_bytes}')
    if not (1 <= a.max_batches <= MAX_BATCHES_CAP):
        p.error(f'--max-batches must be between 1 and {MAX_BATCHES_CAP}, got {a.max_batches}')
    if a.batches_dir is not None and not a.batches_dir.strip():
        p.error('--batches-dir must be a non-empty directory path')
    if (a.check_judge or a.verify_finding) and (a.batches_dir is not None or a.exclude_file is not None):
        p.error('--batches-dir and --exclude-file cannot be combined with --check-judge or --verify-finding')


def main(argv=None, *, scanner=scan_candidates, gate=None):
    if gate is None:
        import ssotaudit_gate as gate
    p = argparse.ArgumentParser(description=gate.__doc__.split('\n', 1)[0])
    p.add_argument('--repo', default='.')
    p.add_argument('--sha', default='HEAD')
    p.add_argument('--project')
    p.add_argument('--area')
    p.add_argument('--max-groups', type=int, default=MAX_GROUPS)
    p.add_argument('--max-bytes', type=int, default=MAX_BYTES)
    p.add_argument('--exclude-file')
    p.add_argument('--exclude-fingerprints')
    p.add_argument('--batches-dir')
    p.add_argument('--max-batches', type=int, default=MAX_BATCHES)
    p.add_argument('--out')
    p.add_argument('--check-judge', action='store_true')
    p.add_argument('--dossier')
    p.add_argument('--text')
    p.add_argument('--dismissed', default='')
    p.add_argument('--verify-finding')
    p.add_argument('--canonical-path', default='')
    p.add_argument('--copy-path', default='')
    p.add_argument('--canonical-symbol')
    p.add_argument('--copy-symbol')
    a = p.parse_args(sys.argv[1:] if argv is None else argv)
    _validate_args(p, a)
    try:
        if a.check_judge:
            if not a.dossier or not a.text:
                p.error('--check-judge requires --dossier and --text')
            text = gate.check_judge_output(a.repo, a.sha, a.dossier, a.text, a.dismissed)
        elif a.verify_finding is not None:
            text = gate.verify_finding(a.repo, a.sha, a.project, a.verify_finding,
                                       a.canonical_path, a.copy_path, a.area, a.canonical_symbol, a.copy_symbol)
        else:
            exclude_ids = _load_exclude_file(a.exclude_file) if a.exclude_file else None
            text = scan_repo(a.repo, a.sha, a.project, a.area, a.max_groups, a.max_bytes,
                             exclude_ids=exclude_ids, batches_dir=a.batches_dir, max_batches=a.max_batches,
                             scanner=scanner, fingerprints=_load_fingerprints(a.exclude_fingerprints, gate.PAIR_ID_RE)
                             if a.exclude_fingerprints else None)
        if a.out:
            if not writeatomic(a.out, text):
                raise ValueError(f'{a.out} could not be written')
        else:
            sys.stdout.write(text)
    except (ValueError, TypeError, OSError) as e:
        print(f'{p.prog}: {e}', file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())
