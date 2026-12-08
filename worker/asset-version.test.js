// node worker/asset-version.test.js
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { VERSIONED_PREFIX, BUILD, fingerprintOf, unversioned, versionedResponse, isAdminPage, versionAdminPage } from './asset-version.js';
import { VERSION } from '../admin/version.js';

// The fingerprint is admin/version.js's.
assert.equal(fingerprintOf('v2026.12.08 · 3c5ecc9'), '3c5ecc9');
assert.equal(BUILD, fingerprintOf(VERSION));
assert.match(BUILD, /^[\w-]+$/);
assert.equal(VERSIONED_PREFIX, '/_v/');

// Addresses under the prefix lose it, and say whether their fingerprint is the current one.
const u = (path) => new URL(`https://shop.com${path}`);
let v = unversioned(u('/_v/abc1234/admin/sections/customers.js?x=1'), 'abc1234');
assert.equal(v.url.href, 'https://shop.com/admin/sections/customers.js?x=1');
assert.equal(v.current, true);
assert.equal(unversioned(u('/_v/old0000/js/data.js'), 'abc1234').current, false);
assert.equal(unversioned(u('/admin/admin.js')), null);
assert.equal(unversioned(u('/_v/abc1234')), null); // no file
assert.equal(unversioned(u('/x/_v/abc1234/admin/a.js')), null);

// Current fingerprint: kept for a year; old one: never kept (so an old address can't cache new code).
const ok = (type = 'text/javascript') => new Response('x', { status: 200, headers: { 'Content-Type': type, 'Cache-Control': 'public, max-age=0, must-revalidate', ETag: '"e"' } });
let res = versionedResponse(ok(), '/admin/lib.js', true);
assert.equal(res.headers.get('Cache-Control'), 'public, max-age=31536000, immutable');
assert.equal(res.headers.get('ETag'), '"e"');
assert.equal(await res.text(), 'x');
assert.equal(versionedResponse(ok('text/css'), '/css/site.css', true).headers.get('Cache-Control'), 'public, max-age=31536000, immutable');
assert.equal(versionedResponse(ok(), '/js/vendor/quill/quill.js', true).headers.get('Cache-Control'), 'public, max-age=31536000, immutable');
assert.equal(versionedResponse(ok(), '/admin/lib.js', false).headers.get('Cache-Control'), 'no-cache');
// The per-shop config, files outside the fingerprint, and errors keep their own headers.
const config = new Response('c', { headers: { 'Cache-Control': 'no-cache', ETag: '"c"' } });
assert.equal(versionedResponse(config, '/js/config.js', true), config);
const font = ok('font/woff2');
assert.equal(versionedResponse(font, '/fonts/archivo-black-latin.woff2', true), font);
const missing = new Response('no', { status: 404 });
assert.equal(versionedResponse(missing, '/admin/nope.js', true), missing);

// Only the admin page itself is rewritten.
assert.ok(isAdminPage('/admin/'));
assert.ok(isAdminPage('/admin/index.html'));
assert.ok(!isAdminPage('/admin/style-guide.html'));
assert.ok(!isAdminPage('/admin/admin.js'));
assert.ok(!isAdminPage('/index.html'));

// Its own stylesheets and scripts move under the prefix; other links, outside files and inline scripts don't.
const html = `<link rel="stylesheet" href="base.css"><link rel="stylesheet" href="admin.css">
<script>try{x()}catch(e){}</script><script type="module" src="admin.js"></script><script src="../js/a.js"></script>
<link rel="stylesheet" href="https://cdn.example/x.css"><link rel="icon" href="/favicon.png"><a href="../index.html">Shop</a><a href="style-guide.html">Guide</a>`;
const out = versionAdminPage(html, 'abc1234');
assert.ok(out.includes('<link rel="stylesheet" href="/_v/abc1234/admin/base.css">'));
assert.ok(out.includes('<link rel="stylesheet" href="/_v/abc1234/admin/admin.css">'));
assert.ok(out.includes('<script type="module" src="/_v/abc1234/admin/admin.js"></script>'));
assert.ok(out.includes('<script src="/_v/abc1234/js/a.js"></script>'));
assert.ok(out.includes('<script>try{x()}catch(e){}</script>'));
assert.ok(out.includes('href="https://cdn.example/x.css"'));
assert.ok(out.includes('href="/favicon.png"'));
assert.ok(out.includes('<a href="../index.html">') && out.includes('<a href="style-guide.html">'));

// The real admin page: exactly its two stylesheets and its script move.
const page = versionAdminPage(readFileSync(new URL('../admin/index.html', import.meta.url), 'utf8'), 'abc1234');
assert.deepEqual(page.match(/\/_v\/abc1234\/[^"]+/g), ['/_v/abc1234/admin/base.css', '/_v/abc1234/admin/admin.css', '/_v/abc1234/admin/admin.js']);

console.log('asset version tests passed');
