// SPDX-License-Identifier: Apache-2.0
import assert from 'node:assert/strict'
import childProcess from 'node:child_process'
import { mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test } from 'node:test'
import { setImmediate } from 'node:timers/promises'
import plugin from './opencode-foreman.js'

function orca(t, cli) {
  const env = process.env
  process.env = { ...env, ORCA_CLI_COMMAND: cli, ORCA_AGENT_SESSION_ID: 'chat' }
  t.after(() => { process.env = env })
}

test('Orca gets startup, checks and pending wakes without a competing OpenCode wait', async t => {
  orca(t, process.execPath)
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

async function nativeSession(t, prompt, pending = '') {
  orca(t, '/missing/orca')
  t.mock.timers.enable({ apis: ['setTimeout'] })
  const children = [], actions = []
  t.mock.method(childProcess, 'execFile', (_, [action], options, done) => {
    const child = {
      kill: t.mock.fn(() => done({ signal: 'SIGTERM' }, '', '')),
      exit: (code, text = '') => done(code ? { code } : null, '', text),
      stdin: {
        on() {},
        end(input) {
          actions.push([action, JSON.parse(input).wake])
          if (action === 'wait') children.push(child)
          else done(null, action === 'requeue' ? pending : '')
        },
      },
    }
    return child
  })
  const controller = new AbortController()
  t.after(() => controller.abort())
  let next
  async function* subscribe() {
    while (true) yield await new Promise(resolve => { next = resolve })
  }
  await plugin.setup({ session: { hook() {}, prompt }, event: { subscribe }, signal: controller.signal })
  const event = async (type, sessionID = 'one') => {
    next({ type, sessionID })
    await setImmediate()
  }
  const tick = async ms => {
    t.mock.timers.tick(ms)
    await setImmediate()
  }
  await event('session.idle')
  return { event, tick, children, actions, controller }
}

test('an idle session receives later wakes once and deletion stops only its own waiter', async t => {
  const prompt = t.mock.fn()
  const { event, tick, children, actions, controller } = await nativeSession(t, prompt)
  await event('session.tool.called')
  assert.equal(children.length, 1)
  children[0].exit(2, 'wake\n')
  await setImmediate()
  assert.deepEqual(prompt.mock.calls[0].arguments, [{ sessionID: 'one', text: 'wake' }])
  assert.equal(actions.at(-1)[0], 'ack')
  assert.equal(children.length, 1)
  await tick(2000)
  await event('session.created', 'two')
  assert.equal(children.length, 3)
  await event('session.deleted')
  assert.equal(children[1].kill.mock.callCount(), 1)
  assert.equal(children[2].kill.mock.callCount(), 0)
  controller.abort()
  assert.equal(children[2].kill.mock.callCount(), 1)
  await tick(5000)
  assert.equal(children.length, 3)
})

test('three refusals requeue the wake and prevent another wait until drained', async t => {
  const pending = mkdtempSync(join(tmpdir(), 'wake-'))
  t.after(() => rmSync(pending, { recursive: true, force: true }))
  const prompt = t.mock.fn(() => { throw new Error('busy') })
  const { children, tick, actions } = await nativeSession(t, prompt, pending)
  children[0].exit(2, 'still pending\n')
  await setImmediate()
  for (const attempt of [1, 2]) {
    assert.equal(prompt.mock.callCount(), attempt)
    await tick(5000)
  }
  assert.equal(prompt.mock.callCount(), 3)
  assert.deepEqual(actions.at(-1), ['requeue', 'still pending'])
  await tick(2000)
  assert.equal(children.length, 1)
  rmSync(pending, { recursive: true })
  await tick(2000)
  assert.equal(children.length, 2)
  children[1].exit(0)
  await setImmediate()
  await tick(5000)
  assert.equal(children.length, 2)
})

test('empty exit 2 cannot cause an endless restart loop', async t => {
  const { children, tick } = await nativeSession(t, assert.fail)
  for (let i = 0; i < 5; i++) {
    children[i].exit(2)
    await setImmediate()
    await tick(5000)
  }
  assert.equal(children.length, 5)
})
