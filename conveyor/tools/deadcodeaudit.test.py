# SPDX-License-Identifier: Apache-2.0
"""Tests for conveyor/tools/deadcodeaudit.py and deadcodeaudit_scan.py.

Run with: python3 conveyor/tools/deadcodeaudit.test.py
"""
import json
import os
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
if HERE not in sys.path:
    sys.path.insert(0, HERE)
import auditcommon
import deadcodeaudit as da
import deadcodeaudit_scan as scan

GIT_ENV = {
    **os.environ,
    'GIT_AUTHOR_NAME': 'Test',
    'GIT_AUTHOR_EMAIL': 'test@example.com',
    'GIT_COMMITTER_NAME': 'Test',
    'GIT_COMMITTER_EMAIL': 'test@example.com',
    'GIT_OPTIONAL_LOCKS': '0',
    'LC_ALL': 'C',
}


def git(repo, *args):
    r = subprocess.run(['git', '-C', repo, *args], capture_output=True, env=GIT_ENV, check=False)
    if r.returncode != 0:
        raise AssertionError(f'git {" ".join(args)} failed: {r.stderr.decode("utf-8", "replace")}')
    return r.stdout.decode('utf-8', 'replace').strip()


def init_repo(root):
    os.makedirs(root, exist_ok=True)
    git(root, 'init', '-q')
    git(root, 'config', 'core.autocrlf', 'false')


def write_files(root, mapping):
    for rel, content in mapping.items():
        full = os.path.join(root, rel)
        os.makedirs(os.path.dirname(full), exist_ok=True)
        with open(full, 'w', encoding='utf-8') as fh:
            fh.write(content)


def commit_all(root, msg='commit'):
    git(root, 'add', '-A')
    git(root, 'commit', '-q', '--allow-empty', '-m', msg)
    return git(root, 'rev-parse', 'HEAD')


def make_repo_and_scan(mapping, project='demo', area=None):
    with tempfile.TemporaryDirectory() as repo:
        init_repo(repo)
        write_files(repo, mapping)
        sha = commit_all(repo)
        corpus, _ = auditcommon.load_corpus(repo, sha)
        return scan.scan(corpus, project, area=area)


def by_key(result):
    return {(c['detector'], c['path'], c['symbol']): c for c in result['candidates']}


class DeadCodeDetectorTests(unittest.TestCase):
    # Bug it catches: Python detector missing test-only functions/classes, unreferenced functions/classes/constants,
    # or orphan modules, or letting a recursive self-call hide an unreferenced function.
    def test_python_all_three_detectors_and_self_recursion(self):
        res = make_repo_and_scan({
            'pkg/mixed.py': (
                'DEAD_LIMIT = 42\n'
                'def live_fn():\n'
                '    return 1\n'
                'def test_only_fn():\n'
                '    return 2\n'
                'class TestOnlyCls:\n'
                '    pass\n'
                'def unused_rec(n):\n'
                '    return unused_rec(n - 1) if n > 0 else 0\n'
            ),
            'pkg/models.py': (
                'class LiveCls:\n'
                '    pass\n'
                'class UnusedCls:\n'
                '    pass\n'
            ),
            'pkg/orphan.py': (
                'def orphan_helper():\n'
                '    return 99\n'
            ),
            'pkg/app.py': (
                'from pkg.mixed import live_fn\n'
                'from pkg.models import LiveCls\n'
                'if __name__ == "__main__":\n'
                '    live_fn(); LiveCls()\n'
            ),
            'tests/test_mixed.py': (
                'from pkg.mixed import test_only_fn, TestOnlyCls\n'
                'def test_it():\n'
                '    assert test_only_fn() == 2\n'
                '    assert TestOnlyCls()\n'
            ),
        })
        found = by_key(res)
        self.assertIn(('test-only-symbol', 'pkg/mixed.py', 'test_only_fn'), found)
        self.assertIn(('test-only-symbol', 'pkg/mixed.py', 'TestOnlyCls'), found)
        self.assertIn(('unreferenced-symbol', 'pkg/mixed.py', 'DEAD_LIMIT'), found)
        self.assertIn(('unreferenced-symbol', 'pkg/mixed.py', 'unused_rec'), found)
        self.assertIn(('unreferenced-symbol', 'pkg/models.py', 'UnusedCls'), found)
        self.assertIn(('orphan-module', 'pkg/orphan.py', '<module>'), found)
        # Orphan module must absorb its inner symbol instead of emitting it separately.
        self.assertNotIn(('unreferenced-symbol', 'pkg/orphan.py', 'orphan_helper'), found)
        self.assertNotIn(('unreferenced-symbol', 'pkg/mixed.py', 'live_fn'), found)
        self.assertEqual(found[('test-only-symbol', 'pkg/mixed.py', 'test_only_fn')]['priority'], 'P2')
        self.assertEqual(found[('unreferenced-symbol', 'pkg/mixed.py', 'DEAD_LIMIT')]['priority'], 'P3')
        self.assertEqual(found[('orphan-module', 'pkg/orphan.py', '<module>')]['priority'], 'P3')

    # Bug it catches: JS/TS detector failing on functions/arrows/classes/constants/orphans,
    # or flagging export default as dead.
    def test_jsts_all_three_detectors(self):
        res = make_repo_and_scan({
            'src/util.ts': (
                'export const UNUSED_TIMEOUT = 5000;\n'
                'export function liveUtil() { return 1; }\n'
                'export function testOnlyUtil() { return 2; }\n'
                'export const unusedArrow = (x: number) => { return x + 1; };\n'
                'export class UnusedBox { value = 1; }\n'
            ),
            'src/orphan.js': (
                'export function neverCalled() {\n'
                '  return "gone";\n'
                '}\n'
            ),
            'src/app.ts': (
                'import { liveUtil } from "./util";\n'
                'export default function App() { return liveUtil(); }\n'
            ),
            'tests/util.test.ts': (
                'import { testOnlyUtil } from "../src/util";\n'
                'test("u", () => { expect(testOnlyUtil()).toBe(2); });\n'
            ),
        })
        found = by_key(res)
        self.assertIn(('test-only-symbol', 'src/util.ts', 'testOnlyUtil'), found)
        self.assertIn(('unreferenced-symbol', 'src/util.ts', 'UNUSED_TIMEOUT'), found)
        self.assertIn(('unreferenced-symbol', 'src/util.ts', 'unusedArrow'), found)
        self.assertIn(('unreferenced-symbol', 'src/util.ts', 'UnusedBox'), found)
        self.assertIn(('orphan-module', 'src/orphan.js', '<module>'), found)
        self.assertNotIn(('unreferenced-symbol', 'src/orphan.js', 'neverCalled'), found)
        self.assertNotIn(('unreferenced-symbol', 'src/app.ts', 'App'), found)
        self.assertNotIn(('orphan-module', 'src/app.ts', '<module>'), found)

    # Bug it catches: Shell detector failing to detect test-only/unreferenced functions, constants,
    # or orphan scripts, or flagging sourced/shebang entry scripts as orphans.
    def test_shell_all_three_detectors_and_shebang(self):
        res = make_repo_and_scan({
            'lib/helpers.sh': (
                'UNUSED_FLAG="off"\n'
                'live_sh() {\n'
                '  echo ok\n'
                '}\n'
                'test_only_sh() {\n'
                '  echo t\n'
                '}\n'
                'dead_sh() {\n'
                '  echo d\n'
                '}\n'
            ),
            'lib/orphan.sh': (
                'orphan_sh_fn() {\n'
                '  echo bye\n'
                '}\n'
            ),
            'bin/cli.sh': (
                '#!/usr/bin/env bash\n'
                'source "${ROOT}/lib/helpers.sh"\n'
                'live_sh\n'
            ),
            'tests/helpers.test.sh': (
                'source "lib/helpers.sh"\n'
                'test_only_sh\n'
            ),
        })
        found = by_key(res)
        self.assertIn(('test-only-symbol', 'lib/helpers.sh', 'test_only_sh'), found)
        self.assertIn(('unreferenced-symbol', 'lib/helpers.sh', 'dead_sh'), found)
        self.assertIn(('unreferenced-symbol', 'lib/helpers.sh', 'UNUSED_FLAG'), found)
        self.assertIn(('orphan-module', 'lib/orphan.sh', '<module>'), found)
        self.assertNotIn(('unreferenced-symbol', 'lib/orphan.sh', 'orphan_sh_fn'), found)
        self.assertNotIn(('orphan-module', 'bin/cli.sh', '<module>'), found)
        self.assertNotIn(('unreferenced-symbol', 'lib/helpers.sh', 'live_sh'), found)

    # Bug it catches: Go detector flagging receiver methods or exported public API symbols outside
    # internal/cmd, or missing unexported/internal dead functions, structs, constants, and orphan files.
    def test_go_detectors_and_public_export_exemption(self):
        res = make_repo_and_scan({
            'pkg/pub/api.go': (
                'package pub\n'
                'func PublicExport() int { return 1 }\n'
                'type PublicType struct{}\n'
                'func (p *PublicType) ReceiverMethod() int { return 2 }\n'
            ),
            'internal/work/work.go': (
                'package work\n'
                'const DEAD_RETRIES = 3\n'
                'func liveWork() int { return 1 }\n'
                'func testOnlyWork() int { return 2 }\n'
                'func deadWork() int { return 3 }\n'
                'type DeadStruct struct{}\n'
            ),
            'internal/orphan/orphan.go': (
                'package orphan\n'
                'func unusedOrphan() int { return 0 }\n'
            ),
            'cmd/app/main.go': (
                'package main\n'
                'import "example.com/demo/internal/work"\n'
                'func main() { work.liveWork() }\n'
            ),
            'internal/work/work_test.go': (
                'package work\n'
                'func TestWork(t *testing.T) { _ = testOnlyWork() }\n'
            ),
        })
        found = by_key(res)
        # Exported symbols outside internal/ and cmd/ must be exempt.
        self.assertNotIn(('unreferenced-symbol', 'pkg/pub/api.go', 'PublicExport'), found)
        self.assertNotIn(('unreferenced-symbol', 'pkg/pub/api.go', 'PublicType'), found)
        self.assertNotIn(('orphan-module', 'pkg/pub/api.go', '<module>'), found)
        # Receiver methods are excluded from v1.
        self.assertNotIn(('unreferenced-symbol', 'pkg/pub/api.go', 'ReceiverMethod'), found)
        # Internal symbols and orphan file are detected.
        self.assertIn(('test-only-symbol', 'internal/work/work.go', 'testOnlyWork'), found)
        self.assertIn(('unreferenced-symbol', 'internal/work/work.go', 'deadWork'), found)
        self.assertIn(('unreferenced-symbol', 'internal/work/work.go', 'DEAD_RETRIES'), found)
        self.assertIn(('unreferenced-symbol', 'internal/work/work.go', 'DeadStruct'), found)
        self.assertIn(('orphan-module', 'internal/orphan/orphan.go', '<module>'), found)
        self.assertNotIn(('unreferenced-symbol', 'internal/orphan/orphan.go', 'unusedOrphan'), found)
        self.assertNotIn(('orphan-module', 'cmd/app/main.go', '<module>'), found)

    # Bug it catches: failing to collapse a 100%-dead test-only shim file into a single <module> candidate
    # with top test callers.
    def test_test_only_module_collapse(self):
        res = make_repo_and_scan({
            'src/shim.py': (
                'def shim_alpha():\n'
                '    return "a"\n'
                'def shim_beta():\n'
                '    return "b"\n'
            ),
            'tests/test_shim.py': (
                'from src.shim import shim_alpha, shim_beta\n'
                'def test_shim():\n'
                '    assert shim_alpha() == "a"\n'
                '    assert shim_beta() == "b"\n'
            ),
        })
        found = by_key(res)
        self.assertEqual(list(found.keys()), [('test-only-symbol', 'src/shim.py', '<module>')])
        item = found[('test-only-symbol', 'src/shim.py', '<module>')]
        self.assertEqual(item['kind'], 'File')
        self.assertEqual(item['condition'], 'Test-only')
        self.assertEqual(item['priority'], 'P2')
        self.assertGreaterEqual(len(item['callers']), 1)
        self.assertEqual(item['callers'][0]['path'], 'tests/test_shim.py')

    # Bug it catches: filtering the reference index by --area instead of only candidate definitions,
    # causing cross-area live callers to disappear and producing false dead-code findings.
    def test_area_filters_candidates_while_retaining_cross_area_refs(self):
        res = make_repo_and_scan({
            'area_a/mod.py': (
                'def used_by_b():\n'
                '    return 1\n'
                'def dead_in_a():\n'
                '    return 2\n'
            ),
            'area_b/consumer.py': (
                'from area_a.mod import used_by_b\n'
                'def dead_in_b():\n'
                '    return used_by_b()\n'
            ),
        }, area='area_a')
        found = by_key(res)
        self.assertNotIn(('unreferenced-symbol', 'area_a/mod.py', 'used_by_b'), found)
        self.assertNotIn(('orphan-module', 'area_a/mod.py', '<module>'), found)
        self.assertIn(('unreferenced-symbol', 'area_a/mod.py', 'dead_in_a'), found)
        # Candidate from area_b must be filtered out.
        self.assertFalse(any(p.startswith('area_b/') for _, p, _ in found))

    # Bug it catches: false positives on hook-invoked scripts, documented CLIs, config-referenced symbols,
    # string literals, dynamic dispatch prefixes, vars()/globals(), examples/bench/integration callers,
    # decorators, dunders, __all__, or package.json entry points.
    def test_protective_config_docs_strings_dynamic_and_entries(self):
        res = make_repo_and_scan({
            'hooks/hook_target.sh': 'run_hook() { echo hi; }\n',
            'hooks/hooks.json': '{"command": "hooks/hook_target.sh"}\n',
            'scripts/doc_cli.sh': 'cli_entry() { echo cli; }\n',
            'docs/cli.md': 'Run `scripts/doc_cli.sh` to inspect.\n',
            'README.md': 'Manual helper: `scripts/readme_tool.py`.\n',
            'scripts/readme_tool.py': 'def run_manual(): return 1\n',
            'scripts/ci_task.sh': 'ci_fn() { echo ci; }\n',
            '.github/workflows/ci.yml': 'run: bash scripts/ci_task.sh\n',
            'scripts/mk_task.sh': 'mk_fn() { echo mk; }\n',
            'Makefile': 'all:\n\tbash scripts/mk_task.sh\n',
            'scripts/dock_task.sh': 'dock_fn() { echo dock; }\n',
            'Dockerfile': 'COPY scripts/dock_task.sh /app/\n',
            'src/parts.js': 'export function dynamicPart() { return 1; }\n',
            'src/loader.js': (
                'DASH_APP.part("dynamicPart");\n'
                'const fnName = `cmd_${kind}`;\n'
                'export default fnName;\n'
            ),
            'src/cmd_run.js': 'export function cmd_start() { return 1; }\n',
            'src/dyn_py.py': (
                'def do_alpha(): return 1\n'
                'def do_beta(): return 2\n'
                'def exact_attr(): return 3\n'
                'def unref_in_dyn(): return 5\n'
                'def _dispatch(obj, kind):\n'
                '    getattr(obj, f"do_{kind}")\n'
                '    return getattr(obj, "exact_attr")\n'
                'def __special__(): return 6\n'
                '__all__ = ["exported_name"]\n'
                'def exported_name(): return 7\n'
            ),
            'src/globals_py.py': (
                'def global_target(): return 4\n'
                'def global_other(): return 8\n'
                'def _dispatch_globals():\n'
                '    return globals()["global_target"]\n'
            ),
            'src/decorated.py': (
                'def route(fn): return fn\n'
                '@route\n'
                'def handle_req(): return "ok"\n'
            ),
            'src/vars_mod.py': 'def hidden_via_vars(): return 1\n',
            'src/vars_caller.py': (
                'import src.vars_mod as vm\n'
                'def lookup(): return vars(vm)\n'
            ),
            'src/live_from_nonprod.py': (
                'def used_by_example(): return 1\n'
                'def used_by_bench(): return 2\n'
                'def used_by_integration(): return 3\n'
            ),
            'examples/demo.py': 'from src.live_from_nonprod import used_by_example\nused_by_example()\n',
            'bench/perf.py': 'from src.live_from_nonprod import used_by_bench\nused_by_bench()\n',
            'integration/flow.py': 'from src.live_from_nonprod import used_by_integration\nused_by_integration()\n',
            'package.json': json.dumps({
                'main': './src/pkg_main.js',
                'bin': {'tool': './src/pkg_bin.js'},
                'exports': {'.': {'import': './src/pkg_exp.js'}},
            }),
            'src/pkg_main.js': 'export function mainEntry() {}\n',
            'src/pkg_bin.js': 'export function binEntry() {}\n',
            'src/pkg_exp.js': 'export function expEntry() {}\n',
            'src/entry_wrap.py': (
                'from src.dyn_py import _dispatch\n'
                'from src.globals_py import _dispatch_globals\n'
                'if __name__ == "__main__":\n'
                '    _dispatch(None, "alpha")\n'
                '    _dispatch_globals()\n'
            ),
        })
        found = by_key(res)
        protected_paths = [
            'hooks/hook_target.sh', 'scripts/doc_cli.sh', 'scripts/readme_tool.py',
            'scripts/ci_task.sh', 'scripts/mk_task.sh', 'scripts/dock_task.sh',
            'src/pkg_main.js', 'src/pkg_bin.js', 'src/pkg_exp.js',
        ]
        for path in protected_paths:
            self.assertNotIn(('orphan-module', path, '<module>'), found, f'{path} should be protected')
        for sym in ('do_alpha', 'do_beta', 'exact_attr', '__special__', 'exported_name'):
            self.assertNotIn(('unreferenced-symbol', 'src/dyn_py.py', sym), found, f'{sym} should be protected')
        # Canary: src/dyn_py.py must NOT be skipped via protected_files (globals() lives in src/globals_py.py).
        self.assertIn(('unreferenced-symbol', 'src/dyn_py.py', 'unref_in_dyn'), found)
        self.assertNotIn(('unreferenced-symbol', 'src/globals_py.py', 'global_target'), found)
        self.assertNotIn(('unreferenced-symbol', 'src/globals_py.py', 'global_other'), found)
        self.assertNotIn(('unreferenced-symbol', 'src/decorated.py', 'handle_req'), found)
        self.assertNotIn(('unreferenced-symbol', 'src/parts.js', 'dynamicPart'), found)
        self.assertNotIn(('unreferenced-symbol', 'src/cmd_run.js', 'cmd_start'), found)
        self.assertNotIn(('orphan-module', 'src/vars_mod.py', '<module>'), found)
        self.assertNotIn(('unreferenced-symbol', 'src/vars_mod.py', 'hidden_via_vars'), found)
        for sym in ('used_by_example', 'used_by_bench', 'used_by_integration'):
            self.assertNotIn(('test-only-symbol', 'src/live_from_nonprod.py', sym), found)
            self.assertNotIn(('unreferenced-symbol', 'src/live_from_nonprod.py', sym), found)

    # Bug it catches: Python colliding symbol names failing to resolve via imports, or non-Python
    # ambiguous symbol collisions falsely accusing the wrong file.
    def test_python_import_resolution_and_non_python_collision_suppression(self):
        res = make_repo_and_scan({
            'py_a/helpers.py': 'def fmt(): return "a"\ndef live_a(): return 1\n',
            'py_b/helpers.py': 'def fmt(): return "b"\ndef live_b(): return 2\n',
            'py_app.py': (
                'from py_a.helpers import fmt, live_a\n'
                'from py_b.helpers import live_b\n'
                'if __name__ == "__main__":\n'
                '    fmt(); live_a(); live_b()\n'
            ),
            'tests/test_py_b.py': (
                'from py_b.helpers import fmt\n'
                'def test_b(): assert fmt() == "b"\n'
            ),
            'js/a.js': 'export function sharedName() { return 1; }\nexport function keepA() { return 1; }\n',
            'js/b.js': 'export function sharedName() { return 2; }\nexport function keepB() { return 2; }\n',
            'js/app.js': (
                'import { keepA } from "./a.js";\n'
                'import { keepB } from "./b.js";\n'
                'export default function run() { return keepA() + keepB(); }\n'
            ),
            'tests/js.test.js': 'import { sharedName } from "../js/b.js"; sharedName();\n',
        })
        found = by_key(res)
        # Python resolves imports cleanly: py_a:fmt is live, py_b:fmt is test-only.
        self.assertNotIn(('test-only-symbol', 'py_a/helpers.py', 'fmt'), found)
        self.assertIn(('test-only-symbol', 'py_b/helpers.py', 'fmt'), found)
        # JS collision is suppressed rather than accusing js/a.js or js/b.js.
        self.assertNotIn(('unreferenced-symbol', 'js/a.js', 'sharedName'), found)
        self.assertNotIn(('test-only-symbol', 'js/a.js', 'sharedName'), found)
        self.assertNotIn(('test-only-symbol', 'js/b.js', 'sharedName'), found)

    # Bug it catches: PATH_TOKEN_RE and _scan_shell_refs missing relative (./, ../), dot-directory (.claude/),
    # and parameter-expansion-prefixed (${VAR}/, ${BASH_SOURCE[0]%/*}/) paths, causing false orphan-module findings.
    def test_relative_dotdir_and_param_expansion_paths(self):
        res = make_repo_and_scan({
            'hooks/index.tsx': 'export const hookView = 1;\n',
            '.claude/hooks/board-open.sh': 'open_board() { echo open; }\n',
            'hooks/ast-grep.sh': 'run_ast() { echo ast; }\n',
            'hooks/hooks.json': json.dumps({
                'modules': ['./index.tsx'],
                'hooks': [
                    {'command': '.claude/hooks/board-open.sh'},
                    {'command': 'bash "${CLAUDE_PLUGIN_ROOT}"/hooks/ast-grep.sh'},
                ],
            }),
            'conveyor/lib/issueform.sh': 'form_helper() { echo form; }\n',
            'conveyor/lib/rel_sibling.sh': 'rel_helper() { echo rel; }\n',
            'conveyor/lib/codeaudit.sh': (
                '#!/usr/bin/env bash\n'
                '. "${BASH_SOURCE[0]%/*}/issueform.sh"\n'
                'source "../lib/rel_sibling.sh"\n'
            ),
        })
        found = by_key(res)
        for path in (
            'hooks/index.tsx',
            '.claude/hooks/board-open.sh',
            'hooks/ast-grep.sh',
            'conveyor/lib/issueform.sh',
            'conveyor/lib/rel_sibling.sh',
        ):
            self.assertNotIn(('orphan-module', path, '<module>'), found, f'{path} should be protected')

    # Bug it catches: _scan_py_file_refs slicing parts[:-1]/parts[-1] instead of parts[1:]/parts[0],
    # dropping live calls made through dotted Python module attribute access (import pkg.mod; pkg.mod.fn()).
    def test_python_dotted_module_attribute_access(self):
        res = make_repo_and_scan({
            'pkg/mod.py': 'def live_fn(): return 1\ndef unused_fn(): return 2\n',
            'pkg/app.py': (
                'import pkg.mod\n'
                'if __name__ == "__main__":\n'
                '    pkg.mod.live_fn()\n'
            ),
        })
        found = by_key(res)
        self.assertNotIn(('unreferenced-symbol', 'pkg/mod.py', 'live_fn'), found)
        self.assertIn(('unreferenced-symbol', 'pkg/mod.py', 'unused_fn'), found)

    # Bug it catches: GO_IMPORT_SINGLE_RE and GO_IMPORT_BLOCK_RE missing re.MULTILINE, causing Go imports
    # after the package line to be ignored and imported Go files to be reported as orphan-module.
    def test_go_multiline_imports_protect_imported_files(self):
        res = make_repo_and_scan({
            'internal/side/side.go': 'package side\nfunc sideHelper() {}\n',
            'internal/work/methods.go': 'package work\nfunc (w *Worker) Run() {}\n',
            'cmd/app/main.go': (
                'package main\n'
                'import _ "example.com/demo/internal/side"\n'
                'import (\n'
                '    _ "example.com/demo/internal/work"\n'
                ')\n'
                'func main() {}\n'
            ),
        })
        found = by_key(res)
        self.assertNotIn(('orphan-module', 'internal/side/side.go', '<module>'), found)
        self.assertNotIn(('orphan-module', 'internal/work/methods.go', '<module>'), found)

    # Bug it catches: JS_ANON_DEFAULT_RE failing to exempt expression default exports
    # such as arrow functions and object literals from orphan-module.
    def test_js_expression_default_exports_are_exempt(self):
        res = make_repo_and_scan({
            'src/arrow_default.js': 'export default () => 42;\n',
            'src/obj_default.ts': 'export default { port: 3000 };\n',
        })
        found = by_key(res)
        self.assertNotIn(('orphan-module', 'src/arrow_default.js', '<module>'), found)
        self.assertNotIn(('orphan-module', 'src/obj_default.ts', '<module>'), found)

    # Bug it catches: nondeterministic IDs, broken quotas (PER_FILE=4, PER_DETECTOR=24),
    # or fingerprints ignoring body/caller changes.
    def test_quotas_stable_ids_and_fingerprints(self):
        mapping = {}
        for i in range(8):
            body = ''.join(f'def dead_{i}_{j}(): return {j}\n' for j in range(6))
            mapping[f'src/m{i}.py'] = body
        mapping['src/entry.py'] = (
            ''.join(f'from src.m{i} import dead_{i}_0\n' for i in range(8))
            + 'if __name__ == "__main__":\n    pass\n'
        )
        res = make_repo_and_scan(mapping, project='proj-a')
        self.assertEqual(len(res['candidates']), scan.PER_DETECTOR)
        self.assertEqual(sum(c['path'] == 'src/m0.py' for c in res['candidates']), scan.PER_FILE)
        for c in res['candidates']:
            self.assertRegex(c['id'], r'^(test-only-symbol|unreferenced-symbol|orphan-module):[0-9a-f]{16}$')
            self.assertRegex(c['evidenceFingerprint'], r'^[0-9a-f]{64}$')
        res_other = make_repo_and_scan(mapping, project='proj-b')
        self.assertNotEqual(res['candidates'][0]['id'], res_other['candidates'][0]['id'])

        # Fingerprint must change when a test caller changes even if the body stays identical.
        base = {
            'src/m.py': 'def live(): return 1\ndef only_t(): return 2\n',
            'src/app.py': 'from src.m import live\nif __name__ == "__main__": live()\n',
            'tests/test_m.py': 'from src.m import only_t\ndef test_one(): assert only_t() == 2\n',
        }
        c1 = by_key(make_repo_and_scan(base))[('test-only-symbol', 'src/m.py', 'only_t')]
        updated = dict(base)
        updated['tests/test_m.py'] = (
            'from src.m import only_t\n'
            'def test_one(): assert only_t() == 2\n'
            'def test_two(): assert only_t() != 9\n'
        )
        c2 = by_key(make_repo_and_scan(updated))[('test-only-symbol', 'src/m.py', 'only_t')]
        self.assertEqual(c1['id'], c2['id'])
        self.assertNotEqual(c1['evidenceFingerprint'], c2['evidenceFingerprint'])


class DeadCodeGateAndVerifyTests(unittest.TestCase):
    # Bug it catches: AuditSpec accepting invalid fields or allowing test-only-symbol findings
    # without CALLER evidence, or rejecting valid unreferenced-symbol/orphan-module findings without CALLER.
    def test_audit_spec_and_caller_requirement(self):
        with tempfile.TemporaryDirectory() as repo:
            init_repo(repo)
            write_files(repo, {
                'src/m.py': (
                    'def live():\n    return 1\n'
                    'def only_test():\n    return 2\n'
                    'def unused():\n    return 3\n'
                ),
                'src/orphan.py': 'def gone():\n    return 4\n',
                'src/app.py': 'from src.m import live\nif __name__ == "__main__":\n    live()\n',
                'tests/test_m.py': 'from src.m import only_test\ndef test_t():\n    assert only_test() == 2\n',
            })
            sha = commit_all(repo)
            meta, cands = da.scan_candidates(repo, sha, 'demo', None, None, None)
            dossier = os.path.join(repo, 'dossier.json')
            write_files(repo, {'dossier.json': json.dumps({**meta, 'candidates': cands})})
            cmap = {(c['detector'], c['path'], c['symbol']): c for c in cands}
            to_item = cmap[('test-only-symbol', 'src/m.py', 'only_test')]
            ur_item = cmap[('unreferenced-symbol', 'src/m.py', 'unused')]
            or_item = cmap[('orphan-module', 'src/orphan.py', '<module>')]

            # 1. Valid test-only-symbol WITH CALLER + valid unreferenced-symbol WITHOUT CALLER + orphan WITHOUT CALLER.
            good_text = os.path.join(repo, 'good.txt')
            write_files(repo, {'good.txt': (
                f'FINDING: {to_item["id"]}\n'
                'KIND: Function\n'
                'CONDITION: Test-only\n'
                'FIX: DELETE-WITH-TESTS\n'
                'SUMMARY: only_test is called only by tests/test_m.py\n'
                'CHECKED: searched all tracked files and configs\n'
                f'SITE: src/m.py:{to_item["line"]}-{to_item["endLine"]} | only_test\n'
                'SITE QUOTE:\n'
                f'{to_item["evidence"]}\n'
                'END QUOTE\n'
                f'CALLER: tests/test_m.py:1-1 | <module>\n'
                'CALLER QUOTE:\n'
                'from src.m import only_test\n'
                'END QUOTE\n'
                'END FINDING\n'
                f'CARD: Delete test-only only_test\nFOR: {to_item["id"]}\n## Cause\nTest only.\n## Design\nDelete.\n## Done when\n- Deleted\nEND CARD\n\n'
                f'FINDING: {ur_item["id"]}\n'
                'KIND: Function\n'
                'CONDITION: Unreferenced\n'
                'FIX: DELETE\n'
                'SUMMARY: unused has zero references\n'
                'CHECKED: searched all tracked files\n'
                f'SITE: src/m.py:{ur_item["line"]}-{ur_item["endLine"]} | unused\n'
                'SITE QUOTE:\n'
                f'{ur_item["evidence"]}\n'
                'END QUOTE\n'
                'END FINDING\n'
                f'CARD: Delete unused\nFOR: {ur_item["id"]}\n## Cause\nUnused.\n## Design\nDelete.\n## Done when\n- Deleted\nEND CARD\n\n'
                f'FINDING: {or_item["id"]}\n'
                'KIND: File\n'
                'CONDITION: Unreferenced\n'
                'FIX: DELETE\n'
                'SUMMARY: orphan.py has no imports or mentions\n'
                'CHECKED: searched all tracked files\n'
                'SITE: src/orphan.py:1-2 | <module>\n'
                'SITE QUOTE:\n'
                'def gone():\n    return 4\n'
                'END QUOTE\n'
                'END FINDING\n'
                f'CARD: Delete orphan.py\nFOR: {or_item["id"]}\n## Cause\nOrphan.\n## Design\nDelete.\n## Done when\n- Deleted\nEND CARD\n'
            )})
            good_out = json.loads(da.check_judge_output(repo, sha, dossier, good_text))
            self.assertEqual(len(good_out['findings']), 3, good_out['skipped'])
            self.assertEqual(len(good_out['cards']), 3)

            # 2. test-only-symbol WITHOUT CALLER must be rejected.
            bad_text = os.path.join(repo, 'bad.txt')
            write_files(repo, {'bad.txt': (
                f'FINDING: {to_item["id"]}\n'
                'KIND: Function\n'
                'CONDITION: Test-only\n'
                'FIX: MOVE-TO-TESTS\n'
                'SUMMARY: missing caller\n'
                'CHECKED: checked repo\n'
                f'SITE: src/m.py:{to_item["line"]}-{to_item["endLine"]} | only_test\n'
                'SITE QUOTE:\n'
                f'{to_item["evidence"]}\n'
                'END QUOTE\n'
                'END FINDING\n'
                f'CARD: Missing caller\nFOR: {to_item["id"]}\n## Cause\nTest only.\n## Design\nMove.\n## Done when\n- Moved\nEND CARD\n'
            )})
            bad_out = json.loads(da.check_judge_output(repo, sha, dossier, bad_text))
            self.assertEqual(bad_out['findings'], [])
            self.assertTrue(any('CALLER is required' in s['why'] for s in bad_out['skipped']), bad_out['skipped'])

            # 3. Invalid FIX / KIND / CONDITION must be rejected.
            inv_text = os.path.join(repo, 'inv.txt')
            write_files(repo, {'inv.txt': (
                f'FINDING: {ur_item["id"]}\n'
                'KIND: Method\n'
                'CONDITION: Stale\n'
                'FIX: CONSOLIDATE\n'
                'SUMMARY: bad enum\n'
                'CHECKED: checked\n'
                f'SITE: src/m.py:{ur_item["line"]}-{ur_item["endLine"]} | unused\n'
                'SITE QUOTE:\n'
                f'{ur_item["evidence"]}\n'
                'END QUOTE\n'
                'END FINDING\n'
            )})
            inv_out = json.loads(da.check_judge_output(repo, sha, dossier, inv_text))
            self.assertEqual(inv_out['findings'], [])
            self.assertTrue(inv_out['skipped'])

    # Bug it catches: verify_finding failing to bypass quotas, misreporting Verified/Still present/Could not verify
    # on deletion, new live reference, move, or lingering test reference.
    def test_verify_finding_deletion_aware_and_unbounded(self):
        with tempfile.TemporaryDirectory() as repo:
            init_repo(repo)
            # Create > PER_DETECTOR unreferenced functions so the target sits past quota.
            extra = {f'src/extra_{i:02d}.py': f'def extra_{i:02d}(): return {i}\n' for i in range(30)}
            write_files(repo, {
                **extra,
                'src/target.py': (
                    'def live(): return 1\n'
                    'def zombie_fn(): return 2\n'
                    'def unused_fn(): return 3\n'
                ),
                'src/orphan_mod.py': 'def alone(): return 4\n',
                'src/app.py': 'from src.target import live\nif __name__ == "__main__": live()\n',
                'tests/test_target.py': 'from src.target import zombie_fn\ndef test_z(): assert zombie_fn() == 2\n',
            })
            sha1 = commit_all(repo, 'initial')
            corpus, _ = auditcommon.load_corpus(repo, sha1)
            full = scan.scan(corpus, 'demo', unbounded=True)
            cmap = {(c['detector'], c['path'], c['symbol']): c for c in full['candidates']}
            zombie_id = cmap[('test-only-symbol', 'src/target.py', 'zombie_fn')]['id']
            unused_id = cmap[('unreferenced-symbol', 'src/target.py', 'unused_fn')]['id']
            orphan_id = cmap[('orphan-module', 'src/orphan_mod.py', '<module>')]['id']
            last_extra_id = cmap[('orphan-module', 'src/extra_29.py', '<module>')]['id']

            def verify(sha, pid, spath, ssym):
                return json.loads(da.verify_finding(repo, sha, 'demo', pid, spath, '', None, ssym, ''))

            # Still present (including item past PER_DETECTOR quota).
            self.assertEqual(verify(sha1, zombie_id, 'src/target.py', 'zombie_fn')['status'], 'Still present')
            self.assertEqual(verify(sha1, unused_id, 'src/target.py', 'unused_fn')['status'], 'Still present')
            self.assertEqual(verify(sha1, orphan_id, 'src/orphan_mod.py', '<module>')['status'], 'Still present')
            self.assertEqual(verify(sha1, last_extra_id, 'src/extra_29.py', '<module>')['status'], 'Still present')

            # Delete zombie_fn from src/target.py while test still names it -> Could not verify.
            write_files(repo, {'src/target.py': 'def live(): return 1\ndef unused_fn(): return 3\n'})
            sha2 = commit_all(repo, 'del-zombie-only')
            self.assertEqual(verify(sha2, zombie_id, 'src/target.py', 'zombie_fn')['status'], 'Could not verify')

            # Now remove test reference to zombie_fn -> Verified.
            write_files(repo, {'tests/test_target.py': 'def test_ok(): assert True\n'})
            sha3 = commit_all(repo, 'clean-zombie-test')
            self.assertEqual(verify(sha3, zombie_id, 'src/target.py', 'zombie_fn')['status'], 'Verified')

            # Add a new live reference to unused_fn -> Verified.
            write_files(repo, {
                'src/app.py': 'from src.target import live, unused_fn\nif __name__ == "__main__": live(); unused_fn()\n'
            })
            sha4 = commit_all(repo, 'live-ref-unused')
            self.assertEqual(verify(sha4, unused_id, 'src/target.py', 'unused_fn')['status'], 'Verified')

            # Move orphan_mod.py to lib/orphan_mod.py -> Could not verify.
            os.makedirs(os.path.join(repo, 'lib'), exist_ok=True)
            os.rename(os.path.join(repo, 'src/orphan_mod.py'), os.path.join(repo, 'lib/orphan_mod.py'))
            sha5 = commit_all(repo, 'move-orphan')
            self.assertEqual(verify(sha5, orphan_id, 'src/orphan_mod.py', '<module>')['status'], 'Could not verify')

            # Delete moved file cleanly -> Verified.
            os.remove(os.path.join(repo, 'lib/orphan_mod.py'))
            sha6 = commit_all(repo, 'delete-orphan')
            self.assertEqual(verify(sha6, orphan_id, 'src/orphan_mod.py', '<module>')['status'], 'Verified')

    # Bug it catches: adding only a test ref to an unreferenced-symbol falsely verifying it, or failing to
    # report Could not verify when a deleted collapsed test-only module is still named by a test, or broken CLI wiring.
    def test_verify_test_only_collapse_unreferenced_to_test_and_cli_smoke(self):
        with tempfile.TemporaryDirectory() as repo:
            init_repo(repo)
            write_files(repo, {
                'a/mod.py': 'def dead_sym(): return 1\ndef live_sym(): return 2\n',
                'a/shim.py': 'def s1(): return 1\ndef s2(): return 2\n',
                'b/main.py': 'from a.mod import live_sym\nif __name__ == "__main__": live_sym()\n',
                'tests/test_shim.py': 'from a.shim import s1, s2\ndef test_s(): assert s1() + s2() == 3\n',
            })
            sha1 = commit_all(repo, 'init')
            cli = subprocess.run(
                [sys.executable, os.path.join(HERE, 'deadcodeaudit.py'), '--repo', repo, '--sha', sha1, '--project', 'demo'],
                capture_output=True, text=True, check=True,
            )
            doc = json.loads(cli.stdout)
            cmap = {(c['detector'], c['path'], c['symbol']): c for c in doc['candidates']}
            dead_id = cmap[('unreferenced-symbol', 'a/mod.py', 'dead_sym')]['id']
            shim_id = cmap[('test-only-symbol', 'a/shim.py', '<module>')]['id']

            # Adding only a test reference to unreferenced-symbol must remain Still present.
            write_files(repo, {
                'tests/test_shim.py': (
                    'from a.shim import s1, s2\nfrom a.mod import dead_sym\n'
                    'def test_s(): assert s1() + s2() + dead_sym() == 4\n'
                ),
            })
            sha2 = commit_all(repo, 'test-ref-only')
            r = json.loads(da.verify_finding(repo, sha2, 'demo', dead_id, 'a/mod.py', '', 'a', 'dead_sym', ''))
            self.assertEqual(r['status'], 'Still present')

            # Cross-area live reference in b/ verifies dead_sym even when --area is a.
            write_files(repo, {
                'b/main.py': 'from a.mod import live_sym, dead_sym\nif __name__ == "__main__": live_sym(); dead_sym()\n',
            })
            sha3 = commit_all(repo, 'cross-area-live')
            r = json.loads(da.verify_finding(repo, sha3, 'demo', dead_id, 'a/mod.py', '', 'a', 'dead_sym', ''))
            self.assertEqual(r['status'], 'Verified')

            # Deleting shim.py while tests/test_shim.py still names it -> Could not verify.
            os.remove(os.path.join(repo, 'a/shim.py'))
            sha4 = commit_all(repo, 'del-shim')
            r = json.loads(da.verify_finding(repo, sha4, 'demo', shim_id, 'a/shim.py', '', 'a', '<module>', ''))
            self.assertEqual(r['status'], 'Could not verify')

    # Bug it catches: verify_finding falsely returning Verified when a dead finding transitions to another
    # dead state (test-only->unreferenced, symbol absorbed into orphan/<module>, collapsed test-only->orphan,
    # or orphan gaining only a test reference).
    def test_verify_dead_to_dead_transitions_stay_still_present(self):
        with tempfile.TemporaryDirectory() as repo:
            init_repo(repo)
            write_files(repo, {
                'src/m.py': 'def live(): return 1\ndef to_sym(): return 2\ndef ur_sym(): return 3\n',
                'src/shim.py': 'def s1(): return 1\ndef s2(): return 2\n',
                'src/orph.py': 'def o1(): return 1\ndef o2(): return 2\n',
                'src/app.py': 'from src.m import live\nif __name__ == "__main__": live()\n',
                'tests/test_all.py': (
                    'from src.m import to_sym\n'
                    'from src.shim import s1, s2\n'
                    'def test_all(): assert to_sym() + s1() + s2() == 5\n'
                ),
            })
            sha1 = commit_all(repo, 'init')
            corpus, _ = auditcommon.load_corpus(repo, sha1)
            cmap = {(c['detector'], c['path'], c['symbol']): c for c in scan.scan(corpus, 'demo', unbounded=True)['candidates']}
            to_id = cmap[('test-only-symbol', 'src/m.py', 'to_sym')]['id']
            ur_id = cmap[('unreferenced-symbol', 'src/m.py', 'ur_sym')]['id']
            shim_id = cmap[('test-only-symbol', 'src/shim.py', '<module>')]['id']
            orph_id = cmap[('orphan-module', 'src/orph.py', '<module>')]['id']

            def verify(sha, pid, spath, ssym):
                return json.loads(da.verify_finding(repo, sha, 'demo', pid, spath, '', None, ssym, ''))

            # Delete test of to_sym (becomes unreferenced-symbol) and shim (becomes orphan-module).
            write_files(repo, {'tests/test_all.py': 'def test_ok(): assert True\n'})
            sha2 = commit_all(repo, 'drop-tests')
            self.assertEqual(verify(sha2, to_id, 'src/m.py', 'to_sym')['status'], 'Still present')
            self.assertEqual(verify(sha2, shim_id, 'src/shim.py', '<module>')['status'], 'Still present')

            # Delete sibling live function so ur_sym and to_sym are absorbed into orphan-module.
            write_files(repo, {
                'src/m.py': 'def to_sym(): return 2\ndef ur_sym(): return 3\n',
                'src/app.py': 'if __name__ == "__main__": pass\n',
            })
            sha3 = commit_all(repo, 'absorb-into-orphan')
            self.assertEqual(verify(sha3, ur_id, 'src/m.py', 'ur_sym')['status'], 'Still present')
            self.assertEqual(verify(sha3, to_id, 'src/m.py', 'to_sym')['status'], 'Still present')

            # Add test ref to only one symbol of orphan-module (other stays unreferenced, still no live ref).
            write_files(repo, {
                'tests/test_all.py': 'from src.orph import o1\ndef test_o(): assert o1() == 1\n',
            })
            sha4 = commit_all(repo, 'test-ref-one-orphan-sym')
            self.assertEqual(verify(sha4, orph_id, 'src/orph.py', '<module>')['status'], 'Still present')

            # Add test ref to remaining symbol so orphan collapses into test-only-symbol <module>.
            write_files(repo, {
                'tests/test_all.py': 'from src.orph import o1, o2\ndef test_o(): assert o1() + o2() == 3\n',
            })
            sha5 = commit_all(repo, 'test-ref-all-orphan-syms')
            self.assertEqual(verify(sha5, orph_id, 'src/orph.py', '<module>')['status'], 'Still present')

    # Bug it catches: _scan_py_file_refs omitting ast.Attribute.attr and ast.ImportFrom alias names from
    # test_idents, causing verify_finding to return Verified while a Python test still names a deleted symbol.
    def test_verify_python_test_attr_and_importfrom_block_verification(self):
        with tempfile.TemporaryDirectory() as repo:
            init_repo(repo)
            write_files(repo, {
                'pkg/mod.py': 'def live(): return 1\ndef attr_z(): return 2\ndef imp_z(): return 3\n',
                'pkg/app.py': 'from pkg.mod import live\nif __name__ == "__main__": live()\n',
                'tests/test_attr.py': 'import pkg.mod as mod\ndef test_a(): assert mod.attr_z() == 2\n',
                'tests/test_imp.py': 'from pkg.mod import imp_z\n',
            })
            sha1 = commit_all(repo, 'init')
            corpus, _ = auditcommon.load_corpus(repo, sha1)
            cmap = {(c['detector'], c['path'], c['symbol']): c for c in scan.scan(corpus, 'demo', unbounded=True)['candidates']}
            attr_id = cmap[('test-only-symbol', 'pkg/mod.py', 'attr_z')]['id']
            imp_id = cmap[('test-only-symbol', 'pkg/mod.py', 'imp_z')]['id']

            # Delete both symbols while tests still reference them via attribute access / leftover ImportFrom.
            write_files(repo, {'pkg/mod.py': 'def live(): return 1\n'})
            sha2 = commit_all(repo, 'delete-both')
            r_attr = json.loads(da.verify_finding(repo, sha2, 'demo', attr_id, 'pkg/mod.py', '', None, 'attr_z', ''))
            r_imp = json.loads(da.verify_finding(repo, sha2, 'demo', imp_id, 'pkg/mod.py', '', None, 'imp_z', ''))
            self.assertEqual(r_attr['status'], 'Could not verify')
            self.assertEqual(r_imp['status'], 'Could not verify')

    # Bug it catches: verify_finding falsely returning Still present after clean deletion of a single
    # symbol when the remaining symbols in site_path collapse into orphan-module or test-only-symbol <module>.
    def test_verify_deleted_symbol_when_remaining_collapse_to_module(self):
        with tempfile.TemporaryDirectory() as repo:
            init_repo(repo)
            write_files(repo, {
                'src/m.py': 'def sym_a(): return 1\ndef sym_b(): return 2\n',
                'tests/test_a.py': 'from src.m import sym_a\ndef test_a(): assert sym_a() == 1\n',
            })
            sha1 = commit_all(repo, 'init')
            corpus, _ = auditcommon.load_corpus(repo, sha1)
            cmap = {(c['detector'], c['path'], c['symbol']): c for c in scan.scan(corpus, 'demo', unbounded=True)['candidates']}
            a_id = cmap[('test-only-symbol', 'src/m.py', 'sym_a')]['id']
            b_id = cmap[('unreferenced-symbol', 'src/m.py', 'sym_b')]['id']

            # Delete sym_a and its test; remaining sym_b turns src/m.py into orphan-module <module>.
            write_files(repo, {
                'src/m.py': 'def sym_b(): return 2\n',
                'tests/test_a.py': 'def test_ok(): assert True\n',
            })
            sha2 = commit_all(repo, 'del-sym-a-to-orphan')
            r_a = json.loads(da.verify_finding(repo, sha2, 'demo', a_id, 'src/m.py', '', None, 'sym_a', ''))
            self.assertEqual(r_a['status'], 'Verified')

            # Reset and delete sym_b; remaining sym_a collapses src/m.py into test-only-symbol <module>.
            write_files(repo, {
                'src/m.py': 'def sym_a(): return 1\n',
                'tests/test_a.py': 'from src.m import sym_a\ndef test_a(): assert sym_a() == 1\n',
            })
            sha3 = commit_all(repo, 'del-sym-b-to-test-only-module')
            r_b = json.loads(da.verify_finding(repo, sha3, 'demo', b_id, 'src/m.py', '', None, 'sym_b', ''))
            self.assertEqual(r_b['status'], 'Verified')


if __name__ == '__main__':
    unittest.main()
