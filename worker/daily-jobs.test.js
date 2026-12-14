// node worker/daily-jobs.test.js
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { DAILY_CRON, DAILY_JOBS, isDailyRun, lastDue, startDailyJobs, timeOn } from './daily-jobs.js';
import { doneToday } from '../tools/daily-guard.mjs';
import { githubApi } from './daily-jobs.js';

const env = { GITHUB_TOKEN: 'ghtok', GITHUB_REPO: 'me/repo' };
const at = (hhmm, day = '2026-12-15') => Date.parse(`${day}T${hhmm}:00Z`);
const daily = (created, extra = {}) => ({ id: 1, event: 'workflow_dispatch', display_title: 'X (daily)', status: 'completed', conclusion: 'success', created_at: created, html_url: 'https://gh/run/1', ...extra });

/** A fake GitHub: `runs` per workflow file, filtered by the created filter as GitHub does; a dispatch adds a queued run. */
function fake(runs = {}, { now = 0, fail = () => false } = {}) {
  const started = [];
  const fn = async (url, init = {}) => {
    const u = new URL(url);
    const [, file, what] = /^\/repos\/me\/repo\/actions\/workflows\/([a-z-]+\.yml)\/(runs|dispatches)$/.exec(u.pathname);
    assert.equal(init.headers.Authorization, 'Bearer ghtok');
    assert.ok(init.headers['User-Agent']);
    if (fail(file, what)) return new Response('', { status: 500 });
    if (what === 'dispatches') {
      assert.equal(init.method, 'POST');
      assert.deepEqual(JSON.parse(init.body), { ref: 'main', inputs: { daily: true } });
      started.push(file);
      (runs[file] ??= []).push(daily(new Date(fn.now).toISOString(), { status: 'queued', conclusion: null }));
      return new Response(null, { status: 204 });
    }
    const since = Date.parse(u.searchParams.get('created').slice(2));
    assert.ok(since, 'a created filter GitHub can read');
    return new Response(JSON.stringify({ workflow_runs: (runs[file] ?? []).filter((r) => Date.parse(r.created_at) >= since) }));
  };
  return Object.assign(fn, { started, now });
}
const tick = async (f, now) => { f.now = now; return startDailyJobs(env, now, f); };

// What counts as the day's own run.
assert.equal(isDailyRun({ event: 'schedule', display_title: 'Automatic backup' }), true);
assert.equal(isDailyRun({ event: 'workflow_dispatch', display_title: 'Automatic backup (daily)' }), true);
assert.equal(isDailyRun({ event: 'workflow_dispatch', display_title: 'Automatic backup' }), false, 'Run now and dry runs');

// The day runs from the job's time to the next.
const prh = DAILY_JOBS.find((j) => j.file === 'prh-import.yml');
assert.equal(lastDue(prh, at('10:30')), at('10:30'));
assert.equal(lastDue(prh, at('02:12')), at('10:30', '2026-12-14'));

// A whole morning: each job once, in order, at its time.
{
  const runs = {};
  const f = fake(runs);
  const log = [];
  for (let now = at('08:00'); now <= at('13:55'); now += 300000) {
    for (const list of Object.values(runs)) for (const r of list) Object.assign(r, { status: 'completed', conclusion: 'success' });
    for (const file of await tick(f, now)) log.push(`${new Date(now).toISOString().slice(11, 16)} ${file}`);
  }
  assert.deepEqual(log, ['08:15 backup.yml', '10:30 prh-import.yml', '10:45 lunar-import.yml', '11:35 status-report.yml']);
}

// Yesterday's run, a manual run and a dry run don't count; a failed daily run does (GitHub's schedule retries it).
const yesterday = { 'backup.yml': [daily('2026-12-14T08:15:02Z'), daily('2026-12-15T08:16:00Z', { display_title: 'Automatic backup' })] };
assert.deepEqual(await tick(fake(yesterday), at('08:20')), ['backup.yml']);
assert.deepEqual(await tick(fake({ 'backup.yml': [daily('2026-12-15T08:15:02Z', { conclusion: 'failure' })] }), at('08:20')), []);

// A job waits while an earlier one runs, until its latest time.
const done = { 'backup.yml': [daily('2026-12-15T08:15:02Z')], 'prh-import.yml': [daily('2026-12-15T10:30:02Z')] };
const stuck = { ...done, 'lunar-import.yml': [daily('2026-12-15T10:45:02Z', { status: 'in_progress', conclusion: null })] };
assert.deepEqual(await tick(fake(structuredClone(stuck)), at('11:45')), []);
assert.deepEqual(await tick(fake(structuredClone(stuck)), at('11:50')), ['status-report.yml']);

// A start that fails is an error without the token in it, and is tried again at the next tick.
{
  let broken = true;
  const f = fake({}, { fail: (_, what) => broken && what === 'dispatches' });
  await assert.rejects(tick(f, at('08:15')), (err) => /Backup: GitHub answered 500/.test(err.message) && !err.message.includes('ghtok'));
  broken = false;
  assert.deepEqual(await tick(f, at('08:20')), ['backup.yml']);
}
await assert.rejects(startDailyJobs({ GITHUB_REPO: 'me/repo' }, at('08:15'), fake()), /GITHUB_TOKEN/);

// The guard in each workflow: only another run of the same day that succeeded stops a run.
const guard = (runs, now, id = 9) => doneToday(githubApi({ repo: 'me/repo', token: 'ghtok', fetchFn: fake({ 'prh-import.yml': runs }) }), 'prh-import.yml', id, now);
const ok = daily('2026-12-14T10:30:02Z');
assert.equal((await guard([ok], at('02:12')))?.id, 1, 'the schedule arriving after midnight is the day before’s');
assert.equal(await guard([ok], at('10:31')), null, 'the next day');
assert.equal(await guard([ok], at('02:12'), 1), null, 'not itself');
assert.equal(await guard([{ ...ok, conclusion: 'failure' }], at('02:12')), null);
assert.equal(await guard([{ ...ok, display_title: 'Automatic PRH import' }], at('02:12')), null, 'a manual run');
await assert.rejects(doneToday(null, 'ci.yml', 9, 0), /DAILY_JOBS/);

// The workflows, the deploy and this list agree.
const read = (f) => fs.readFileSync(new URL(`../.github/workflows/${f}`, import.meta.url), 'utf8');
for (const job of DAILY_JOBS) {
  const yml = read(job.file);
  assert.match(yml, /^run-name: .*inputs\.daily && '[^']* \(daily\)'/m, `${job.file}: daily runs are marked`);
  assert.match(yml, /^ {6}daily:\n/m, `${job.file}: the daily input`);
  assert.match(yml, /^ {2}actions: read/m, `${job.file}: may read its runs`);
  assert.ok(yml.includes(`run: node tools/daily-guard.mjs ${job.file}\n`), `${job.file}: checks for an earlier run`);
  const after = yml.slice(yml.indexOf('tools/daily-guard.mjs ' + job.file));
  assert.equal((after.match(/- name:/g) ?? []).length, (after.match(/if: steps\.today\.outputs\.skip != 'true'/g) ?? []).length, `${job.file}: every later step stops too`);
  const [, min, hour] = /- cron: '(\d+) (\d+) \* \* \*'/.exec(yml);
  assert.ok(timeOn(0, `${hour.padStart(2, '0')}:${min.padStart(2, '0')}`) > timeOn(0, job.latest), `${job.file}: GitHub's schedule is after the Worker's`);
  assert.ok(yml.includes(`starts this at ${job.at} UTC`), `${job.file}: its comment has the right time`);
}
const deploys = read('deploy.yml').split('\n').filter((l) => l.includes('$WRANGLER deploy'));
assert.deepEqual(deploys.map((l) => l.includes(`--triggers '${DAILY_CRON}'`)), [false, true], 'the main Worker has the cron, the canary doesn’t');

console.log('daily-jobs ok');
