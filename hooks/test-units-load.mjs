// SPDX-License-Identifier: Apache-2.0
// Loads the mod's sources in node for the hooks/*.test.mjs files: import this module before importing a source.
// Its name matches the test patterns (test-*.mjs), so a run of the tests on main's code takes it with them. Run as a
// test of its own, it checks the loader (the case at its end).
// The mod's sources import each other with no extension ('./elements', './auto'), as its bundler reads them: node finds
// the .ts, else the .tsx. 'claude-code' is the host's module: here atoms in a Map, read by a test through
// `import('claude-code')`; onUpdate(f) calls f with an atom's key after each update, as a test's barrier, and returns
// the call that stops it. A .tsx is transpiled with its JSX as calls of globalThis.h; a query on its address
// (`./units.tsx?case=2`) loads a module of its own, with its own module state.
import { readFileSync } from 'node:fs'
import { registerHooks } from 'node:module'
import ts from 'typescript'

const ENGINE = `const store = new Map(), subs = new Set()
export const atom = (d, init) => ({ key: d.key, init })
export const read = async (_, a) => (store.has(a.key) ? store.get(a.key) : a.init)
export const update = async (_, a, f) => { store.set(a.key, f(store.has(a.key) ? store.get(a.key) : a.init)); for (const s of [...subs]) s(a.key) }
export const onUpdate = f => { subs.add(f); return () => subs.delete(f) }`
registerHooks({
  resolve(spec, ctx, next) {
    if (spec === 'claude-code') return { url: 'node:claude-code-test', shortCircuit: true }
    if (/^\.\.?\//.test(spec) && !/\.[cm]?[jt]sx?(\?.*)?$/.test(spec)) {
      for (const ext of ['.ts', '.tsx']) {
        try { return next(`${spec}${ext}`, ctx) } catch { /* no such file: try the next, then resolve it as written */ }
      }
    }
    return next(spec, ctx)
  },
  load(url, ctx, next) {
    if (url === 'node:claude-code-test') return { format: 'module', source: ENGINE, shortCircuit: true }
    if (!url.startsWith('file:') || !new URL(url).pathname.endsWith('.tsx')) return next(url, ctx)
    const src = readFileSync(new URL(url), 'utf8')
    const out = ts.transpileModule(src, { compilerOptions: { jsx: ts.JsxEmit.React, jsxFactory: 'h', module: ts.ModuleKind.ESNext, target: ts.ScriptTarget.ES2022 } })
    return { format: 'module', source: out.outputText, shortCircuit: true }
  },
})
globalThis.h = (type, props, ...children) => ({ type, props: props ?? {}, children: children.flat(Infinity) })

// The loader's own case, only when node runs this file: a test file that imports it adds no copy of it to its run.
// It fails when the loader breaks what the hooks tests read through it: a .tsx with JSX and extensionless imports
// loads, each query on its address is a module of its own, and an atom keeps what update() wrote.
if (import.meta.main) {
  const { test } = await import('node:test')
  const { default: assert } = await import('node:assert/strict')
  test('the loader loads units.tsx, gives each query its own module and keeps atoms', async () => {
    const one = await import('./units.tsx?case=one'), two = await import('./units.tsx?case=two')
    assert.equal(typeof one.register, 'function', 'units.tsx?case=one has no register export')
    assert.notEqual(one, two, 'two queries on units.tsx gave one module, so the cases would share its state')
    assert.equal(await import('./units.tsx?case=one'), one, 'one query on units.tsx gave two modules')
    const { atom, read, update } = await import('claude-code')
    const a = atom({ key: 'test-units-load' }, 1)
    await update(null, a, n => n + 1)
    assert.equal(await read(null, a), 2, 'the claude-code atom did not keep what update() wrote')
  })
}
