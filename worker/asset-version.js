// Long-lived caching for the staff admin's scripts and styles.
//
// Cloudflare serves static files with "max-age=0, must-revalidate", so every visit asked again about each of the
// admin's ~30 modules, a chain of round trips 7 deep, even when nothing had changed. Instead the admin page
// (admin/index.html, rewritten here on the way out) loads its files from /_v/<fingerprint>/…, and those answers may be
// kept for a year. The fingerprint is admin/version.js's: a hash of every file under admin/, js/ and css/
// (tools/stamp-version.js), stamped before each deploy, so it changes exactly when that code does and a deploy gives
// every file a new address. Modules import each other by relative paths, so the whole graph follows the prefix.
//
// An address with an older fingerprint (a tab opened before a deploy, loading a screen it hasn't opened yet) gets the
// current file, marked not to be kept, so the old address never caches new code; the admin's update bar (update-check.js)
// reads version.js the same way and offers a reload. Locally, with no Worker, the page loads its files unversioned.

import { VERSION } from '../admin/version.js';

export const VERSIONED_PREFIX = '/_v/';
/** The fingerprint in admin/version.js ("v2026.12.08 · 3c5ecc9" → "3c5ecc9"). */
export const fingerprintOf = (version) => String(version).split('·').pop().trim();
export const BUILD = fingerprintOf(VERSION);
const LONG = 'public, max-age=31536000, immutable';
// Only these folders are in the fingerprint; anything else under the prefix (fonts/, say) keeps its usual headers.
const FINGERPRINTED = /^\/(admin|js|css)\//;
const ADMIN_PAGE = /^\/admin\/(index\.html)?$/;

/** For an address under the prefix: the address without it, and whether its fingerprint is the current one. Else null. */
export function unversioned(url, build = BUILD) {
  const m = url.pathname.match(/^\/_v\/([\w-]+)(\/.*)$/);
  if (!m) return null;
  const plain = new URL(url);
  plain.pathname = m[2];
  return { url: plain, current: m[1] === build };
}

/**
 * The answer for a versioned address, from the answer for its plain one: kept for a year when the fingerprint is
 * current and the file is one it covers; never kept when the fingerprint is old. Anything else (config.js, which the
 * Worker writes per shop; errors) keeps the headers it had.
 */
export function versionedResponse(res, path, current) {
  const generated = path === '/js/config.js';
  if (generated || !res.ok || !FINGERPRINTED.test(path)) return res;
  const headers = new Headers(res.headers);
  headers.set('Cache-Control', current ? LONG : 'no-cache');
  return new Response(res.body, { status: res.status, statusText: res.statusText, headers });
}

export const isAdminPage = (path) => ADMIN_PAGE.test(path);

/** admin/index.html with its own stylesheets and scripts (relative addresses) loaded from the versioned prefix. */
export function versionAdminPage(html, build = BUILD) {
  return html.replace(/(<(?:link|script)\b[^>]*?\b(?:href|src)=")(?![a-z]+:|\/)([^"]+\.(?:css|js))"/gi, (all, start, file) => {
    const path = new URL(file, 'https://x/admin/').pathname;
    return `${start}${VERSIONED_PREFIX}${build}${path}"`;
  });
}
