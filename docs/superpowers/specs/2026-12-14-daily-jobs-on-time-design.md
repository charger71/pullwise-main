# Daily jobs on time: design

**Why.** GitHub starts scheduled workflows 2 to 21 hours late (13 to 17 hours in the week to 2026-12-14). Shops got
distributor changes in the evening and the morning status email arrived at night. Runs started on demand begin in seconds.

**Goals.** Backup, PRH import, Lunar import and status report start in that order near their times; never twice for the
same day; a missed start is noticed. **Not goals:** moving the jobs off GitHub Actions, or changing manual and dry runs.

## Approaches
- **Cloudflare Worker cron trigger (picked).** The Worker already holds a GitHub token for the "Run now" buttons, so no
  new secret, and it can look at GitHub's run list before starting anything.
- **The catalog's `pg_cron`.** Works, but needs a second copy of the token in the database, and reading the answer and
  retrying through `pg_net` is awkward.
- **Earlier GitHub schedules.** The delay changes by many hours from day to day, so no time is safe.

## Design
- `worker/daily-jobs.js` holds the one list of jobs and times: backup 08:15, PRH 10:30, Lunar 10:45, status report 11:35
  UTC. Lunar is done before the shops' 11:20 catalog copy, and the report follows that copy.
- The main Worker's cron (every 5 minutes, 08:00 to 13:55 UTC) starts each due job that has no daily run yet today, with
  the workflow's `daily` input. GitHub's run list is the only state. A failed start is tried again at the next tick.
- A job waits for the ones before it to finish, up to its own limit (status report: 11:50 UTC).
- The canary Worker has no cron: the trigger is a flag on the main Worker's deploy, not in the shared `wrangler.jsonc`.
- GitHub's own schedules stay as a fallback, a little after each job's time. A daily or scheduled run first checks
  (`tools/daily-guard.mjs`) whether the day's run already succeeded, and stops if so. "The day" runs from the job's time to
  its next one, so a schedule that arrives after midnight still belongs to the day before.
- The run's name marks daily runs ("… (daily)"), because GitHub's run list doesn't show inputs. "Run now", dry runs and
  other manual runs have no mark, skip the check and never count.
- The status report has a Daily jobs line: a Problem when a job hasn't started or started over 45 minutes late.

## Limits
- If the token expires the Worker starts nothing; GitHub's late schedule still does the work, and that evening's report
  says the jobs started late. If GitHub itself is down, the only sign is that no report arrives.
