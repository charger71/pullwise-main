// node js/import/comet.test.js
import assert from 'node:assert/strict';
import { FACTS, mediaRating, seriesFacts, formatType, pageCount } from './comet.js';

assert.deepEqual(FACTS, ['publisher_name', 'imprint_name', 'page_count', 'media_rating', 'adult', 'primary_format_type', 'series_type', 'series_frequency', 'max_issue']);

assert.deepEqual(
  ['T', 'T - TEEN', 'T+ ', 'T+-Teen Plus', 'T+-Teen+', 'M - MATURE', 'E- Everyone', 'Rated T+', 'MG-Middle Grade', 'Parental Advisory', ''].map(mediaRating),
  ['Rated T', 'Rated T', 'Rated T+', 'Rated T+', 'Rated T+', 'Mature', 'All Ages', 'Rated T+', 'MG-Middle Grade', 'Parental Advisory', undefined],
);
assert.equal(mediaRating(null), undefined);
assert.equal(mediaRating('  m '), 'Mature');

assert.deepEqual(seriesFacts({ title: 'X', issue_number: '3 (of 5)', frequency: 'MO' }), { series_type: 'Limited Series', series_frequency: 'Monthly', max_issue: 5 });
assert.deepEqual(seriesFacts({ title: 'BATMAN ANNUAL', issue_number: '1' }), { series_type: 'Annual' });
assert.deepEqual(seriesFacts({ title: 'BATMAN', issue_number: '9' }), {});
assert.deepEqual(seriesFacts({ title: 'BATMAN', issue_number: '1 (one-shot)' }), { series_type: 'One-Shot' });
assert.deepEqual(seriesFacts({ title: 'BATMAN ONE SHOT', issue_number: null }), { series_type: 'One-Shot' });
assert.deepEqual(seriesFacts({ title: 'X', frequency: 'ON' }), { series_type: 'One-Shot', series_frequency: 'Once' });
assert.deepEqual(seriesFacts({ title: 'X', frequency: 'LM' }), { series_type: 'Limited Series' });
assert.deepEqual(seriesFacts({ title: 'X', frequency: 'TM' }), { series_type: 'Ongoing', series_frequency: 'Twice-Monthly' });
assert.deepEqual(seriesFacts({ title: 'X ANNUAL', issue_number: '2 (of 4)' }), { series_type: 'Limited Series', max_issue: 4 }, 'first match wins');

assert.equal(formatType({ coverType: 'SOFTCOVER', category: 'comics' }), 'CB');
assert.equal(formatType({ coverType: 'SOFTCOVER', category: 'trades' }), 'TR');
assert.equal(formatType({ coverType: 'SOFTCOVER', category: 'omnibuses' }), 'TR');
assert.equal(formatType({ coverType: 'SOFTCOVER', category: 'other' }), undefined);
assert.equal(formatType({ coverType: 'HARDCOVER', category: 'other' }), 'HC');
assert.equal(formatType({ code: 'BX', coverType: 'HARDCOVER' }), 'BX', "PRH's own code wins");
assert.equal(formatType({}), undefined);

assert.equal(pageCount('0'), undefined);
assert.equal(pageCount('32'), 32);
assert.equal(pageCount(48), 48);
assert.equal(pageCount('10000'), undefined);
assert.equal(pageCount('3.5'), undefined);
assert.equal(pageCount(''), undefined);
assert.equal(pageCount(null), undefined);
assert.deepEqual(['RATED T+', 'MATURE', 'all ages', 'rated t', 'Rated E'].map(mediaRating), ['Rated T+', 'Mature', 'All Ages', 'Rated T', 'Rated E']);
assert.equal('max_issue' in seriesFacts({ title: 'X', issue_number: '1 (of 99999999999)' }), false);
assert.deepEqual(seriesFacts({ title: 'X', issue_number: '1 (of 99999999999)' }), { series_type: 'Limited Series' });
assert.deepEqual(seriesFacts({ title: 'X', issue_number: '1 (of 0)' }), { series_type: 'Limited Series' });
assert.equal(seriesFacts({ title: 'X', issue_number: '1 (of 9999)' }).max_issue, 9999);
console.log('comet ok');
