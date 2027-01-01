// SPDX-License-Identifier: Apache-2.0
// Landed today: the cards that landed, or closed their issue as already fixed, or closed as the umbrella of a split
// (its issue stays open until its slices land). Its part: {day, cards, brief, count, byRepo} (count: the day's landings, every
// card of the day but a split's umbrella, the head's tile, and byRepo each project's, the count of the project the page
// filters to; cards: the newest each snapshot keeps, whole; brief: every card of the day without its large fields,
// landedBrief in conveyor/lib/snapshot.sh, which GET /landed gives for the rows in view); a card is
// {repo, card, issue, title, url, parent, step, time, start, tookSec, earlier, usd, reviews, followups, asked, pushed, rounds, fixes, track, batch, rollout, split}:
// asked is what the owner's FILE answers filed (an issue number or a follow-up card's id);
// rollout is its rollout actions ({action, fails, place} each: a step an operator takes to deploy it, no finding);
// rounds is its reviews in order (round, verdict, counts by level), fixes its fix rounds, track its six steps, start when its
// work was first picked up and tookSec its overall time from then to the landing (a card resumed from a kept patch
// counts the earlier card's time); batch the cards it landed with in one landing, itself among them (null: alone).
// A round also has fixed (a fix round followed it) and judge (what the judge made of it, its judge chips).
// Under the day's sum, each project's line shows its landings and their spend. When all its landings are in the part,
// three chips show accepted findings, declined findings and fix rounds for those cards.
// A card with no GitHub issue (issue 0) also has body, and filed and filedUrl once Save a record on GitHub filed an issue from it.
const REVIEWS = window.DASH_APP.use('belt-reviews', {});  // a review line's fold (parts/belt-reviews.js)
const INSPECT = window.DASH_APP.use('belt-inspect', {});  // the Card Inspector (parts/belt-inspect.js)
// A row that is a landing, as the snapshot's landedCount (the head's Landed today tile) counts them: every row but the
// card that split its issue (DASH_APP.splitUmbrella, parts/app-track.js), which landed nothing.
const LANDING = (c) => !window.DASH_APP.splitUmbrella(c);
const keyOf = (c) => `${c.repo}/${c.card}`;
// The fields of the whole card c that its brief row b does not have: its details.
const detailsOf = (c, b) => Object.fromEntries(Object.entries(c).filter(([k]) => !Object.hasOwn(b, k)));
// Every card of the day: each brief row with its details, from the part's whole cards or from got, those read (by card:
// {sig: the JSON of the brief row they were read for, data, error}), then a whole card with no brief row (an older
// engine gives none). A row with no details has unread 'loading', and one whose read failed has 'failed' and why.
const dayRows = (d, got) => {
  const whole = new Map(d.cards.map((c) => [keyOf(c), c]));
  const rows = (Array.isArray(d.brief) ? d.brief : []).map((b) => {
    const k = keyOf(b), c = whole.get(k), o = got.get(k);
    if (whole.delete(k)) return { ...c, ...b };
    if (o?.error && o.sig === JSON.stringify(b)) return { ...o.data, ...b, unread: 'failed', why: o.error };
    return o?.data ? { ...o.data, ...b } : { ...b, unread: 'loading' };
  });
  return rows.concat([...whole.values()]);
};
// A row none of whose details were ever read (a whole card always has its rounds).
const bare = (c) => Boolean(c.unread) && !Object.hasOwn(c, 'rounds');
const UNREAD = { loading: 'Loading details…', failed: 'Could not load the details.' };
// The judge's accepted and declined findings of a card: a brief row's own counts, else the sums over its rounds.
const judgedOf = (c) => {
  const js = (Array.isArray(c.rounds) ? c.rounds : []).map((r) => r.judge).filter((j) => j && j.ran === true);
  const of = (k) => (Number.isFinite(c[k]) ? c[k] : js.reduce((a, j) => a + (Number.isFinite(j[k]) ? j[k] : 0), 0));
  return { accepted: of('accepted'), declined: of('declined') };
};
// The details the page read (got: dayRows), for one day; briefs: the brief rows of the last draw with no whole card, by
// card; inView: the rows of cards in view; ctx: the panel's.
const DETAILS = { day: null, got: new Map(), briefs: new Map(), inView: new Set(), io: null, busy: false, ctx: null };
const MOST = 20; // the cards of one GET /landed, as the page server takes them (LANDED_CARDS)
// Before a draw of d: a whole card's details are kept, so it needs no read once newer landings move it out of the part's cards.
function keepDetails(d) {
  if (DETAILS.day !== d.day) { DETAILS.day = d.day; DETAILS.got.clear(); }
  const whole = new Map(d.cards.map((c) => [keyOf(c), c]));
  DETAILS.briefs.clear();
  (Array.isArray(d.brief) ? d.brief : []).forEach((b) => {
    const k = keyOf(b), c = whole.get(k), sig = JSON.stringify(b);
    if (c) DETAILS.got.set(k, { sig, data: detailsOf(c, b) });
    else DETAILS.briefs.set(k, { b, sig });
  });
}
// Ask for the details of the rows in view whose brief row changed or has none: one request at a time, for cards of one
// project. Details already read stay on screen until the new ones come. A failed read is asked again by Retry, or when the brief row changes.
function askDetails() {
  if (DETAILS.busy) return;
  const { got, briefs } = DETAILS;
  const want = Array.from(DETAILS.inView, (li) => li.card).filter((c) => briefs.has(keyOf(c)) && got.get(keyOf(c))?.sig !== briefs.get(keyOf(c)).sig);
  if (!want.length) return;
  const { repo } = want[0], asked = want.filter((c) => c.repo === repo).slice(0, MOST).map((c) => ({ k: keyOf(c), card: c.card, ...briefs.get(keyOf(c)) }));
  DETAILS.busy = true;
  window.fetch(`landed?repo=${encodeURIComponent(repo)}&cards=${encodeURIComponent(asked.map((x) => x.card).join())}`)
    .then((r) => (r.ok ? r.json() : window.DASH_APP.textOrStatus(r).then((t) => Promise.reject(new Error(String(t).trim())))))
    .then((x) => {
      if (!Array.isArray(x?.cards)) throw new Error('The answer has no list of cards.');
      const by = new Map(x.cards.map((c) => [c.card, c]));
      asked.forEach(({ k, card, b, sig }) => got.set(k, by.has(card) ? { sig, data: detailsOf(by.get(card), b) }
        : { sig, data: got.get(k)?.data, error: 'The build machine gave no details of this card.' }));
    })
    .catch((e) => asked.forEach(({ k, sig }) => got.set(k, { sig, data: got.get(k)?.data, error: e?.message || 'no answer' })))
    .then(() => { DETAILS.busy = false; DETAILS.ctx.redraw(); askDetails(); });
}
// Retry: every failed row of the project, as one failed request covers many of them.
function retryDetails(repo) {
  DETAILS.briefs.forEach(({ b }, k) => { const o = DETAILS.got.get(k); if (b.repo === repo && o?.error) DETAILS.got.set(k, { data: o.data }); });
  DETAILS.ctx.redraw();
  askDetails();
}
// Row li, drawn for the first time, tells askDetails when it is in view; in a browser that cannot say, each drawn row is.
function watchRow(li) {
  if (typeof window.IntersectionObserver !== 'function') { DETAILS.inView.add(li); return; }
  DETAILS.io ||= new window.IntersectionObserver((entries) => {
    entries.forEach((e) => DETAILS.inView[e.isIntersecting ? 'add' : 'delete'](e.target));
    askDetails();
  });
  DETAILS.io.observe(li);
}
// The day's landings: the part's count, as the tile shows it; the landing rows only when the part gave no count.
const DAY_COUNT = (d) => (typeof d.count === 'number' && Number.isFinite(d.count) ? d.count : dayRows(d, new Map()).filter(LANDING).length);
// The landings of the rows cs, as n counts them (the part's count): {n, short, usd, est}. short: fewer landing rows are
// in the part than n (an older engine gives only the newest); usd: their sum, null when short or when one has no price (never
// the newest ones' sum as the whole); est: one of them is an estimate.
const SPEND = (cs, n) => {
  const lands = cs.filter(LANDING), short = lands.length !== n;
  return { n, short, usd: short || lands.some((c) => typeof c.usd !== 'number') ? null : lands.reduce((a, c) => a + c.usd, 0), est: lands.some((c) => c.estimate === true) };
};
// A project's landings: byRepo's count for it (the part's), else its landing rows.
const REPO_COUNT = (d, repo, cs) => {
  const o = d.byRepo && typeof d.byRepo === 'object' && Object.prototype.hasOwnProperty.call(d.byRepo, repo) ? d.byRepo[repo] : null;
  return o && typeof o.count === 'number' && Number.isFinite(o.count) ? o.count : cs.filter(LANDING).length;
};
// The rules of Save a record on GitHub, with no page (dashboard-logic.landed.test.mjs). committed: a card that landed a commit,
// whose landed line names one (the only card `conveyor.sh cardissue` files for). fileable: a non-split card whose record
// as a card with no GitHub issue is still kept, which the snapshot shows by giving its body, a string: `cardissue`
// files from that record, and refuses a card whose record was dropped (an old record's body is not given either).
const committed = (c) => c.step === 'landed' && typeof c.sha === 'string' && c.sha !== '';
// What its meta line names as its follow-ups: what its review filed (followups), then what the owner's FILE answers
// filed (asked), each entry an issue number or the card id of a follow-up card (named as it is, with no #).
const followNames = (c) => [...(Array.isArray(c.followups) ? c.followups : []), ...(Array.isArray(c.asked) ? c.asked : [])]
  .flatMap((n) => (Number.isInteger(n) && n > 0 ? [`#${n}`] : typeof n === 'string' && n !== '' ? [n] : []));
const bullet = (s) => typeof s === 'string' && /\S/.test(s) && !/[\r\n\0]/.test(s);
const releaseNotesOf = (c) => {
  if (!committed(c) || c.releaseNotes == null) return null;
  const { status, built, decisions, reason } = c.releaseNotes;
  if (status === 'failed' && typeof reason === 'string' && reason.trim()) return { status, reason };
  if (status === 'ok' && Array.isArray(built) && built.length && built.length <= 4 && built.every(bullet)
    && Array.isArray(decisions) && decisions.every((d) => d && bullet(d.kind) && bullet(d.text))) return { status, built, decisions };
  return { status: 'invalid', reason: 'Release notes data could not be read' };
};
const buildSummary = (c) => {
  const counts = [], d = window.BELT_RULES.doneCount(c.doneWhen);
  if (c.reviews > 0) counts.push(`${c.reviews} ${c.reviews === 1 ? 'review' : 'reviews'}`);
  if (d) counts.push(`${d} Done when`);
  return counts.length ? `Build details (${counts.join(' · ')})` : 'Build details';
};
const fileable = (c) => committed(c) && typeof c.body === 'string' && !window.DASH_APP.needActions.isPart(c);
window.DASH_LANDED_RULES = { committed, fileable, followNames, releaseNotesOf, buildSummary, dayRows };
window.DASH_APP.panel({
  id: 'landed',
  title: 'Landed Today',
  size: 'wide',
  tab: 'overview',
  order: 11,
  closed: true,
  projects: true,
  rows: 5, // the step of its list (ctx.more)
  // The day's landings, not the rows: a split's card keeps its row but not its count, so the panel and the tile agree.
  count: DAY_COUNT,
  isEmpty: (d) => d.cards.length === 0,
  empty(el, ctx) { el.append(ctx.state('empty', 'No card landed today', 'Landed cards show here with their reviews, time and cost.')); },
  error(el, message, ctx) { el.append(ctx.state('error', 'The Board could not read the landed cards', message)); },
  render(el, d, ctx) {
    const h = ctx.h;
    DETAILS.ctx = ctx;
    keepDetails(d);
    const cards = dayRows(d, DETAILS.got);
    // The sum is of the cards it counts: the landings, and only when every landing of the day is in the part (a dash
    // when an older engine gives only the newest, never their sum as the day's).
    // A count of landings and their spend (SPEND), as the day's line and each project's line say them.
    const spent = (s, key) => [h('span', null, `${s.n} ${s.n === 1 ? 'card' : 'cards'}, `), ctx.number(key, s.usd, (v) => (s.short ? 'cost not read for every card yet' : ctx.money(v, s.est))),
      h('span', null, s.short ? '' : ' at list prices')];
    const sum = h('p', 'foot');
    sum.append(h('strong', null, 'Today: '), ...spent(SPEND(cards, DAY_COUNT(d)), 'total'));
    // Count findings and fix rounds by project. Show them only when the project's landings are complete.
    const per = new Map();
    cards.forEach((c) => {
      const t = per.get(c.repo) || { accepted: 0, declined: 0, fixes: 0, cards: [] }, j = judgedOf(c);
      t.cards.push(c);
      t.accepted += j.accepted;
      t.declined += j.declined;
      t.fixes += Number.isFinite(c.fixes) ? c.fixes : 0;
      per.set(c.repo, t);
    });
    const totals = h('div', 'day-totals');
    totals.append(sum);
    const drawn = cards.filter(LANDING).length;
    if (drawn < DAY_COUNT(d)) totals.append(h('p', 'foot', `Showing ${drawn} of ${DAY_COUNT(d)} cards. To see the others, update Conveyor on the build machine.`));
    per.forEach((t, repo) => {
      const li = h('p', 'foot');
      // Its findings and fix rounds: three chips, the judge's two in the tones of its chips (BELT_RULES.JUDGE).
      const J = window.BELT_RULES.JUDGE;
      const s = SPEND(t.cards, REPO_COUNT(d, repo, t.cards));
      li.append(ctx.tag(repo), ...spent(s, `total:${repo}`));
      if (!s.short) li.append(
        ctx.chip(`${t.accepted} ${t.accepted === 1 ? 'finding' : 'findings'} accepted`, J.Accepted.tone), ctx.chip(`${t.declined} declined`, J.Declined.tone),
        ctx.chip(`${t.fixes} ${t.fixes === 1 ? 'fix round' : 'fix rounds'}`, 'quiet'));
      totals.append(li);
    });
    // The rows are kept by card (ctx.list): a new part keeps the row of each card it still has, with its focus and
    // an open tip, and draws again only a card that changed (every card when the panel is drawn whole, ctx.whole).
    const ul = el.querySelector(':scope > ul.rows') || h('ul', 'rows');
    // A split part shut as done on main (`conveyor.sh shut <card> --done`): landed, with no commit to push or file.
    const onMain = (c) => c.step === 'landed' && c.sha === '';
    // The umbrella of a split, closed with its parts still to land: not already fixed (ctx.splitNotBuilt, app-track.js).
    const split = ctx.splitNotBuilt;
    // The record of a card with no GitHub issue (body: the words it came from): its text, folded and formatted (ctx.md:
    // headings, lists, bold, code), and Save a record on GitHub, which files an issue with its title and raw body (`conveyor.sh cardissue`, closed at once: the work is on main), or,
    // once one is filed, its link. Progress and the build machine's answer show through ACT_FEEDBACK.
    const record = (c) => {
      const af = window.ACT_FEEDBACK, fbKey = `landed:${keyOf(c)}:card-issue`;
      const box = h('div', 'row-record'), text = h('details', 'row-body');
      text.append(h('summary', null, 'Card text'), typeof c.body === 'string' && c.body.trim() ? ctx.md(c.body) : h('p', 'row-body-text', 'no text'));
      box.append(text);
      // A card closed as already fixed landed nothing, nor did a split part shut as done on main (`shut <card> --done`:
      // a landed line with no commit), nor a row with no sha read, and `cardissue` files only for a card that landed a
      // commit (a landed line with a sha): no button. Nor for one whose record was dropped (fileable): `cardissue`
      // files from it.
      if (!committed(c)) return box;
      if (typeof c.filedUrl === 'string' && c.filedUrl) {
        const a = h('a', 'issue-link', typeof c.filed === 'number' ? `Filed as #${c.filed}` : 'Filed on GitHub');
        a.href = c.filedUrl; a.target = '_blank'; a.rel = 'noopener';
        box.append(a);
        return box;
      }
      if (!fileable(c)) return box;
      // GitHub for every project: `cardissue` files with gh, whatever the project's issue tracker.
      const b = h('button', 'btn btn-quiet', 'Save a record on GitHub');
      b.type = 'button'; b.dataset.act = 'card-issue'; b.dataset.focus = fbKey;
      b.setAttribute('aria-label', `Save a record on GitHub from card ${c.card}, with its title and text`);
      b.addEventListener('click', () => {
        const ctrl = af?.start({ key: fbKey, focus: fbKey, btn: b, repo: c.repo, page: 'Landed today', dest: 'live', sub: 'landed', multiRepo: true, running: 'Filing', done: 'Filed' });
        ctx.post('control', { action: 'card-issue', args: [c.card], repo: c.repo })
          .then((r) => window.DASH_APP.textOrStatus(r).then((t) => {
            const said = String(t).trim() || `the build machine answered ${r.status}`;
            if (r.ok) ctrl?.ok({ doneText: 'Filed', detail: `Filed: ${said}`, keepDisabled: true });
            else ctrl?.fail({ reason: `Not filed: ${said}` });
          }),
          (e) => {
            const msg = e?.localError || window.DASH_APP.NO_ANSWER;
            ctrl?.lost({ msg });
          });
      });
      box.append(b, h('span', 'row-record-help', "Makes a closed issue with this card's text and commit, so you can find it on GitHub later. It does not start new work."));
      af?.apply(b, fbKey);
      return box;
    };
    // Its reviews in order, one row a review (REVIEWS.row: the state chip, a mark a severity
    // count, the "came back" chip, the judge chips with 0 left out, a chip's findings under the row, why the fix loop
    // ended). The list is kept on the card's row (ctx.list), so an open list stays across a draw. Null for a card with
    // no reviews.
    const reviewRows = (li, c) => {
      const rounds = Array.isArray(c.rounds) ? c.rounds : [];
      if (!rounds.length) return null;
      const ul = li.querySelector(':scope > ul.reviews') || h('ul', 'reviews');
      const done = rounds.map((r, i) => ({ r, key: `${i}:${JSON.stringify(r)}` }));
      ctx.list(ul, done, (x) => x.key, ({ r }) => REVIEWS.row(ctx, c, r, done.length, false), (row) => REVIEWS.rowSync(row, done.length, false, c));
      return ul;
    };
    // A card that landed on a NO-GO: how many findings became follow-ups, as one chip; with one follow-up, a link to it
    // (the meta line names each when there are more). Null for none.
    const followChip = (c) => {
      const ups = Array.isArray(c.followups) ? c.followups : [];
      if ((c.verdict ?? (Array.isArray(c.rounds) ? c.rounds : []).at(-1)?.verdict) !== 'NO-GO' || !ups.length) return null;
      const chip = ctx.chip(`${ups.length} became ${ups.length === 1 ? 'a follow-up' : 'follow-ups'}`, 'info'), repo = ctx.text.repoOf(c);
      const p = h('p', 'row-meta');
      // The link as every issue link is made (ctx.issueLink: issueUrl, falling back to repoUrl/issues/n), with the chip's look.
      const fuItem = ups.length === 1 && Number.isInteger(ups[0]) && ups[0] > 0
        ? { issue: ups[0], ...(typeof c.followupKey === 'string' && c.followupKey ? { issueKey: c.followupKey } : {}), ...(Object.prototype.hasOwnProperty.call(c, 'followupUrl') ? { issueUrl: c.followupUrl } : {}) }
        : null;
      const a = fuItem ? ctx.issueLink(fuItem, repo) : null;
      if (!a || a.tagName !== 'A') { p.append(chip); return p; }
      a.className = `${chip.className} follow-chip`;
      a.replaceChildren(...chip.childNodes);
      p.append(a);
      return p;
    };
    const stateChip = (c) => {
      if (split(c)) return ctx.chip('Split, not built', 'quiet');
      if (c.step === 'closed') return ctx.chip('Already fixed', 'quiet');
      if (onMain(c)) return ctx.chip('Already on main', 'quiet');
      const why = c.pushWhy ?? (c.track?.steps?.[5]?.state === 'failed' ? c.track.reason : null);
      if (why?.startsWith('GitHub did not close the issue')) return ctx.chip('Issue still open', 'bad');
      if (c.pushed) return ctx.chip('Landed and pushed', 'ok');
      return window.UNITS.pushState(c).push === 'in this push' ? ctx.chip('In this push', 'info') : ctx.chip('Waits for the next push', 'warn');
    };
    // On v2, Inspect: the card's Card Inspector (parts/belt-inspect.js), with the card as the row shows it now
    // (li.card), its reviews as its rounds, landed, so no tab has a button. Each draw gives the Inspector the cards
    // again (INSPECT.refresh, at the end), so an open one follows its card.
    // unreadNote: what its tabs say in place of details that are not read.
    const inspected = (x) => Object.assign({}, x, { reviews: Array.isArray(x.rounds) ? x.rounds : [], landed: true }, bare(x) ? { unreadNote: UNREAD[x.unread] } : {});
    const inspectBtn = (li) => {
      const go = h('button', 'btn btn-quiet', 'Inspect');
      go.type = 'button'; go.dataset.act = 'inspect';
      go.title = 'Open the Card Inspector: steps and timeline, reviews, Done when and seats';
      go.addEventListener('click', () => {
        const x = li.card;
        if (x) INSPECT.open(ctx, inspected(x), { from: go, belt: false });
      });
      return go;
    };
    const notesBlock = (notes) => {
      const label = (s) => h('div', 'landed-notes-label', s);
      const text = (s) => ctx.text.fill(h('span'), s, null, new Set(), 'text-sentence');
      if (notes.status !== 'ok') {
        const failed = h('div', 'landed-notes-failed');
        failed.append(label('Release notes not written'), text(notes.reason));
        return failed;
      }
      const box = h('div', 'landed-notes');
      const list = (cls, title, count) => {
        const block = h('div', cls), ul = h('ul');
        const head = h('div', 'landed-note-head');
        head.append(label(title), ctx.chip(String(count), 'quiet'));
        block.append(head, ul);
        box.append(block);
        return ul;
      };
      const built = list('landed-built', 'What it built', notes.built.length);
      for (const s of notes.built) {
        const item = h('li');
        item.append(text(s));
        built.append(item);
      }
      if (notes.decisions.length) {
        const decisions = list('landed-decisions', 'Decisions & other changes', notes.decisions.length);
        for (const d of notes.decisions) {
          const li = h('li');
          const tag = h('strong', 'landed-dec-tag', d.kind);
          tag.title = d.kind;
          li.append(tag, ' ', text(d.text));
          decisions.append(li);
        }
      }
      return box;
    };
    // In the place of the notes: the details are on their way, or their read failed, with Retry.
    const unreadBlock = (li, c) => {
      const line = h('p', 'landed-unread board-from', UNREAD[c.unread]);
      if (c.unread !== 'failed') return line;
      line.title = c.why;
      const b = h('button', 'btn btn-quiet', 'Retry');
      b.type = 'button'; b.dataset.act = 'landed-retry';
      b.setAttribute('aria-label', `Retry: load the details of card ${c.card}`);
      b.addEventListener('click', () => {
        // The button goes with the next draw: the keyboard stays on the row.
        ctx.focusQuiet(li.querySelector(':scope > .landed-build-details > summary'));
        retryDetails(c.repo);
      });
      line.append(' ', b);
      return line;
    };
    const rowIssue = (c) => {
      const repo = window.DASH_APP.needActions.isPart(c) && ctx.text.repoOf(c);
      if (!repo) return ctx.issueLink(c);
      const at = c.name.indexOf('#');
      const parent = ctx.issueLink({ issue: Number(c.name.slice(at + 1)) }, repo);
      const name = h('span', 'issue');
      name.append(c.name.slice(0, at), parent, ctx.text.issueLabel(c).slice(c.name.length));
      return name;
    };
    // The collector gives them newest first.
    const fill = (li, c) => {
      const json = JSON.stringify(c);
      if (li.json === undefined) watchRow(li);
      if (li.json === json && !ctx.whole) return;
      li.json = json;
      const parts = [];
      const head = h('div', 'row-main');
      head.append(rowIssue({ ...c, name: window.UNITS.fixedName(c.name) }), h('span', 'title', c.title || 'untitled'));
      if (typeof c.parent === 'number' && c.parent > 0) head.append(h('span', 'parent', `↳ #${c.parent}`));
      head.append(stateChip(c));
      if (INSPECT.v2()) head.append(inspectBtn(li));
      const meta = h('p', 'row-meta');
      const took = ctx.dur(c.tookSec);
      // When it was picked up and its overall time to the landing; then when it landed.
      meta.append(ctx.tag(c.repo),h('span', null, c.start ? `started ${ctx.when(c.start)}` : 'start not read'), took ? ctx.earlierTip(h('span', null, `${took} overall`), c.earlier) : h('span', null, 'overall time not read'),
        h('span', null, `landed ${ctx.clock(c.time)}`), h('span', null, `${c.reviews} ${c.reviews === 1 ? 'review' : 'reviews'}`), h('span', 'num row-cost', ctx.money(c.usd, c.estimate === true)));
      const ups = window.DASH_LANDED_RULES.followNames(c);
      if (ups.length) meta.append(h('span', null, `follow-ups ${ups.join(' ')}`));
      parts.push(head, meta);
      const notes = releaseNotesOf(c);
      if (c.unread) parts.push(unreadBlock(li, c));
      else if (notes) parts.push(notesBlock(notes));
      // Its rollout actions, beside its push state: what an operator must do, in order, to deploy it. No finding.
      (Array.isArray(c.rollout) ? c.rollout : []).forEach((r) => {
        if (!r || typeof r.action !== 'string') return;
        const rollout = h('div', 'landed-rollout'), title = h('div', 'landed-rollout-head');
        title.append(h('strong', null, '⚠ Before deploy · Rollout action'), h('code', 'rt-path', r.place));
        rollout.append(title);
        for (const [label, value] of [['Action', r.action], ['Without it', r.fails]]) {
          const line = h('div', 'landed-rollout-row');
          line.append(h('strong', null, label), ctx.text.fill(h('span'), value, null, new Set(), 'text-sentence'));
          rollout.append(line);
        }
        parts.push(rollout);
      });
      const details = li.querySelector(':scope > .landed-build-details') || h('details', 'landed-build-details');
      const body = details.querySelector('.landed-build-body') || h('div', 'landed-build-body');
      ctx.patch(details, [h('summary', null, buildSummary(c)), body]);
      parts.push(details);
      if (c.issue === 0 && !bare(c)) parts.push(record(c));
      ctx.patch(li, parts);
      const diagnostics = [reviewRows(body, c), followChip(c)];
      // Its steps are drawn only once it is opened (ctx.trackShell, newest: the row's card of the last draw, li.card);
      // one the owner has open is drawn with them again, and a closed one as its shell, whose steps go until it opens again.
      li.card = c;
      const was = body.querySelector(':scope > details.track-detail');
      if (c.track && (Array.isArray(c.track.records) || Array.isArray(c.track.detail))) {
        diagnostics.push(was && was.open ? ctx.trackDetail(c.track, c.card, null, c.earlier, ctx.text.repoOf(c), c.repo, undefined, c.testSkip)
          : ctx.trackShell(c.track, c.card, c.earlier, () => li.card));
      }
      ctx.patch(body, [...diagnostics, body.querySelector(':scope > .board-foot')]);
      // The card's own lines from the Board: its Done-when check, stalls, split and the seats the Judge picked
      // (panels/board.js, cardFoot).
      window.DASH_APP.cardFoot?.(body, 'landed', c, ctx.redraw, true, ctx);
    };
    const rows = (box, cs) => ctx.list(box, cs, keyOf, () => h('li', 'row'), fill);
    // The cards of one batch (batch: the cards that landed together, in one repo) are one landing: one row that
    // lists them, each with its own row inside. The list pages by landing, so a batch is never cut short.
    const landings = [];
    const batches = new Map();
    cards.forEach((c) => {
      if (!Array.isArray(c.batch) || c.batch.length < 2) { landings.push([c]); return; }
      const k = JSON.stringify([c.repo, c.batch]);
      if (!batches.has(k)) { batches.set(k, []); landings.push(batches.get(k)); }
      batches.get(k).push(c);
    });
    // A landing of one card is that card's row; a batch is one row keyed by its cards, with their rows kept inside it.
    const alone = (cs) => !Array.isArray(cs[0].batch) || cs[0].batch.length < 2;
    const landingKey = (cs) => (alone(cs) ? keyOf(cs[0]) : `batch ${JSON.stringify([cs[0].repo, cs[0].batch])}`);
    const landing = (cs) => {
      if (alone(cs)) return h('li', 'row');
      const li = h('li', 'row batch');
      li.append(ctx.chip(`One landing of ${cs[0].batch.length} cards`, 'quiet'), h('ul', 'rows'));
      return li;
    };
    const show = (ls) => { ctx.list(ul, ls, landingKey, landing, (li, cs) => (alone(cs) ? fill(li, cs[0]) : rows(li.lastChild, cs))); askDetails(); };
    // The list and its Show more box stay in the panel (kept: the box's buttons show this draw's landings), and what is
    // around them is drawn in place (ctx.patch), so a row keeps its focus.
    const box = ctx.more('cards', landings, show, undefined, el.querySelector(':scope > .show-more'));
    ctx.patch(el, [totals, ul, box]);
    if (INSPECT.v2()) INSPECT.refresh(ctx, cards.map(inspected), false);
  },
});
