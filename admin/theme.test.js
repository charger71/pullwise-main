// The appearance choice → what is put on <html>, and which color slot custom colors use. node admin/theme.test.js
import assert from 'node:assert/strict';

const store = new Map();
const props = new Map();
globalThis.localStorage = { getItem: (k) => store.get(k) ?? null, setItem: (k, v) => store.set(k, v) };
globalThis.matchMedia = () => ({ matches: false, addEventListener() {} });
globalThis.document = { documentElement: { dataset: {}, style: { setProperty: (k, v) => props.set(k, v), removeProperty: (k) => props.delete(k), getPropertyValue: (k) => props.get(k) ?? '' } } };
const { applyTheme, getTheme, currentMode, applyColors } = await import('./theme.js');
const on = document.documentElement.dataset;

// Pullwise sits on the dark theme, marked as its own skin
applyTheme('pullwise');
assert.equal(getTheme(), 'pullwise');
assert.equal(on.theme, 'dark');
assert.equal(on.skin, 'pullwise');
assert.equal(currentMode(), 'pullwise');

// Leaving it removes the skin
applyTheme('dark');
assert.equal(on.theme, 'dark');
assert.equal('skin' in on, false);
assert.equal(currentMode(), 'dark');

// Custom colors are kept per theme: Dark's don't show under Pullwise
applyColors({ dark: { '--brand-primary': '#ffee00' } });
assert.equal(props.get('--brand-primary'), '#ffee00');
assert.equal(props.get('--on-primary'), '#161616', 'text on a light main color turns dark');
applyTheme('pullwise');
assert.equal(props.has('--brand-primary'), false);
assert.equal(props.has('--on-primary'), false);

// A dark main color gets white text
applyColors({ pullwise: { '--brand-primary': '#102040' } });
assert.equal(props.get('--on-primary'), '#ffffff');

console.log('ok theme');
