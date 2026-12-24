import { input, run, setOutput, summary, warning } from '../_lib/core.mjs'
import { createClient, readEvent, repository } from '../_lib/github.mjs'
import { findPassedRun, pickRun } from './status.mjs'

await run(async () => {
  const workflow = input('workflow', { required: true })
  const sha = input('sha') || process.env.GITHUB_SHA
  if (!/^[0-9a-f]{40}$/.test(sha ?? '')) throw new Error(`sha must be a full commit sha, got "${sha}"`)
  const waitMinutes = Number(input('wait-minutes') || '0')
  if (!Number.isFinite(waitMinutes) || waitMinutes < 0) throw new Error('wait-minutes must be a number of 0 or more')
  const event = input('event') || 'push'
  const repo = repository()
  const client = createClient({ token: input('token', { required: true }) })
  const runsPath = `/repos/${repo}/actions/workflows/${encodeURIComponent(workflow)}/runs?head_sha=${sha}&event=${encodeURIComponent(event)}&per_page=100`

  let result
  try {
    const branch = input('branch') || readEvent().repository?.default_branch
      || (await client.request('GET', `/repos/${repo}`)).default_branch
    result = await findPassedRun({
      findRun: async () => pickRun(await client.paginate(runsPath, data => data.workflow_runs), {
        sha, event, branch, currentRunId: process.env.GITHUB_RUN_ID,
      }),
      listJobs: ({ id }) => client.paginate(`/repos/${repo}/actions/runs/${id}/jobs?per_page=100`, data => data.jobs),
      waitMs: waitMinutes * 60_000,
      pause: ms => new Promise(resolve => { setTimeout(resolve, ms) }),
    })
  } catch (cause) {
    // Unknown counts as not passed: the caller then runs its CI.
    warning(`Cannot read the ${workflow} runs: ${cause instanceof Error ? cause.message : cause}`)
    result = { passed: false, run: null, reason: 'status unknown' }
  }

  const { passed, reason } = result
  const link = result.run ? ` ([run](${result.run.html_url}))` : ''
  console.log(`${workflow} on ${sha}: passed=${passed}, ${reason}${result.run ? `, ${result.run.html_url}` : ''}`)
  summary(passed ? `Reusing green \`${workflow}\` for ${sha}${link}` : `No green \`${workflow}\` to reuse for ${sha}: ${reason}${link}`)
  setOutput('passed', passed)
  setOutput('run-id', passed ? result.run.id : '')
  setOutput('reason', reason)
})
