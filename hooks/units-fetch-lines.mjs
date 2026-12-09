// SPDX-License-Identifier: Apache-2.0
// The hooks' node tests' shared fetch output: the lines hooks/units-fetch.sh prints for one project, bookstore, read on
// the ssh machine buildbox with no Fast lane, with the snapshot given. parseFetch (hooks/sources.ts) reads them.
export const fetchedOf = snap => `paths\t/r/ws\t/r/home\tbookstore\nfast\tnone\nhost\tbuildbox\tssh\t0\nbookstore\t${JSON.stringify(snap)}\n`
