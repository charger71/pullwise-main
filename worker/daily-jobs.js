// Starts the daily GitHub Actions jobs on time. GitHub's own schedules run hours late, so the main Worker's cron trigger
// (DAILY_CRON, set by the Deploy workflow; the canary Worker has none) starts them instead, through GitHub's
// workflow dispatch API with the GITHUB_TOKEN Worker secret the catalog's "Run now" buttons use (SETUP.md).
//
// Every tick looks at each job that is due: if GitHub shows no daily run of it since its time today, it is started, so a
// start that failed is tried again at the next tick. A job waits for the ones before it to finish, until its `latest`.
// The workflows' own schedules stay as a fallback, later than these times: a scheduled or daily run stops at once when
// the day's run has already succeeded (tools/daily-guard.mjs), and the status report says when a job started late
// (tools/shop-status.mjs). Both read the jobs and their times from here.

export const DAILY_CRON = '*/5 8-13 * * *';

// In the order they run. `at` and `latest` are UTC. Lunar is done before the shops copy the catalog at 11:20, and the
// report follows that copy, so it doesn't list the morning's new titles as missing from the shops.
export const DAILY_JOBS = [
  { file: 'backup.yml', name: 'Backup', at: '08:15', latest: '08:15' },
  { file: 'prh-import.yml', name: 'PRH import', at: '10:30', latest: '10:40' },
  { file: 'lunar-import.yml', name: 'Lunar import', at: '10:45', latest: '11:15' },
  { file: 'status-report.yml', name: 'Status report', at: '11:35', latest: '11:50' }, // in before 8 a.m. Eastern
];

const DAY = 24 * 3600000;
const CLOCK_SLACK = 60000; // GitHub's clock and ours may differ by a few seconds

/** That day's `hhmm` (UTC), in ms. */
export const timeOn = (now, hhmm) => Date.parse(`${new Date(now).toISOString().slice(0, 10)}T${hhmm}:00Z`);

/** When the job was last due, in ms: today's time, or yesterday's while today's is still to come. */
export function lastDue(job, now) {
  const today = timeOn(now, job.at);
  return today <= now ? today : today - DAY;
}

/**
 * Whether a run (as GitHub lists it) is the day's own: started by this Worker (the workflow's run-name ends in "(daily)")
 * or by GitHub's schedule. "Run now", dry runs and other runs started by hand are not.
 */
export const isDailyRun = (run) => run.event === 'schedule' || (run.event === 'workflow_dispatch' && /\(daily\)$/.test(run.display_title ?? ''));

/** Calls GitHub's Actions API for one repository; throws on anything but a 2xx. Never put the token in an error. */
export function githubApi({ repo, token, fetchFn = fetch }) {
  return async (path, init = {}) => {
    const res = await fetchFn(`https://api.github.com/repos/${repo}/actions/workflows/${path}`, {
      ...init,
      headers: { Authorization: `Bearer ${token}`, Accept: 'application/vnd.github+json', 'X-GitHub-Api-Version': '2022-11-28', 'User-Agent': 'pullwise-daily-jobs', ...(init.body ? { 'Content-Type': 'application/json' } : {}) },
    }).catch(() => null);
    if (!res?.ok) throw new Error(`GitHub answered ${res?.status ?? 'nothing'}`);
    return res;
  };
}

/** The job's daily runs since it was due at `due` (ms), oldest first. */
export async function dailyRuns(gh, job, due) {
  const since = new Date(due - CLOCK_SLACK).toISOString().replace('.000Z', 'Z');
  const res = await gh(`${job.file}/runs?per_page=50&created=${encodeURIComponent(`>=${since}`)}`);
  return ((await res.json()).workflow_runs ?? []).filter(isDailyRun).sort((a, b) => a.created_at.localeCompare(b.created_at));
}

/**
 * One tick: start every job that is due and hasn't run today. Throws when a job couldn't be read or started, after
 * trying the others, so the failure shows in the Worker's cron events; the next tick tries again.
 * @returns the workflow files it started
 */
export async function startDailyJobs(env, now, fetchFn = fetch) {
  if (!env.GITHUB_TOKEN || !env.GITHUB_REPO) throw new Error('Daily jobs not started: the Worker has no GITHUB_TOKEN secret (SETUP.md)');
  const gh = githubApi({ repo: env.GITHUB_REPO, token: env.GITHUB_TOKEN, fetchFn });
  const started = [];
  const problems = [];
  let earlierDone = true;
  for (const job of DAILY_JOBS) {
    const due = timeOn(now, job.at);
    if (now < due) break;
    try {
      const runs = await dailyRuns(gh, job, due);
      if (runs.length) {
        if (runs.some((r) => r.status !== 'completed')) earlierDone = false;
        continue;
      }
      if (earlierDone || now >= timeOn(now, job.latest)) {
        await gh(`${job.file}/dispatches`, { method: 'POST', body: JSON.stringify({ ref: 'main', inputs: { daily: true } }) });
        started.push(job.file);
      }
    } catch (err) {
      problems.push(`${job.name}: ${err.message}`);
    }
    earlierDone = false;
  }
  if (started.length) console.log(`Daily jobs started: ${started.join(', ')}`);
  if (problems.length) throw new Error(`Daily jobs not started: ${problems.join('; ')}`);
  return started;
}
