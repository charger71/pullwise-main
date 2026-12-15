// Ordering → Can't Order: reservations for titles the shop can't order from a distributor it uses (staff_cant_order). They are
// left off Place Order, so nobody orders them by mistake; here staff see who is waiting, and mark the copies ordered once they get
// them another way. Shown only while the shop's distributor rule is on (admin/sections/reservations.js).

import { $, $$, esc, must, toast, fmtDate, itemName, sortableTable, solidIcon, friendlyError, fetchAll, setHint } from '../lib.js';
import { titleCell } from '../order-columns.js';
import { loadDistributors, distributorName, cantOrderQuestion, markedText } from '../distributors.js';

const HINT = `Titles customers reserved that no distributor this shop orders from carries, so they aren’t on Place Order. Who Ordered lists the customers, to call them or put the copies aside. If you get the copies another way, order them, then Mark Ordered: they follow the usual path from there (Received, then picked up). A copy whose customer is paused or waiting for approval stays here until they are resumed or approved.`;

const count = (n, one, many) => `${n} ${n === 1 ? one : many}`;
/** The name and number, as Place Order writes them; the cover goes on the line under it. */
const nameOf = (r) => [r.title, r.issue_number && `#${r.issue_number}`].filter(Boolean).join(' ');

/**
 * Draw the tab into body.
 * @param {HTMLElement} body
 * @param {{ sb: object, location: number|null, onCount?: (titles: number) => void }} opts  onCount: the tab's count, after each load
 */
export async function renderCantOrder(body, { sb, location, onCount = () => {} }) {
  setHint(body, HINT);
  body.innerHTML = '<div data-cant aria-busy="true"></div>';
  const box = $('[data-cant]', body);
  let rows = [];

  /**
   * Load and draw the list. After a Mark Ordered, focus: { id, at } puts the keyboard on that title's Mark Ordered, else on the
   * one now in its place (the next title), else the last one, else the list.
   */
  const load = async (focus = null) => {
    let dists;
    box.setAttribute('aria-busy', 'true');
    try {
      [rows, { list: dists }] = await Promise.all([fetchAll(() => sb.rpc('staff_cant_order', { p_location: location })), loadDistributors(sb)]);
    } catch (err) {
      box.removeAttribute('aria-busy');
      box.innerHTML = `<p class="form-error">${esc(friendlyError(err))}</p>`;
      return;
    }
    box.removeAttribute('aria-busy');
    onCount(rows.length);
    if (!rows.length) {
      box.innerHTML = '<p class="empty" tabindex="-1">Every reserved title can be ordered from a distributor you use.</p>';
      if (focus) $('.empty', box).focus();
      return;
    }
    box.innerHTML = `<p class="results-count" tabindex="-1">${count(rows.length, 'title', 'titles')} · ${count(rows.reduce((n, r) => n + r.copies, 0), 'copy', 'copies')}</p>
      <table class="admin-table cards cards--slim order-cards">
        <thead><tr><th scope="col" data-sort="text">Title</th><th scope="col" data-sort="text">Was From</th><th scope="col" class="center" data-sort="num" data-first="desc" data-sort-label="Customers" title="Customers">Cust.</th><th scope="col" class="center" data-sort="num" data-first="desc">Copies</th><th scope="col"><span class="visually-hidden">Who ordered</span></th><th scope="col"><span class="visually-hidden">Mark ordered</span></th></tr></thead>
        <tbody>${rows.map((r) => {
          const name = itemName(r);
          const under = [r.variant, r.release_date && `out ${fmtDate(r.release_date)}`].filter(Boolean).join(' · ');
          return `<tr>
          ${titleCell(r, r.item_id, nameOf(r), { under: under ? `<span class="order-code">${esc(under)}</span>` : '' })}
          <td>${esc(distributorName(dists, r.distributor ?? null))}</td>
          <td class="center card-key card-label">${r.customers}</td>
          <td class="center card-key card-label"><strong>${r.copies}</strong></td>
          <td class="card-foot"><button class="btn btn--ghost btn--small" type="button" data-who="${r.item_id}" aria-label="Who ordered ${esc(name)}">${solidIcon('person', 16)} Who Ordered</button></td>
          <td class="card-foot"><button class="btn btn--green btn--small" type="button" data-mark="${r.item_id}" aria-label="Mark ordered: ${count(r.copies, 'copy', 'copies')} of ${esc(name)}" title="After you’ve ordered the copies another way">${solidIcon('check', 16)} Mark Ordered</button></td>
        </tr>`;
        }).join('')}</tbody>
      </table>`;
    sortableTable($('table', box));
    if (!focus) return;
    const marks = $$('[data-mark]', box);
    (marks.find((b) => Number(b.dataset.mark) === focus.id) ?? marks[focus.at] ?? marks.at(-1)).focus();
  };

  box.addEventListener('click', async (e) => {
    const who = e.target.closest('[data-who]');
    if (who) {
      const { showWhoOrdered } = await import('./titles.js');
      return void showWhoOrdered({ sb }, Number(who.dataset.who));
    }
    const btn = e.target.closest('[data-mark]');
    if (!btn) return;
    const r = rows.find((x) => x.item_id === Number(btn.dataset.mark));
    if (!r || !confirm(cantOrderQuestion(r.copies, itemName(r)))) return;
    btn.disabled = true;
    let n;
    try {
      n = await must(sb.rpc('staff_set_line_status', { p_ids: r.line_ids, p_status: 'ordered', p_from: ['open'] }));
    } catch (err) {
      btn.disabled = false;
      btn.focus(); // a disabled button loses the keyboard
      return void toast(`Not saved: ${friendlyError(err)}`, 'error');
    }
    if (n === r.line_ids.length) toast(`${itemName(r)}: ${markedText([{ quantity: r.copies, status: 'ordered' }])}`);
    else {
      // Fewer than asked: the lines as they are now say how many copies are held back and how many changed meanwhile.
      try {
        toast(`${itemName(r)}: ${markedText(await must(sb.from('reservations').select('quantity,status').in('id', r.line_ids)))}`, 'error');
      } catch {
        toast(`${itemName(r)}: ${n} of ${r.line_ids.length} reservations marked. The others are on hold or changed meanwhile.`, 'error');
      }
    }
    load({ id: r.item_id, at: $$('[data-mark]', box).indexOf(btn) });
  });

  await load();
}
