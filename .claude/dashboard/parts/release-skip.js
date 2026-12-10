// SPDX-License-Identifier: Apache-2.0
// When Release without tests (`release-run skip <version>`, actions.json release-skip) is offered and for which version:
// the one source of both for the Board's Release panel (panels/release.js) and for /units (hooks/actions.ts), so the
// two never offer it for a version one of them hides. The Board loads this file with the panel files' parts
// (panels/index.js DASH_PARTS), and /units imports it (hooks/actions.ts). It sets DASH_RELEASE_SKIP on the global
// object, as it uses nothing of the page.
(() => {
  'use strict';
  // A version as release-prep and release take it: three numbers, no leading zero.
  const RELEASED = /^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$/;
  // A version a press can send: that form, each number of six digits at most, as the Board's server takes it (VERSION,
  // .claude/scripts/dashboard_server_base.py): it refuses a press of a longer one.
  const VERSION = /^(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})$/;
  // True when version and tag (v<version>) are both as release takes them (RELEASED: the engine can make a tag of any
  // length) and the version is not higher than the tag's, as release() compares them (sort -V); false when either is
  // not, as nothing is known of the order then.
  function notAbove(version, tag) {
    const a = RELEASED.exec(version), b = typeof tag === 'string' && tag.startsWith('v') ? RELEASED.exec(tag.slice(1)) : null;
    if (!a || !b) return false;
    for (let i = 1; i <= 3; i++) if (Number(a[i]) !== Number(b[i])) return Number(a[i]) < Number(b[i]);
    return true;
  }
  // run: the release record (the snapshot's suite of kind release), or null; typed: the version in the Release panel's
  // field ('' where there is none: /units); tag: the newest release tag on main (the snapshot's release.tag), '' when
  // not read. The version: the record's when it has one and is not released, else the typed one, as a released record
  // is done and the next release is the one typed. null: not offered, as the version is not higher than the newest
  // tag (relskip() refuses a tag that exists, lib/relskip.sh, and release() a version not higher than the newest tag,
  // commands/release-prep.sh; the snapshot names only the newest tag), or it is the released record's own version, or
  // none is typed after a release (/units). Else {version, why}: why is '' when a press can send it, else why not,
  // after the words "Release without tests": it needs a version, or it waits for the end of the release step under way
  // (a second skip would stop that release: releasestop(), lib/fulltest.sh), or for an ended run that still holds the
  // release lock as it gives back its box (the snapshot's closing), which refuses the skip.
  function skipOf(run, typed, tag) {
    const rec = run && typeof run === 'object' ? run : null;
    const released = !!rec && rec.state === 'released';
    const version = rec && !released && RELEASED.test(String(rec.version)) ? String(rec.version) : String(typed == null ? '' : typed);
    if ((released && (version === '' || version === String(rec.version))) || notAbove(version, tag)) return null;
    const why = !VERSION.test(version) ? 'needs a version such as 1.2.0'
      : rec && rec.ended === null && rec.step === 'release' ? `waits for the release of ${version} under way to end`
        : rec && rec.ended !== null && rec.closing === true ? `waits for the run of ${rec.version} to end` : '';
    return { version, why };
  }
  // notAbove: also /units' test of a release notes draft already released (hooks/actions.ts).
  globalThis.DASH_RELEASE_SKIP = { VERSION, skipOf, notAbove };
})();
