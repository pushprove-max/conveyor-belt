# ghostty-web 0.4.0, vendored for Board Terminals

The standalone `/terminal` page renders terminal sessions with [ghostty-web](https://github.com/coder/ghostty-web)
0.4.0 (Ghostty's VT core compiled to WebAssembly). The Board loads no code from another site, so the files it uses are
kept here and served by the dashboard's own server. They are lazy-loaded on `/terminal` only and stay out of the main
Board index startup bundle.

- Source: the npm package `ghostty-web@0.4.0`
  (tarball integrity `sha512-0puDBik2qapbD/QQBW9o5ZHfXnZBqZWx/ctBiVtKZ6ZLds4NYb+wZuw1cRLXZk9zYovIQ908z3rvFhexAvc5Hg==`,
  git commit `9e4e126d89ac3537d2b2ebec075849851566de9f`).
- Licence: MIT, in `LICENSE` beside this file (the package's own).
- Ghostty commit: `5714ed07a1012573261b7b7e3ed2add9c1504496` (`ghostty-org/ghostty` submodule in `coder/ghostty-web`).
- Zig toolchain: `0.15.2` (pinned in `coder/ghostty-web` `.github/workflows/publish.yml` and `ci.yml`).
- `ghostty-web.js` is the package's `dist/ghostty-web.js` ESM module, patched so alternate-screen `handleWheel` emits
  mouse wheel reports (SGR 1006, URXVT 1015, or X11 normal clamped to 95 so UTF-8 transport keeps each coordinate
  single-byte `<= 0x7F`) scaled by `deltaMode` and cell height (with fractional accumulation, direction-change reset,
  and a 5-report per-event cap) when mouse tracking is active instead of synthetic arrow keys.
- `ghostty-vt.wasm` is the package's `dist/ghostty-vt.wasm` WebAssembly VT core (byte-identical to root `ghostty-vt.wasm`), unmodified.
- `__vite-browser-external-2447137e.js` is the package's `dist/__vite-browser-external-2447137e.js` 41-byte stub dynamically imported by `ghostty-web.js` during `Ghostty.loadFromPath`, kept beside `ghostty-web.js` so browser loads incur no 404.

## Rebuild from source

To rebuild `ghostty-vt.wasm` and `dist/ghostty-web.js` from upstream source:

```bash
git clone --recursive https://github.com/coder/ghostty-web.git
cd ghostty-web
git checkout 9e4e126d89ac3537d2b2ebec075849851566de9f
git submodule update --init --recursive
# With Zig 0.15.2 and Bun installed:
./scripts/build-wasm.sh
bun install
bun run build
```

To update from npm: fetch the pinned release with `npm pack ghostty-web@<version>`, record the tarball's `sha512`
integrity, Ghostty submodule commit, and Zig toolchain version above, copy `LICENSE`, `dist/ghostty-web.js`,
`dist/ghostty-vt.wasm`, and any runtime chunk imported by `dist/ghostty-web.js` into this directory, and update every
file's sha256 below. The vendor integrity test checks every file here against its recorded sha256.

| File | sha256 |
| --- | --- |
| LICENSE | 5eccd0eeca906db6d661b64dd05e1d4a4b2e49d37d43bbcfd2c8cce4d7832920 |
| ghostty-web.js | 8c3ecf7ed440adc71709be2bd8354061c12b8dd835f24af196c3566f2cf4316e |
| ghostty-vt.wasm | d6f0326f1874ad2ce9f289e3a4a0c5f3507d4cb38d8747e4b287def470a0c60a |
| __vite-browser-external-2447137e.js | f8c456031e5001c0cda4837cd9ee3a33d79beeba120ec633ec9d990632fb2aa6 |
