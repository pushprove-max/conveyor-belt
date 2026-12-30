# xterm.js 6.0.0, vendored for Board Terminals

The standalone `/terminal` page renders terminal sessions with [xterm.js](https://xtermjs.org) (`@xterm/xterm` 6.0.0,
`@xterm/addon-fit` 0.11.0, `@xterm/addon-web-links` 0.12.0, `@xterm/addon-unicode11` 0.9.0, `@xterm/addon-webgl`
0.19.0, `@xterm/addon-search` 0.16.0, `@xterm/addon-image` 0.9.0, `@xterm/addon-progress` 0.2.0,
`@xterm/addon-program-status` 0.1.0, and opt-in `@xterm/addon-ligatures` 0.11.0-beta.334). The page loads no code from
another site, so the files it uses are kept here and served by the dashboard's own server. They are loaded only on
`/terminal`, never in the main Board startup bundle.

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
  - `@xterm/addon-progress@0.2.0`
    (`sha512-94uxxYyv30z3+6QIqJhCgALrzZfH7z2ounuZWQvb5Lp8dA7bWZmsUZGi5V7lKsq3Fyif4hTbaxq8YoCsQRtXgg==`).
  - `@xterm/addon-program-status@0.1.0`
    (`sha512-x+7iy9fM1f2TJUmeAQ46+Wftyi4TcVFSR1T8AgmrqDXdzn/DAVwZoO9MIfhvQtmRjSqcYSZ33ogNNi+iXRgFPw==`).
  - `@xterm/addon-ligatures@0.11.0-beta.334`
    (`sha512-EoiKl3uqnSPlKLoUf6dwSDdSy5JG18/ahWYrpQXczlLte0H3Mry7c0J/XDAKw+VtItCWHztpC0bUjXHtP0Awsw==`).
    Pinned to `0.11.0-beta.334` because `0.10.0` omits the UMD `lib/addon-ligatures.js` build (shipping only `.mjs`),
    and `0.9.0` declares Node builtins in its UMD wrapper and omits `fontFeatureSettings`.
- Licence: MIT, in `LICENSE` beside this file (from `@xterm/xterm`). `@xterm/addon-fit`, `@xterm/addon-web-links`,
  `@xterm/addon-unicode11`, `@xterm/addon-webgl`, `@xterm/addon-search`, `@xterm/addon-image`, `@xterm/addon-progress`,
  `@xterm/addon-program-status` (all by The xterm.js authors), and `@xterm/addon-ligatures` (including its
  `font-ligatures` fork) are also MIT-licensed. `addon-ligatures.js` also bundles `opentype.js` (MIT) and `lru-cache`
  (Blue Oak Model License 1.0.0); their notices are in `addon-ligatures.js.LICENSE.txt` beside this file.
- `xterm.js` is `@xterm/xterm`'s `lib/xterm.js` UMD build, patched once in `_reflowSmaller`:
  the circular-buffer reflow insertion loop checks `&&h>=0`
  (`for(let e=a.newLines.length-1;e>=0&&h>=0;e--)this.lines.set(h--,a.newLines[e]);`)
  so narrowing a full scrollback buffer past the circular-buffer head cannot write to a negative
  index or overwrite the active prompt. Re-apply this guard when updating `@xterm/xterm` if upstream
  still omits it.
- `xterm.css` is `@xterm/xterm`'s `css/xterm.css`, unmodified.
- `addon-fit.js` is `@xterm/addon-fit`'s `lib/addon-fit.js` UMD build, unmodified.
- `addon-web-links.js` is `@xterm/addon-web-links`'s `lib/addon-web-links.js` UMD build, unmodified.
- `addon-unicode11.js` is `@xterm/addon-unicode11`'s `lib/addon-unicode11.js` UMD build, unmodified.
- `addon-webgl.js` is `@xterm/addon-webgl`'s `lib/addon-webgl.js` UMD build, unmodified.
- `addon-search.js` is `@xterm/addon-search`'s `lib/addon-search.js` UMD build, unmodified.
- `addon-image.js` is `@xterm/addon-image`'s `lib/addon-image.js` UMD build, unmodified.
- `addon-progress.js` is `@xterm/addon-progress`'s `lib/addon-progress.js` UMD build, unmodified.
- `addon-program-status.js` is `@xterm/addon-program-status`'s `lib/addon-program-status.js` UMD build, unmodified.
- `addon-ligatures.js` is `@xterm/addon-ligatures`'s `lib/addon-ligatures.js` UMD build, unmodified.
- `addon-ligatures.js.LICENSE.txt` satisfies the banner comment on line 1 of `addon-ligatures.js` (the published
  `@xterm/addon-ligatures@0.11.0-beta.334` tarball omits that file). It gathers the verbatim licence texts of
  `@xterm/addon-ligatures` (including `font-ligatures`), `opentype.js`, and `lru-cache` (the only packages bundled from
  `node_modules`, per `lib/addon-ligatures.js.map`).

To update from npm: fetch the pinned releases with
`npm pack @xterm/xterm@<version> @xterm/addon-fit@<version> @xterm/addon-web-links@<version> @xterm/addon-unicode11@<version> @xterm/addon-webgl@<version> @xterm/addon-search@<version> @xterm/addon-image@<version> @xterm/addon-progress@<version> @xterm/addon-program-status@<version> @xterm/addon-ligatures@<version>`,
record each tarball's `sha512` integrity above, copy `LICENSE`, `lib/xterm.js`, `css/xterm.css`, `lib/addon-fit.js`,
`lib/addon-web-links.js`, `lib/addon-unicode11.js`, `lib/addon-webgl.js`, `lib/addon-search.js`, `lib/addon-image.js`,
`lib/addon-progress.js`, `lib/addon-program-status.js`, and `lib/addon-ligatures.js` into this directory, refresh
`addon-ligatures.js.LICENSE.txt` from the `@xterm/addon-ligatures` tarball and the bundled dependencies listed in its
`lib/addon-ligatures.js.map`, and update every file's sha256 below. The server vendor test checks every file listed
here against its sha256.

| File | sha256 |
| --- | --- |
| LICENSE | b569f629d00f2626a8100df2a1798210535621e42164dfd426a6fe5aac7b0ccd |
| addon-fit.js | ba3ea256ce0620a0992a197d6c9baea64823fc93d8da07a9e366ca9943c18527 |
| addon-image.js | 1f28c132c9c43e7d649d49e5acddad63660291296855bed59511e60a0558b61e |
| addon-ligatures.js | 5a93658810499419bc630acda073d931ee909da4cdbb0ed88e3046c64b1f69f7 |
| addon-ligatures.js.LICENSE.txt | ff7ab9ba165833fea546fc2b8c8b471eeb6fbf8100103e56acef924bd58fb475 |
| addon-program-status.js | 42f94335a1388c10d509c620fd4f71aaa093c41bec1338a544ea50b3235df18e |
| addon-progress.js | c97a86b5737807e3f04f858259e092349b82e9405f3045151849a9f8c63f6edc |
| addon-search.js | 7bc1b8c7b3549411f6f6f779524c4ded6ca621fd80d64b40a70ae7c78aefbf55 |
| addon-unicode11.js | 72353b5178e1a7382716df1cfedf8ab070eea655d38995bb9f4f284fe56e2f2b |
| addon-web-links.js | b74864125ef3889753b94e61eb4dabb99b2a27f920f0c9a7bd53cbe6d10f032a |
| addon-webgl.js | b85f8d4b3e9756bebb757e3fe47134d70f03ea3d6b187624426d2e2b65dec06c |
| xterm.css | 854a7c0fb70e8b1a083c16797ab827299fb18744f5ad34f227b48337e33293c6 |
| xterm.js | e53dec0be33d0e048c4474bf88d6895186e29ea05a7874b3acaede4f9ebd494e |
