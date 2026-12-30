# highlight.js 11.12.0, vendored for Board Chat

The `/terminal` Chat view colors fenced code blocks for known languages with
[highlight.js](https://highlightjs.org) 11.12.0 (common languages bundle). The page loads no code from another site,
so the file it uses is kept here and served by the dashboard's own server. It is loaded only when a Chat message near
the view has a fenced code block with a language.

- Source package (npm): `@highlightjs/cdn-assets@11.12.0`
  (`sha512-KvOKXODaiFmId9xaq3xc5xCL66wVLUuOngDbO9B/kewbFTqdGbn2nJxNhN3H5R1cgDTVj6R8vH0zgiNDEGjpDw==`).
- Licence: BSD-3-Clause, in `LICENSE` beside this file (the package's own).
- `highlight.min.js` is the package's `highlight.min.js` with its common languages, unmodified.

To update from npm: fetch the pinned release with `npm pack @highlightjs/cdn-assets@<version>`, record the tarball's
`sha512` integrity above, copy `LICENSE` and `highlight.min.js` into this directory, and update every file's sha256
below. The server vendor test checks every file listed here against its sha256.

| File | sha256 |
| --- | --- |
| LICENSE | 6c081431591d9df696c82dc598fe1423765b8a299b200ed00b281afd0f64c490 |
| highlight.min.js | 8ab71eb09c51f501e5e25157d9cff100e46cc29bcbfc744d0b746d451fca7f53 |
