// The menu's keyboard shortcuts: m opens the menu, then a letter opens a screen (admin.js); / is the search box
// (search.js). Staff can turn them off on their device (Staff → My Account). No imports, so Node can test it.

export const KEYS = {
  dashboard: 'd', analytics: 'a', reservations: 'o', customers: 'c', chat: 'h', notifications: 'n', titles: 't', series: 's',
  emails: 'e', pages: 'p', news: 'w', events: 'v', media: 'm', faq: 'f', qr: 'q', surveys: 'u', import: 'i', settings: 'g',
  locations: 'l', staff: 'r', backup: 'b', help: '?',
};

const STORE = 'admin-shortcuts';
export const shortcutsOn = () => {
  try {
    return localStorage.getItem(STORE) !== 'off';
  } catch {
    return true;
  }
};

/** Show or hide the key letters to match the switch. */
export function showShortcuts() {
  if (!globalThis.document) return;
  const on = shortcutsOn();
  document.body.classList.toggle('keys-off', !on);
  document.querySelectorAll('#admin-nav-list a').forEach((a) => {
    const key = KEYS[a.hash.slice(1)];
    if (on && key) a.setAttribute('aria-keyshortcuts', key);
    else a.removeAttribute('aria-keyshortcuts');
  });
}

export function setShortcuts(on) {
  try {
    if (on) localStorage.removeItem(STORE);
    else localStorage.setItem(STORE, 'off');
  } catch {
    /* remembering is optional */
  }
  showShortcuts();
}

/** The character a shortcut may act on, lower-cased; '' when this key press is not one (typing, a dialog, a modifier). */
export function plainKey(e) {
  if (!shortcutsOn() || e.ctrlKey || e.metaKey || e.altKey || e.defaultPrevented || e.repeat || e.key?.length !== 1) return '';
  if (e.target.closest?.('input, textarea, select, [contenteditable="true"], .ql-editor, dialog[open]')) return '';
  if (globalThis.document?.querySelector('dialog[open]')) return '';
  return e.key.toLowerCase();
}
