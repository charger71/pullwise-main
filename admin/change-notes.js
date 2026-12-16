// The notes above the header saying that a Pullwise default change moved the shop's orders (#admin-change-notes): one per
// change, from admin_startup().default_notes, until someone dismisses it. A dismissed note is gone for the whole shop.

import { $, esc, uid, must, friendlyError } from './lib.js';
import { loadDistributors } from './distributors.js';
import { noteText } from './default-changes.js';

/**
 * @param {Element} box
 * @param {object} opts
 * @param {object[]} [opts.notes]  [{ id, reached, publishers, effective }]; a database without them yet gives nothing
 * @param {boolean} opts.isOwner  only owners open Shop Settings, so only they get the link
 * @param {() => void} [opts.onEmpty]  the last note was dismissed: somewhere else for the focus to go
 */
export async function mountChangeNotes(box, { sb, isOwner, notes, onEmpty }) {
  box.innerHTML = '';
  if (!Array.isArray(notes) || !notes.length) return;
  // The names only make the note nicer to read: without them it shows the distributors' keys.
  const dists = await loadDistributors(sb).then((d) => d.list, () => []);
  for (const note of notes) {
    // A shop that has since turned every distributor off has no order to name.
    const changes = (note.reached ?? []).filter((c) => c.what !== 'order' || note.effective?.order?.length);
    if (changes.length) box.append(noteEl(note, changes, dists));
  }

  function noteEl(note, changes, dists) {
    const el = document.createElement('div');
    const textId = uid('change-note');
    el.className = 'admin-notice admin-notice--change';
    el.innerHTML = `
      <div class="admin-notice__text" id="${textId}">${changes.map((c) => `<p>${esc(noteText(c, { dists, publishers: note.publishers, effective: note.effective }))}</p>`).join('')}</div>
      <div class="admin-notice__actions">
        ${isOwner ? '<a class="btn btn--ghost btn--small" href="#settings/distributors">Review Distributor Settings</a>' : ''}
        <button class="btn btn--ghost btn--small" type="button" aria-describedby="${textId}">Dismiss</button>
        <p class="admin-status admin-status--error" role="alert"></p>
      </div>`;
    const dismiss = $('button', el);
    const error = $('[role="alert"]', el);
    dismiss.addEventListener('click', async () => {
      const focusIsHere = () => [null, document.body, dismiss].includes(document.activeElement);
      dismiss.disabled = true;
      error.textContent = '';
      try {
        await must(sb.rpc('dismiss_default_change', { p_change: note.id }));
      } catch (err) {
        error.textContent = `Not dismissed: ${friendlyError(err)}`;
        dismiss.disabled = false;
        if (focusIsHere()) dismiss.focus();
        return;
      }
      const move = focusIsHere();
      el.remove();
      if (!move) return;
      const next = $('button', box);
      if (next) next.focus();
      else onEmpty?.();
    });
    return el;
  }
}
