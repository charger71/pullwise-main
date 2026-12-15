// What a change to the catalog's distributor defaults is, as plain data (no DOM). A JS twin of the catalog's
// _defaults_changes(base, target) in supabase/migrations/20270516000000_catalog_defaults.sql: keep them in step.
//
// Defaults: { ranks: { prh: 1, lunar: 2 }, publishers: { 'dc:issues': 'lunar', 'dc:trades': null } }
// Changes, order first, then publishers by key, issues before trades:
//   { what: 'order', from: [keys], to: [keys] }                      the ranked distributors, first choice first
//   { what: 'issues' | 'trades', publisher, from, to }               a distributor or null (no default; a missing key is null)

const rankedKeys = (defaults) =>
  Object.entries(defaults?.ranks ?? {})
    .filter(([, rank]) => typeof rank === 'number')
    .sort(([ka, a], [kb, b]) => a - b || (ka < kb ? -1 : ka > kb ? 1 : 0))
    .map(([key]) => key);

export function defaultChanges(base, target) {
  const changes = [];
  const from = rankedKeys(base);
  const to = rankedKeys(target);
  if (JSON.stringify(from) !== JSON.stringify(to)) changes.push({ what: 'order', from, to });

  const was = base?.publishers ?? {};
  const now = target?.publishers ?? {};
  const rows = [...new Set([...Object.keys(was), ...Object.keys(now)])].map((key) => ({
    publisher: key.replace(/:[^:]*$/, ''),
    format: key.match(/:([^:]*)$/)?.[1] ?? '',
    from: was[key] ?? null,
    to: now[key] ?? null,
  }));
  const cmp = (a, b) => (a < b ? -1 : a > b ? 1 : 0);
  rows.sort((a, b) => cmp(a.publisher, b.publisher) || cmp(a.format, b.format));
  for (const r of rows) if (r.from !== r.to) changes.push({ what: r.format, publisher: r.publisher, from: r.from, to: r.to });
  return changes;
}
