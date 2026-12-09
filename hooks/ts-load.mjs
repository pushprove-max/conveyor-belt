// SPDX-License-Identifier: Apache-2.0
// The loader the hooks' node tests import first, so they can import the mod's .ts and .tsx sources as node modules.
// The mod's sources import each other with no extension ('./elements'), as its bundler reads them: node finds the .ts.
// 'claude-code' is the host's module: here atoms in a Map. A .tsx is transpiled with its JSX as calls of globalThis.h.
import { readFileSync } from 'node:fs'
import { registerHooks } from 'node:module'
import ts from 'typescript'

const ENGINE = `const store = new Map()
export const atom = (d, init) => ({ key: d.key, init })
export const read = async (_, a) => (store.has(a.key) ? store.get(a.key) : a.init)
export const update = async (_, a, f) => { store.set(a.key, f(store.has(a.key) ? store.get(a.key) : a.init)) }`
registerHooks({
  resolve(spec, ctx, next) {
    if (spec === 'claude-code') return { url: 'node:claude-code-test', shortCircuit: true }
    if (/^\.\.?\//.test(spec) && !/\.[cm]?[jt]sx?$/.test(spec)) {
      try { return next(`${spec}.ts`, ctx) } catch { /* not a .ts file: resolve it as written */ }
    }
    return next(spec, ctx)
  },
  load(url, ctx, next) {
    if (url === 'node:claude-code-test') return { format: 'module', source: ENGINE, shortCircuit: true }
    if (!url.endsWith('.tsx')) return next(url, ctx)
    const src = readFileSync(new URL(url), 'utf8')
    const out = ts.transpileModule(src, { compilerOptions: { jsx: ts.JsxEmit.React, jsxFactory: 'h', module: ts.ModuleKind.ESNext, target: ts.ScriptTarget.ES2022 } })
    return { format: 'module', source: out.outputText, shortCircuit: true }
  },
})
globalThis.h = (type, props, ...children) => ({ type, props: props ?? {}, children: children.flat(Infinity) })
