# SPDX-License-Identifier: Apache-2.0
"""Detect silent fallbacks in production inputs from auditcommon.load_files."""
import ast
import hashlib
import re
from collections import Counter, defaultdict
from dataclasses import dataclass

import auditcommon
import ssotaudit_scan as shared

PER_FILE = 4
PER_DETECTOR = 24
SOURCE = re.compile(
    r'\b(?:open|read\w*|load\w*|parse\w*|fetch\w*|request\w*|urlopen|run|check_output|'
    r'Popen|exec\w*|getItem|getConfig|getState|json|stat|exists)\s*\(|'
    r'\b(?:requests|axios|subprocess|fs|storage|state|config)\.\w+\s*\(', re.IGNORECASE)
COMMAND = re.compile(r'(?:^|[\s(;|&])(?:jq|cat|curl|wget|git|gh_run|gh|read|grep|stat|'
                     r'python3|node|stdb|load\w*|read\w*|fetch\w*|parse\w*)\b')
PREDICATE = re.compile(r'\b(?:grep\b[^|;&]*?\s(?:-\w*q\w*|--quiet|--silent)|'
                       r'jq\b[^|;&]*?\s(?:-\w*e\w*|--exit-status))\b')
CAPTURED_JQ = re.compile(r'=\$\(\s*jq\b')
JQ_FILE = re.compile(r'=\$\(\s*jq\b[^<]*"\$(\w+)(?:\.[\w.-]+)?"\s+2>/dev/null')
OUTPUT = re.compile(r'(?<![2>])>>?(?![>&]|\s*/dev/null\b)')
ECHO_WRITE = re.compile(r'\becho\b[^;|&]*' + OUTPUT.pattern + r'[^;|&]*')
SIGNAL = re.compile(r'\b(?:raise|throw|die|fail|warn|log|logger|logging|console|error|'
                    r'print|echo|alert|abort|sys\.stderr|'
                    r'return\s+[1-9]|exit\s+[1-9])\b|>&2', re.IGNORECASE)
SINK = re.compile(r'\b(?:if|elif|while|unless|case|switch|assert|exit|check\w*|gate\w*|'
                  r'allow\w*|deny\w*|authorize\w*|policy|write\w*|save\w*|store\w*|persist\w*|'
                  r'delete\w*|remove\w*|unlink|rm|file|file\w*Issue|send\w*|post|put|fetch|'
                  r'requests|subprocess|exec\w*|curl|gh_run|gh|git)\b|\[\s|&&|\|\||(?<![=2])>(?![=&])', re.IGNORECASE)
GATE = re.compile(r'^(?:is_|can_|should_|check|allow|authorize|validate|verify|guard|gate|policy|permit)', re.IGNORECASE)
EMPTY = r"""(?:\[\s*\]|\{\s*\}|0|""|''|false|true|null|undefined)"""


@dataclass
class Site:
    start: int
    end: int
    detector: str
    value: str = ''
    terminal: bool = False
    after: str = ''
    fallback: str = ''


def source_call(call):
    name = ast.unparse(call.func)
    if (name.endswith('open') and len(call.args) > 1 and isinstance(call.args[1], ast.Constant)
            and re.search('[wax]', str(call.args[1].value))):
        return False
    return SOURCE.search(name + '(')


def python_sites(pf, dropped):
    final = {child for node in ast.walk(pf.py_tree) if isinstance(node, ast.Try)
             for stmt in node.finalbody for child in ast.walk(stmt)}
    for node in ast.walk(pf.py_tree):
        if not isinstance(node, ast.Try):
            continue
        for handler in node.handlers:
            stmt = handler.body[-1]
            if node in final or (handler.type and 'ProcessLookupError' in ast.unparse(handler.type)):
                dropped['cleanup'] += 1
                continue
            if not any(source_call(call)
                       for part in node.body for call in ast.walk(part) if isinstance(call, ast.Call)):
                dropped['source'] += 1
                continue
            if len(handler.body) != 1 or not isinstance(stmt, (ast.Return, ast.Assign)):
                dropped['signal'] += 1
                continue
            value = ast.unparse(stmt.value) if stmt.value else 'None'
            if (value not in ('[]', '{}', '0', "''", 'None', 'False', 'True')
                    and not re.fullmatch(r'(?:self\.)?(?:stale|cached?|defaults?|previous)\w*', value, re.IGNORECASE)):
                dropped['distinct'] += 1
                continue
            if isinstance(stmt, ast.Return):
                yield Site(node.lineno, stmt.end_lineno, 'swallowed-error', fallback=value)
            elif isinstance(stmt.targets[0], ast.Name):
                yield Site(node.lineno, stmt.end_lineno, 'default-fallback', stmt.targets[0].id, fallback=value)


JS_CATCH = re.compile(r'\btry\s*\{(?P<body>[^{}]*(?:\{[^{}]*\}[^{}]*)*)\}\s*catch'
                      r'(?:\s*\([^)]*\))?\s*\{(?P<handler>(?:[^{}]|\{\s*\})*)\}')
JS_DEFAULT = re.compile(r'(?:return\s+|(\w+)\s*=\s*)(' + EMPTY + r'|(?:cached?|stale|defaults?)\w*)\s*;?')
JS_PROMISE = re.compile(r'\.catch\(\s*(?:\([^)]*\)|\w+)\s*=>\s*(' + EMPTY + r')\s*\)')


def finally_lines(lines):
    cleanup = set()
    for i, line in enumerate(lines):
        if match := re.search(r'\bfinally\s*\{', line):
            end = shared._find_brace_end([line[match.start():], *lines[i + 1:]], 0)
            if end is not None:
                cleanup.update(range(i + 1, i + end + 2))
    return cleanup


def js_sites(pf, dropped):
    lines = pf.masked_text.splitlines()
    cleanup = finally_lines(lines)
    for match in JS_CATCH.finditer(pf.masked_text):
        start = pf.masked_text.count('\n', 0, match.start()) + 1
        if start in cleanup:
            dropped['cleanup'] += 1
            continue
        if not SOURCE.search(match['body']):
            dropped['source'] += 1
            continue
        handler = pf.cleaned_text[slice(*match.span('handler'))].strip()
        result = JS_DEFAULT.fullmatch(handler)
        if not result:
            dropped['signal'] += 1
            continue
        end = pf.masked_text.count('\n', 0, match.end()) + 1
        name = result[1]
        after = pf.cleaned_text[match.end():].split('\n', 1)[0]
        yield Site(start, end, 'default-fallback' if name else 'swallowed-error', name or '',
                   after=after, fallback=result[2])
    for no, line in enumerate(lines, 1):
        promise = JS_PROMISE.search(line)
        if promise and no not in cleanup and SOURCE.search(line[:promise.start()]):
            assign = re.search(r'(\w+)\s*=', line[:promise.start()])
            if assign or 'return ' in line:
                yield Site(no, no, 'swallowed-error', assign[1] if assign else '', fallback=promise[1])


def probe_site(pf, no, code, dropped):
    probe = '\n'.join(pf.shell_codes.get(i, '') for i in range(no, no + 5))
    missing = re.search(r'command -v\b[^\n]*\|\||\bif\s+!\s*command -v\b', code)
    result = re.search(r'\bexit\s+0\b', re.split(r'\b(?:fi|else)\b|}', probe)[0])
    if missing and result and 'return 0' not in code:
        yield Site(no, no + probe[:result.start()].count('\n'), 'error-coerced', terminal=True)
    else:
        dropped['probe'] += 1


def signals(line):
    # A redirected echo writes data, even when the destination is called "log".
    return SIGNAL.search(ECHO_WRITE.sub('', line))


def shell_sites(pf, dropped):
    for no, code in pf.shell_codes.items():
        if '||' not in code and 'command -v' not in code:
            continue
        raw = pf.sf.lines[no - 1][:len(code)]
        left, _, right = code.rpartition('||')
        if 'command -v' in code:
            yield from probe_site(pf, no, code, dropped)
            continue
        if re.search(r'\b(?:rm\s+-\w*f|kill|cleanup|trap)\b', left):
            dropped['cleanup'] += 1
            continue
        if not COMMAND.search(left.split('||')[-1]) or re.search(r'\[\s|!\s+(?:jq|git)\b', left):
            dropped['source'] += 1
            continue
        fallback = raw[len(left) + 2:].strip()
        default = re.match(r'(\w+)=(' + EMPTY + r"""|'(?:\[\]|\{[^']*\}|0)'|"(?:\[\]|\{\}|0)")(?=\s|;|$)""", fallback)
        if PREDICATE.search(left) and not CAPTURED_JQ.search(left) and not default and not OUTPUT.search(left):
            dropped['predicate'] += 1
        elif signals(right[default.end():] if default else right):
            dropped['signal'] += 1
        elif default and re.search(r'\b' + default[1] + r'=\$\(', left):
            yield Site(no, no, 'default-fallback', default[1], fallback=default[2])
        elif re.match(r'\s*(?:true|:|exit 0|return 0)(?=$|[;)\s])', right):
            assign = re.search(r'(\w+)=\$\(', left)
            terminal = bool(re.match(r'\s*(?:exit|return) 0(?:\s*;|\s*$)', right))
            writes = not assign and bool(OUTPUT.search(left))
            yield Site(no, no, 'error-coerced', assign[1] if assign else '', terminal or writes)
        else:
            dropped['distinct'] += 1


def closed_sets(pf):
    """Only a finite literal action dispatch with a permissive catch-all."""
    dispatch = re.compile(r'\b(?:switch|match|case)\s*[\s("$\x27]*action\b', re.IGNORECASE)
    fallback = re.compile(r'(?:\bdefault\s*:|\bcase\s+_:|\*\))\s*(?:return|exit)\s+(?:true|True|0)\b')
    literal = re.compile(r"""case\s+['"]([\w-]+)['"]|^\s*([\w-]+)\)""", re.MULTILINE)
    for match in fallback.finditer(pf.masked_text):
        no = pf.cleaned_text.count('\n', 0, match.start()) + 1
        start = pf.cleaned_text.rfind('\n', 0, match.start())
        before = pf.cleaned_text[:start + 1].splitlines()[-24:]
        block = '\n'.join([*before, pf.cleaned_text[start + 1:match.start()]])
        choices = dispatch.split(block)
        if len(choices) < 2:
            continue
        arms = choices[-1]
        if pf.sf.lang != 'shell' and re.search(r"""\bcase\s+(?!['"])""", arms):
            continue
        if len(set(literal.findall(arms))) >= 2:
            end = no + match[0].count('\n')
            yield Site(no, end, 'silent-degrade', terminal=True)


def use(lines, name, shell=False, collection=False):
    ref = re.compile((r'\$\{?' if shell else r'\b') + re.escape(name) + r'\b')
    for idx, line in enumerate(lines):
        if not ref.search(line):
            continue
        # A later jq error handler cannot detect an earlier read replaced with valid JSON.
        if collection and (f'<<<"${name}"' in line or ('| jq ' in line and ref.search(line.partition('| jq ')[0]))):
            return 'sink'
        if signals(line) or re.search(r'(?:is(?: not)?|[!=]=+)\s*(?:None|null|undefined)\b', line):
            return 'signal'
        if re.search(r'\b' + re.escape(name) + r'\s*=(?!=)', line):
            break
        if SINK.search(line):
            if re.search(r'\bif\b|^\s*\[', line) and idx + 1 < len(lines) and signals(lines[idx + 1]):
                return 'signal'
            return 'sink'
    return ''


def functions(pf):
    sf = pf.sf
    shell = sf.lang == 'shell'
    if shell:
        spans = shared._extract_shell_funcs(pf)[1]
        detect = shell_sites
    elif pf.py_tree:
        spans = shared._extract_py_funcs(pf)[1]
        detect = python_sites
    else:
        spans = shared._extract_brace_funcs(pf)[1]
        detect = js_sites
    return spans, detect


def single_line_function(line):
    match = shared.BRACE_DEF.match(line)
    if match and '}' in line and line.count('{') == line.count('}'):
        name = next(g for g in match.groups() if g)
        if name not in shared.CONTROL_KEYWORDS:
            return name
    return None


def index_file(pf, calls, dropped, symbols):
    sf = pf.sf
    shell = sf.lang == 'shell'
    spans, detect = functions(pf)
    symbols.update((sf.path, span.name) for span in spans)
    symbols.add((sf.path, '<module>'))
    scopes = {}
    for span in spans:
        for n in range(span.line, span.end_line + 1):
            scopes[n] = (span.name, span.end_line)
    lines = pf.cleaned_text.splitlines()
    if shell:
        # shellline masks double-quoted variable references along with literals.
        lines = [raw[:len(pf.shell_codes.get(i, ''))] for i, raw in enumerate(sf.lines, 1)]
    family = shared.FAMILY.get(sf.lang, sf.lang)
    for n, line in enumerate(pf.masked_text.splitlines(), 1):
        if family == 'js' and (name := single_line_function(line)):
            symbols.add((sf.path, name))
            scopes[n] = (name, n)
        owner, end = scopes.get(n, ('<module>', len(lines)))
        pattern = r'(?:^|[;( |&])(\w+)(?=\s|[;)]|$)' if shell else r'\b(\w+)\s*\('
        for name in re.findall(pattern, line):
            if name != owner:
                calls[family, name].append((sf.path, owner, n, lines, end))
    for site in sorted([*detect(pf, dropped), *closed_sets(pf)], key=lambda s: s.start):
        owner, end = scopes.get(site.start, ('<module>', len(lines)))
        tail = lines[site.end:end]
        if site.after.strip():
            tail.insert(0, site.after)
        yield sf, owner, site, tail


def assess(owner, site, tail, callers, shell):
    if site.terminal:
        return 'sink'
    collection = shell and site.fallback.strip("'\"").startswith(('[', '{'))
    if tail and signals(tail[0]) and not (collection and f'${site.value}' in tail[0]):
        return 'signal'
    if site.value:
        return use(tail, site.value, shell, collection)
    if shell and any(line.strip() not in ('', '}') for line in tail):
        return ''
    sink = bool(GATE.match(owner))
    for _, _, n, lines, end in callers:
        line = lines[n - 1]
        assign = re.search(r'(\w+)\s*=(?!=)', line)
        result = use(lines[n:end], assign[1], shell) if assign else use(lines[n - 1:end], owner)
        if result == 'signal':
            return result
        sink |= result == 'sink'
    return 'sink' if sink else ''


def priority(site, evidence):
    if site.detector == 'silent-degrade':
        return 0
    # Prefer persisted state over transformations of JSON already in memory.
    file = JQ_FILE.search(evidence)
    fallback = site.fallback.strip("'\"")
    # A replacement object can be written back. A failed scalar probe may just end the check.
    if file and site.detector == 'default-fallback' and not re.search(r'jq -\w+ "\$', evidence) and (
            fallback.startswith(('[', '{')) or (fallback == 'null' and file[1].isupper()) or '.commit' in evidence):
        return 1
    if file and file[1].isupper():
        return 2
    if 'JSON.parse(window.localStorage' in evidence or ('json.load(' in evidence and fallback in ('[]', '{}')):
        return 2
    return 3 if fallback in ('[]', '{}', '0') else 4


def rank(sites, calls, project, dropped):
    ranked = []
    seen = set()
    ordinals = Counter()
    for sf, owner, site, tail in sites:
        key = sf.path, owner, site.detector
        family = shared.FAMILY.get(sf.lang, sf.lang)
        callers = calls[family, owner]
        local = [call for call in callers if call[0] == sf.path]
        callers = local or callers
        result = assess(owner, site, tail, callers, family == 'shell')
        if result != 'sink':
            dropped[result or 'sink'] += 1
            continue
        context = [{'path': path, 'symbol': symbol, 'line': n, 'code': lines[n - 1].strip()}
                   for path, symbol, n, lines, _ in callers[:2]]
        idiom = key + (site.value,)
        if idiom in seen:
            dropped['repeated'] += 1
            continue
        seen.add(idiom)
        ordinals[key] += 1
        ordinal = ordinals[key]
        digest = shared.stable_digest([project, site.detector, sf.path, owner, ordinal])
        evidence = '\n'.join(sf.lines[site.start - 1:site.end])
        pid = f'{site.detector}:{digest}'
        item = {'id': pid, 'pairIds': [pid], 'detector': site.detector, 'path': sf.path,
                'symbol': owner, 'ordinal': ordinal, 'line': site.start, 'evidence': evidence,
                'evidenceFingerprint': hashlib.sha256(evidence.encode()).hexdigest(), 'callers': context}
        ranked.append((priority(site, evidence), item))
    # Input is already in path and line order.
    return [item for _, item in sorted(ranked, key=lambda pair: pair[0])]


def scan(files, project, *, verify_symbols=None, exclude_ids=None, fingerprints=None):
    """Return ranked candidates and suppression counts, independent of input order."""
    prepared, errors = shared.prepare_files(sorted(
        (f for f in files if f.production and f.lang in ('python', 'javascript', 'typescript', 'shell')),
        key=lambda f: f.path))
    dropped = Counter()
    calls = defaultdict(list)
    symbols = set() if verify_symbols is None else verify_symbols
    sites = [site for pf in prepared for site in index_file(pf, calls, dropped, symbols)]
    ranked = rank(sites, calls, project, dropped)
    total = len(ranked)
    handled = 0
    if exclude_ids or fingerprints:
        ranked, handled = auditcommon.filter_handled(ranked, exclude_ids or frozenset(), fingerprints)
    by_path, by_kind = Counter(), Counter()
    candidates = []
    # Verification must see matches beyond the presentation quotas.
    for item in ranked:
        path, kind = item['path'], item['detector']
        if verify_symbols is not None:
            candidates.append(item)
        elif by_path[path] >= PER_FILE:
            dropped['fileQuota'] += 1
        elif by_kind[kind] >= PER_DETECTOR:
            dropped['detectorQuota'] += 1
        else:
            by_path[path] += 1
            by_kind[kind] += 1
            candidates.append(item)
    return {'candidates': candidates, 'coverage': {'scannedFiles': len(prepared), 'parseErrors': errors,
                                                   'candidateGroupsTotal': total, 'handledGroups': handled,
                                                   'suppressed': dict(dropped)}}
