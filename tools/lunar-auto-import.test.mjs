// node tools/lunar-auto-import.test.mjs
import assert from 'node:assert/strict';
import { sheetList, switchSheetList, sheetUrl, sheetName, summary, FOC_WEEKS, RELEASE_WEEKS, SWITCH_BACK_WEEKS } from './lunar-auto-import.mjs';

// Which sheets: FOC Mondays from today, then this week's Wednesday (even if passed) and the next 4
const tue = sheetList('2026-11-03'); // a Tuesday
assert.equal(tue.length, FOC_WEEKS + RELEASE_WEEKS);
assert.deepEqual(tue.slice(0, 2), [{ kind: 'foc', date: '2026-11-09' }, { kind: 'foc', date: '2026-11-16' }]);
assert.equal(FOC_WEEKS, 52, 'a year of FOC sheets: everything Lunar has posted');
assert.deepEqual(tue[FOC_WEEKS - 1], { kind: 'foc', date: '2027-11-01' });
assert.deepEqual(tue.slice(FOC_WEEKS).map((s) => s.date), ['2026-11-04', '2026-11-11', '2026-11-18', '2026-11-25', '2026-12-02']);
assert.equal(sheetList('2026-11-09')[0].date, '2026-11-09', 'on a Monday, that day\'s FOC sheet');
assert.equal(sheetList('2026-11-06').find((s) => s.kind === 'release').date, '2026-11-04', 'on a Friday, the Wednesday just gone');
assert.equal(sheetList('2026-11-04').find((s) => s.kind === 'release').date, '2026-11-04', 'on a Wednesday, that day');
assert.equal(sheetList('2026-11-08').find((s) => s.kind === 'release').date, '2026-11-11', 'on a Sunday, the coming Wednesday');

// --switch-dc: the usual sheets, then past FOC Mondays, most recent first
const back = switchSheetList('2026-11-22'); // a Sunday
assert.equal(back.length, FOC_WEEKS + RELEASE_WEEKS + SWITCH_BACK_WEEKS);
assert.deepEqual(back.slice(FOC_WEEKS + RELEASE_WEEKS, FOC_WEEKS + RELEASE_WEEKS + 2), [{ kind: 'foc', date: '2026-11-16' }, { kind: 'foc', date: '2026-11-09' }]);
assert.equal(back[0].date, '2026-11-23');
assert.equal(switchSheetList('2026-11-23')[FOC_WEEKS + RELEASE_WEEKS].date, '2026-11-16', 'on a Monday, the one before');

// Links and names
assert.equal(sheetUrl({ kind: 'foc', date: '2026-11-09' }), 'https://www.lunardistribution.com/home/productdatafile?foc=11/9/2026');
assert.equal(sheetUrl({ kind: 'release', date: '2027-01-06' }), 'https://www.lunardistribution.com/home/productdatafile?release=1/6/2027');
assert.equal(sheetName({ kind: 'foc', date: '2026-11-09' }), 'FOC Nov 9');
assert.equal(sheetName({ kind: 'release', date: '2026-11-04' }), 'Release Nov 4');

// Recent Runs line
assert.equal(summary([
  { sheet: 'FOC Nov 9', added: 120, updated: 4, unchanged: 300, skipped: 30, covers: 118, coversMissing: 2 },
  { sheet: 'FOC Dec 28', missing: true },
  { sheet: 'Release Nov 4', added: 0, updated: 12, unchanged: 400, skipped: 25, covers: 0, coversMissing: 0 },
  { sheet: 'Release Nov 11', error: 'timed out' },
]), 'Lunar, 2 of 4 sheets: 120 added, 16 refreshed, 700 unchanged, 55 skipped, 118 covers, 2 without a cover yet. not out yet: FOC Dec 28. failed: Release Nov 11: timed out');

assert.equal(summary([
  { sheet: 'Release Nov 18', added: 0, updated: 5, unchanged: 474, skipped: 84, upcClashes: ['one', 'two'] },
]), "Lunar, 1 of 1 sheets: 0 added, 5 refreshed, 474 unchanged, 84 skipped, 2 kept their UPC (the sheet's is on another title)");

assert.equal(summary([{ sheet: 'FOC Nov 23', added: 3, updated: 0, unchanged: 10, skipped: 1, switched: 2 }]),
  'Lunar, 1 of 1 sheets: 3 added, 0 refreshed, 10 unchanged, 1 skipped, 2 DC titles switched from PRH');

assert.equal(summary([{ sheet: 'FOC Nov 23', added: 3, updated: 0, unchanged: 10, skipped: 1, listed: 4 }, { sheet: 'FOC Nov 30', added: 0, updated: 0, unchanged: 0, skipped: 0, listed: 1 }]),
  "Lunar, 2 of 2 sheets: 3 added, 0 refreshed, 10 unchanged, 1 skipped, 5 listed on another distributor's title");

// Many sheets not out yet (most of a year far out): a count, not every name
assert.equal(summary([{ sheet: 'FOC Nov 23', added: 1, updated: 0, unchanged: 0, skipped: 0 }, ...['A', 'B', 'C', 'D'].map((sheet) => ({ sheet, missing: true }))]),
  'Lunar, 1 of 5 sheets: 1 added, 0 refreshed, 0 unchanged, 0 skipped. not out yet: 4 sheets');

console.log('lunar auto-import tests passed');
