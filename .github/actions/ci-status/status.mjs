export const POLL_MS = 20_000
export const APPEAR_MS = 60_000
export const STALL_MS = 10 * 60_000

// Newest run that tested exactly this commit as this event on this branch, never the current run.
export function pickRun(runs, { sha, event, branch, currentRunId }) {
  return runs
    .filter(run => run.head_sha === sha && run.event === event && run.head_branch === branch
      && String(run.id) !== String(currentRunId))
    .reduce((newest, run) => (newest === null || run.id > newest.id ? run : newest), null)
}

// Resolves to { passed, run, reason }. Waits up to waitMs for a missing or unfinished run, and gives up
// when none of its jobs runs for STALL_MS: this job may hold the runner slot they are queued for.
export async function findPassedRun({ findRun, listJobs, waitMs, pause, now = Date.now, log = console.log }) {
  const start = now()
  let active = start
  let announced = null
  for (;;) {
    const run = await findRun()
    const waited = now() - start
    if (run?.status === 'completed') {
      return { passed: run.conclusion === 'success', run, reason: `finished with ${run.conclusion}` }
    }
    if (!run && waited >= Math.min(APPEAR_MS, waitMs)) return { passed: false, run: null, reason: 'no matching run' }
    if (run) {
      if (waited >= waitMs) return { passed: false, run, reason: `still ${run.status}` }
      const jobs = await listJobs(run)
      if (jobs.some(job => job.status === 'in_progress')) active = now()
      if (now() - active >= STALL_MS) return { passed: false, run, reason: 'none of its jobs is running' }
      if (announced !== run.id) log(`Waiting for ${run.html_url}`)
      announced = run.id
    }
    await pause(Math.min(POLL_MS, waitMs - waited))
  }
}
