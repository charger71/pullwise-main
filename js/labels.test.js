import { test } from 'node:test';
import assert from 'node:assert/strict';
import { lineStatusChoices } from './labels.js';

test('staff cannot pick Canceled for a line by hand; a line that has it shows it', () => {
  const labels = (current) => lineStatusChoices(current).map(([, label]) => label).filter((l) => ['Canceled', 'Removed'].includes(l));
  assert.deepEqual(labels('open'), ['Removed']);
  assert.deepEqual(labels('cancelled'), ['Removed']);
  assert.deepEqual(labels('title_canceled'), ['Canceled', 'Removed']);
});
