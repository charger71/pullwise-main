// Run: node admin/filters.test.js
import assert from 'node:assert/strict';
import { searchTerm, customerFilter, titleFilter, listingIds, emailMatch, digitsMatch, anyOf } from './filters.js';

// Search text: characters that could change the filter become spaces.
assert.equal(searchTerm('  Jane,(Smith)  '), 'Jane  Smith');
assert.equal(searchTerm('a%b_c"d\\e'), 'a b c d e');
assert.equal(searchTerm(null), '');
assert.equal(searchTerm('12*34 1***'), '12 34 1', 'a * is a wildcard in ilike: it goes too');

// Customer search: name, email, phone digits, plus each word when asked.
assert.equal(customerFilter(''), '');
assert.equal(customerFilter('Smith'), 'name.ilike.%Smith%,email.ilike.%Smith%');
assert.equal(customerFilter('Smith Jane', { words: true }), 'name.ilike.%Smith Jane%,email.ilike.%Smith Jane%,first_name.ilike.%Smith%,last_name.ilike.%Smith%,first_name.ilike.%Jane%,last_name.ilike.%Jane%');
assert.match(customerFilter('502 555 0100'), /phone_digits\.like\.%5025550100%/);
assert.ok(!customerFilter('x,evil.eq.1').includes(',evil'), 'a comma in the search cannot add a clause');

// Email: exact, case-insensitive, underscores kept (and only match themselves), unsafe addresses left out.
assert.equal(emailMatch('email', 'Jane@Example.com'), 'email.ilike.Jane@Example.com');
assert.equal(emailMatch('to_email', 'john_smith+x@mail.co'), 'to_email.ilike.john\\_smith+x@mail.co');
for (const bad of ['a,b@x.com', 'a(b)@x.com', 'a"b@x.com', 'a b@x.com', 'a%b@x.com', 'a*b@x.com', 'a\\b@x.com', '', '  ', null, undefined]) assert.equal(emailMatch('email', bad), '', `left out: ${bad}`);

// Phone digits: only a run of digits.
assert.equal(digitsMatch('phone_digits', '5025550100'), 'phone_digits.eq.5025550100');
for (const bad of ['', null, '502-555', '1);drop', 'abc']) assert.equal(digitsMatch('phone_digits', bad), '');

// Joining: empty clauses disappear.
assert.equal(anyOf('id.eq.5', '', emailMatch('email', 'a,b'), digitsMatch('phone_digits', '123')), 'id.eq.5,phone_digits.eq.123');
assert.equal(anyOf('', null, undefined), '');
assert.equal(anyOf(['a.eq.1', 'b.eq.2'], 'c.eq.3'), 'a.eq.1,b.eq.2,c.eq.3');


// Title search: every word in search_norm (like the site search), codes as typed.
assert.equal(titleFilter(''), '');
assert.equal(titleFilter('Spider-Man'), 'and(search_norm.like.%spider%,search_norm.like.%man%)');
assert.equal(titleFilter('spiderman'), 'search_norm.like.%spiderman%');
assert.equal(titleFilter('Pokémon 7'), 'and(search_norm.like.%pokemon%,search_norm.like.%7%)');
assert.equal(titleFilter('75960620', { codes: true }), 'search_norm.like.%75960620%,sku.ilike.%75960620%,upc.ilike.%75960620%,isbn.ilike.%75960620%');
assert.ok(!titleFilter('x,evil.eq.1', { codes: true }).includes(',evil'), 'a comma in the search cannot add a clause');
assert.ok(!titleFilter('12*34', { codes: true }).includes('*'), 'no * in the code clauses');

// Another distributor's code: the titles listing it are added by id.
assert.equal(titleFilter('1125DC0412', { codes: true, ids: [4, 9] }), `${titleFilter('1125DC0412', { codes: true })},id.in.(4,9)`);
assert.ok(titleFilter('1125DC0412', { codes: true, ids: [4, 9] }).endsWith(',id.in.(4,9)'));
assert.equal(titleFilter('1125DC0412', { codes: true, ids: [] }), titleFilter('1125DC0412', { codes: true }), 'no ids: unchanged');
assert.equal(titleFilter('saga', { ids: ['1),evil.eq.(1', 2.5, 7] }), 'search_norm.like.%saga%,id.in.(7)', 'only whole numbers go in');

// The titles listing a code: only for code-like text, at most 100, and [] when it can't be read.
{
  const asked = [];
  const client = (answer) => ({
    from: (table) => {
      const call = { table };
      asked.push(call);
      const q = {
        select: (cols) => ((call.select = cols), q),
        ilike: (col, pattern) => ((call.ilike = [col, pattern]), q),
        limit: (n) => ((call.limit = n), typeof answer === 'function' ? answer() : Promise.resolve(answer)),
      };
      return q;
    },
  });
  const rows = { data: [{ item_id: 4 }, { item_id: 9 }, { item_id: 4 }], error: null };
  for (const q of ['', 'dc0', 'Saga', 'Night Sentinel', '  12  ', 'Batman 12', 'spider-man 7', 'Saga 2024', '97817,99(5)', '1***']) assert.deepEqual(await listingIds(client(rows), q), [], `nothing asked for "${q}"`);
  assert.equal(asked.length, 0, 'only one word of 4 characters or more with a digit is looked up');
  assert.deepEqual(await listingIds(client(rows), ' 1125dc0412 '), [4, 9]);
  assert.deepEqual(asked.at(-1), { table: 'item_listings', select: 'item_id', ilike: ['stock_code', '%1125dc0412%'], limit: 100 });
  await listingIds(client(rows), '1125DC*');
  assert.deepEqual(asked.at(-1).ilike, ['stock_code', '%1125DC%'], 'no * wildcard in the pattern');
  assert.equal(asked.length, 2);
  assert.deepEqual(await listingIds(client({ data: null, error: { message: 'Failed to fetch' } }), '1125DC0412'), [], 'an error: no ids');
  assert.deepEqual(await listingIds(client(() => Promise.reject(new TypeError('Failed to fetch'))), '1125DC0412'), [], 'no answer: no ids');
}

console.log('filter tests passed');
