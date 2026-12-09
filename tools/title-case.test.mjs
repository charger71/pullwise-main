// Buttons and headings are in Title Case (README, Style guide). Checks the text written straight into the markup; words
// worked out at run time (${…}) and screen-reader text, notes, counts and icons inside the element are left out.
import assert from 'node:assert/strict';
import { execSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const SMALL = new Set('a an the and but or nor for of to in on at by from with as vs via per'.split(' '));
const root = fileURLToPath(new URL('..', import.meta.url));
const files = execSync("git ls-files '*.html' 'admin/*.js' 'js/*.js' 'supabase/*.js' 'supabase/*.ts'", { cwd: root, encoding: 'utf8' })
  .trim().split('\n').filter((f) => !/vendor|\.test\.|smoke|help\/articles/.test(f));

/** Words that should start with a capital: every word but the small ones, which need it only at the start. */
export const lowercaseWords = (text) => text.split(/\s+/).filter((w, i) => /^[(“"']*[a-z]/.test(w) && !/\.\w|^h[1-6]\b|hintFold/.test(w.replace(/[(“"')]/g, ''))
  && (i === 0 || !SMALL.has(w.replace(/[^a-z]/gi, '').toLowerCase())));

assert.deepEqual(lowercaseWords('Add to a Pull List'), []);
assert.deepEqual(lowercaseWords('Add to a pull list'), ['pull', 'list']);

const bad = [];
for (const f of files) {
  const t = readFileSync(`${root}${f}`, 'utf8');
  // Plain text only: an icon may come first, and a hidden or note span may follow.
  for (const m of t.matchAll(/<(button|h[1-6]|summary|th)\b(?:[^<>$`]|\$\{[^{}<>]*\})*>(?:\$\{solidIcon\([^)]*\)\}|<svg[^]{0,600}?<\/svg>)?\s*([^<>${}`]+)(?=<\/\1>|<span class="(?:visually-hidden|fold__note|card__meta))/g)) {
    if (/job-log|\d orders?|already in the catalog/.test(m[0])) continue;
    const words = lowercaseWords(m[2].trim().replace(/&\w+;/g, '&'));
    if (words.length && !/^[←\w\W]*\.(pdf|docx)$/.test(m[2])) bad.push(`${f}:${t.slice(0, m.index).split('\n').length} “${m[2].trim()}” (${words.join(', ')})`);
  }
}
assert.equal(bad.length, 0, `Buttons and headings are in Title Case (see Buttons in admin/style-guide.html):\n${bad.join('\n')}`);
console.log('title case tests passed');
