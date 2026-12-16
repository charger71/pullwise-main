// Admin appearance: "auto" follows the device, or force "light" / "dark" / "pullwise" (the dark theme with the
// marketing site's colors: data-skin="pullwise" on <html>). The choice is saved on the
// staff member's sign-in (user metadata) so it follows them to any device, and cached in
// localStorage so the page can paint in the right theme before anything loads (see the snippet in
// the <head> of index.html and style-guide.html, which does the same lookup).

const KEY = 'admin-theme';
const CHOICES = ['auto', 'light', 'dark', 'pullwise'];
const dark = matchMedia('(prefers-color-scheme: dark)');

export const getTheme = () => {
  try {
    const t = localStorage.getItem(KEY);
    return CHOICES.includes(t) ? t : 'auto';
  } catch {
    return 'auto';
  }
};

function paint(choice) {
  const on = document.documentElement.dataset;
  const skin = choice === 'pullwise';
  on.theme = skin || choice === 'dark' || (choice === 'auto' && dark.matches) ? 'dark' : 'light';
  if (skin) on.skin = 'pullwise';
  else delete on.skin;
  paintColors();
}

// ---- Custom colors -------------------------------------------------------------------------------
// Staff can override the main admin color variables, separately for each theme.
// Inline styles on <html> beat both :root rules in base.css, so clearing them restores the defaults.
const COLORS_KEY = 'admin-colors';
export const COLOR_VARS = [
  ['--brand-primary', 'Main color', 'Tabs, charts, alerts and primary buttons'],
  ['--brand-accent', 'Accent', 'Highlights and badges, and the menu\u2019s current page in Light and Dark'],
  ['--brand-ink', 'Text', 'Body text'],
  ['--brand-paper', 'Page background', 'Behind everything'],
  ['--surface', 'Cards and panels', 'Boxes sitting on the page'],
  ['--header-bg', 'Top bar', 'Background of the bar at the very top'],
  ['--header-fg', 'Top bar text', 'Text and icons on the top bar'],
];
const isHex6 = (v) => /^#[0-9a-f]{6}$/i.test(v ?? '');
const lum = (hex) => {
  const [r, g, b] = [1, 3, 5].map((i) => parseInt(hex.slice(i, i + 2), 16) / 255).map((c) => (c <= 0.03928 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4));
  return 0.2126 * r + 0.7152 * g + 0.0722 * b;
};
export const contrast = (a, b) => { const [x, y] = [lum(a), lum(b)].sort((m, n) => n - m); return (x + 0.05) / (y + 0.05); };

/** All saved overrides: { light: {'--var': '#rrggbb'}, dark: {...}, pullwise: {...} }. */
export function getColors() {
  try {
    const c = JSON.parse(localStorage.getItem(COLORS_KEY));
    return c && typeof c === 'object' ? c : {};
  } catch {
    return {};
  }
}

/** The theme in effect right now: 'light', 'dark' or 'pullwise'. */
export const currentMode = () => document.documentElement.dataset.skin ?? (document.documentElement.dataset.theme === 'dark' ? 'dark' : 'light');

function paintColors() {
  const root = document.documentElement.style;
  const mine = getColors()[currentMode()] ?? {};
  for (const [v] of COLOR_VARS) isHex6(mine[v]) ? root.setProperty(v, mine[v]) : root.removeProperty(v);
  // Text on a fill follows the fill so any pick stays readable.
  for (const [fill, text] of [['--brand-accent', '--on-accent'], ['--brand-primary', '--on-primary']]) {
    const c = mine[fill];
    isHex6(c) ? root.setProperty(text, contrast(c, '#161616') >= contrast(c, '#ffffff') ? '#161616' : '#ffffff') : root.removeProperty(text);
  }
}

/** Show these overrides now and remember them on this device. */
export function applyColors(colors) {
  try {
    localStorage.setItem(COLORS_KEY, JSON.stringify(colors));
  } catch {}
  paintColors();
}

/** Save the overrides on the account. Resolves to an error (or null). */
// Send only this key: Supabase merges it into the account's metadata. Spreading the page-load copy of
// user_metadata would put back whatever else was saved since (a reset undone by the next theme change).
export async function saveColors(sb, user, colors) {
  applyColors(colors);
  const { error } = await sb.auth.updateUser({ data: { admin_colors: colors } });
  return error;
}

/** Show a choice now and remember it on this device. */
export function applyTheme(choice) {
  if (!CHOICES.includes(choice)) choice = 'auto';
  try {
    localStorage.setItem(KEY, choice);
  } catch {}
  paint(choice);
}

// Follow the device when the choice is "auto".
dark.addEventListener('change', () => getTheme() === 'auto' && paint('auto'));

/** On sign-in: the saved choice on the account wins over whatever this device remembered. */
export function syncTheme(user) {
  const meta = user?.user_metadata?.admin_colors;
  if (meta && typeof meta === 'object') try { localStorage.setItem(COLORS_KEY, JSON.stringify(meta)); } catch {}
  const saved = user?.user_metadata?.admin_theme;
  if (CHOICES.includes(saved)) applyTheme(saved);
  else paint(getTheme());
}

/** Choose a theme and save it on the account. Resolves to an error (or null). */
export async function saveTheme(sb, user, choice) {
  applyTheme(choice);
  const { error } = await sb.auth.updateUser({ data: { admin_theme: choice } }); // only this key, as saveColors
  return error;
}
