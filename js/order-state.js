// What the storefront shows for a title the shop can't order (items.order_state, written by the database).
// No DOM, so it loads in Node too.

import { esc } from './util.js';

/** Can customers order this title here? `ask` and `hide` titles can't be; a missing state (old cached pages, sample data) can. */
export const orderable = (item) => (item.order_state ?? 'order') === 'order';

/** The note that stands in for a title's buttons. `name` tells screen readers which title, where its heading doesn't. */
export const askNote = (name = '') =>
  `<p class="ask-note"><strong>Ask in store${name ? `<span class="visually-hidden"> about ${esc(name)}</span>` : ''}</strong><span>We don’t order this online</span></p>`;
