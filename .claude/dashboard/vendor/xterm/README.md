# xterm.js 6.0.0, vendored for Board Terminals

The standalone `/terminal` page renders terminal sessions with [xterm.js](https://xtermjs.org) (`@xterm/xterm` 6.0.0,
`@xterm/addon-fit` 0.11.0, `@xterm/addon-web-links` 0.12.0, `@xterm/addon-unicode11` 0.9.0, `@xterm/addon-webgl`
0.19.0, `@xterm/addon-search` 0.16.0, and `@xterm/addon-image` 0.9.0). The page loads no code from another site (its
security policy allows only its own folder), so the files it uses are kept here and served by the dashboard's own
server. They are loaded only on `/terminal`, never in the main Board startup bundle.

- Source packages (npm):
  - `@xterm/xterm@6.0.0`
    (`sha512-TQwDdQGtwwDt+2cgKDLn0IRaSxYu1tSUjgKarSDkUM0ZNiSRXFpjxEsvc/Zgc5kq5omJ+V0a8/kIM2WD3sMOYg==`).
  - `@xterm/addon-fit@0.11.0`
    (`sha512-jYcgT6xtVYhnhgxh3QgYDnnNMYTcf8ElbxxFzX0IZo+vabQqSPAjC3c1wJrKB5E19VwQei89QCiZZP86DCPF7g==`).
  - `@xterm/addon-web-links@0.12.0`
    (`sha512-4Smom3RPyVp7ZMYOYDoC/9eGJJJqYhnPLGGqJ6wOBfB8VxPViJNSKdgRYb8NpaM6YSelEKbA2SStD7lGyqaobw==`).
  - `@xterm/addon-unicode11@0.9.0`
    (`sha512-FxDnYcyuXhNl+XSqGZL/t0U9eiNb/q3EWT5rYkQT/zuig8Gz/VagnQANKHdDWFM2lTMk9ly0EFQxxxtZUoRetw==`).
  - `@xterm/addon-webgl@0.19.0`
    (`sha512-b3fMOsyLVuCeNJWxolACEUED0vm7qC0cy4wRvf3oURSzDTYVQiGPhTnhWZwIHdvC48Y+oLhvYXnY4XDXPoJo6A==`).
  - `@xterm/addon-search@0.16.0`
    (`sha512-9OeuBFu0/uZJPu+9AHKY6g/w0Czyb/Ut0A5t79I4ULoU4IfU5BEpPFVGQxP4zTTMdfZEYkVIRYbHBX1xWwjeSA==`).
  - `@xterm/addon-image@0.9.0`
    (`sha512-oYWA8/QAr5/Emwl1xL7WCoOqeG3IZfpzEz/OVq1j4Oi9934TQmHiyubClikRf0D/jL3JNiNuz/Lsqx0kXQ02BA==`).
- Licence: MIT, in `LICENSE` beside this file (from `@xterm/xterm`). `@xterm/addon-fit`, `@xterm/addon-web-links`,
  `@xterm/addon-unicode11`, `@xterm/addon-webgl`, `@xterm/addon-search`, and `@xterm/addon-image` are also MIT-licensed
  by The xterm.js authors.
- `xterm.js` is `@xterm/xterm`'s `lib/xterm.js` UMD build, unmodified.
- `xterm.css` is `@xterm/xterm`'s `css/xterm.css`, unmodified.
- `addon-fit.js` is `@xterm/addon-fit`'s `lib/addon-fit.js` UMD build, unmodified.
- `addon-web-links.js` is `@xterm/addon-web-links`'s `lib/addon-web-links.js` UMD build, unmodified.
- `addon-unicode11.js` is `@xterm/addon-unicode11`'s `lib/addon-unicode11.js` UMD build, unmodified.
- `addon-webgl.js` is `@xterm/addon-webgl`'s `lib/addon-webgl.js` UMD build, unmodified.
- `addon-search.js` is `@xterm/addon-search`'s `lib/addon-search.js` UMD build, unmodified.
- `addon-image.js` is `@xterm/addon-image`'s `lib/addon-image.js` UMD build, unmodified.

To update from npm: fetch the pinned releases with
`npm pack @xterm/xterm@<version> @xterm/addon-fit@<version> @xterm/addon-web-links@<version> @xterm/addon-unicode11@<version> @xterm/addon-webgl@<version> @xterm/addon-search@<version> @xterm/addon-image@<version>`,
record each tarball's `sha512` integrity above, copy `LICENSE`, `lib/xterm.js`, `css/xterm.css`, `lib/addon-fit.js`,
`lib/addon-web-links.js`, `lib/addon-unicode11.js`, `lib/addon-webgl.js`, `lib/addon-search.js`, and
`lib/addon-image.js` into this directory, and update every file's sha256 below. The server vendor test checks every
file listed here against its sha256.

| File | sha256 |
| --- | --- |
| LICENSE | b569f629d00f2626a8100df2a1798210535621e42164dfd426a6fe5aac7b0ccd |
| addon-fit.js | ba3ea256ce0620a0992a197d6c9baea64823fc93d8da07a9e366ca9943c18527 |
| addon-image.js | 1f28c132c9c43e7d649d49e5acddad63660291296855bed59511e60a0558b61e |
| addon-search.js | 7bc1b8c7b3549411f6f6f779524c4ded6ca621fd80d64b40a70ae7c78aefbf55 |
| addon-unicode11.js | 72353b5178e1a7382716df1cfedf8ab070eea655d38995bb9f4f284fe56e2f2b |
| addon-web-links.js | b74864125ef3889753b94e61eb4dabb99b2a27f920f0c9a7bd53cbe6d10f032a |
| addon-webgl.js | b85f8d4b3e9756bebb757e3fe47134d70f03ea3d6b187624426d2e2b65dec06c |
| xterm.css | 854a7c0fb70e8b1a083c16797ab827299fb18744f5ad34f227b48337e33293c6 |
| xterm.js | 14903579ff54664cd72f8e8699e6961a6272c21863ec1c3b118cdc8af5d4a972 |
