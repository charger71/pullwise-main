// What the "Follow this series?" dialog shows (storefront, app and Admin → Customers): the next issue still open for
// ordering, from series_follow_preview() in the database, with its cover and dates, and the other open issues that
// come in with it. Each side draws its own markup from these facts.
import { localDate, lastReserveDay } from './dates.js';
import { nameFromKey } from './follow-link.js';

const day = (iso) => localDate(iso).toLocaleDateString('en-US', { weekday: 'short', month: 'short', day: 'numeric' });

/**
 * preview: { label, issues, next, more, ask, ask_covers } from series_follow_preview(), or null when it couldn't be loaded.
 * label: the series name to use when there's no preview. Returns
 *   { name, loaded, next: { title, covers, orderBy, foc, coverUrl, thumbUrl } | null, also: ['#26', …], alsoMore, ask, askCovers }
 *   also: the other open issues added now (up to six); alsoMore: how many more beyond those;
 *   ask: how many open issues the shop can't order (0 from a database that doesn't count them yet), or for an all-covers
 *   follow how many open covers (askCovers true). A database without ask_covers counts issues for both.
 */
export function seriesFollowFacts(preview, { label = 'this series', allCovers = false } = {}) {
  const name = preview?.label || label;
  const n = preview?.next;
  const next = n ? {
    title: [n.title, n.issue_number && `#${n.issue_number}`].filter(Boolean).join(' '),
    covers: allCovers ? (n.covers > 1 ? `All ${n.covers} covers` : 'All covers') : 'Main cover',
    orderBy: n.foc_date ? day(lastReserveDay(n.foc_date)) : '',
    foc: n.foc_date ? day(n.foc_date) : '',
    coverUrl: n.cover_url || '',
    thumbUrl: n.cover_thumb_url || n.cover_url || '',
  } : null;
  const also = (preview?.more ?? []).map((m) => (m.issue_number ? `#${m.issue_number}` : '')).filter(Boolean);
  const askCovers = allCovers && preview?.ask_covers != null;
  return {
    name, loaded: !!preview, next, also, alsoMore: Math.max(0, (preview?.issues ?? 0) - 1 - also.length),
    ask: (askCovers ? preview.ask_covers : preview?.ask) ?? 0, askCovers,
  };
}

/** "#26, #27 and 3 more" */
export const alsoText = (f) => [f.also.join(', '), f.alsoMore && `${f.alsoMore} more`].filter(Boolean).join(' and ');

const moreOpen = (f) => `${f.ask} more open ${f.askCovers ? 'cover' : 'issue'}${f.ask === 1 ? '' : 's'}`;
/** "2 more open issues: ask in store." ("covers" for an all-covers follow), beside the issues a follow adds now. staffAskText is the staff dialog's wording. */
export const askText = (f) => (f.ask ? `${moreOpen(f)}: ask in store.` : '');
export const staffAskText = (f) => (f.ask ? `${moreOpen(f)} can’t be ordered from a distributor you use.` : '');

/** What a series page says is listed: "2 issues listed", else for titles without a number (a one-shot) "1 title listed",
 * a title's covers counted once; '' when nothing is. */
export function seriesListed(items) {
  const issues = new Set(items.map((i) => i.issue_number).filter(Boolean)).size;
  if (issues) return `${issues} ${issues === 1 ? 'issue' : 'issues'} listed`;
  const titles = new Set(items.map((i) => i.title?.trim().toLowerCase()).filter(Boolean)).size;
  return titles ? `${titles} ${titles === 1 ? 'title' : 'titles'} listed` : '';
}

export const NEVER_ADDED = 'Facsimiles and later printings are never added.';

const ROLE_LABEL = { cover: 'Cover artist', creator: 'Writer / artist' };

/** What a follow adds, for the Following lists (storefront, app, Admin → Customers): "Series · main cover", "Cover artist · X-Men only". */
export function followKindText(f) {
  if (f.kind === 'series') return f.all_covers ? 'Series · every cover' : 'Series · main cover';
  if (f.in_series) return `Cover artist · ${f.in_series_label || nameFromKey(f.in_series)} only`;
  return ROLE_LABEL[f.role] ?? '';
}

/** A follow's name in messages: "Peach Momoko on X-Men" for a cover artist followed on one series. */
export const followName = (f) => (f.in_series ? `${f.label} on ${f.in_series_label || nameFromKey(f.in_series)}` : f.label);
