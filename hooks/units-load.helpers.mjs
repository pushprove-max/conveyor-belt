// SPDX-License-Identifier: Apache-2.0
// The mod's loader for node, test-units-load.mjs, under the name the hooks' node tests import, and the walker of what
// its globalThis.h draws.
import './test-units-load.mjs'

// Every node of a drawn tree (globalThis.h's nodes), depth first.
export const nodes = el => (el && typeof el === 'object' ? (Array.isArray(el) ? el.flatMap(nodes) : [el, ...(el.children ?? []).flatMap(nodes)]) : [])
