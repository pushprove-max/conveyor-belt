# SPDX-License-Identifier: Apache-2.0
"""JavaScript/TypeScript, Go and Rust part of the performance scanner (perfaudit_scan.py).

Loops are character spans of the masked text (comments and string text blanked), so each operation belongs to the
innermost loop around it that is not small, also when a whole loop is on one line."""
import os
import re
from bisect import bisect_right
from collections import namedtuple

from leakaudit_scan import _brace_scopes, _line_of, _scope_for_line, _site
from perfaudit_rules import (
    BACKOFF_RE,
    FANOUT_CMDS,
    GUARD_RE,
    MUTATED,
    PAGE_SLICE_RE,
    REFRESH_NAME_RE,
    SMALL_LIMIT,
    SMALL_VAR_RE,
    SQL_LIMIT_RE,
    SQL_SET_QUERY_RE,
    SQL_VERB_RE,
    SQL_WRITE_RE,
    STARTUP_NAME_RE,
    STR_NAME_RE,
    count_literal_list,
    lang_key,
    unsaved_stamp,
)

Loop = namedtuple('Loop', 'start body end small callback')
CLOSERS = {')': '(', ']': '[', '}': '{'}

LOOP_RES = {
    'js': re.compile(r'\b(?:for\s*(?:await\s*)?|while\s*)\(|\.\s*(map|forEach|filter|reduceRight|reduce|flatMap|'
                     r'(?:some|every|find|findIndex|findLast|findLastIndex)(?=\s*\(\s*(?:async\s*)?(?:\(|function\b|[\w$]+\s*=>)))\s*\('),
    'go': re.compile(r'\bfor\b'),
    'rust': re.compile(r'\bfor\s+[^;{}]+?\s+in\b|\b(?:while|loop)\b|\.(?:iter|iter_mut|into_iter)\(\)\s*'
                       r'\.(map|for_each|filter_map|filter|flat_map|any|all|find_map|find|position)\s*\('),
}
# Callbacks that stop at the first match.
EARLY_EXIT_CALLBACKS = frozenset({
    'some', 'every', 'find', 'findIndex', 'findLast', 'findLastIndex', 'any', 'all', 'find_map', 'position'})
UNBOUNDED_RES = {
    'js': re.compile(r'while\s*\(\s*(?:true|1)\s*\)|for\s*\(\s*;\s*;'),
    'go': re.compile(r'for\s*$'),
    'rust': re.compile(r'loop\b|while\s+true\b'),
}
# The names a loop header, a callback or a declaration binds: a value held in one is not the same on each iteration.
BIND_RES = {
    'js': re.compile(r'\b(?:const|let|var)\s+(?:([A-Za-z_$][\w$]*)|[\[{]([^=]*?)[\]}]\s*(?:=|\bof\b|\bin\b))|'
                     r'\(([^()]*)\)\s*(?::[^=()]*)?=>|([A-Za-z_$][\w$]*)\s*=>|\bfunction\b[^()]*\(([^()]*)\)'),
    'go': re.compile(r'\b([A-Za-z_]\w*(?:\s*,\s*[A-Za-z_]\w*)*)\s*:=|\bvar\s+([A-Za-z_]\w*)|\bfunc\s*\(([^()]*)\)'),
    'rust': re.compile(r'\blet\s+(?:mut\s+)?([A-Za-z_]\w*|\([^=]*?\))\s*[:=]|\bfor\s+([^;{}]+?)\s+in\b|\|([^|\n]*)\||\bSome\(([^()]*)\)\s*='),
}
LINEAR_RES = {
    'js': re.compile(r'(?<![\w$.])([A-Za-z_$][\w$]*(?:\??\.[A-Za-z_$][\w$]*)*?)\??\.(?:includes|indexOf|find|findIndex|some|every|filter)\s*\('),
    'go': re.compile(r'\b(?:slices\.(?:Contains|Index)|contains)\s*\(\s*([A-Za-z_][\w.]*)'),
    'rust': re.compile(r'(?<![\w.])([A-Za-z_]\w*(?:\.[A-Za-z_]\w*)*?)\.(?:iter\(\)\s*\.(?:find|any|position|filter)|contains)\s*\('),
}
COPY_RES = {
    'js': re.compile(
        r'(?<![\w$.])([A-Za-z_$][\w$]*)\s*=\s*(?:[\[{](?=[^\]}\n]*\.\.\.\s*\1\b)|\1\.concat\s*\(|'
        r'Object\.assign\s*\((?=\s*\{\s*\}\s*,\s*\1\b)|\1\.slice\s*\((?=\s*\)))'),
    'go': re.compile(r'\bcopy\s*\(\s*\w+\s*,\s*([A-Za-z_]\w*)\s*\)|\bappend\s*\(\s*\[\]\w+(?:\{\}|\(\s*nil\s*\))\s*,\s*([A-Za-z_]\w*)\.\.\.\s*\)'),
    'rust': re.compile(r'\b([A-Za-z_]\w*)\.(?:clone|to_vec)\s*\(\s*\)|\[\s*([A-Za-z_]\w*)\.as_slice\(\)\s*,[^\n;]*\]\s*\.concat\s*\('),
}
GROW_RES = {
    'js': r'\b{}\.(?:push|unshift)\s*\(',
    'go': r'\b{}\s*=(?!=)',
    'rust': r'\b{}\s*=(?!=)|\b{}\.(?:push|push_str|extend|insert|append)\s*\(',
}
DB_RES = {
    'js': re.compile(
        r'(?<![\w$.])(?:this\.|env\.)?(?:(?:db|DB|conn|client|pool|tx)\.(?P<prepare>prepare)|(?:db|DB|conn|client|pool|tx)\.(?P<any>query|execute)|'
        r'(?:db|DB|conn|client|pool|tx)\.(?P<text>get|all|run|exec|first)|stmt\.(?P<stmt>get|all|run|first)|'
        r'prisma\.\w+\.(?P<orm>findUnique|findFirst|findMany|count|aggregate|create|update|upsert|delete))\s*\('),
    'go': re.compile(r'\b(?P<recv>db|conn|tx|pool)\.(?P<go>QueryRow|Query|Exec)(?:Context)?\s*\('),
    'rust': re.compile(r'\bsqlx::(?P<prepare>query\w*)!?(?:::<[^()]*>)?\s*\(|\b(?P<recv>conn|tx|pool|stmt|db)\.(?P<any>query_row|query_map|execute|fetch_one|fetch_all)\s*\('),
}
PREPARED_END_RE = re.compile(r'get|all|first|run|raw|execute|fetch_one|fetch_optional|fetch_all')
CHAIN_RE = re.compile(r'\s*\??\s*\.\s*(\w+)\s*\(')
TXN_CALL_RE = re.compile(r'\b(?:\$?transaction|withTransaction|[Bb]egin(?:Tx|Transaction)?)\s*\(')
TXN_TEXT_RE = re.compile(r'(["\'`])\s*BEGIN\b', re.IGNORECASE)
TXN_END_RE = re.compile(r'\.commit\s*\(|["\'`]\s*(?:COMMIT|END)\b', re.IGNORECASE)
READ_RES = {
    'js': re.compile(r'(?<![\w$.])(?:fs\.(?:promises\.)?|fsp\.)?(readFileSync|readFile|readdirSync|readdir|globSync|glob)\s*\('),
    'go': re.compile(r'\b((?:os|ioutil)\.ReadFile|os\.ReadDir|filepath\.Walk(?:Dir)?)\s*\('),
    'rust': re.compile(r'\b((?:std::)?fs::(?:read_to_string|read_dir|read)|WalkDir::new)\s*\('),
}
EXEC_RES = {
    'js': re.compile(r'(?<![\w$.])(?:child_process\.|cp\.)?(?:execSync|spawnSync|execFileSync|execFile|exec|spawn)\s*\(\s*[\'"`]([^\'"`]+)'),
    'go': re.compile(r'\bexec\.Command(?:Context)?\s*\(\s*(?:[^,"\n]+,\s*)?"([^"]+)"'),
    'rust': re.compile(r'\bCommand::new\s*\(\s*"([^"]+)"\s*\)'),
}
# In Go and Rust the command is only an object until one of these runs it.
START_CALLS = {
    'go': frozenset({'Run', 'Start', 'Output', 'CombinedOutput'}),
    'rust': frozenset({'spawn', 'output', 'status'}),
}
COMMAND_VAR_RE = re.compile(r'\b([A-Za-z_]\w*)\s*(?::(?!:)[^=;{}]+)?:?=\s*(?:\w+::)*$')
IF_RES = {
    'js': re.compile(r'\bif\s*\('),
    'go': re.compile(r'\b(?:if|switch)\b'),
    'rust': re.compile(r'\b(?:if|match)\b'),
}
ELSE_RE = re.compile(r'[};]?\s*else\b')
ASSIGN_RE = re.compile(r'\s*(?:(?:const|let|var)\s+(?:mut\s+)?)?([A-Za-z_$][\w$.]*)(?:\[[^\]]*\])?(?:\s*,\s*\w+)*\s*(?::[^=]+)?(\?\?|\|\||:)?=(?![=>])')
# A value given to a name, a member or an entry (`a, b = ...` names two), or saved with a method of a collection.
SAVE_RE = re.compile(
    r'([A-Za-z_$][\w$]*(?:\.[\w$]+)*)(?:\[[^\]\n]*\][\w$.]*)?(?:\s*,\s*([A-Za-z_$][\w$.]*))?\s*(?::[^=;,(){}\n]+)?(?:[:+]|\?\?|\|\|)?=(?![=>])|'
    r'([A-Za-z_$][\w$]*(?:\.[\w$]+)*)\.(?:set|Set|insert|put|Store)\s*\(')
LAZY_CALL_RE = re.compile(r'(?:cache|memo)\w*(?:\.\w+)*\([^;]*=>[^;]*$', re.IGNORECASE)
INDEX_RES = {
    'js': re.compile(r'\b([A-Za-z_$][\w$]*)\s*(?::[^=;()\n]+)?=\s*(?:new\s+(?:Set|Map|WeakSet|WeakMap)\b|\{)|\b([A-Za-z_$][\w$]*)\??\s*:\s*(?:Readonly)?(?:Set|Map)\s*<'),
    'go': re.compile(r'\b([A-Za-z_]\w*)\s+map\[|\b([A-Za-z_]\w*)\s*:?=\s*(?:make\s*\(\s*)?map\['),
    'rust': re.compile(r'\b([A-Za-z_]\w*)\s*(?::[^=;(){}\n]+)?=\s*(?:HashSet|BTreeSet|HashMap|BTreeMap)::|\b([A-Za-z_]\w*)\s*:\s*&?(?:mut\s+)?(?:HashSet|BTreeSet|HashMap|BTreeMap)\b'),
}
STRING_RES = {
    'js': re.compile(r'\b([A-Za-z_$][\w$]*)\??\s*:\s*string\b(?!\s*\[)|\b([A-Za-z_$][\w$]*)\s*=\s*(?:[\'"`]|String\s*\()'),
    'go': re.compile(r'(?!)'),
    'rust': re.compile(r'\b([A-Za-z_]\w*)\s*:\s*&?(?:\'\w+\s+)?(?:mut\s+)?(?:str|String)\b'),
}
# A full materialization bound to a name (LATE_DECL_RES), and the reads of that name that need only part of it.
LATE_DECL_RES = {
    'js': re.compile(r'\b(?:const|let|var)\s+([A-Za-z_$][\w$]*)\s*(?::[^=\n]+)?=\s*(?:await\s+)?[^;\n]*\.(?:filter|sort)\s*\('),
    'go': re.compile(r'\b([A-Za-z_]\w*)(?:\s*,\s*\w+)?\s*:=\s*(?:[\w.]+\.)?(?:[lL]oadAll|[fF]etchAll|[rR]eadAll|[lL]istAll|os\.ReadFile|ReadFile)\s*\('),
    'rust': re.compile(r'\blet\s+(?:mut\s+)?([A-Za-z_]\w*)\s*(?=[:=][^;]*\bVec\b[^;]*;)[^;]*\.collect\b'),
}
LATE_USES = {
    'js': r'{}(?:\s*\[\s*0\s*\]|\.length\b|\.at\s*\(\s*(?:0|-\s*1)\s*\)|\.slice\s*\(\s*(?:-\s*[\w$]+|\d+\s*,))',
    'go': r'{}\s*\[\s*(?:0\s*\]|:\s*\w+\s*\])|(?<=len\(){}\s*\)',
    'rust': r'{}(?:\.(?:first|last|len|is_empty)\s*\(|\s*\[\s*(?:0|\.\.\s*\w+)\s*\])',
}
LATE_TAIL_RE = re.compile(r'\s*(?:\.\s*slice\s*\(\s*(?:-\s*[\w$]+|\d+\s*,)|\[\s*0\s*\]|\.\s*(?P<length>length)\b|\.\s*at\s*\(\s*(?:0|-\s*1)\s*\)|\.\s*(?:shift|pop)\s*\(\s*\))')
LATE_CAP_RE = re.compile(r'\s*\.\s*slice\s*\(\s*-\s*([\w$]+)\s*\)')
STORE_GET_RE = re.compile(r'(?:window\.|globalThis\.)?(localStorage|sessionStorage)\.getItem\s*\(\s*([\w$]+)\s*\)(?:\s*(?:\|\||\?\?)\s*([\'"])\[\]\3)?')
DECL_RES = {
    'js': re.compile(r'^\s*(?:const|let|var)\s+([A-Za-z_$][\w$]*)\s*(?::[^=]+)?='),
    'go': re.compile(r'^\s*([A-Za-z_]\w*)(?:\s*,\s*\w+)?\s*:='),
    'rust': re.compile(r'^\s*let\s+(?:mut\s+)?([A-Za-z_]\w*)\s*(?::[^=]+)?='),
}


class _Brace:
    """One file of a brace language: its text, bracket pairs, scopes and loops."""

    def __init__(self, sf, clean, masked, enums, indexes, emit):
        self.sf, self.key, self.clean, self.masked, self.emit = sf, lang_key(sf.lang), clean, masked, emit
        self.enums, self.tree_indexes = enums, indexes
        self.lines, self.mlines = clean.split('\n'), masked.split('\n')
        self.starts = [0]
        for ln in self.lines:
            self.starts.append(self.starts[-1] + len(ln) + 1)
        self.scopes = _brace_scopes(self.lines, sf.lang, self.mlines)
        self.close, self.open = self._pairs()
        self.loops = self._find_loops()

    def _pairs(self):
        close, opened, stack = {}, {}, []
        for i, ch in enumerate(self.masked):
            if ch in '([{':
                stack.append((ch, i))
            elif ch in CLOSERS:
                k = len(stack) - 1
                while k >= 0 and stack[k][0] != CLOSERS[ch]:
                    k -= 1
                if k >= 0:
                    close[stack[k][1]], opened[i] = i, stack[k][1]
                    del stack[k:]
        return close, opened

    def line_no(self, pos):
        return bisect_right(self.starts, pos)

    def owner(self, pos):
        return _scope_for_line(self.scopes, self.line_no(pos))[0]

    def outer_span(self, pos):
        """The span of the outermost function around pos, or the whole file."""
        no = self.line_no(pos)
        around = [sc for sc in self.scopes if sc[1] <= no <= sc[2]]
        if not around:
            return 0, len(self.masked)
        sc = max(around, key=lambda s: s[2] - s[1])
        return self.starts[sc[1] - 1], self.starts[min(sc[2], len(self.lines))]

    def found(self, rx, lo=0, hi=None):
        """Matches in the clean text that do not start in a string or a comment."""
        for m in rx.finditer(self.clean, lo, len(self.clean) if hi is None else hi):
            if self.masked[m.start()] == self.clean[m.start()]:
                yield m

    def report(self, det, pos, amplifier, loop=None):
        no, owner = self.line_no(pos), self.owner(pos)
        ctx = _site(self.sf.path, owner, self.line_no(loop.start), self.line_no(loop.start)) if loop else None
        self.emit(det, self.sf.path, owner, no, no, amplifier, _line_of(self.sf.lines, no), ctx)

    # Loops

    def _block(self, pos):
        """The body of a Go or Rust loop whose header follows pos: its `{` has a space before it, a literal's has none."""
        k = self.masked.find('{', pos)
        while k >= 0 and k in self.close:
            if ';' in self.masked[pos:k] and self.key == 'rust':
                return None
            if self.masked[k - 1].isspace():
                return k + 1, self.close[k]
            k = self.masked.find('{', self.close[k])
        return None

    def _statement(self, pos):
        """The body of a JavaScript loop from pos: a block, or one statement."""
        while pos < len(self.masked) and self.masked[pos].isspace():
            pos += 1
        if self.masked[pos:pos + 1] == '{' and pos in self.close:
            return pos + 1, self.close[pos]
        end = pos
        while end < len(self.masked) and self.masked[end] not in ';\n':
            end = self.close.get(end, end) + 1
        return pos, end

    def _find_loops(self):
        out = []
        for m in LOOP_RES[self.key].finditer(self.masked):
            callback = m.group(1) if m.lastindex else None
            if callback or self.key == 'js':
                end = self.close.get(m.end() - 1)
                span = None if end is None else (m.end(), end) if callback else self._statement(end + 1)
            else:
                span = self._block(m.end())
            if span:
                small = self._small_receiver(m.start()) if callback else self._small_header(self.clean[m.start():span[0]])
                out.append(Loop(m.start(), *span, small, callback))
        return out

    def _small_name(self, name):
        return name in self.enums or bool(SMALL_VAR_RE.match(name.split('.')[-1]))

    def _small_receiver(self, pos):
        """Whether the value a callback runs over, which ends at pos, is a small literal, a fixed enum or a page."""
        while True:
            head = self.clean[max(0, pos - 300):pos].rstrip()
            if PAGE_SLICE_RE.search(head):
                return True
            if m := re.search(r'(?:^|[^\w$)\]\s])\s*\[([^\[\]]*)\]$', head):
                return count_literal_list(m.group(1)) is not None
            if m := re.search(r'([A-Za-z_$][\w$.]*)$', head):
                return self._small_name(m.group(1))
            last = max(0, pos - 300) + len(head) - 1
            if last not in self.open or not (m := re.search(r'\.\s*(?:filter|map|sort|reverse)\s*$', self.masked[:self.open[last]][-300:])):
                return False
            pos = self.open[last] - len(m.group(0))

    def _small_header(self, header):
        head = header.rstrip().removesuffix('{').rstrip()
        head = head.removesuffix(')') if self.key == 'js' else head
        if PAGE_SLICE_RE.search(head):
            return True
        if m := re.search(r'<=?\s*(\d+)\s*;|\bin\s+0\s*\.\.=?\s*(\d+)$', head):
            return int(m.group(1) or m.group(2)) <= SMALL_LIMIT
        if m := re.search(r'\b(?:of|in|range)\s+&?(?:(?:\[\]\w+)?[\[{]([^\[\]{}]*)[\]}]|([A-Za-z_$][\w$]*))$', head):
            return self._small_name(m.group(2)) if m.group(2) else count_literal_list(m.group(1)) is not None
        return False

    def loop_at(self, pos):
        """The innermost loop around pos that is not small."""
        around = [lp for lp in self.loops if lp.body <= pos < lp.end and not lp.small]
        return max(around, key=lambda lp: lp.start) if around else None

    def bound(self, loop):
        """The names the loop's header, its callbacks and its body declare."""
        out = set()
        for m in BIND_RES[self.key].finditer(self.masked, loop.start, loop.end):
            for raw in (g for g in m.groups() if g):
                parts = [re.sub(r'(?::|=(?!>)).*', '', p, flags=re.DOTALL) for p in raw.split(',')]
                if re.search(r'\.\s*reduce\s*\(\s*$', self.masked[max(0, m.start() - 40):m.start()]):
                    parts = parts[1:]
                out.update(w for p in parts for w in re.findall(r'[A-Za-z_$][\w$]*', p))
        return out - {'_', 'ref', 'mut', 'async'}

    def scoped(self, rx):
        """Names with a type the pattern proves, each with the function (or whole file) it holds in."""
        return [(next(g for g in m.groups() if g), *self.span(m.start())) for m in self.found(rx)]

    def span(self, pos):
        """The span of the innermost function around pos, or the whole file."""
        sc = _scope_for_line(self.scopes, self.line_no(pos))
        return (0, len(self.masked)) if sc[0] == '<module>' else (self.starts[sc[1] - 1], self.starts[min(sc[2], len(self.lines))])

    # Detectors

    def lookups(self):
        known = self.scoped(INDEX_RES[self.key]) + self.scoped(STRING_RES[self.key])

        def searched(coll, pos, loop):
            last = re.split(r'\??\.', coll)
            return (not self._small_name(coll) and coll not in self.tree_indexes and not STR_NAME_RE.match(last[-1])
                    and last[0] not in self.bound(loop)
                    and not any(name == last[-1] and lo <= pos < hi for name, lo, hi in known))

        for m in LINEAR_RES[self.key].finditer(self.masked):
            loop = self.loop_at(m.start())
            if loop and searched(m.group(1), m.start(), loop):
                self.report('quadratic-lookup', m.start(), f'linear search in {m.group(1)} inside loop', loop)
        if self.key != 'go':
            return
        for lp in self.loops:
            outer = None if lp.small else self.loop_at(lp.start)
            rm = re.search(r'\brange\s+([A-Za-z_][\w.]*)\s*$', self.masked[lp.start:lp.body - 1]) if outer else None
            if rm and '==' in self.masked[lp.body:lp.end] and searched(rm.group(1), lp.start, outer):
                self.report('quadratic-lookup', lp.start, f'nested range scan over {rm.group(1)} inside loop', outer)

    def _adds_data(self, var, start):
        """Whether the array, object or call text opened at start copies var and adds data: a new item or a computed key."""
        end = self.close.get(start)
        if end is None or re.match(r'\s*\)?\s*\.\s*slice\s*\(', self.masked[end + 1:end + 40]):
            return False
        body = self.masked[start + 1:end]
        if self.masked[start] == '[':
            return ',' in body
        rest = re.sub(rf'\.\.\.\s*{re.escape(var)}\b', '', body, count=1)
        return bool(re.search(r'\[[^\]]*\]\s*:|\.\.\.', rest))

    def copies(self):
        for lp in self.loops:
            if lp.callback != 'reduce' or lp.small:
                continue
            head = re.match(r'\s*(?:function\s*)?\(\s*([A-Za-z_$][\w$]*)', self.masked[lp.body:lp.end])
            m = head and re.compile(
                rf'(?:=>\s*\(?|\breturn)\s*([\[{{])(?=[^\]}}\n]*\.\.\.\s*{re.escape(head.group(1))}\b)').search(self.masked, lp.body, lp.end)
            if m and self._adds_data(head.group(1), m.start(1)):
                self.report('growing-copy', m.start(1), 'reduce accumulator copied on every iteration', lp)
        for m in COPY_RES[self.key].finditer(self.masked):
            loop = self.loop_at(m.start())
            var = next(g for g in m.groups() if g)
            if not loop or var in self.bound(loop):
                continue
            if self.key == 'js' and '.slice' not in m.group(0):
                grows = '.concat' in m.group(0) or self._adds_data(var, m.end() - 1)
            else:
                grows = re.search(GROW_RES[self.key].replace('{}', re.escape(var)), self.masked[loop.start:loop.end])
            if grows:
                self.report('growing-copy', m.start(), f'{var} copied on every loop iteration', loop)

    def _in_transaction(self, loop):
        """Whether a transaction is open at the loop: its call encloses the loop, or it began before and has no commit."""
        lo, _ = self.outer_span(loop.start)
        begun = max((m.start() for m in self.found(TXN_TEXT_RE, lo, loop.start)), default=-1)
        for m in TXN_CALL_RE.finditer(self.masked, lo, loop.start):
            end = self.close.get(m.end() - 1, -1)
            if end > loop.start:
                return True
            if not re.search(r'=>|\bfunc|\|', self.masked[m.end():end]):
                begun = max(begun, m.start())
        return begun >= 0 and not any(self.found(TXN_END_RE, begun, loop.start))

    def queries(self):
        for m in DB_RES[self.key].finditer(self.masked):
            loop, end = self.loop_at(m.start()), self.close.get(m.end() - 1)
            if not loop or end is None:
                continue
            kind, sql, last = m.lastgroup, self.clean[m.end():end], end
            method = m.group(kind)
            if kind == 'prepare':
                method = None
                while cm := CHAIN_RE.match(self.masked, last + 1):
                    last = self.close.get(cm.end() - 1)
                    if PREPARED_END_RE.fullmatch(cm.group(1)):
                        method = cm.group(1)
                    if last is None or method:
                        break
            if not method or (kind == 'text' and not SQL_VERB_RE.search(sql)) or SQL_SET_QUERY_RE.search(sql):
                continue
            write = SQL_WRITE_RE.search(sql) or method in ('Exec', 'execute', 'create', 'update', 'upsert', 'delete') or (
                kind == 'stmt' and method == 'run')
            on_tx = self.key != 'js' and (m.group('recv') == 'tx' or re.search(r'\btx\b', self.masked[end:(last or end) + 1]))
            if not (write and (on_tx or self._in_transaction(loop))):
                self.report('db-n-plus-one', m.start(), 'DB query inside loop', loop)

    def _ifs(self, lo, hi):
        """The (start, condition span, arm spans) of each if, switch and match that begins between lo and hi."""
        def arm(pos):
            return self._statement(pos) if self.key == 'js' else self._block(pos)

        for m in IF_RES[self.key].finditer(self.masked, lo, hi):
            end = self.close.get(m.end() - 1) if self.key == 'js' else m.end()
            body = arm(end + (self.key == 'js')) if end is not None else None
            if not body:
                continue
            arms = [body]
            while (em := ELSE_RE.match(self.masked, arms[-1][1])) and (more := arm(em.end())):
                arms.append(more)
            yield m.start(), (m.end(), end if self.key == 'js' else body[0] - 1), arms

    def _given(self, loop):
        """The texts the loop gives each name, [] for a name it only binds."""
        out = {name: [] for name in self.bound(loop)}
        for m in SAVE_RE.finditer(self.masked, loop.body, loop.end):
            for name in filter(None, m.groups()):
                out.setdefault(name, []).append(self.clean[slice(*self._statement(m.end()))])
        return out

    def _leaves(self, start, pos, loop):
        """Whether a return or break that always runs with the read at pos, in the statement from start, ends the loop."""
        if loop.callback and loop.callback not in EARLY_EXIT_CALLBACKS:
            return False
        for m in re.compile(r'\b(?:return|break)\b').finditer(self.masked, start, loop.end):
            line = self.masked[self.masked.rfind('\n', 0, m.start()) + 1:m.start()]
            if (m.start() < pos or not re.search(r'\bif\b', line)) and all(
                    a < pos < b for a, b in self.close.items() if loop.body <= a < m.start() < b and self.masked[a] == '{'):
                return True
        return False

    def _read_guarded(self, m, end, lo, hi, loop=None):
        """Whether a test on a saved revision or on the earlier result decides whether the read runs. A guard that the
        code only mentions does not, nor a test on a saved time that the loop never updates."""
        pos = m.start()
        start = max(lo, *(self.masked.rfind(c, lo, pos) + 1 for c in ';{}\n'))
        given = self._given(loop) if loop and not self._leaves(start, pos, loop) else None
        prefix = self.clean[start:pos]
        assign = ASSIGN_RE.match(prefix)
        if assign and assign.group(2) in ('??', '||'):
            return True
        target, value = (assign.group(1), prefix[assign.end():]) if assign else (None, prefix)
        source = set(re.findall(r'[A-Za-z_$][\w$]*', self.masked[m.end():end]))

        def says(text):
            if given is not None and unsaved_stamp(text, given):
                return False
            # The path of the read itself is no guard, whatever its name.
            text = re.sub(r'(?<![\w$.])[A-Za-z_$][\w$]*', lambda w: '' if w.group(0) in source else w.group(0), text)
            if GUARD_RE.search(text) or (target and re.search(rf'(?<![\w$.]){re.escape(target)}(?![\w$])', text)):
                return True
            return any(
                GUARD_RE.search(v) for w in set(re.findall(r'(?<![\w$.])[A-Za-z_$][\w$]*', text)) - {'err', 'nil'}
                for v in re.findall(rf'(?<![\w$.]){re.escape(w)}\s*(?:,\s*\w+\s*)?(?::[^=;\n]+)?:?=(?![=>])([^;\n]*)', self.clean[lo:hi]))

        if LAZY_CALL_RE.search(value) or (re.search(r'\?\?|\|\||&&|\?(?!\.)', value) and says(value)):
            return True
        for at, cond, arms in self._ifs(lo, pos):
            if not says(self.clean[cond[0]:cond[1]]):
                continue
            if any(a <= pos < b for a, b in arms):
                return True
            block_end = min((b for a, b in self.close.items() if a < at < b and self.masked[a] == '{'), default=len(self.masked))
            if arms[-1][1] <= pos < block_end and any(re.search(r'\b(?:continue|return|break)\b', self.masked[a:b]) for a, b in arms):
                return True
        return False

    def reads(self):
        for m in READ_RES[self.key].finditer(self.masked):
            loop, end = self.loop_at(m.start()), self.close.get(m.end() - 1)
            if not loop or end is None or self._read_guarded(m, end, loop.body, loop.end, loop):
                continue
            # The source is the first argument; a walk's callback binds names of its own.
            cut = m.end()
            while cut < end and self.masked[cut] != ',':
                cut = self.close.get(cut, cut) + 1
            args = self.masked[m.end():cut] + ' '.join(re.findall(r'\$\{([^}]*)\}', self.clean[m.end():cut]))
            if not self.bound(loop) & set(re.findall(r'[A-Za-z_$][\w$]*', args)):
                self.report('repeated-full-read', m.start(), f'repeated {m.group(1)} in loop', loop)
        for owner, s, e, _ in self.scopes:
            lo, hi = self.starts[s - 1], self.starts[min(e, len(self.lines))]
            if not REFRESH_NAME_RE.search(owner.split('.')[-1]):
                continue
            for m in READ_RES[self.key].finditer(self.masked, lo, hi):
                if not self._read_guarded(m, self.close.get(m.end() - 1, m.end()), lo, hi):
                    self.report('repeated-full-read', m.start(), f'full read in refresh path {owner}')
                    break

    def _probe(self, pos, loop):
        """Whether the command at pos is a probe that ends the loop early: its own result decides a return or a break."""
        line = self.masked.rfind('\n', 0, pos) + 1
        k = head = pos
        if not re.search(r'\bif\b', self.masked[line:pos]):
            dm = DECL_RES[self.key].match(self.masked[line:pos])
            im = dm and re.compile(rf'\bif\b([^{{\n]*\b{re.escape(dm.group(1))}\b[^{{\n]*)').search(self.masked, pos, loop.end)
            if not im:
                return False
            k = head = im.start()
        while k < loop.end and self.masked[k] not in '{\n':
            k = self.close[k] + 1 if self.masked[k] == '(' and k in self.close else k + 1
        # A test for a failed command only reports an error.
        if re.search(r'!==?\s*(?:0|nil)\b|\bis_err\b|!\s*\w+\.status\.success', self.masked[head:k]):
            return False
        stop = self.close.get(k, k) if self.masked[k:k + 1] == '{' else k
        return bool(re.search(r'\b(?:return|break)\b', self.masked[head:stop]))

    def _chain_starts(self, pos):
        """Whether one of the method calls chained from pos starts the command."""
        while cm := CHAIN_RE.match(self.masked, pos):
            end = self.close.get(cm.end() - 1)
            if cm.group(1) in START_CALLS[self.key]:
                return True
            if end is None:
                break
            pos = end + 1
        return False

    def _started(self, m, hi):
        """Where the command of an EXEC_RES match starts its process before hi, or None when nothing shows that it does."""
        end = self.close.get(self.masked.find('(', m.start()))
        if self.key == 'js' or (end is not None and self._chain_starts(end + 1)):
            return m.start()
        var = COMMAND_VAR_RE.search(self.masked[self.masked.rfind('\n', 0, m.start()) + 1:m.start()])
        if end is None or not var:
            return None
        uses = re.compile(rf'(?<![\w.]){re.escape(var.group(1))}\b').finditer(self.masked, end, hi)
        return next((u.start() for u in uses if self._chain_starts(u.end())), None)

    def spawns(self):
        for m in self.found(EXEC_RES[self.key]):
            loop, words = self.loop_at(m.start()), m.group(1).split()
            cmd = os.path.basename(words[0]) if words else ''
            if not loop or cmd not in FANOUT_CMDS or loop.callback in EARLY_EXIT_CALLBACKS:
                continue
            started = self._started(m, loop.end)
            if started is None or self._probe(started, loop):
                continue
            if UNBOUNDED_RES[self.key].match(self.masked[loop.start:loop.body].rstrip('{ \n')) and BACKOFF_RE.search(self.masked[loop.start:loop.end]):
                continue
            self.report('process-fanout', m.start(), f'spawns {cmd} per loop item', loop)

    def _const_value(self, expr, pos):
        """The value of the constant that expr names in the function around pos, '' when it is not certain; expr when it is no name."""
        if not re.fullmatch(r'[A-Za-z_$][\w$]*', expr):
            return expr
        name, (lo, hi) = re.escape(expr), self.span(pos)
        decls = list(re.compile(rf'\bconst\s+{name}\s*(?::[^=;\n]+)?=\s*').finditer(self.masked, lo, pos))
        if len(decls) != 1 or re.search(MUTATED.format(name), self.masked[lo:hi]):
            return ''
        return self.clean[slice(*self._statement(decls[0].end()))].strip()

    def _capped_store(self, dot, tail):
        """Whether the array before dot, which .slice(-N) at tail cuts, comes from a browser store that already holds at
        most N: each write under the same key in this file cuts its array to the same N."""
        cut = LATE_CAP_RE.match(self.masked, tail)
        name = re.search(r'(?<![\w$.])[A-Za-z_$][\w$]*$', self.masked[max(0, dot - 300):dot].rstrip())
        parsed = re.fullmatch(r'JSON\.parse\s*\((.*)\)', self._const_value(name.group(0), dot), re.DOTALL) if cut and name else None
        got = STORE_GET_RE.fullmatch(self._const_value(parsed.group(1).strip(), dot)) if parsed else None
        # A name declared twice, or a parameter, can hold another key or limit in the function that writes.
        if not got or any(not n.isdigit() and len(re.findall(rf'\bconst\s+{re.escape(n)}(?![\w$])', self.masked)) != 1
                          for n in (cut.group(1), got.group(2))):
            return False
        writes = list(re.finditer(rf'\b{got.group(1)}\.setItem\s*(\()\s*{re.escape(got.group(2))}\s*,', self.masked))
        for w in writes:
            text = re.fullmatch(r'\s*JSON\.stringify\s*\((.*)\)\s*', self.clean[w.end():self.close.get(w.start(1), w.end())], re.DOTALL)
            stored = self._const_value(text.group(1).strip(), w.start()) if text else ''
            if not re.search(rf'\.\s*slice\s*\(\s*-\s*{re.escape(cut.group(1))}\s*\)$', stored):
                return False
        return bool(writes)

    def late(self):
        if self.key == 'js':
            for m in re.finditer(r'(?:\.\s*(filter|map|sort|all)|\bArray\.from)\s*\(', self.masked):
                end = self.close.get(m.end() - 1)
                tail = LATE_TAIL_RE.match(self.masked, end + 1) if end is not None else None
                if (not tail or (tail.group('length') and m.group(1) in (None, 'map', 'sort')) or self._small_receiver(m.start())
                        or self._capped_store(m.start(), end + 1)
                        or (m.group(1) == 'all' and (self.masked[:m.start()].endswith('Promise') or SQL_LIMIT_RE.search(
                            self.clean[self.clean.rfind('\n', 0, m.start()) + 1:m.start()])))):
                    continue
                self.report('late-limit', m.start(), 'full array/query materialization sliced or aggregated')
        for m in LATE_DECL_RES[self.key].finditer(self.masked):
            var, hi = re.escape(m.group(1)), self.starts[min(_scope_for_line(self.scopes, self.line_no(m.start()))[2], len(self.lines))]
            stmt_end = self.close.get(m.end() - 1, m.end()) if self.key != 'rust' else self.masked.find(';', m.end())
            if re.search(r'\.take\s*\(', self.masked[m.start():stmt_end]) or (self.key == 'js' and re.match(r'\s*[.\[]', self.masked[stmt_end + 1:hi])):
                continue
            uses = [u.start() for u in re.finditer(rf'(?<![\w$.]){var}\b', self.masked[stmt_end:hi])]
            part = {u.start() for u in re.finditer(rf'(?<![\w$.])(?:{LATE_USES[self.key].replace("{}", var)})', self.masked[stmt_end:hi])}
            dot = self.masked.rfind('.', m.start(), m.end())
            if uses and part.issuperset(uses) and not all(self._capped_store(dot, stmt_end + u + len(m.group(1))) for u in uses):
                self.report('late-limit', m.start(), f'{m.group(1)} materialized fully but only a bounded or scalar read escapes')

    def eager(self):
        spans = [(o, self.starts[s - 1], self.starts[min(e, len(self.lines))]) for o, s, e, _ in self.scopes if STARTUP_NAME_RE.match(o.split('.')[-1])]
        for owner, lo, hi in spans or [('<module>', 0, len(self.masked))]:
            top = 0 if owner == '<module>' else 1
            arms = self._arms(lo, hi, top)
            for rx in (READ_RES[self.key], EXEC_RES[self.key]):
                for m in self.found(rx, lo, hi):
                    line = self.masked.rfind('\n', 0, m.start()) + 1
                    dm = DECL_RES[self.key].match(self.masked[line:m.start()])
                    if (not dm or self._depth(lo, m.start()) != top
                            or re.search(r'=>|\|[^|\n]*\|', self.masked[line:m.start()])):  # a closure: not run here
                        continue
                    end = self.masked.find('\n', m.start())
                    if rx is EXEC_RES[self.key] and self._started(m, end) is None:
                        continue
                    uses = [u.start() for u in re.finditer(rf'(?<![\w$.]){re.escape(dm.group(1))}\b', self.clean[:hi]) if u.start() > end > 0]
                    hit = {arm for arm in arms for u in uses if arm[0] <= u < arm[1]}
                    if len(hit) == 1 and all(any(a <= u < b for a, b in arms) for u in uses):
                        self.report('eager-startup', m.start(), f'{dm.group(1)} loaded unconditionally at startup for 1 branch')

    def _depth(self, lo, pos):
        return sum(1 for a, b in self.close.items() if lo <= a < pos <= b and self.masked[a] == '{')

    def _arms(self, lo, hi, top):
        """The spans of the branches at the startup path's own level: if/else blocks, and each case of a switch or match."""
        arms = []
        for m in re.compile(r'\b(?:if|else|switch|match|select)\b').finditer(self.masked, lo, hi):
            k = self.masked.find('{', m.end(), hi)
            if k not in self.close or self._depth(lo, m.start()) != top or ';' in self.masked[m.end():k] and self.key != 'go':
                continue
            if m.group(0) in ('if', 'else'):
                arms.append((k + 1, self.close[k]))
                continue
            heads = re.compile(r'^\s*(?:case\b|default\b|[^\n{}]*=>)', re.MULTILINE).finditer(self.masked, k + 1, self.close[k])
            cuts = [h.start() for h in heads if self._depth(k, h.end()) == 1]
            arms.extend(zip(cuts, cuts[1:] + [self.close[k]]))
        return sorted(set(arms))


def scan_brace(sf, clean, masked, enums, indexes, emit):
    """Run every detector over one JavaScript/TypeScript, Go or Rust file."""
    code = _Brace(sf, clean, masked, enums, indexes, emit)
    code.lookups()
    code.copies()
    code.queries()
    code.reads()
    code.spawns()
    code.late()
    code.eager()
