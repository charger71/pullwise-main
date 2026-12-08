// The columns the Ordering lists share (Store Order, Place Order and its Past orders, Received, Re-order), defined once so
// every list shows them in the same order with the same headings. A list leaves out the ones it has no use for.

import { esc, titleLink } from './lib.js';

/** In display order. key → [heading, the full name when the heading is short, sort type ('' for none)]. */
const COLUMNS = {
  title: ['Title', '', 'text'],
  publisher: ['Pub.', 'Publisher', 'text'],
  distributor: ['Dist.', 'Distributor', 'text'],
  out: ['Out', '', 'text'],
  customers: ['Cust.', 'Customers', 'num'],
  store: ['Store', '', 'num'],
  copies: ['Copies', '', 'num'],
  sent: ['Sent', '', 'num'],
  change: ['Chg.', 'Change', 'num'],
};

/**
 * The headings for these columns, always in the shared order.
 * @param {string[]} keys
 * @param {{ named?: boolean }} [opts]  named: data-sort carries the column's key (a list that sorts its own data)
 */
export const orderHead = (keys, { named = false } = {}) =>
  Object.entries(COLUMNS)
    .filter(([key]) => keys.includes(key))
    .map(([key, [label, full, sort]]) => {
      const num = sort === 'num';
      return `<th scope="col"${num ? ' class="center"' : ''}${sort ? ` data-sort="${named ? key : sort}"` : ''}${num ? ' data-first="desc"' : ''}${full ? ` data-sort-label="${full}" title="${full}"` : ''}>${label}</th>`;
    })
    .join('');

/** A title's code: the barcode (UPC, or a book's ISBN), else the distributor's own code. */
export const productCode = (item) => item.upc || item.isbn || item.sku || '';

/** The title's cell: its name (a link to its details), then its code in small print. Sorts by the name alone. */
export const titleCell = (item, id, name, { pill = '', under = '' } = {}) => {
  const code = productCode(item);
  return `<td class="card-title" data-sort="${esc(name)}">${titleLink(id, name)}${pill}${code ? `<span class="order-code"><span class="visually-hidden">UPC / SKU: </span>${esc(code)}</span>` : ''}${under}</td>`;
};

/** The cells after the title: publisher and, when given, the distributor's name. */
export const aboutCells = (item, distributor) =>
  `<td>${esc(item.publisher ?? '')}</td>${distributor == null ? '' : `<td>${esc(distributor)}</td>`}`;
