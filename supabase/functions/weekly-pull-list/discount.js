// Copy of js/discount.js (a deployed function cannot import files outside its folder). Keep the two identical: email.test.js checks.
// Pull list discount: the more series a customer follows, the bigger the percent off. Only series
// follows count: titles or covers added to the list one at a time don't, and neither do artist follows. The tiers and the on/off switch live in Shop Settings (settings.discount_tiers and
// settings.discount_enabled); DEFAULT_TIERS only applies if the settings row doesn't have them.
// A tier's `min` is the fewest series that earns it. A copy of this file sits in
// supabase/functions/weekly-pull-list/discount.js for the emails: copy it across after any change.

export const DEFAULT_TIERS = [
  { min: 1, pct: 10 },
  { min: 16, pct: 15 },
  { min: 31, pct: 20 },
  { min: 51, pct: 25 },
];

export const ACTIVE = ['open', 'ordered', 'reordered', 'arrived'];

/** The tiers in force for a settings row, lowest first: none when the program is switched off. */
export function tiersFrom(settings) {
  if (settings?.discount_enabled === false) return [];
  const t = settings?.discount_tiers;
  return (Array.isArray(t) ? t : DEFAULT_TIERS).map(({ min, pct }) => ({ min: Number(min), pct: Number(pct) })).sort((a, b) => a.min - b.min);
}

/** Distinct series the customer follows, from their subscriptions ({ kind, key }); artist follows don't count. */
export function followedSeries(follows = []) {
  return new Set(follows.filter((f) => f.kind === 'series').map((f) => f.key).filter(Boolean)).size;
}

/** The current tier's percent, and what the next tier needs: { pct, next: { pct, more } | null }. */
export function discountFor(count, tiers = DEFAULT_TIERS) {
  const now = [...tiers].reverse().find((t) => count >= t.min) ?? { pct: 0 };
  const next = tiers.find((t) => t.min > count);
  return { pct: now.pct, next: next ? { pct: next.pct, more: next.min - count } : null };
}

/** A line not ordered yet, on a title the shop can't order (Ask in store, or not shown): it won't be ordered, so no total counts it. */
export const askLine = (l) => l.status === 'open' && ['ask', 'hide'].includes(l.item?.order_state);
/** What an estimated total says when it leaves out askLine lines: '' when there are none. */
export const askTotalsNote = (lines) => (lines.some(askLine) ? 'Ask in store titles aren’t counted.' : '');

/** Subtotal at cover price (lines without a price, and askLine lines, are skipped), the discount taken off, and the total, in cents-rounded dollars. */
export function totals(lines, pct) {
  const subtotal = lines.filter((l) => ACTIVE.includes(l.status) && l.item?.price != null && !askLine(l)).reduce((n, l) => n + l.item.price * l.quantity, 0);
  const discount = Math.round(subtotal * pct) / 100;
  return { subtotal, discount, total: Math.round((subtotal - discount) * 100) / 100 };
}
