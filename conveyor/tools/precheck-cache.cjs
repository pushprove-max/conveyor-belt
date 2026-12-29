// SPDX-License-Identifier: Apache-2.0
'use strict';
const fs = require('node:fs');
const path = require('node:path');
const { resolve, join } = path;
const temp = resolve(process.env.TMPDIR);
const { existsSync, statSync, copyFileSync, mkdirSync, constants } = fs;

// Keep workspace packages separate even when they use the same build info name.
function cache(file) {
  if (typeof file !== 'string' || !file.includes('node_modules')) return file;
  const full = resolve(file);
  if (full.startsWith(temp + '/') || !/\/node_modules\/(?:\.(?:tmp|vite|vite-temp)(?:\/|$)|.*\.tsbuildinfo$)/.test(full)) return file;
  const target = temp + full;
  // Seed only the build info the compiler asks for. Later reads use its own updates.
  if (full.endsWith('.tsbuildinfo') && !existsSync(target)) {
    const source = statSync(full, { throwIfNoEntry: false });
    if (!source) return target;
    mkdirSync(path.dirname(target), { recursive: true });
    try {
      copyFileSync(full, target, constants.COPYFILE_EXCL);
      // Another card can write newer build info. Make tsc -b compare this card's root hashes.
      fs.utimesSync(target, source.atime, 0);
      // The dependency copy can be read-only. The compiler must update its private copy.
      fs.chmodSync(target, 0o600);
    } catch (error) {
      if (error.code !== 'EEXIST') throw error;
    }
  }
  return target;
}

// Vite passes resolved paths to the module loader and native tools as well as fs.
path.resolve = (...args) => cache(resolve(...args));
path.join = (...args) => cache(join(...args));

// tsc passes its own paths straight to fs, including relative --tsBuildInfoFile values.
for (const name of ['statSync', 'existsSync', 'readFileSync', 'mkdirSync', 'openSync', 'writeFileSync']) {
  const original = fs[name];
  fs[name] = (file, ...args) => {
    const target = cache(file);
    if (target !== file && ['mkdirSync', 'openSync', 'writeFileSync'].includes(name)) {
      fs.mkdirSync(path.dirname(target), { recursive: true });
    }
    return original(target, ...args);
  };
}
require('node:module').syncBuiltinESMExports();
