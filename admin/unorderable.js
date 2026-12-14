// What the staff screens say about a title the shop can't order (items.order_state is 'ask' or 'hide'). They may still
// add such a title for a customer or the shelf, after confirming. The customer site refuses it; the staff screens ask first.

import { orderable } from '../js/order-state.js';

/** The staff note on a search result for such a title. */
export const UNORDERABLE_NOTE = 'We don’t order this from a distributor you use.';

/** After the title's name in the Ordering lists. */
export const CANT_ORDER_PILL = ' <span class="pill pill--warn" title="Not available from the distributors this shop orders from">Can’t order</span>';

/** Instead of saving a number for it. */
export const CANT_ORDER_NOTE = 'This title can’t be ordered from this shop’s distributors.';

/** May this title be added now? True at once when the shop orders it; otherwise asks, and returns the answer. */
export const confirmUnorderable = (item, ask = (text) => confirm(text)) => orderable(item) || ask(`${UNORDERABLE_NOTE}\n\nAdd it anyway?`);
