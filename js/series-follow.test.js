import assert from 'node:assert/strict';
import { seriesFollowFacts, alsoText, askText, staffAskText, followKindText, followName, seriesListed } from './series-follow.js';

// Next open issue with its cover and cutoff: FOC Monday 2026-11-23 → order by Saturday 2026-11-21.
const preview = {
  label: 'ABSOLUTE BATMAN',
  issues: 9,
  next: { title: 'ABSOLUTE BATMAN', issue_number: '25', foc_date: '2026-11-23', cover_url: 'https://x/c.jpg', cover_thumb_url: 'https://x/c-sm.jpg', covers: 4 },
  more: ['26', '27', '28', '29', '30', '31'].map((n) => ({ issue_number: n, foc_date: null })),
};
const f = seriesFollowFacts(preview);
assert.equal(f.name, 'ABSOLUTE BATMAN');
assert.ok(f.loaded);
assert.deepEqual(f.next, { title: 'ABSOLUTE BATMAN #25', covers: 'Main cover', orderBy: 'Sat, Nov 21', foc: 'Mon, Nov 23', coverUrl: 'https://x/c.jpg', thumbUrl: 'https://x/c-sm.jpg' });
assert.equal(f.also.length, 6);
assert.equal(f.alsoMore, 2);
assert.equal(alsoText(f), '#26, #27, #28, #29, #30, #31 and 2 more');

// All covers names the count; one cover says just "All covers".
assert.equal(seriesFollowFacts(preview, { allCovers: true }).next.covers, 'All 4 covers');
assert.equal(seriesFollowFacts({ ...preview, next: { ...preview.next, covers: 1 } }, { allCovers: true }).next.covers, 'All covers');

// No cutoff date yet, no cover, nothing else open.
const one = seriesFollowFacts({ label: 'SAGA', issues: 1, next: { title: 'SAGA', issue_number: '71', foc_date: null }, more: [] });
assert.equal(one.next.orderBy, '');
assert.equal(one.next.thumbUrl, '');
assert.equal(alsoText(one), '');

// Nothing open yet.
const none = seriesFollowFacts({ label: 'BONE', issues: 0, next: null, more: [] });
assert.equal(none.next, null);
assert.ok(none.loaded);

// Preview couldn't load: the button's name, nothing claimed about issues.
const failed = seriesFollowFacts(null, { label: 'SPAWN' });
assert.equal(failed.name, 'SPAWN');
assert.equal(failed.loaded, false);
assert.equal(failed.next, null);

// Open issues the shop can't order; a database without the count (or no preview) counts as none.
assert.equal(seriesFollowFacts({ label: 'BONE', issues: 0, next: null, more: [], ask: 2 }).ask, 2);
assert.equal(seriesFollowFacts({ label: 'BONE', issues: 0, next: null, more: [] }).ask, 0);
assert.equal(failed.ask, 0);
assert.equal(askText({ ...f, ask: 0 }), '');
assert.equal(askText({ ...f, ask: 1 }), '1 more open issue: ask in store.');
assert.equal(askText({ ...f, ask: 3 }), '3 more open issues: ask in store.');
assert.equal(staffAskText({ ...f, ask: 0 }), '');
assert.equal(staffAskText({ ...f, ask: 1 }), '1 more open issue can’t be ordered from a distributor you use.');
assert.equal(staffAskText({ ...f, ask: 2 }), '2 more open issues can’t be ordered from a distributor you use.');

// An all-covers follow counts covers (ask_covers); a main-cover follow, issues. A database without ask_covers counts issues.
const askPreview = { ...preview, ask: 1, ask_covers: 3 };
const allAsk = seriesFollowFacts(askPreview, { allCovers: true });
assert.equal(askText(allAsk), '3 more open covers: ask in store.');
assert.equal(staffAskText(allAsk), '3 more open covers can’t be ordered from a distributor you use.');
assert.equal(askText(seriesFollowFacts({ ...preview, ask: 1, ask_covers: 1 }, { allCovers: true })), '1 more open cover: ask in store.');
assert.equal(askText(seriesFollowFacts(askPreview)), '1 more open issue: ask in store.');
assert.equal(staffAskText(seriesFollowFacts(askPreview)), '1 more open issue can’t be ordered from a distributor you use.');
const oldDb = seriesFollowFacts({ ...preview, ask: 2 }, { allCovers: true });
assert.equal(askText(oldDb), '2 more open issues: ask in store.');
assert.equal(staffAskText(oldDb), '2 more open issues can’t be ordered from a distributor you use.');
assert.equal(seriesFollowFacts({ ...preview, ask: 0, ask_covers: 0 }, { allCovers: true }).ask, 0);

// What a series page says is listed: numbered issues, else titles without a number (a one-shot), else nothing.
const it = (title, issue_number = null, variant = null) => ({ title, issue_number, variant });
assert.equal(seriesListed([it('SAGA', '1'), it('SAGA', '1', 'CVR B'), it('SAGA', '2')]), '2 issues listed');
assert.equal(seriesListed([it('SAGA', '1')]), '1 issue listed');
assert.equal(seriesListed([it('BATMAN ONE SHOT'), it('BATMAN ANNUAL')]), '2 titles listed');
assert.equal(seriesListed([it('BATMAN ONE SHOT')]), '1 title listed');
assert.equal(seriesListed([it('BATMAN ONE SHOT'), it('Batman One Shot ', null, 'CVR B')]), '1 title listed', 'covers of one title count once');
assert.equal(seriesListed([]), '');

// What each follow adds, and its name in messages: a cover artist on one series names the series.
assert.equal(followKindText({ kind: 'series', all_covers: false }), 'Series · main cover');
assert.equal(followKindText({ kind: 'series', all_covers: true }), 'Series · every cover');
assert.equal(followKindText({ kind: 'artist', role: 'creator' }), 'Writer / artist');
assert.equal(followKindText({ kind: 'artist', role: 'cover' }), 'Cover artist');
const momoko = { kind: 'artist', role: 'cover', label: 'Peach Momoko', in_series: 'x men 2024', in_series_label: 'X-MEN' };
assert.equal(followKindText(momoko), 'Cover artist · X-MEN only');
assert.equal(followName(momoko), 'Peach Momoko on X-MEN');
assert.equal(followName({ ...momoko, in_series_label: null }), 'Peach Momoko on X Men 2024');
assert.equal(followName({ kind: 'artist', role: 'cover', label: 'Peach Momoko' }), 'Peach Momoko');

console.log('series-follow: ok');
