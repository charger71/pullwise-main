// What the storefront shows for a title the shop can't order (items.order_state, written by the database).
// No DOM, so it loads in Node too.

import { esc } from './util.js';

/** Can customers order this title here? `ask` and `hide` titles can't be; a missing state (old cached pages, sample data) can. */
export const orderable = (item) => (item.order_state ?? 'order') === 'order';

/** Do a card and the title's details show the note? Not on a canceled title: it says that instead. */
export const asksInStore = (item) => !orderable(item) && item.status !== 'canceled';

/** The note that stands in for a title's buttons. `name` tells screen readers which title, where its heading doesn't. */
export const askNote = (name = '') =>
  `<p class="ask-note"><strong>Ask in store${name ? `<span class="visually-hidden"> about ${esc(name)}</span>` : ''}</strong><span>We don’t order this online</span></p>`;

/** The note on a customer's own line: only while the shop hasn't ordered the copy. Such a line can go down, never up. */
export const lineNote = (line) => (line.status === 'open' && asksInStore(line.item) ? 'Ask in store: we don’t order this online' : '');

const FOLLOW_NOTE = { all: 'New issues: Ask in store', some: 'Some new issues: Ask in store' };
/** The note on a follow, from my_follow_notes(): 'all' or 'some' of its open issues can't be ordered. */
export const followNote = (state) => FOLLOW_NOTE[state] ?? '';
