#!/usr/bin/env node
// The first check of a daily job's workflow: has the day's run already succeeded? The Worker starts each job on time
// (worker/daily-jobs.js) and GitHub's own schedule, hours late, starts it again; this makes that second run stop.
// Writes skip=true or skip=false to the step's outputs. Runs started by hand don't use it.
//
//   node tools/daily-guard.mjs backup.yml
//
// "The day" is from the job's time to its next one, so a schedule that arrives after midnight belongs to the day before.
// When GitHub can't be read, a run the Worker started goes ahead (it is the day's first), and a scheduled one fails, so
// GitHub emails rather than the job running twice or a missed day passing unseen.
// Needs GITHUB_TOKEN with actions: read.

import fs from 'node:fs';
import { fileURLToPath } from 'node:url';
import { DAILY_JOBS, dailyRuns, githubApi, lastDue } from '../worker/daily-jobs.js';

const pause = (ms) => new Promise((r) => setTimeout(r, ms));

/** The day's earlier successful run of this job, or null. `runId` is the run asking. */
export async function doneToday(gh, file, runId, now) {
  const job = DAILY_JOBS.find((j) => j.file === file);
  if (!job) throw new Error(`${file} is not in DAILY_JOBS (worker/daily-jobs.js)`);
  const runs = await dailyRuns(gh, job, lastDue(job, now));
  return runs.find((r) => String(r.id) !== String(runId) && r.conclusion === 'success') ?? null;
}

async function main(file) {
  const gh = githubApi({ repo: process.env.GITHUB_REPOSITORY, token: process.env.GITHUB_TOKEN });
  let done = null;
  for (let attempt = 1; ; attempt++) {
    try {
      done = await doneToday(gh, file, process.env.GITHUB_RUN_ID, Date.now());
      break;
    } catch (err) {
      if (attempt < 3) { await pause(5000 * attempt); continue; }
      if (process.env.GITHUB_EVENT_NAME === 'schedule') throw new Error(`Couldn't check whether today's run is done: ${err.message}`);
      console.log(`Couldn't check for an earlier run (${err.message}); going ahead.`);
      break;
    }
  }
  const message = done ? `Already done today: ${done.html_url}. Nothing to do.` : 'No successful run yet today: going ahead.';
  console.log(message);
  if (process.env.GITHUB_OUTPUT) fs.appendFileSync(process.env.GITHUB_OUTPUT, `skip=${!!done}\n`);
  if (done && process.env.GITHUB_STEP_SUMMARY) fs.appendFileSync(process.env.GITHUB_STEP_SUMMARY, `${message}\n`);
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  await main(process.argv[2]).catch((err) => {
    console.error(`✗ ${err.message}`);
    process.exit(1);
  });
}
