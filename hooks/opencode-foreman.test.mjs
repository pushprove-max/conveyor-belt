// SPDX-License-Identifier: Apache-2.0
import assert from 'node:assert/strict'
import childProcess from 'node:child_process'
import { test } from 'node:test'
import plugin from './opencode-foreman.js'

test('interactive OpenCode missed startup, waiter checks and pending wakes', async t => {
  const calls = [], hooks = {}, prompts = []
  const sessionID = 'ses_one'
  const session = {
    hook(name, fn) { hooks[name] = fn },
    prompt(input) { prompts.push(input) },
  }
  t.mock.method(childProcess, 'execFile', (path, [action], options, done) => ({
    stdin: {
      on() {},
      end(input) {
        calls.push({ path, action, options, ...JSON.parse(input) })
        done(null, { start: 'instructions', prompt: 'claim', drain: 'wake', check: '' }[action])
      },
    },
  }))
  const context = async id => {
    const system = []
    await hooks.context({ sessionID: id, system })
    return system
  }
  const finished = Promise.withResolvers()
  async function* subscribe() {
    try {
      yield { type: 'session.created', properties: { info: { id: 'child', parentID: sessionID } } }
      yield { type: 'session.created', data: { sessionID } }
      await hooks.prompt({ sessionID, prompt: { text: 'take on foreman role' } })
      assert.deepEqual(await context('child'), [])
      assert.deepEqual(await context(sessionID), [{ text: 'instructions' }, { text: 'claim' }])
      for (const type of ['session.next.tool.called', 'session.next.step.started', 'session.tool.called', 'session.step.started']) {
        yield { type, properties: { sessionID } }
      }
      yield { type: 'session.idle', properties: { sessionID } }
      assert.deepEqual(prompts, [{ sessionID, text: 'wake' }])
      assert.deepEqual(await context(sessionID), [])
      delete session.prompt
      yield { type: 'session.idle', properties: { sessionID } }
      assert.deepEqual(await context(sessionID), [{ text: 'wake' }])
      assert.deepEqual(await context(sessionID), [])
      finished.resolve()
    } catch (error) {
      finished.reject(error)
    }
  }
  await plugin.setup({ location: { directory: '/project' }, session, event: { subscribe } })
  await finished.promise
  assert.deepEqual(calls.map(c => c.action), ['start', 'prompt', 'check', 'check', 'check', 'check', 'drain', 'drain'])
  assert.equal(calls[1].prompt, 'take on foreman role')
  for (const call of calls) {
    assert.match(call.path, /\/conveyor\/opencode-hook\.sh$/)
    assert.equal(call.options.timeout, 15000)
    assert.equal(call.cwd, '/project')
    assert.equal(call.session_pid, process.pid)
    assert.equal(call.session_id, sessionID)
  }
})
