// Saving the title editor (sections/titles.js). With the distributor rule on, the hourly update can move a title to
// another distributor, code, price and dates while it is open, so a save only writes those that staff changed.

import { must } from '../js/util.js';

/** The fields the distributor rule can change, as stored, from what a form or a title gives for each (`get(name)`). */
export function orderingFields(get) {
  const text = (k) => String(get(k) ?? '').trim() || null;
  const retail = text('retail_price');
  return { sku: text('sku'), retail_price: retail === null ? null : Number(retail), foc_date: text('foc_date'), release_date: text('release_date') };
}

/** The form's `row` without the ordering fields that still say what is stored on `item`. */
export function changedRow(row, item) {
  const stored = orderingFields((k) => item[k]);
  return Object.fromEntries(Object.entries(row).filter(([k, v]) => !(k in stored) || v !== stored[k]));
}

/**
 * Save the form's `row` over `item`, the title as it was when the editor opened (no id: a new title). When the code
 * changed, the old code's listing goes too, or the rule could move the title back onto it; one that the catalog or a
 * distributor's sheet also gave stays.
 * @returns {Promise<{ saved: boolean, deleteError?: Error }>} saved false: the title's distributor or code changed while
 *   it was open, so nothing was written. deleteError: saved, but the old code's listing is still there.
 */
export async function saveTitle(sb, row, item) {
  if (!item.id) {
    await must(sb.from('items').insert(row));
    return { saved: true };
  }
  const patch = changedRow(row, item);
  const newCode = 'sku' in patch;
  const update = sb.from('items').update(patch).eq('id', item.id);
  if (!newCode) {
    await must(update);
    return { saved: true };
  }
  // Only while the title still has the distributor and code it opened with, checked by the update itself.
  const still = (q, k) => (item[k] == null ? q.is(k, null) : q.eq(k, item[k]));
  const rows = await must(still(still(update, 'distributor'), 'sku').select('id'));
  if (!rows.length) {
    const there = await must(sb.from('items').select('id').eq('id', item.id));
    if (!there.length) throw new Error('That title was deleted while it was open.');
    return { saved: false };
  }
  if (item.distributor && item.sku) {
    try {
      await must(sb.from('item_listings').delete()
        .eq('item_id', item.id).eq('distributor', item.distributor).eq('stock_code', item.sku)
        .eq('from_catalog', false).is('last_seen_on', null).is('full_title', null));
    } catch (deleteError) {
      return { saved: true, deleteError };
    }
  }
  return { saved: true };
}
