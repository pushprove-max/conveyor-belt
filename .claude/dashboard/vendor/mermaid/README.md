# mermaid 12.4.1, vendored for Board Chat

The `/terminal` Chat view draws `mermaid` and `termaid` diagrams with [Mermaid](https://mermaid.js.org) 12.4.1 inside
a sandboxed iframe (`sandbox="allow-scripts"` only, no network). The page loads no code from another site, so the
minified browser bundle is kept here and served by the dashboard's own server. It is fetched only when a Chat message
near the view has a diagram.

- Source package (npm): `mermaid@12.4.1`
  (`sha512-8uCLCSeow+N6CrNzAB54lbNFipC1DOPXZeOTeSlfvJaNUohg0A9eebmJNxs4Ik/OyEDqmF2thvyCzkwkmNnTtg==`).
- Licence: MIT, in `LICENSE` beside this file (the package's own).
- `mermaid.min.js` is the package's `dist/mermaid.min.js`, unmodified.

To update from npm: fetch the pinned release with `npm pack mermaid@<version>`, record the tarball's `sha512`
integrity above, copy `LICENSE` and `dist/mermaid.min.js` into this directory, and update every file's sha256 below.
The server vendor test checks every file listed here against its sha256.

| File | sha256 |
| --- | --- |
| LICENSE | ec9fb67dcb25eccc416ed56e1aab819222c805a2a4bfe4cb19e7556bf2ffde80 |
| mermaid.min.js | 9b5293fd4b93ee841010d1089147c585d2a29a7f9605070d2a0d8d3c32f90820 |
