import assert from 'node:assert/strict';
import { addDays, weekStart, localDate, holdUntil, todayIn, dayIn, lastReserveDay, firstOpenFoc, setShopCloseDay, shopCloseDay, closeDayName, closeTimeName, knownCloseDay, knownCloseTime, timeIn, whenIn, setShopTimeZone, shopTimeZone, shopToday, daysUntil, cutoffPassed, fmtDateIn, fmtTimeIn } from './dates.js';
import * as email from '../supabase/functions/weekly-pull-list/email.js';
import * as push from '../supabase/functions/push-notify/messages.js';

assert.equal(addDays('2026-12-30', 3), '2027-01-02');
assert.equal(addDays('2026-03-08', 1), '2026-03-09'); // across a US DST change
assert.equal(addDays('2026-10-05', -7), '2026-09-28');
assert.equal(localDate('2026-10-05').getDay(), 1);
assert.equal(weekStart('2026-10-07'), '2026-10-04'); // Wednesday -> Sunday
assert.equal(weekStart('2026-10-04'), '2026-10-04');
assert.equal(weekStart('2026-03-10'), '2026-03-08'); // across a DST change
assert.equal(holdUntil('2026-10-01', 30), '2026-10-31');
assert.equal(holdUntil(null), '');
assert.equal(dayIn('2026-10-02T02:30:00Z', 'America/New_York'), '2026-10-01');
assert.match(todayIn('Not/AZone'), /^\d{4}-\d{2}-\d{2}$/);
assert.equal(lastReserveDay('2026-10-12'), '2026-10-10'); // Monday FOC -> Saturday before
assert.equal(lastReserveDay('2026-10-10'), '2026-10-03'); // Saturday FOC -> the Saturday before
// Shops pick the day (Settings → Reservations close on): the last such day before the FOC.
assert.equal(lastReserveDay('2026-10-12', 0), '2026-10-11'); // Monday FOC, closing Sunday -> the day before
assert.equal(lastReserveDay('2026-10-11', 0), '2026-10-04'); // Sunday FOC, closing Sunday -> the Sunday before
assert.equal(lastReserveDay('2026-10-10', 0), '2026-10-04'); // Saturday FOC, closing Sunday -> the Sunday before
assert.equal(lastReserveDay('2026-10-12', 5), '2026-10-09'); // Monday FOC, closing Friday
assert.equal(lastReserveDay('2026-10-12', 1), '2026-10-05'); // Monday FOC, closing Monday -> a week before
assert.equal(lastReserveDay('2026-10-12', 'junk'), '2026-10-10', 'an unknown day means Saturday');
assert.equal(knownCloseDay(null), 6);
assert.equal(knownCloseDay(undefined), 6);
assert.equal(knownCloseDay(7), 6);
assert.equal(knownCloseDay(0), 0);
assert.equal(knownCloseDay('3'), 3);
assert.equal(closeDayName(0), 'Sunday');
assert.equal(closeDayName(6), 'Saturday');
assert.equal(knownCloseTime('18:30:00'), '18:30');
assert.equal(knownCloseTime('00:00:00'), '', 'start of the day is not a close time');
assert.equal(knownCloseTime(null), '');
assert.equal(knownCloseTime('25:00'), '');
assert.equal(closeTimeName(''), 'midnight');
assert.equal(closeTimeName('18:00:00'), '6:00 PM');
assert.equal(closeTimeName('12:15'), '12:15 PM');
assert.equal(closeTimeName('09:05'), '9:05 AM');
// The first open FOC is the earliest one whose close hasn't passed, on every weekday, for every day and time.
for (const day of [0, 1, 2, 3, 4, 5, 6]) {
  for (const [time, now] of [['', '23:59'], ['18:00', '17:59'], ['18:00', '18:00']]) {
    for (let i = 0; i < 14; i++) {
      const today = addDays('2026-10-04', i);
      const first = firstOpenFoc(today, day, time, now);
      const open = (foc) => lastReserveDay(foc, day) > today || (lastReserveDay(foc, day) === today && !(time && now >= time));
      assert.ok(open(first), `${day} ${time}@${now}: ${first} open on ${today}`);
      assert.ok(!open(addDays(first, -1)), `${day} ${time}@${now}: the day before ${first} closed on ${today}`);
    }
  }
}
assert.equal(firstOpenFoc('2026-10-10', 6), '2026-10-11', 'Saturday, closing Saturday midnight: from Sunday on');
assert.equal(firstOpenFoc('2026-10-10', 0), '2026-10-12', 'Saturday, closing Sunday: from Monday on');
assert.equal(firstOpenFoc('2026-10-11', 0, '18:00', '17:00'), '2026-10-12', 'Sunday 5 PM, closing Sunday 6 PM: Monday FOCs still open');
assert.equal(firstOpenFoc('2026-10-11', 0, '18:00', '18:00'), '2026-10-19', 'Sunday 6 PM, closing Sunday 6 PM: Monday FOCs closed');
// The shop's close day and time, as set from settings, are the defaults.
assert.equal(shopCloseDay(), 6);
setShopCloseDay(0, '18:00:00');
assert.equal(lastReserveDay('2026-10-12'), '2026-10-11');
assert.equal(closeDayName(), 'Sunday');
assert.equal(closeTimeName(), '6:00 PM');
setShopCloseDay(undefined, null);
assert.equal(shopCloseDay(), 6);
assert.equal(closeTimeName(), 'midnight');
assert.match(timeIn('Not/AZone'), /^\d{2}:\d{2}$/);
assert.equal(timeIn('America/New_York', new Date('2026-10-01T22:43:00Z')), '18:43');
assert.equal(whenIn('2026-10-01T22:43:00Z', 'America/New_York'), 'Thu, Oct 1, 6:43 PM');
assert.equal(whenIn(null), '');

// The weekly email and push reminders keep their own copies of the date rules (the Edge Function deploys alone);
// make sure it never drifts from the site's.
for (let i = 0; i < 400; i++) {
  const day = addDays('2026-01-01', i);
  assert.equal(email.lastChangeDay(day), lastReserveDay(day), `lastChangeDay ${day}`);
  assert.equal(email.lastChangeDay(day, 0), lastReserveDay(day, 0), `lastChangeDay ${day} (Sunday)`);
  assert.equal(push.lastChangeDay(day, 6), lastReserveDay(day, 6), `push lastChangeDay ${day}`);
  for (const d of [0, 1, 2, 3, 4, 5, 6]) {
    assert.equal(email.lastChangeDay(day, d), lastReserveDay(day, d), `lastChangeDay ${day} (${d})`);
    assert.equal(push.lastChangeDay(day, d), lastReserveDay(day, d), `push lastChangeDay ${day} (${d})`);
  }
  assert.equal(email.addDays(day, 30), addDays(day, 30), `addDays ${day}`);
  assert.equal(email.addDays(day, -7), addDays(day, -7), `addDays ${day}`);
}

// The shop's timezone, shared by the site and the admin: "today" and the cutoffs follow it, not the browser's zone.
assert.equal(shopTimeZone(), undefined, 'the browser zone until set');
setShopTimeZone('Not/AZone');
assert.equal(shopTimeZone(), undefined, 'a typo in settings falls back to the browser zone');
for (const zone of ['Pacific/Kiritimati', 'Pacific/Pago_Pago']) { // a day apart: one of them is never the test machine's date
  setShopTimeZone(zone);
  assert.equal(shopTimeZone(), zone);
  assert.equal(shopToday(), todayIn(zone));
  assert.equal(daysUntil(shopToday()), 0);
  assert.equal(daysUntil(addDays(shopToday(), 3)), 3);
  // A title is open through its last reserve day (shop time) and closed from the day after.
  for (let n = -10; n <= 14; n++) {
    const foc = addDays(shopToday(), n);
    assert.equal(cutoffPassed({ foc_date: foc }), lastReserveDay(foc) < shopToday(), `${zone}: FOC ${foc}`);
  }
}
assert.notEqual(todayIn('Pacific/Kiritimati'), todayIn('Pacific/Pago_Pago'), 'the two zones are a day apart');
assert.equal(cutoffPassed({}), false);
// With a close time, a title is still open on its last day until that time (shop time).
setShopTimeZone('America/New_York');
for (const day of [0, 6]) {
  const foc = addDays(shopToday(), 1);
  const lastIsToday = lastReserveDay(foc, day) === shopToday();
  setShopCloseDay(day, '00:01'); // passed (unless it is the first minute of the day)
  if (lastIsToday && timeIn('America/New_York') >= '00:01') assert.equal(cutoffPassed({ foc_date: foc }), true);
  setShopCloseDay(day, '23:59');
  if (lastIsToday && timeIn('America/New_York') < '23:59') assert.equal(cutoffPassed({ foc_date: foc }), false);
}
{ // whichever weekday today is, closing today at an early time vs midnight
  const today = shopToday();
  const foc = addDays(today, 1);
  const dow = localDate(today).getDay();
  setShopCloseDay(dow, null);
  assert.equal(cutoffPassed({ foc_date: foc }), false, 'closing at midnight today: still open');
  if (timeIn('America/New_York') >= '00:01') {
    setShopCloseDay(dow, '00:01');
    assert.equal(cutoffPassed({ foc_date: foc }), true, 'closing at 12:01 AM today: closed');
  }
}
setShopCloseDay(undefined, null);
setShopTimeZone(undefined);
assert.equal(fmtDateIn('', undefined, 'UTC'), '');
assert.equal(fmtDateIn('2026-10-01', { month: 'short', day: 'numeric' }, 'Pacific/Kiritimati'), new Date('2026-10-01T00:00:00Z').toLocaleDateString(undefined, { month: 'short', day: 'numeric', timeZone: 'UTC' }), 'a plain date is a calendar day in any zone');
assert.notEqual(fmtDateIn('2026-10-01T22:43:00Z', { day: 'numeric' }, 'Pacific/Kiritimati'), fmtDateIn('2026-10-01T22:43:00Z', { day: 'numeric' }, 'America/New_York'));
assert.notEqual(fmtTimeIn('2026-10-01T22:43:00Z', 'America/New_York'), fmtTimeIn('2026-10-01T22:43:00Z', 'America/Chicago'));
console.log('dates ok');
