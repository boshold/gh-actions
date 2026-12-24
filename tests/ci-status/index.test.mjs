import assert from 'node:assert/strict'
import { execFile } from 'node:child_process'
import { mkdtemp, readFile, rm, writeFile } from 'node:fs/promises'
import { createServer } from 'node:http'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test } from 'node:test'
import { fileURLToPath } from 'node:url'

const action = fileURLToPath(new URL('../../.github/actions/ci-status/index.mjs', import.meta.url))
const sha = 'a'.repeat(40)
const green = { id: 5, head_sha: sha, event: 'push', head_branch: 'trunk', status: 'completed', conclusion: 'success', html_url: 'https://ci.test/5' }

async function runAction(reply, inputs = {}) {
  const requests = []
  const server = createServer((request, response) => {
    requests.push(request.url)
    const { status = 200, body } = reply
    response.writeHead(status, { 'content-type': 'application/json' }).end(JSON.stringify(body))
  })
  await new Promise(resolve => { server.listen(0, '127.0.0.1', resolve) })
  const dir = await mkdtemp(join(tmpdir(), 'ci-status-'))
  const files = { GITHUB_OUTPUT: join(dir, 'output'), GITHUB_STEP_SUMMARY: join(dir, 'summary'), GITHUB_EVENT_PATH: join(dir, 'event') }
  try {
    await writeFile(files.GITHUB_OUTPUT, '')
    await writeFile(files.GITHUB_EVENT_PATH, JSON.stringify({ repository: { default_branch: 'trunk' } }))
    const env = {
      PATH: process.env.PATH, ...files, GITHUB_API_URL: `http://127.0.0.1:${server.address().port}`,
      GITHUB_REPOSITORY: 'o/r', GITHUB_SHA: sha, GITHUB_RUN_ID: '9', INPUT_WORKFLOW: 'ci.yml', INPUT_TOKEN: 't', ...inputs,
    }
    const { code, stdout } = await new Promise((resolve) => {
      execFile(process.execPath, [action], { env }, (cause, out) => resolve({ code: cause?.code ?? 0, stdout: out }))
    })
    const text = await readFile(files.GITHUB_OUTPUT, 'utf8')
    const outputs = Object.fromEntries([...text.matchAll(/^(.+)<<(EOF_.+)\n([^]*?)\n\2$/gm)].map(([, name, , value]) => [name, value]))
    return { code, stdout, outputs, requests }
  } finally {
    server.close()
    await rm(dir, { recursive: true })
  }
}

test('reports a green push run on the default branch', async () => {
  const { code, outputs, requests } = await runAction({ body: { workflow_runs: [green] } })
  assert.equal(code, 0)
  assert.deepEqual(outputs, { passed: 'true', 'run-id': '5', reason: 'finished with success' })
  assert.deepEqual(requests, [`/repos/o/r/actions/workflows/ci.yml/runs?head_sha=${sha}&event=push&per_page=100`])
})

test('an unreadable status warns and does not pass', async () => {
  const { code, stdout, outputs } = await runAction({ status: 403, body: { message: 'Resource not accessible by integration' } })
  assert.equal(code, 0)
  assert.match(stdout, /::warning::.*HTTP 403/)
  assert.deepEqual(outputs, { passed: 'false', 'run-id': '', reason: 'status unknown' })
})

test('rejects invalid input without passing', async () => {
  for (const inputs of [{ INPUT_SHA: 'abc' }, { 'INPUT_WAIT-MINUTES': 'soon' }]) {
    const { code, outputs } = await runAction({ body: { workflow_runs: [green] } }, inputs)
    assert.equal(code, 1)
    assert.deepEqual(outputs, {})
  }
})
