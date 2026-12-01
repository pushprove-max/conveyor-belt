// SPDX-License-Identifier: Apache-2.0
// When Release without tests (`release-run skip <version>`, actions.json release-skip) is offered and for which version:
// the one source of both for the Board's Release panel (panels/release.js) and for /units (hooks/actions.ts), so the
// two never offer it for a version one of them hides. The Board loads this file with the panel files' parts
// (panels/index.js DASH_PARTS), and /units imports it (hooks/sources.ts). It sets DASH_RELEASE_SKIP on the global
// object, as it uses nothing of the page.
(() => {
  'use strict';
  // A version as release-prep and release take it: three numbers, no leading zero.
  const VERSION = /^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$/;
  // run: the release record (the snapshot's suite of kind release), or null; typed: the version in the Release panel's
  // field ('' where there is none: /units); tag: the newest release tag on main (the snapshot's release.tag), '' when
  // not read. null: not offered, as the record is released or the version is tagged already (relskip() refuses a tag
  // that exists, lib/relskip.sh). Else {version, why}: the record's version when it has one, else the typed one; why
  // is '' when a press can send it, else why not, after the words "Release without tests": it needs a version, or it
  // waits for the end of the release step under way (a second skip would stop that release: releasestop(),
  // lib/fulltest.sh).
  function skipOf(run, typed, tag) {
    const rec = run && typeof run === 'object' ? run : null;
    const version = rec && VERSION.test(String(rec.version)) ? String(rec.version) : String(typed == null ? '' : typed);
    if ((rec && rec.state === 'released') || tag === `v${version}`) return null;
    const why = !VERSION.test(version) ? 'needs a version such as 1.2.0'
      : rec && rec.ended === null && rec.step === 'release' ? `waits for the release of ${version} under way to end` : '';
    return { version, why };
  }
  globalThis.DASH_RELEASE_SKIP = { VERSION, skipOf };
})();
