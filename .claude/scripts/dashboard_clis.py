# SPDX-License-Identifier: Apache-2.0
"""Pure CLI version payload helpers shared by dashboard_server_clis.py and dashboard_service.sh.

CLI usage (called from dashboard_service.sh without loading server modules):
  dashboard_clis.py check <host-label> <host-json-file>
  dashboard_clis.py combine <host-label> <host-json-file> [<local-json-file>]
"""
import json
import sys


def strip_tail(obj):
    if isinstance(obj, dict) and 'outputTail' in obj:
        return {k: v for k, v in obj.items() if k != 'outputTail'}
    return dict(obj) if isinstance(obj, dict) else obj


def sanitize_machine(raw, include_tail, label):
    """Validate a `clis status|check --json` object and copy it, stripping outputTail unless include_tail is True."""
    if not isinstance(raw, dict):
        return None, f'{label} gave an unexpected JSON shape: expected JSON object'
    clis = raw.get('clis')
    if not isinstance(clis, dict):
        return None, f'{label} gave an unexpected JSON shape: clis must be an object'
    worker = raw.get('worker')
    if worker is not None and not isinstance(worker, dict):
        return None, f'{label} gave an unexpected JSON shape: worker must be an object or null'
    history = raw.get('history')
    if history is None:
        history = []
    elif not isinstance(history, list) or not all(isinstance(item, dict) for item in history):
        return None, f'{label} gave an unexpected JSON shape: history must be a list of objects'
    out = dict(raw)
    out['worker'] = (dict(worker) if include_tail else strip_tail(worker)) if isinstance(worker, dict) else None
    out['history'] = [dict(item) if include_tail else strip_tail(item) for item in history]
    return out, None


def merge_history(host_obj, local_obj):
    """Merge host and local history entries, tagging each with machine, sorted newest-first by ts."""
    merged = []
    for name, obj in (('host', host_obj), ('local', local_obj)):
        if not isinstance(obj, dict):
            continue
        for item in obj.get('history') or ():
            entry = dict(item)
            entry['machine'] = name
            merged.append(entry)
    merged.sort(key=lambda e: e.get('ts') if isinstance(e.get('ts'), str) else '', reverse=True)
    return merged


def compute_drift(host_obj, local_obj, local_err=None):
    """Compare installed CLI versions between host and local machines."""
    if local_obj is None:
        return {'hasDrift': False, 'clis': {}}
    if local_err is not None:
        return {'hasDrift': False, 'clis': {}, 'error': local_err[1]}
    host_clis = host_obj.get('clis') if isinstance(host_obj.get('clis'), dict) else {}
    local_clis = local_obj.get('clis') if isinstance(local_obj.get('clis'), dict) else {}
    diffs = {}
    for cli in sorted(set(host_clis) | set(local_clis)):
        h_info = host_clis.get(cli)
        l_info = local_clis.get(cli)
        hv = h_info.get('version') if isinstance(h_info, dict) else None
        lv = l_info.get('version') if isinstance(l_info, dict) else None
        if hv != lv:
            diffs[cli] = {'host': hv, 'local': lv}
    return {'hasDrift': bool(diffs), 'clis': diffs}


def newest_checked_at(host_obj, local_obj):
    stamps = [
        obj.get('checkedAt')
        for obj in (host_obj, local_obj)
        if isinstance(obj, dict) and isinstance(obj.get('checkedAt'), str) and obj['checkedAt']
    ]
    return max(stamps) if stamps else None


def build_payload(two_machine, host_obj, local_obj, local_err=None):
    return {
        'twoMachine': two_machine,
        'checkedAt': newest_checked_at(host_obj, local_obj),
        'host': host_obj,
        'local': local_obj,
        'drift': compute_drift(host_obj, local_obj, local_err),
        'history': merge_history(host_obj, local_obj),
    }


def _load_sanitized(path, label):
    try:
        with open(path, encoding='utf-8') as f:
            raw = json.loads(f.read())
    except (OSError, ValueError) as e:
        return None, f'{label} gave invalid JSON: {e}'
    return sanitize_machine(raw, False, label)


def main(argv=None):
    args = sys.argv[1:] if argv is None else list(argv)
    if len(args) == 3 and args[0] == 'check':
        _obj, err = _load_sanitized(args[2], args[1])
        if err:
            print(err, file=sys.stderr)
            return 1
        return 0
    if len(args) in (3, 4) and args[0] == 'combine':
        host_obj, err = _load_sanitized(args[2], args[1])
        if err:
            print(err, file=sys.stderr)
            return 1
        two_machine = len(args) == 4
        local_obj = None
        if two_machine:
            local_obj, err = _load_sanitized(args[3], 'local')
            if err:
                print(err, file=sys.stderr)
                return 1
        print(json.dumps(build_payload(two_machine, host_obj, local_obj), separators=(',', ':')))
        return 0
    print('usage: dashboard_clis.py check <label> <file> | combine <host-label> <host-file> [<local-file>]', file=sys.stderr)
    return 2


if __name__ == '__main__':
    raise SystemExit(main())
