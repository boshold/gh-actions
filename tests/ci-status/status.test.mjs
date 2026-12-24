import assert from 'node:assert/strict'
import { test } from 'node:test'
import { findPassedRun, pickRun } from '../../.github/actions/ci-status/status.mjs'

const MINUTE = 60_000
const sha = 'a'.repeat(40)
const ci = (over = {}) => ({
  id: 5, head_sha: sha, event: 'push', head_branch: 'main', status: 'completed', conclusion: 'success', html_url: 'https://ci.test/5', ...over,
})
const running = ci({ status: 'in_progress', conclusion: null })
const queued = ci({ status: 'queued', conclusion: null })

// `at` returns the run (or null) seen after that many minutes; time only passes in pause.
async function check(at, { waitMinutes = 45, jobs = () => [{ status: 'in_progress' }] } = {}) {
  let time = 0
  const result = await findPassedRun({
    findRun: async () => at(time / MINUTE),
    listJobs: async () => jobs(time / MINUTE),
    waitMs: waitMinutes * MINUTE,
    now: () => time,
    pause: async (ms) => { assert.ok(ms > 0, 'never spins'); time += ms },
    log: () => {},
  })
  return { ...result, minutes: time / MINUTE }
}

test('picks the newest run of the commit, event and branch, never the current run', () => {
  const want = { sha, event: 'push', branch: 'main', currentRunId: '9' }
  assert.equal(pickRun([ci({ id: 6 }), ci({ id: 8, conclusion: 'failure' }), ci({ id: 7 })], want).id, 8)
  assert.equal(pickRun([ci({ id: 9 })], want), null)
  assert.equal(pickRun([ci({ event: 'pull_request' })], want), null)
  assert.equal(pickRun([ci({ head_branch: 'feature' })], want), null)
  assert.equal(pickRun([ci({ head_sha: 'b'.repeat(40) })], want), null)
  assert.equal(pickRun([], want), null)
})

test('a green run passes at once', async () => {
  const result = await check(() => ci())
  assert.deepEqual([result.passed, result.run.id, result.minutes], [true, 5, 0])
})

test('every other conclusion does not pass', async () => {
  for (const conclusion of ['failure', 'cancelled', 'skipped', 'timed_out', 'neutral', 'action_required', 'startup_failure', null]) {
    assert.equal((await check(() => ci({ conclusion }))).passed, false, String(conclusion))
  }
})

test('waits for a queued, running or re-running CI', async () => {
  const green = await check(minute => (minute < 1 ? queued : minute < 14 ? running : ci()))
  assert.equal(green.passed, true)
  assert.ok(green.minutes >= 14 && green.minutes < 15)
  const red = await check(minute => (minute < 14 ? running : ci({ conclusion: 'failure' })))
  assert.equal(red.passed, false)
})

test('waits for a run that appears after the release started, but not for long', async () => {
  assert.equal((await check(minute => (minute < 0.5 ? null : ci()))).passed, true)
  const none = await check(() => null)
  assert.deepEqual([none.passed, none.minutes], [false, 1])
})

test('gives up at the time limit', async () => {
  const result = await check(() => running)
  assert.deepEqual([result.passed, result.minutes], [false, 45])
})

test('gives up when no job runs, so waiting releases cannot block each other', async () => {
  const stuck = await check(() => queued, { jobs: () => [{ status: 'queued' }] })
  assert.deepEqual([stuck.passed, stuck.minutes], [false, 10])
  const gap = await check(minute => (minute < 20 ? running : ci()), {
    jobs: minute => [{ status: minute > 8 && minute < 16 ? 'queued' : 'in_progress' }],
  })
  assert.equal(gap.passed, true, 'a short gap between jobs is fine')
})

test('without waiting it checks once', async () => {
  for (const run of [null, queued, running]) {
    const result = await check(() => run, { waitMinutes: 0 })
    assert.deepEqual([result.passed, result.minutes], [false, 0])
  }
})
