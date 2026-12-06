// SPDX-License-Identifier: Apache-2.0
// The config of ESLint, the pack's lint command for the Board's JavaScript (.conveyor/project.json, lint;
// .conveyor/lint-js.sh): ESLint's recommended rules, the complexity rules complexity, max-lines-per-function and
// max-depth with their limits, the globals the Board's files share, and no-restricted-syntax on a bare focus call in
// the Board's files.
'use strict';
const js = require('@eslint/js');

// The browser's names the Board's files use without `window.`, and the Board's own names that one file sets on
// window and others read (panels/index.js, app.js, belt3d-scene.js).
const shared = {
  window: 'readonly',
  document: 'readonly',
  navigator: 'readonly',
  setTimeout: 'readonly',
  URL: 'readonly',
  URLSearchParams: 'readonly',
  DASH: 'readonly',
  DASH_ALIVE: 'readonly',
  DASH_APP: 'readonly',
  DASH_BELT3D_SCENE: 'readonly',
  DASH_FOCUS: 'readonly',
  DASH_PANELS: 'readonly',
};

// A focus call made while the page draws or refreshes scrolls the page to the element unless it asks for no scroll:
// on a phone the page jumps at each redraw. The Board focuses only through its two helpers (focus.js), the one file
// that calls an element's own focus(). The rule finds the call in each way it can name the method: el.focus(),
// el['focus']() and el[`focus`]().
const focusRule = {
  selector: [
    "CallExpression[callee.type='MemberExpression'][callee.computed=false][callee.property.name='focus']",
    "CallExpression[callee.type='MemberExpression'][callee.property.type='Literal'][callee.property.value='focus']",
    "CallExpression[callee.type='MemberExpression'][callee.property.type='TemplateLiteral'][callee.property.expressions.length=0][callee.property.quasis.0.value.cooked='focus']",
  ].join(', '),
  message: 'Use ctx.focusQuiet(el), or ctx.focusInto(el) for a move the user asked for',
};

module.exports = [
  {
    files: ['**/*.js'],
    ...js.configs.recommended,
    languageOptions: { sourceType: 'script', globals: shared },
    rules: {
      ...js.configs.recommended.rules,
      complexity: ['error', 20],
      'max-lines-per-function': ['error', 50],
      'max-depth': ['error', 4],
    },
  },
  // The 3D floor is the one ES module of the Board: panels/belt3d.js loads it with import().
  { files: ['.claude/dashboard/belt3d-scene.js'], languageOptions: { sourceType: 'module' } },
  {
    files: ['.claude/dashboard/**/*.js'],
    ignores: ['.claude/dashboard/focus.js', '.claude/dashboard/vendor/**'],
    rules: { 'no-restricted-syntax': ['error', focusRule] },
  },
];
