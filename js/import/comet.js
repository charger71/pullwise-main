// COMET names and value mappings for the facts about a book that distributors' sheets send (see
// docs/superpowers/specs/2026-12-13-comet-catalog-format.md). Pure functions: no imports, no I/O.
// Every function answers undefined for "no value", never null: the importers leave a column alone then.

/** The items columns that hold these facts, in a fixed order (apply.js lists them after the fields it always synced). */
export const FACTS = ['publisher_name', 'imprint_name', 'page_count', 'media_rating', 'adult', 'primary_format_type', 'series_type', 'series_frequency', 'max_issue'];

const RATINGS = { T: 'Rated T', 'T+': 'Rated T+', M: 'Mature', E: 'All Ages' };
// COMET's own words, in any case
const RATING_WORDS = { 'RATED T': 'Rated T', 'RATED T+': 'Rated T+', MATURE: 'Mature', 'ALL AGES': 'All Ages' };

/** A sheet's rating ('T+ - TEEN PLUS', 'M-MATURE') as COMET words; a rating we don't know is kept as written. */
export function mediaRating(text) {
  const written = String(text ?? '').trim();
  if (!written) return undefined;
  const code = written.split(/[-–—]/)[0].replace(/\s+/g, '').toUpperCase();
  return RATINGS[code] ?? RATING_WORDS[written.replace(/\s+/g, ' ').toUpperCase()] ?? written;
}

const FREQUENCY = { MO: 'Monthly', TM: 'Twice-Monthly', ON: 'Once' };
const TYPE_BY_FREQUENCY = { ON: 'One-Shot', LM: 'Limited Series', MO: 'Ongoing', TM: 'Ongoing' };

/**
 * What a comic's title, issue number ('3 (of 5)', '1 (one-shot)') and PRH's frequency code say about its series.
 * Keys with no answer are left out.
 */
export function seriesFacts({ title, issue_number, frequency } = {}) {
  const issue = String(issue_number ?? '');
  const name = String(title ?? '');
  const of = /\(\s*of\s+(\d+)\s*\)/i.exec(issue)?.[1];
  const max = of && Number(of) >= 1 && Number(of) <= 9999 ? Number(of) : undefined; // a bigger number would fail the batch
  const code = String(frequency ?? '').trim().toUpperCase();
  const type = (/\(\s*one[- ]?shot\s*\)/i.test(issue) || /\bone[- ]?shot\b/i.test(name) ? 'One-Shot' : null)
    ?? (of ? 'Limited Series' : null)
    ?? (/\bannual\b/i.test(name) ? 'Annual' : null)
    ?? TYPE_BY_FREQUENCY[code];
  return Object.fromEntries(Object.entries({
    series_type: type, series_frequency: FREQUENCY[code], max_issue: max,
  }).filter(([, v]) => v != null));
}

/** The format code: PRH's own when it sends one, else read from Lunar's CoverType and the title's category. */
export function formatType({ code, coverType, category } = {}) {
  const own = String(code ?? '').trim();
  if (own) return own;
  const cover = String(coverType ?? '').trim().toUpperCase();
  if (cover === 'HARDCOVER') return 'HC';
  if (cover === 'SOFTCOVER') return category === 'comics' ? 'CB' : category === 'trades' || category === 'omnibuses' ? 'TR' : undefined;
  return undefined;
}

/** A digital edition (e-book EL, digital download DN or DG): nothing to order or hand over, so the catalog leaves it out. */
export const isDigitalFormat = (code) => ['EL', 'DN', 'DG'].includes(String(code ?? '').trim().toUpperCase());

/** A page count: a whole number from 1 to 9999. */
export function pageCount(v) {
  const s = String(v ?? '').trim();
  if (!/^\d{1,4}$/.test(s)) return undefined;
  const n = Number(s);
  return n >= 1 ? n : undefined;
}
