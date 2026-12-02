# SPDX-License-Identifier: Apache-2.0
"""suiteaudit.py [--repo <checkout>] [--state <folder>] [--host <host file>] [--target <min>] [--shm <folder>]
[--out <file>]: the facts of a project's whole test suite, as one JSON object, for a plan that makes the suite fit in
<min> minutes (default 10). It runs no test, writes no file but <file> (standard output when not given) and calls no
service of its own. It reads:
  the engine (conveyor.sh beside this folder, run in <repo>): the state folder (`conveyor.sh state-dir`, when --state
      is not given), and from the Board's snapshot (`conveyor.sh snapshot`) the project's test files (tests.files, those
      not removed) and the control record (control: suiteMode and suiteAtOnce, a release suite's files at once);
  the machine: its cores (less the host file's reserveCores, as lib/slots.sh slot_reserved() keeps them: only where
      taskset is there), its RAM and the free space of <folder> (--shm, default /dev/shm: the RAM disk of the host
      file's testTmpfs);
  <state>/suiteruns.jsonl (the full suite's runs, lib/testlist.sh suiterec()): each file's newest {sec, cpu};
  the card logs, as lib/testfiles.sh testlines() reads them: <state>/retried.jsonl, <state>/archive/ended.jsonl, then
      <state>/cards.jsonl: a test step's times (CPU seconds) and clocks (wall seconds) of a file that no suite run
      timed, the newest such line; a file the line names carried or partial is not this step's time;
  <repo>/.conveyor/project.json: the pack's test settings; the host file (default
      $XDG_CONFIG_HOME/conveyor/host.json): testTmpfs, testTmpMB, reserveCores and testSlots;
  each test file of the suite in <repo>: its cases and the anti-patterns of its language (PATTERNS).
The suite is the project's test files but the pack's test.wholeCommands (a runner that runs the other files again,
so its time is theirs). An engine command that fails, or a snapshot of another shape, stops the command. Any other
file or line that cannot be read is left out, and counted in sources.skipped by line. A suite file that is not in
<repo> now is left out, and counted in sources.gone; a timed file that is not in the suite (deleted, a runner) is
counted in sources.notSuite. The facts:
  target {minutes, cores, cpuBudget, cpuTotal, wallTotal, noCpu, untimed, fits}: cpuBudget is cores x minutes x 60
      CPU seconds; noCpu counts the suite files with no CPU time (a wall-only report, or no time at all: untimed
      lists those); a total, and fits, is null when one of its files has no such time;
  host {cpus, reserved, cores, ramMB, shm {path, totalMB, freeMB, writable} or null, testSlots, pool}: pool is the
      test slots (testSlots, at most cores, as lib/slots.sh slot_pool() sizes it);
  byRunner, byFolder {<name>: {files, cpu, wall}} (cpu or wall null when one of its files has none); slowest: the 20
      files of most wall time (a file with no wall time left out);
  floors: per runner, its 1-case file of least CPU {runner, file, cpu, wall, files, overhead}, where overhead is
      cpu x the runner's files (the cost of a cold start of each); floor: the smallest of them;
  waits: files of WAITSEC wall seconds or more that wait WAITRATIO times their CPU time or more (sleep, I/O, a lock);
      a file with no CPU time is no wait: its record cannot tell waiting from work;
  accelerators {<name>: {on, value}} and disabled (the names that are off): on as the engine takes it on this machine
      (testTmpfs as lib/testtmpfs.sh testtmpfs() picks the folder, suiteAtOnce as commands/release-prep.sh
      relatonce() caps it at the test slots); antiPatterns [{file, lang, pattern,
      lines}] and antiPatternCounts {<lang>: {<pattern>: <files>}}.
"""
import argparse
import json
import os
import re
import shutil
import subprocess
import sys

ENGINE = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), 'conveyor.sh')
TOP = 20
WAITSEC = 1.0
WAITRATIO = 3.0
RUNNERS = (('shell', ('.sh', '.bats')), ('node', ('.js', '.mjs', '.cjs', '.ts', '.mts', '.cts', '.jsx', '.tsx')),
           ('python', ('.py',)), ('go', ('.go',)), ('rust', ('.rs',)), ('ruby', ('.rb',)))
# The cases of a test file, by its runner: a file with none of these has no count (None), so it is no floor.
CASES = {'shell': r'^(t_\w+\s*\(\)|@test\s)', 'node': r'\b(test|it)\s*\(\s*[\'"`]', 'python': r'^\s*(async\s+)?def test\w*\(',
         'go': r'^func Test\w*\(', 'rust': r'#\[(\w+::)?test\]', 'ruby': r'^\s*(it|test)\s+[\'"]|^\s*def test_'}
# Anti-patterns of each language, a line at a time (comment lines left out): a wait for a fixed time, and a test that
# starts a process (a runner's cold start in each case, or a shell file that runs another runner's tests).
PATTERNS = {
    'shell': {'sleep': r'\bsleep\s+[0-9.]+',
              # node with its flags before --test; bash or sh with its flags before another test file
              'wraps a runner': r'\b(node\s+(-\S+\s+)*--test|pytest|python3?\s+-m\s+(pytest|unittest)|go\s+test'
                                r'|cargo\s+test|npx\s+(jest|vitest|mocha)|rspec|(bash|sh)\s+(-\S+\s+)*\S+\.test\.sh)\b'},
    # child_process's calls, each with or without Sync; exec( alone, not a method such as a RegExp's .exec(
    'node': {'sleep': r'new\s+Promise\b.*\bsetTimeout\s*\(',
             'child process': r'\b(execSync|execFile|execFileSync|spawn|spawnSync|fork)\s*\(|(^|[^\w.$])exec\s*\('},
    'python': {'sleep': r'\btime\.sleep\s*\(', 'child process': r'\bsubprocess\.(run|call|check_call|check_output|Popen)\s*\('},
    'go': {'sleep': r'\btime\.Sleep\s*\(', 'child process': r'\bexec\.Command\s*\('},
    'rust': {'sleep': r'\bthread::sleep\s*\(', 'child process': r'\bCommand::new\s*\('},
    'ruby': {'sleep': r'(^|\s)sleep[\s(]+[0-9.]', 'child process': r'\bsystem\s*\(|%x\(|\bOpen3\.'},
}
COMMENT = re.compile(r'^\s*(#|//)')


def runner(f):
    return next((r for r, ends in RUNNERS if f.endswith(ends)), 'other')


def jsonfile(p, skipped):
    """The JSON object in file <p>; {} when it is not there, and when it is not an object (counted in skipped)."""
    try:
        with open(p, encoding='utf-8') as fh:
            v = json.load(fh)
    except FileNotFoundError:
        return {}
    except (OSError, ValueError):
        skipped.append(p)
        return {}
    if not isinstance(v, dict):
        skipped.append(p)
        return {}
    return v


def jsonlines(p, skipped):
    """The JSON objects of file <p>, a line each; a line that is not one is counted in skipped as <p>:<line>."""
    try:
        with open(p, encoding='utf-8') as fh:
            lines = fh.readlines()
    except FileNotFoundError:
        return
    except OSError:
        skipped.append(p)
        return
    for n, line in enumerate(lines, 1):
        if not line.strip():
            continue
        try:
            v = json.loads(line)
        except ValueError:
            v = None
        if isinstance(v, dict):
            yield v
        else:
            skipped.append(f'{p}:{n}')


def num(v):
    return float(v) if isinstance(v, (int, float)) and not isinstance(v, bool) and v >= 0 else None


def timings(state, skipped):
    """{file: {wall, cpu, source}}: each file's newest suite run time, else its newest card test step's."""
    out, runs, newest = {}, 0, None
    for rec in jsonlines(os.path.join(state, 'suiteruns.jsonl'), skipped):
        files = rec.get('files')
        if not isinstance(files, dict):
            continue
        runs += 1
        newest = rec.get('time') if isinstance(rec.get('time'), str) else newest
        for f, t in files.items():
            if isinstance(t, dict) and num(t.get('sec')) is not None:
                out[f] = {'wall': num(t['sec']), 'cpu': num(t.get('cpu')), 'source': 'suite'}
    cards, lines = {}, 0
    # Oldest first, as testlines() reads them, so the newest line's time is kept.
    logs = (os.path.join(state, 'retried.jsonl'), os.path.join(state, 'archive', 'ended.jsonl'),
            os.path.join(state, 'cards.jsonl'))
    for rec in (r for p in logs for r in jsonlines(p, skipped)):
        if rec.get('step') != 'test' or not (isinstance(rec.get('times'), dict) or isinstance(rec.get('clocks'), dict)):
            continue
        lines += 1
        cpus = rec.get('times') if isinstance(rec.get('times'), dict) else {}
        walls = rec.get('clocks') if isinstance(rec.get('clocks'), dict) else {}
        notown = {f for k in ('carried', 'partial') if isinstance(rec.get(k), list) for f in rec[k]}
        for f in set(cpus) | set(walls):
            if f in notown or f in out:
                continue
            wall, cpu = num(walls.get(f)), num(cpus.get(f))
            if wall is not None or cpu is not None:
                cards[f] = {'wall': wall, 'cpu': cpu, 'source': 'card'}
    out.update(cards)
    return out, {'suiteRuns': runs, 'suiteRunTime': newest, 'cardLines': lines}


def machine(shm):
    """The machine's cpus, RAM (MB), the RAM disk <shm> {path, totalMB, freeMB, writable} (None when it is not a
    folder), whether it is Linux (testtmpfs() takes a RAM disk only there) and whether taskset is there (slot_reserved()
    keeps cores only then)."""
    try:
        ram = os.sysconf('SC_PAGE_SIZE') * os.sysconf('SC_PHYS_PAGES') // 2**20
    except (ValueError, OSError, AttributeError):
        ram = None
    disk = None
    if os.path.isdir(shm):
        u = shutil.disk_usage(shm)
        disk = {'path': shm, 'totalMB': u.total // 2**20, 'freeMB': u.free // 2**20, 'writable': os.access(shm, os.W_OK)}
    return {'cpus': os.cpu_count() or 1, 'ramMB': ram, 'shm': disk, 'linux': sys.platform.startswith('linux'),
            'taskset': shutil.which('taskset') is not None}


def reserved(v, n, taskset=True):
    """The cores of n that the host file's reserveCores <v> keeps from card work (lib/slots.sh slot_reserved()): none
    where taskset is not there."""
    if not taskset:
        return 0
    if isinstance(v, (int, float)) and not isinstance(v, bool) and int(v) > 0:
        return n - max(n - int(v), 1)
    if isinstance(v, list):
        k = len({int(c) for c in v if isinstance(c, (int, float)) and not isinstance(c, bool) and 0 <= int(c) < n})
        return k - 1 if k >= n else k
    return 0


def scan(path, run):
    """The cases (None when no line is one) and {pattern: [lines]} of the test file at <path>; None when unreadable."""
    try:
        with open(path, encoding='utf-8', errors='replace') as fh:
            lines = fh.read().splitlines()
    except OSError:
        return None
    cases = len([ln for ln in lines if CASES.get(run) and re.search(CASES[run], ln)]) or None
    hits = {}
    for name, rx in PATTERNS.get(run, {}).items():
        at = [n for n, ln in enumerate(lines, 1) if not COMMENT.match(ln) and re.search(rx, ln)]
        if at:
            hits[name] = at
    return cases, hits


def total(vals):
    """The sum of <vals>, rounded; None when one of them is None (not measured), never that one taken as 0."""
    vals = list(vals)
    return None if any(v is None for v in vals) else round(sum(vals), 3)


def bucket(rows, key):
    groups = {}
    for r in rows:
        groups.setdefault(key(r), []).append(r)
    out = {k: {'files': len(g), 'cpu': total(r['cpu'] for r in g), 'wall': total(r['wall'] for r in g)}
           for k, g in groups.items()}
    # Most CPU first; a bucket of an unknown total after the measured ones.
    return dict(sorted(out.items(), key=lambda kv: (kv[1]['cpu'] is None, -(kv[1]['cpu'] or 0), kv[0])))


def tmpfson(tmpfs, mb, pool, mach):
    """Whether testtmpfs() (lib/testtmpfs.sh) gives a test run a folder other than /tmp on this machine: auto takes the
    RAM disk on Linux when it can be written and has 2 x pool x testTmpMB MB free; a path from / is taken when it is
    a folder this user can write outside $HOME. Any other value, or a testTmpMB that is not a whole number of MB from 1,
    runs no test there."""
    # The engine reads testTmpMB as jq's tostring of it, so "2048" passes as 2048 does.
    m = str(mb) if isinstance(mb, (int, str)) and not isinstance(mb, bool) else ''
    if not re.fullmatch(r'[1-9][0-9]{0,6}', m):
        return False
    mb = int(m)
    if tmpfs == 'auto':
        shm = mach['shm']
        return bool(mach.get('linux') and shm and shm.get('writable') and shm['freeMB'] >= 2 * pool * mb)
    if isinstance(tmpfs, str) and tmpfs.startswith('/'):
        home = os.environ.get('HOME') or '/nonexistent'
        if (tmpfs.rstrip('/') + '/').startswith(home.rstrip('/') + '/'):
            return False
        return os.path.isdir(tmpfs) and os.access(tmpfs, os.W_OK)
    return False


def accelerators(pack, host, control, mach, pool):
    """Each accelerator {value, on}; <control> is the control record as the engine reads it (its defaults in place)."""
    t = pack.get('test') if isinstance(pack.get('test'), dict) else {}
    tmpfs = host.get('testTmpfs', 'auto')
    tmpfs = 'auto' if tmpfs is None else tmpfs
    mb = host.get('testTmpMB', 2048)
    mb = 2048 if mb is None else mb
    mode, atonce = control.get('suiteMode'), control.get('suiteAtOnce')
    # relatonce(): the floor of suiteAtOnce, at most the test slots.
    files = min(int(atonce), pool) if num(atonce) is not None else None
    acc = {
        'testTmpfs': {'value': tmpfs, 'testTmpMB': mb, 'on': tmpfson(tmpfs, mb, pool, mach)},
        'test.poolCommand': {'value': t.get('poolCommand'), 'on': isinstance(t.get('poolCommand'), str) and bool(t['poolCommand'].strip())},
        'test.cache': {'value': t.get('cache', 'off'), 'on': t.get('cache') == 'manifest'},
        'test.shellAccel': {'value': t.get('shellAccel', False), 'on': t.get('shellAccel') is True},
        'suiteAtOnce': {'value': atonce, 'mode': mode, 'files': files,
                        'on': mode == 'parallel' and files is not None and files > 1},
    }
    return acc, [k for k, v in acc.items() if not v['on']]


def engine(repo, *args):
    """The output of `bash conveyor.sh <args>` (ENGINE) run in <repo>; ValueError, naming the command, when it fails."""
    cmd = 'conveyor.sh ' + ' '.join(args)
    try:
        p = subprocess.run(['bash', ENGINE, *args], cwd=repo, capture_output=True, text=True, timeout=600, check=False)
    except (OSError, subprocess.TimeoutExpired) as e:
        raise ValueError(f'{cmd} could not run: {e}') from e
    if p.returncode != 0:
        why = (p.stderr.strip().splitlines() or ['no message'])[-1]
        raise ValueError(f'{cmd} failed (exit {p.returncode}): {why}')
    return p.stdout


def statefolder(repo):
    """The engine's state folder for checkout <repo> (`conveyor.sh state-dir`, the one reader of it)."""
    out = engine(repo, 'state-dir').rstrip('\n')
    if not out.startswith('/') or '\n' in out:
        raise ValueError(f'conveyor.sh state-dir printed no one folder: {out[:200]!r}')
    return out


def fromsnapshot(text):
    """The project's test files (tests.files, less those removed) and the control record of the Board's snapshot
    <text>; ValueError or TypeError, naming the part, for a snapshot of any other shape."""
    try:
        snap = json.loads(text)
    except ValueError as e:
        raise ValueError(f'the snapshot is not JSON: {e}') from e
    if not isinstance(snap, dict) or not isinstance(snap.get('control'), dict):
        raise TypeError('the snapshot has no control record (control)')
    tests = snap.get('tests')
    if not isinstance(tests, dict) or not isinstance(tests.get('files'), list):
        raise TypeError('the snapshot has no list of test files (tests.files)')
    files = []
    for n, e in enumerate(tests['files']):
        if not isinstance(e, dict) or not isinstance(e.get('file'), str) or not e['file'] \
                or not isinstance(e.get('removed', False), bool):
            raise ValueError(f'tests.files[{n}] of the snapshot is not a test file entry: {json.dumps(e)[:200]}')
        if not e.get('removed'):
            files.append(e['file'])
    return files, snap['control']


def audit(repo, state, hostfile, target, mach, suite, control):
    """The facts of the test files <suite> (fromsnapshot()) with the control record <control>, from the state folder
    <state>."""
    skipped = []
    host = jsonfile(hostfile, skipped)
    pack = jsonfile(os.path.join(repo, '.conveyor', 'project.json'), skipped)
    tst = pack.get('test') if isinstance(pack.get('test'), dict) else {}
    # The runners: lib/prompts.sh runnerfiles() takes test.wholeCommands' paths with a leading ./ off.
    whole = tst.get('wholeCommands') if isinstance(tst.get('wholeCommands'), list) else []
    whole = {w.removeprefix('./') for w in whole if isinstance(w, str)}
    files = sorted(set(suite) - whole)
    times, sources = timings(state, skipped)
    rows, anti, counts, gone = [], [], {}, []
    none = {'wall': None, 'cpu': None, 'source': None}
    for f in files:
        t, run = times.get(f, none), runner(f)
        # A suite file that is not in the checkout now (deleted here, or a path out of it) is left out.
        if os.path.isabs(f) or '..' in f.split('/') or not os.path.isfile(os.path.join(repo, f)):
            gone.append(f)
            continue
        got = scan(os.path.join(repo, f), run)
        cases, hits = got if got else (None, {})
        rows.append({'file': f, 'runner': run, 'folder': os.path.dirname(f) or '.', 'wall': t['wall'], 'cpu': t['cpu'],
                     'cases': cases, 'source': t['source']})
        for name, at in hits.items():
            anti.append({'file': f, 'lang': run, 'pattern': name, 'lines': at})
            counts.setdefault(run, {}).setdefault(name, 0)
            counts[run][name] += 1
    cpus = mach['cpus']
    keep = reserved(host.get('reserveCores'), cpus, mach.get('taskset', True))
    cores = cpus - keep
    slots = host.get('testSlots')
    slots = int(slots) if num(slots) is not None and slots >= 1 else None
    # slot_pool(): testSlots, at most the cores; the cores when it names none.
    pool = min(slots, cores) if slots else cores
    cputotal = total(r['cpu'] for r in rows)
    budget = round(cores * target * 60, 3)
    byrun = bucket(rows, lambda r: r['runner'])
    floors = []
    for run, b in byrun.items():
        ones = [r for r in rows if r['runner'] == run and r['cases'] == 1 and r['cpu'] is not None]
        if ones:
            low = min(ones, key=lambda r: (r['cpu'], r['file']))
            floors.append({'runner': run, 'file': low['file'], 'cpu': low['cpu'], 'wall': low['wall'], 'files': b['files'],
                           'overhead': round(low['cpu'] * b['files'], 3)})
    floors.sort(key=lambda x: (x['cpu'], x['runner']))
    # A file with no CPU time (a wall-only report) is no wait: its record cannot tell waiting from work.
    waits = [r for r in rows if r['wall'] is not None and r['wall'] >= WAITSEC and r['cpu'] is not None
             and (r['cpu'] == 0 or r['wall'] / r['cpu'] >= WAITRATIO)]
    waits.sort(key=lambda r: (-(r['wall'] - r['cpu']), r['file']))
    acc, disabled = accelerators(pack, host, control, mach, pool)
    return {
        'target': {'minutes': target, 'cores': cores, 'cpuBudget': budget, 'cpuTotal': cputotal,
                   'wallTotal': total(r['wall'] for r in rows), 'noCpu': sum(r['cpu'] is None for r in rows),
                   'untimed': [r['file'] for r in rows if r['source'] is None],
                   'fits': None if cputotal is None else cputotal <= budget},
        'host': {'cpus': cpus, 'reserved': keep, 'cores': cores, 'ramMB': mach['ramMB'], 'shm': mach['shm'],
                 'testSlots': slots, 'pool': pool},
        'sources': dict(sources, files=len(rows), skipped=skipped, gone=len(gone),
                        notSuite=len(set(times) - set(files)), state=state),
        'byRunner': byrun,
        'byFolder': bucket(rows, lambda r: r['folder']),
        'slowest': sorted((r for r in rows if r['wall'] is not None), key=lambda r: (-r['wall'], r['file']))[:TOP],
        'floors': floors,
        'floor': floors[0] if floors else None,
        'waits': [dict(r, ratio=round(r['wall'] / r['cpu'], 1) if r['cpu'] else None) for r in waits],
        'accelerators': acc,
        'disabled': disabled,
        'antiPatterns': anti,
        'antiPatternCounts': counts,
    }


def minutes(v):
    try:
        m = float(v)
    except ValueError:
        m = 0
    if not 0 < m <= 1440:
        raise argparse.ArgumentTypeError(f'{v!r} is not a number of minutes from more than 0 to 1440')
    return m


def main(argv=None):
    p = argparse.ArgumentParser(prog='suiteaudit.py', description=__doc__.split('\n', 1)[0])
    p.add_argument('--repo', default='.')
    p.add_argument('--state')
    p.add_argument('--host', default=os.path.join(os.environ.get('XDG_CONFIG_HOME') or os.path.expanduser('~/.config'),
                                                  'conveyor', 'host.json'))
    p.add_argument('--target', type=minutes, default=10.0)
    p.add_argument('--shm', default='/dev/shm')
    p.add_argument('--out')
    a = p.parse_args(argv)
    try:
        state = a.state or statefolder(a.repo)
        suite, control = fromsnapshot(engine(a.repo, 'snapshot'))
        facts = audit(a.repo, state, a.host, a.target, machine(a.shm), suite, control)
    except (ValueError, TypeError) as e:
        print(f'suiteaudit.py: {e}', file=sys.stderr)
        return 1
    text = json.dumps(facts, indent=1) + '\n'
    if a.out:
        with open(a.out, 'w', encoding='utf-8') as fh:
            fh.write(text)
    else:
        sys.stdout.write(text)
    return 0


if __name__ == '__main__':
    sys.exit(main())
