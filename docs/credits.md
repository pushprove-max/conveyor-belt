# Credits

Conveyor ships a copy of these works. The repository holds each one's license text, and [NOTICE](../NOTICE) lists
them:

- [STE80 Humanizer](https://github.com/Dodaios/ste80-humanizer) by Dodaios, MIT license (`conveyor/rules/ste80-LICENSE`):
  the writing rules for the Board's texts, the engine's reason texts and these pages, a pinned copy in
  `conveyor/rules/ste80.md`. Its Pass 1 is adapted from [humanizer](https://github.com/blader/humanizer) by Siqi Chen,
  MIT license, in the same license file. The reviewer of a card does not read this copy. It gets a short plain-English
  rule ([Review and the judge](cards.md#review-and-the-judge)).
- [three.js](https://threejs.org) by the three.js authors, MIT license (`.claude/dashboard/vendor/three/LICENSE`): the
  Board's 3D belt view, a copy in `.claude/dashboard/vendor/three/`.
- [xterm.js](https://xtermjs.org) (`@xterm/xterm`, `@xterm/addon-fit`, `@xterm/addon-web-links`,
  `@xterm/addon-unicode11`, `@xterm/addon-webgl`, `@xterm/addon-search`, `@xterm/addon-image`, `@xterm/addon-progress`,
  `@xterm/addon-program-status`, `@xterm/addon-ligatures`) by the xterm.js authors, MIT license
  (`.claude/dashboard/vendor/xterm/LICENSE`): the Board's terminal emulator, a copy in
  `.claude/dashboard/vendor/xterm/`. `@xterm/addon-ligatures` also includes `font-ligatures` (MIT license) and bundles
  `opentype.js` (MIT license) and `lru-cache` (Blue Oak Model License 1.0.0); their notices are in
  `.claude/dashboard/vendor/xterm/addon-ligatures.js.LICENSE.txt`.
- [termaid](https://github.com/fasouto/termaid) by Fabio Souto, MIT license (`conveyor/vendor/termaid/LICENSE`):
  draws Mermaid diagrams as Unicode or ASCII box-drawing art in Claude Code replies and from the command line, a copy
  of its `claude-plugin` branch at commit `9f58359f1bb9d537c0e1208d879de46659c11f22` (`v0.16.0`) in
  `conveyor/vendor/termaid/`.
- [Mermaid](https://mermaid.js.org) (`mermaid` 12.4.1) by Knut Sveidqvist and contributors, MIT license
  (`.claude/dashboard/vendor/mermaid/LICENSE`): draws `mermaid` and `termaid` diagrams in the Board's Chat view, a copy
  in `.claude/dashboard/vendor/mermaid/`.
- [highlight.js](https://highlightjs.org) (`@highlightjs/cdn-assets` 11.12.0) by Ivan Sagalaev and contributors,
  BSD-3-Clause license (`.claude/dashboard/vendor/highlight/LICENSE`): colors fenced code blocks in the Board's Chat
  view, a copy in `.claude/dashboard/vendor/highlight/`.
- [KaTeX](https://katex.org) (`katex` 0.19.1) by Khan Academy and contributors, MIT license
  (`.claude/dashboard/vendor/katex/LICENSE`): sets math formulas in the Board's Chat view, a copy in
  `.claude/dashboard/vendor/katex/`.

Conveyor features are built on these works, which Conveyor does not copy:

- [Matt Pocock's skills](https://github.com/mattpocock/skills) (`mattpocock-skills`) by Matt Pocock, MIT license: the
  plan command recommends skills from this plugin.
- [Claude Code](https://github.com/anthropics/claude-code) by Anthropic, Anthropic's commercial terms: it runs the
  builder, reviewer and Foreman sessions.
- [Codex CLI](https://github.com/openai/codex) by OpenAI, Apache-2.0 license: the Codex reviewer and builder models.
- [OpenCode](https://github.com/sst/opencode) by SST, MIT license: the OpenCode models.
- [Antigravity CLI](https://antigravity.google) (`agy`) by Google, Google's terms of service: the antigravity models.
- [jq](https://github.com/jqlang/jq) by Stephen Dolan and the jq contributors, MIT license: the engine reads and
  writes all its JSON with it.
- [gitleaks](https://github.com/gitleaks/gitleaks) by Zachary Rice, MIT license: `conveyor/tools/history-scan.sh`
  finds secrets in the history with it.
- [git filter-repo](https://github.com/newren/git-filter-repo) by Elijah Newren, MIT license:
  `conveyor/tools/history-rewrite.sh` rewrites the history with it.
- The Board's Python packages, from `.claude/scripts/requirements.txt`:
  - [`pyotp`](https://github.com/pyauth/pyotp) by PyAuth, MIT license, for the TOTP codes.
  - [`segno`](https://github.com/heuer/segno) by Lars Heuer, BSD-3-Clause license, for the enrollment QR code.
  - [`cryptography`](https://github.com/pyca/cryptography) by the Python Cryptographic Authority, Apache-2.0 or
    BSD-3-Clause license, for the TOTP secret encrypted at rest. Its own dependencies are
    [`cffi`](https://github.com/python-cffi/cffi) by the CFFI authors, MIT license, and
    [`pycparser`](https://github.com/eliben/pycparser) by Eli Bendersky, BSD-3-Clause license.
  - [`ast-grep-cli`](https://github.com/ast-grep/ast-grep) by Herrington Darkholme and the ast-grep contributors, MIT
    license, is the ast-grep binary that the plugin's `bin/ast-grep` runs.
- The npm packages, from `package.json`:
  - [`jsdom`](https://github.com/jsdom/jsdom) by the jsdom contributors, MIT license, renders the Board's page in its
    view tests.
  - [`typescript`](https://github.com/microsoft/TypeScript) by Microsoft, Apache-2.0 license, compiles
    `hooks/units.tsx` for the tests.
  - [`eslint`](https://github.com/eslint/eslint) by the ESLint contributors, MIT license, checks the Board's
    JavaScript in the lint step (`.conveyor/lint-js.sh`).
  - [`@eslint/js`](https://github.com/eslint/eslint/tree/main/packages/js) by the ESLint contributors, MIT license,
    gives the ESLint configuration (`eslint.config.js`) its recommended rules.
- The demo's npm packages, from `docs/demo/package.json`:
  - [`hyperframes`](https://github.com/heygen-com/hyperframes) by HeyGen, Apache-2.0 license, renders the demo to
    video.
  - [`puppeteer`](https://github.com/puppeteer/puppeteer) by the Chrome DevTools authors, Apache-2.0 license, with its
    own headless Chrome, captures the Board for it.
