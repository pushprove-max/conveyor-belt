// SPDX-License-Identifier: Apache-2.0
import assert from 'node:assert/strict'
import childProcess from 'node:child_process'
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, symlinkSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join, resolve } from 'node:path'
import { test } from 'node:test'
import { setImmediate } from 'node:timers/promises'
import { fileURLToPath } from 'node:url'
import plugin from './opencode-foreman.js'

const REPO_ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..')

function withTmux(t, tmux = '/tmp/ct/tmux.sock,1,0', pane = '%1') {
  const saved = { TMUX: process.env.TMUX, TMUX_PANE: process.env.TMUX_PANE }
  t.after(() => {
    for (const [k, v] of Object.entries(saved)) {
      if (v === undefined) delete process.env[k]
      else process.env[k] = v
    }
  })
  if (tmux === null) delete process.env.TMUX
  else process.env.TMUX = tmux
  if (pane === null) delete process.env.TMUX_PANE
  else process.env.TMUX_PANE = pane
}

test('startup, checks and pending wakes share one OpenCode wait', async t => {
  withTmux(t)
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
        if (action === 'wait') return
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
  const hooksCalled = calls.filter(c => c.action !== 'wait')
  const nonState = hooksCalled.filter(c => c.action !== 'state')
  assert.equal(calls.length - hooksCalled.length, 1)
  assert.deepEqual(nonState.map(c => c.action), ['start', 'prompt', 'check', 'check', 'check', 'check', 'drain', 'drain'])
  assert.equal(nonState[1].prompt, 'take on foreman role')
  assert.deepEqual(
    hooksCalled.filter(c => c.action === 'state').map(c => [c.session_id, c.state, c.detail]),
    [
      [sessionID, 'idle', ''],
      [sessionID, 'working', ''],
      [sessionID, 'working', ''],
      [sessionID, 'working', ''],
      [sessionID, 'working', ''],
      [sessionID, 'working', ''],
      [sessionID, 'working', ''],
      [sessionID, 'idle', ''],
    ],
  )
  for (const call of calls) {
    assert.match(call.path, /\/conveyor\/opencode-hook\.sh$/)
    assert.equal(call.options.timeout, call.action === 'wait' ? undefined : 15000)
    assert.equal(call.cwd, '/project')
    assert.equal(call.session_pid, process.pid)
    assert.equal(call.session_id, sessionID)
  }
})

async function nativeSession(t, prompt, pending = '') {
  withTmux(t)
  t.mock.timers.enable({ apis: ['setTimeout'] })
  const children = [], actions = []
  t.mock.method(childProcess, 'execFile', (_, [action], options, done) => {
    const child = {
      kill: t.mock.fn(() => done({ signal: 'SIGTERM' }, '', '')),
      exit: (code, text = '') => done(code ? { code } : null, '', text),
      stdin: {
        on() {},
        end(input) {
          const { wake, state } = JSON.parse(input)
          actions.push([action, state ?? wake])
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
  await plugin.setup({ session: { id: 'one', hook() {}, prompt }, event: { subscribe }, signal: controller.signal })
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
  // A picker claim runs as a tool. The previous wait must not suppress wakes until another prompt.
  children.shift().exit(0)
  await setImmediate()
  await event('session.tool.called')
  assert.equal(children.length, 0)
  await event('session.idle')
  assert.equal(children.length, 1)
  await event('session.tool.called')
  await event('session.idle')
  assert.deepEqual(actions.at(-1), ['state', 'idle'])
  assert.equal(children.length, 1)
  children[0].exit(2, 'wake\n')
  await setImmediate()
  assert.deepEqual(prompt.mock.calls[0].arguments, [{ sessionID: 'one', text: 'wake' }])
  // A wake has no prompt hook to restore working before the next tool call.
  assert.deepEqual(actions.slice(-2), [['state', 'working'], ['ack', undefined]])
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
  assert.ok(!actions.some(([action, state]) => action === 'state' && state === 'working'))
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

function setupRealProject(t, { adoptFail = false, judgeFail = false } = {}) {
  const tmp = mkdtempSync(join(tmpdir(), 'oc-foreman-'))
  const repo = join(tmp, 'alpha')
  const data = join(tmp, 'data')
  const config = join(tmp, 'config')
  const state = join(tmp, 'state')
  const fd = join(tmp, 'foreman')
  const shm = join(tmp, 'shm')
  const startFile = join(tmp, 'start')
  const callsFile = join(tmp, 'calls')
  const pin = 'a'.repeat(40)
  mkdirSync(join(repo, '.conveyor'), { recursive: true })
  mkdirSync(join(repo, 'src'), { recursive: true })
  mkdirSync(join(repo, 'sub'), { recursive: true })
  chmodSync(join(repo, 'sub'), 0o755)
  mkdirSync(join(repo, '.claude/rules'), { recursive: true })
  mkdirSync(join(data, 'conveyor/versions'), { recursive: true })
  mkdirSync(join(config, 'conveyor'), { recursive: true })
  mkdirSync(state, { recursive: true })
  mkdirSync(fd, { recursive: true })
  mkdirSync(shm, { recursive: true })
  childProcess.execFileSync('git', ['init', '-q', repo])
  symlinkSync(REPO_ROOT, join(data, 'conveyor/versions', pin))
  const launcherPath = join(data, 'conveyor/opencode-hook.sh')
  writeFileSync(launcherPath, `#!/usr/bin/env bash\nexec bash ${JSON.stringify(join(REPO_ROOT, 'hooks/opencode-hook.sh'))} "$@"\n`)
  chmodSync(launcherPath, 0o755)
  writeFileSync(join(repo, '.conveyor/project.json'), JSON.stringify({ plugin: { commit: pin } }) + '\n')
  writeFileSync(join(repo, 'src/app.sh'), 'echo a\n')
  writeFileSync(join(repo, 'package.json'), '{"name":"alpha","dependencies":{"existing":"1.0.0"}}\n')
  writeFileSync(join(repo, '.claude/rules/sample.md'), '# Sample\n')
  writeFileSync(join(repo, 'notes.txt'), 'line one\n')
  writeFileSync(join(repo, 'body.md'), 'Benefit: holds filed issues.\n## Done when\n- The issue starts held.\n')
  writeFileSync(join(repo, 'sub/sub-body.md'), 'Benefit: holds filed issues from workdir.\n## Done when\n- The issue starts held.\n')
  childProcess.execFileSync('git', ['-C', repo, 'add', 'src/app.sh', 'package.json', '.claude/rules/sample.md', 'notes.txt'])
  writeFileSync(join(config, 'conveyor/host.json'), JSON.stringify({ records: [{ repo: 'alpha', main: repo }] }))
  writeFileSync(join(fd, 'session'), 'ses_one\n')
  writeFileSync(startFile, 'queue\n')
  writeFileSync(callsFile, '')

  const envKeys = [
    'XDG_CONFIG_HOME', 'XDG_DATA_HOME', 'XDG_STATE_HOME', 'CONVEYOR_HOST_FILE',
    'CONVEYOR_FOREMAN_DIR', 'CONVEYOR_FOREMAN_ASK', 'CONVEYOR_TEST_SHM',
    'CONVEYOR_FOREMAN_SESSION_PID', 'CONVEYOR_CARD', 'CONVEYOR_LANE',
    'CONVEYOR_DEADLINE', 'CONVEYOR_TESTSTEPONLY', 'CONVEYOR_GUARD_STATE', 'CONVEYOR_MAIN',
    'CLAUDE_PROJECT_DIR', 'CONVEYOR_PROJECT_DIR',
  ]
  const saved = Object.fromEntries(envKeys.map(k => [k, process.env[k]]))
  t.after(() => {
    for (const k of envKeys) {
      if (saved[k] === undefined) delete process.env[k]
      else process.env[k] = saved[k]
    }
    rmSync(tmp, { recursive: true, force: true })
  })
  for (const k of envKeys) delete process.env[k]
  process.env.XDG_CONFIG_HOME = config
  process.env.XDG_DATA_HOME = data
  process.env.XDG_STATE_HOME = state
  process.env.CONVEYOR_FOREMAN_DIR = fd
  process.env.CONVEYOR_TEST_SHM = shm
  process.env.CONVEYOR_FOREMAN_ASK = [
    `echo "$CONVEYOR_REPO $CONVEYOR_CMD" >> ${callsFile};`,
    'case $CONVEYOR_CMD in',
    `control) printf '{"start":"%s"}\\n' "$(cat ${startFile})" ;;`,
    `'control start '*) set -- $CONVEYOR_CMD; echo "$3" > ${startFile} ;;`,
    adoptFail
      ? `'control adopt'*) echo 'adopt failed: offline'; exit 1 ;;`
      : `'control adopt'*) echo '{"held":[41]}' ;;`,
    judgeFail
      ? `'plugin-issue --judge') echo 'judge offline'; exit 1 ;;`
      : `'plugin-issue --judge') echo 'project: own code' ;;`,
    'esac',
  ].join(' ')

  return { repo, startFile, callsFile }
}

async function mountPlugin(t, cwd, { withTool = true } = {}) {
  const sessionHooks = {}, toolHooks = {}
  const controller = new AbortController()
  t.after(() => controller.abort())
  const ctx = {
    location: { directory: cwd },
    signal: controller.signal,
    session: { hook(name, fn) { sessionHooks[name] = fn } },
    event: { async *subscribe() {} },
  }
  if (withTool) {
    ctx.tool = { hook(name, fn) { toolHooks[name] = fn } }
  }
  await plugin.setup(ctx)
  const drainContext = async (sessionID = 'ses_one') => {
    const system = []
    await sessionHooks.context({ sessionID, system })
    return system.map(item => item.text)
  }
  return { sessionHooks, toolHooks, drainContext }
}

// Bug caught (#3679): opencode-foreman.js and opencode-hook.sh skipped hooks/hooks.json PreToolUse guards and filing checks.
test('execute.before enforces shared Fast-lane guards and filing checks for shell, edit, write and patch', async t => {
  const { repo, startFile } = setupRealProject(t)
  const { toolHooks } = await mountPlugin(t, repo)
  const before = toolHooks['execute.before']
  assert.equal(typeof before, 'function')

  const cmd = 'gh issue create -R example/alpha --title Example --body-file body.md'
  const deniedCases = [
    ['git-safety', { tool: 'shell', input: { command: 'git push --force' } }, /force push/i],
    ['bash-guardrails', { tool: 'shell', input: { command: "sed -i 's/a/b/' src/app.sh" } }, /in-place write/i],
    ['machine-service', { tool: 'shell', input: { command: 'systemctl --user restart conveyor-machine.service' } }, /conveyor-machine/i],
    ['dependency-bash', { tool: 'shell', input: { command: 'npm install left-pad' } }, /dependency/i],
    ['filing-inline-body', { tool: 'shell', input: { command: 'gh issue create --title Example --body inline' } }, /--body/i],
    ['filing-background', { tool: 'shell', input: { command: cmd, background: true } }, /in the background/i],
    ['dependency-write', {
      tool: 'write',
      input: { path: join(repo, 'package.json'), content: '{"dependencies":{"existing":"1.0.0","left-pad":"1.0.0"}}\n' },
    }, /left-pad/i],
    ['ruling-cite-edit', {
      tool: 'edit',
      input: { path: '.claude/rules/sample.md', oldString: '# Sample', newString: '# Sample\nRule (ruling:fake-id)' },
    }, /ruling id/i],
    ['patch-dependency', {
      tool: 'patch',
      input: {
        patchText: '*** Begin Patch\n*** Update File: notes.txt\n@@\n-line one\n+line two\n*** Update File: package.json\n@@\n-{"name":"alpha","dependencies":{"existing":"1.0.0"}}\n+{"name":"alpha","dependencies":{"existing":"1.0.0","left-pad":"1.0.0"}}\n*** End Patch\n',
      },
    }, /left-pad/i],
    ['patch-ruling-cite', {
      tool: 'patch',
      input: {
        patchText: '*** Begin Patch\n*** Update File: .claude/rules/sample.md\n@@\n-# Sample\n+# Sample\n+Rule (ruling:fake-id)\n*** End Patch\n',
      },
    }, /ruling id/i],
    ['patch-malformed', { tool: 'patch', input: { patchText: 'not a patch' } }, /Begin Patch/i],
  ]

  for (const [label, call, pattern] of deniedCases) {
    await assert.rejects(
      () => before({ sessionID: 'ses_one', callID: label, ...call }),
      pattern,
      `expected ${label} to throw matching ${pattern}`,
    )
  }
  assert.equal(readFileSync(startFile, 'utf8').trim(), 'queue')

  await before({ sessionID: 'ses_one', callID: 'ok-shell', tool: 'shell', input: { command: 'echo ok' } })
  // Fast lane web reads must pass OpenCode's execute.before hook.
  childProcess.execFileSync('git', ['-C', repo, 'config', '--worktree', 'protocol.allow', 'never'])
  for (const command of ['curl https://example.com', 'git clone https://example.com/repo.git', 'gh api repos/example/repo']) {
    await before({ sessionID: 'ses_one', callID: command, tool: 'shell', input: { command } })
  }
  await before({ sessionID: 'ses_one', callID: 'search', tool: 'websearch', input: { query: 'example' } })
  await before({ sessionID: 'ses_one', callID: 'fetch', tool: 'webfetch', input: { url: 'https://example.com' } })
  childProcess.execFileSync('git', ['-C', repo, 'config', '--worktree', '--unset', 'protocol.allow'])
  await before({ sessionID: 'ses_one', callID: 'ok-write', tool: 'write', input: { path: join(repo, 'notes.txt'), content: 'hello\n' } })
  await before({
    sessionID: 'ses_one',
    callID: 'ok-patch',
    tool: 'patch',
    input: { patchText: '*** Begin Patch\n*** Update File: notes.txt\n@@\n-line one\n+line two\n*** End Patch\n' },
  })
})

// Bug caught (#3679): OpenCode shell calls skipped filing_hook filed, leaving filed issues unheld and discarding hold warnings.
test('execute.after adopts filed issues, restores start queue, and surfaces hold warnings', async t => {
  const { repo, startFile, callsFile } = setupRealProject(t)
  const { toolHooks, drainContext } = await mountPlugin(t, repo)
  const before = toolHooks['execute.before']
  const after = toolHooks['execute.after']
  const cmd = 'gh issue create -R example/alpha --title Example --body-file body.md'

  // 1. Successful foreground filing adopts issue #41, restores start: queue, and surfaces confirmation.
  await before({ sessionID: 'ses_one', callID: 'fg1', tool: 'shell', input: { command: cmd } })
  assert.equal(readFileSync(startFile, 'utf8').trim(), 'held')
  await after({
    sessionID: 'ses_one',
    callID: 'fg1',
    tool: 'shell',
    input: { command: cmd },
    output: 'Created\nhttps://github.com/example/alpha/issues/41\n',
  })
  const calls = readFileSync(callsFile, 'utf8').trim().split('\n')
  assert.ok(calls.includes('alpha control adopt 41'), `missing adopt call: ${calls}`)
  assert.equal(calls.at(-1), 'alpha control start queue filed')
  assert.equal(readFileSync(startFile, 'utf8').trim(), 'queue')
  const heldMsgs = await drainContext('ses_one')
  assert.ok(heldMsgs.some(m => m.includes('Held in Conveyor (alpha: 41)')), `missing held message: ${heldMsgs}`)

  // 2. Failed shell call that printed an issue URL still adopts and restores start: queue.
  writeFileSync(callsFile, '')
  await before({ sessionID: 'ses_one', callID: 'fail1', tool: 'shell', input: { command: cmd } })
  assert.equal(readFileSync(startFile, 'utf8').trim(), 'held')
  await after({
    sessionID: 'ses_one',
    callID: 'fail1',
    tool: 'shell',
    input: { command: cmd },
    output: 'https://github.com/example/alpha/issues/41\nfailed after create',
    error: new Error('exit 1'),
  })
  assert.equal(readFileSync(startFile, 'utf8').trim(), 'queue')
  const failMsgs = await drainContext('ses_one')
  assert.ok(failMsgs.some(m => m.includes('Held in Conveyor (alpha: 41)')), `missing held message on failed call: ${failMsgs}`)

  // 3. Unlinked filing output surfaces the manual hold warning in session context.
  await before({ sessionID: 'ses_one', callID: 'nolink1', tool: 'shell', input: { command: cmd } })
  await after({
    sessionID: 'ses_one',
    callID: 'nolink1',
    tool: 'shell',
    input: { command: cmd },
    output: 'done without url\n',
  })
  const unlinkedMsgs = await drainContext('ses_one')
  assert.ok(unlinkedMsgs.some(m => m.includes('shows no link')), `missing unlinked warning: ${unlinkedMsgs}`)

  // 4. Benign shell call enqueues nothing.
  await after({ sessionID: 'ses_one', callID: 'benign1', tool: 'shell', input: { command: 'echo ok' }, output: 'ok\n' })
  assert.deepEqual(await drainContext('ses_one'), [])
})

// Bug caught (#3679): a failed control adopt in execute.after would silently drop the "Not held in Conveyor" block warning.
test('execute.after surfaces Not held in Conveyor block warnings when adopt fails', async t => {
  const { repo } = setupRealProject(t, { adoptFail: true })
  const { toolHooks, drainContext } = await mountPlugin(t, repo)
  const cmd = 'gh issue create -R example/alpha --title Example --body-file body.md'
  await toolHooks['execute.before']({ sessionID: 'ses_one', callID: 'bad1', tool: 'shell', input: { command: cmd } })
  await toolHooks['execute.after']({
    sessionID: 'ses_one',
    callID: 'bad1',
    tool: 'shell',
    input: { command: cmd },
    output: 'https://github.com/example/alpha/issues/41\n',
  })
  const msgs = await drainContext('ses_one')
  assert.ok(msgs.some(m => m.includes('Not held in Conveyor')), `missing block warning: ${msgs}`)
})

// Bug caught (#3679): bash_guard_payload failed on any string workdir, breaking pretool workdir resolution and silently skipping filing_hook filed in execute.after.
test('execute.before and execute.after resolve relative shell workdir and adopt filed issues', async t => {
  const { repo, startFile, callsFile } = setupRealProject(t)
  const { toolHooks, drainContext } = await mountPlugin(t, repo)
  const before = toolHooks['execute.before']
  const after = toolHooks['execute.after']

  // Relative workdir must resolve against cwd so --body-file sub-body.md (only under repo/sub) is read and filed adopts #41.
  const subCmd = 'gh issue create -R example/alpha --title Example --body-file sub-body.md'
  await before({ sessionID: 'ses_one', callID: 'wd-rel', tool: 'shell', input: { command: subCmd, workdir: 'sub' } })
  assert.equal(readFileSync(startFile, 'utf8').trim(), 'held')
  await after({
    sessionID: 'ses_one',
    callID: 'wd-rel',
    tool: 'shell',
    input: { command: subCmd, workdir: 'sub' },
    output: 'https://github.com/example/alpha/issues/41\n',
  })
  const relCalls = readFileSync(callsFile, 'utf8').trim().split('\n')
  assert.ok(relCalls.includes('alpha control adopt 41'), `missing adopt call for relative workdir: ${relCalls}`)
  assert.equal(relCalls.at(-1), 'alpha control start queue filed')
  assert.equal(readFileSync(startFile, 'utf8').trim(), 'queue')
  const relMsgs = await drainContext('ses_one')
  assert.ok(relMsgs.some(m => m.includes('Held in Conveyor (alpha: 41)')), `missing held message for relative workdir: ${relMsgs}`)
})

// Bug caught (#3679): pretool dropped the filing UNJUDGED note when the plugin-issue judge did not run.
test('execute.before surfaces the filing UNJUDGED note in session context when the judge fails', async t => {
  const { repo, startFile } = setupRealProject(t, { judgeFail: true })
  const { toolHooks, drainContext } = await mountPlugin(t, repo)
  const cmd = 'gh issue create -R example/alpha --title Example --body-file body.md'
  await toolHooks['execute.before']({ sessionID: 'ses_one', callID: 'unjudged1', tool: 'shell', input: { command: cmd } })
  assert.equal(readFileSync(startFile, 'utf8').trim(), 'held')
  const msgs = await drainContext('ses_one')
  assert.ok(
    msgs.some(m => m.includes('The check whether this issue is about Conveyor itself did not run')),
    `missing UNJUDGED note in session context: ${msgs}`,
  )
})

// Bug caught (#3679): read-only tools would spawn guard subprocesses on every call and older hosts without ctx.tool would crash setup.
test('read-only tools skip guard subprocesses, rewrites update shell input, and missing ctx.tool stays error-free', async t => {
  withTmux(t, null, null)
  const calls = []
  let nextReply = { error: null, stdout: '', stderr: '' }
  t.mock.method(childProcess, 'execFile', (path, [action], options, done) => ({
    stdin: {
      on() {},
      end(input) {
        calls.push({ path, action, options, ...JSON.parse(input) })
        done(nextReply.error, nextReply.stdout, nextReply.stderr)
      },
    },
  }))

  const { toolHooks, drainContext } = await mountPlugin(t, '/project', { withTool: true })
  for (const tool of ['read', 'grep', 'glob', 'list', 'webfetch', 'websearch']) {
    await toolHooks['execute.before']({ sessionID: 'ses_one', callID: tool, tool, input: { path: 'a.txt' } })
    await toolHooks['execute.after']({ sessionID: 'ses_one', callID: tool, tool, input: { path: 'a.txt' }, output: 'ok' })
  }
  for (const tool of ['edit', 'write', 'patch']) {
    await toolHooks['execute.after']({ sessionID: 'ses_one', callID: tool, tool, input: {}, output: 'ok' })
  }
  // Bug caught (#4005): outside tmux, emitState must not spawn the launcher on read-only tools.
  assert.equal(calls.length, 0)

  // Bug caught (#4927): execute.after forwards HTML file writes/edits/patches only when a browser env is set and enqueues no context.
  nextReply = { error: null, stdout: 'should not be enqueued', stderr: '' }
  const savedUrl = process.env.CB_BROWSER_URL
  const savedCard = process.env.CONVEYOR_CARD
  try {
    process.env.CB_BROWSER_URL = 'http://127.0.0.1:20099'
    delete process.env.CONVEYOR_CARD
    await toolHooks['execute.after']({ sessionID: 'ses_one', callID: 'w1', tool: 'write', input: { path: 'app.js' }, output: 'ok' })
    await toolHooks['execute.after']({ sessionID: 'ses_one', callID: 'pm1', tool: 'patch', input: { patchText: '*** Begin Patch\n*** Update File: reports/notes.md\n@@\n+See mockup.html\n*** End Patch\n' }, output: 'ok' })
    await toolHooks['execute.after']({ sessionID: 'ses_one', callID: 'pm2', tool: 'patch', input: { patchText: '*** Begin Patch\n*** Add File: reports/mockup.html notes.md\n+hello\n*** End Patch\n' }, output: 'ok' })
    await toolHooks['execute.after']({ sessionID: 'ses_one', callID: 'pm3', tool: 'patch', input: { patchText: '*** Begin Patch\n*** Add File: reports/notes.md\n+Example: *** Add File: reports/mockup.html\n*** End Patch\n' }, output: 'ok' })
    await toolHooks['execute.after']({ sessionID: 'ses_one', callID: 'pm4', tool: 'patch', input: { patchText: '*** Begin Patch\n*** Add File: reports/notes.md\n+Example: \\n*** Add File: reports/mockup.html\n*** End Patch\n' }, output: 'ok' })
    assert.equal(calls.length, 0)
    nextReply = { error: null, stdout: '', stderr: '' }
    await toolHooks['execute.before']({ sessionID: 'ses_one', callID: 'wb1', tool: 'write', input: { path: 'reports/m.html' } })
    assert.equal(calls.at(-1).action, 'pretool')
    assert.equal(calls.at(-1).posttool_html, true)
    calls.length = 0
    nextReply = { error: null, stdout: 'should not be enqueued', stderr: '' }
    await toolHooks['execute.after']({ sessionID: 'ses_one', callID: 'w2', tool: 'write', input: { path: 'reports/m.html' }, output: 'ok' })
    await toolHooks['execute.after']({ sessionID: 'ses_one', callID: 'e1', tool: 'edit', input: { path: 'reports/m.html' }, output: 'ok' })
    await toolHooks['execute.after']({ sessionID: 'ses_one', callID: 'p1', tool: 'patch', input: { patchText: '*** Begin Patch\n*** Add File: reports/m.html\n+<html></html>\n*** End Patch\n' }, output: 'ok' })
    assert.equal(calls.length, 3)
    assert.deepEqual(calls.map(c => c.tool_name), ['Write', 'Edit', 'patch'])
    assert.deepEqual(await drainContext('ses_one'), [])
    process.env.CONVEYOR_CARD = 'c-1'
    await toolHooks['execute.after']({ sessionID: 'ses_one', callID: 'w3', tool: 'write', input: { path: 'reports/m.html' }, output: 'ok' })
    assert.equal(calls.length, 3)
  } finally {
    if (savedUrl === undefined) delete process.env.CB_BROWSER_URL
    else process.env.CB_BROWSER_URL = savedUrl
    if (savedCard === undefined) delete process.env.CONVEYOR_CARD
    else process.env.CONVEYOR_CARD = savedCard
  }

  // Command rewrite updates call.input.command in place and preserves any allow-with-note message.
  nextReply = {
    error: null,
    stdout: JSON.stringify({ decision: 'allow', updatedInput: { command: 'echo safe' }, systemMessage: 'judge skipped' }),
    stderr: '',
  }
  const shellCall = { sessionID: 'ses_one', callID: 'rw1', tool: 'shell', input: { command: 'echo raw' } }
  await toolHooks['execute.before'](shellCall)
  assert.equal(shellCall.input.command, 'echo safe')
  assert.equal(calls.at(-1).options.timeout, 120000)
  assert.deepEqual(await drainContext('ses_one'), ['judge skipped'])

  // Non-zero exit with stderr throws stderr text.
  nextReply = { error: Object.assign(new Error('exit 2'), { code: 2 }), stdout: '', stderr: 'blocked by policy\n' }
  await assert.rejects(
    () => toolHooks['execute.before']({ sessionID: 'ses_one', callID: 'err1', tool: 'shell', input: { command: 'bad' } }),
    /blocked by policy/,
  )

  // Older hosts without ctx.tool or ctx.tool.hook stay error-free and keep prompt/context hooks working.
  nextReply = { error: null, stdout: 'foreman reply', stderr: '' }
  const noTool = await mountPlugin(t, '/project', { withTool: false })
  await noTool.sessionHooks.prompt({ sessionID: 'ses_one', text: 'hello' })
  assert.deepEqual(await noTool.drainContext('ses_one'), ['foreman reply'])

  const emptyToolHooks = {}
  const controller = new AbortController()
  t.after(() => controller.abort())
  await plugin.setup({
    location: { directory: '/project' },
    signal: controller.signal,
    session: { hook(name, fn) { emptyToolHooks[name] = fn } },
    tool: {},
    event: { async *subscribe() {} },
  })
  assert.equal(typeof emptyToolHooks.prompt, 'function')
})

// Bug caught (#4005, #4015 D1): opencode-foreman.js must track top-level session IDs as an allowlist
// from plugin start and session.created, emit state only for those IDs (with start:true on session.created),
// ignore known child AND unannounced other sessions on every state-writing event, and drop IDs on session.deleted.
test('opencode-foreman emits live state transitions only for top-level sessions', async t => {
  withTmux(t)
  const states = [], hooks = {}, toolHooks = {}
  let drainReply = ''
  let promptThrows = false
  const session = {
    id: 'ses_boot',
    hook(name, fn) { hooks[name] = fn },
    prompt() { if (promptThrows) throw new Error('busy') },
  }
  const tool = { hook(name, fn) { toolHooks[name] = fn } }
  t.mock.method(childProcess, 'execFile', (_, [action], options, done) => ({
    kill() {},
    stdin: {
      on() {},
      end(input) {
        const body = JSON.parse(input)
        if (action === 'state') states.push([body.session_id, body.state, body.detail, Boolean(body.start)])
        if (action === 'wait') return
        done(null, action === 'drain' ? drainReply : '')
      },
    },
  }))
  const finished = Promise.withResolvers()
  async function* subscribe() {
    try {
      // Session present at plugin startup is top-level until deleted.
      await hooks.prompt({ sessionID: 'ses_boot', text: 'boot' })
      yield { type: 'session.deleted', properties: { sessionID: 'ses_boot' } }
      yield { type: 'session.idle', properties: { sessionID: 'ses_boot' } }
      await toolHooks['execute.before']({ sessionID: 'ses_boot', callID: 'b0', tool: 'read', input: {} })

      yield { type: 'session.created', properties: { info: { id: 'ses_child', parentID: 'ses_top' } } }
      yield { type: 'session.created', properties: { info: { id: 'ses_top' } } }
      await hooks.prompt({ sessionID: 'ses_top', text: 'go' })
      await toolHooks['execute.before']({ sessionID: 'ses_top', callID: 'c1', tool: 'read', input: {} })
      await toolHooks['execute.after']({ sessionID: 'ses_top', callID: 'c1', tool: 'read', input: {} })
      yield { type: 'permission.asked', properties: { sessionID: 'ses_top' } }
      yield { type: 'permission.replied', properties: { sessionID: 'ses_top' } }
      yield { type: 'permission.updated', properties: { sessionID: 'ses_top' } }
      yield { type: 'question.asked', properties: { sessionID: 'ses_top' } }
      yield { type: 'question.replied', properties: { sessionID: 'ses_top' } }
      drainReply = ''
      yield { type: 'session.idle', properties: { sessionID: 'ses_top' } }
      drainReply = 'wake'
      yield { type: 'session.idle', properties: { sessionID: 'ses_top' } }
      promptThrows = true
      yield { type: 'session.idle', properties: { sessionID: 'ses_top' } }

      // Known child and unannounced child (no parentID on events) must both be ignored on every event.
      for (const otherID of ['ses_child', 'ses_unknown']) {
        await hooks.prompt({ sessionID: otherID, text: 'child work' })
        await toolHooks['execute.before']({ sessionID: otherID, callID: 'c2', tool: 'read', input: {} })
        await toolHooks['execute.after']({ sessionID: otherID, callID: 'c2', tool: 'read', input: {} })
        for (const type of [
          'session.next.tool.called', 'session.next.step.started', 'session.tool.called', 'session.step.started',
          'permission.asked', 'permission.updated', 'permission.replied',
          'question.asked', 'question.replied', 'session.idle', 'session.deleted',
        ]) {
          yield { type, properties: { sessionID: otherID } }
        }
      }
      yield { type: 'question.asked', properties: { sessionID: 'ses_late_child', parentID: 'ses_top' } }

      // Top-level deletion emits clear and removes the ID so subsequent events write nothing.
      yield { type: 'session.deleted', properties: { sessionID: 'ses_top' } }
      yield { type: 'session.idle', properties: { sessionID: 'ses_top' } }
      yield { type: 'permission.asked', properties: { sessionID: 'ses_top' } }
      await toolHooks['execute.before']({ sessionID: 'ses_top', callID: 'c3', tool: 'read', input: {} })
      finished.resolve()
    } catch (error) {
      finished.reject(error)
    }
  }
  const controller = new AbortController()
  t.after(() => controller.abort())
  await plugin.setup({ location: { directory: '/project' }, signal: controller.signal, session, tool, event: { subscribe } })
  await finished.promise
  assert.deepEqual(states, [
    ['ses_boot', 'idle', '', true],
    ['ses_boot', 'working', '', false],
    ['ses_boot', 'clear', '', false],
    ['ses_top', 'idle', '', true],
    ['ses_top', 'working', '', false],
    ['ses_top', 'working', '', false],
    ['ses_top', 'working', '', false],
    ['ses_top', 'waiting', 'permission', false],
    ['ses_top', 'working', '', false],
    ['ses_top', 'waiting', 'permission', false],
    ['ses_top', 'waiting', 'question', false],
    ['ses_top', 'working', '', false],
    ['ses_top', 'idle', '', false],
    ['ses_top', 'working', '', false],
    ['ses_top', 'idle', '', false],
    ['ses_top', 'clear', '', false],
  ])
})

// Bug caught (#4005, #4015): opencode-hook.sh state must run before interactive.sh (working outside Foreman/repo pack),
// preserve allowlisted details, clear non-allowlisted details, enforce @conveyor_agent_session ownership,
// reject control-char session IDs, clear options, and be a zero-write no-op when TMUX is unset.
test('opencode-hook.sh state writes to conveyor-term tmux socket before sourcing interactive.sh', t => {
  const tmp = mkdtempSync(join(tmpdir(), 'oc-state-'))
  t.after(() => rmSync(tmp, { recursive: true, force: true }))
  const sockDir = join(tmp, 'conveyor-term')
  const sock = join(sockDir, 'tmux.sock')
  const log = join(tmp, 'tmux.log')
  const optsDir = join(tmp, 'opts')
  mkdirSync(sockDir, { recursive: true })
  mkdirSync(optsDir, { recursive: true })
  childProcess.execFileSync('python3', [
    '-S', '-c',
    'import os, socket, sys; p = sys.argv[1]; os.path.exists(p) and os.unlink(p); s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); s.bind(p); s.close()',
    sock,
  ])
  const tmuxStub = join(REPO_ROOT, 'hooks/term-state-tmux.helpers.sh')
  const hookScript = join(REPO_ROOT, 'hooks/opencode-hook.sh')
  const runState = (env, payload) => {
    const res = childProcess.spawnSync('bash', [hookScript, 'state'], {
      env: {
        ...process.env,
        CONVEYOR_TERM_TMUX_BIN: tmuxStub,
        TERM_STATE_TEST_OPTS: optsDir,
        TERM_STATE_TEST_LOG: log,
        ...env,
      },
      input: JSON.stringify(payload),
      encoding: 'utf8',
    })
    if (res.error && res.error.code !== 'EPIPE') throw res.error
    assert.equal(res.status, 0, res.stderr)
    return res.stdout
  }

  assert.equal(runState({ TMUX: '', TMUX_PANE: '%1' }, { state: 'working', detail: '' }), '')
  assert.equal(childProcess.execFileSync('test', ['!', '-e', log]).length, 0)

  // Non-repo cwd proves interactive.sh was bypassed; unknown/multiline detail becomes empty and owner is saved.
  assert.equal(
    runState({ TMUX: `${sock},1,0`, TMUX_PANE: '%8' }, { session_id: 'ses_1', cwd: tmp, state: 'waiting', detail: 'perm\nline\t2', start: true }),
    '',
  )
  const waitingLog = readFileSync(log, 'utf8')
  assert.match(waitingLog, /ARG:@conveyor_agent_state\nARG:waiting\n/)
  assert.match(waitingLog, /ARG:@conveyor_agent_detail\nARG:\n/)
  assert.match(waitingLog, /ARG:@conveyor_agent_session\nARG:ses_1\n/)

  // Another session ID or a session ID containing control chars cannot overwrite or clear the owning session.
  writeFileSync(log, '')
  assert.equal(
    runState({ TMUX: `${sock},1,0`, TMUX_PANE: '%8' }, { session_id: 'ses_other', cwd: tmp, state: 'idle', detail: '' }),
    '',
  )
  assert.equal(
    runState({ TMUX: `${sock},1,0`, TMUX_PANE: '%8' }, { session_id: 'ses_other', cwd: tmp, state: 'clear' }),
    '',
  )
  assert.equal(
    runState({ TMUX: `${sock},1,0`, TMUX_PANE: '%8' }, { session_id: 'ses_1\nbad', cwd: tmp, state: 'idle' }),
    '',
  )
  assert.equal(readFileSync(log, 'utf8'), '')

  writeFileSync(log, '')
  assert.equal(
    runState({ TMUX: `${sock},1,0`, TMUX_PANE: '%8' }, { session_id: 'ses_1', cwd: tmp, state: 'waiting', detail: 'permission' }),
    '',
  )
  const permLog = readFileSync(log, 'utf8')
  assert.match(permLog, /ARG:@conveyor_agent_state\nARG:waiting\n/)
  assert.match(permLog, /ARG:@conveyor_agent_detail\nARG:permission\n/)

  writeFileSync(log, '')
  assert.equal(runState({ TMUX: `${sock},1,0`, TMUX_PANE: '%8' }, { session_id: 'ses_1', state: 'clear' }), '')
  const clearLog = readFileSync(log, 'utf8')
  assert.match(clearLog, /ARG:-u\nARG:-t\nARG:%8\nARG:@conveyor_agent_state\n/)
  assert.match(clearLog, /ARG:-u\nARG:-t\nARG:%8\nARG:@conveyor_agent_session\n/)
})

// Bug caught (E1, E2): through the real opencode-hook.sh -> term-state.sh handoff in a pane owned by claude-1,
// a nested headless `opencode run` must leave state and owner unchanged, while a resumed interactive
// `opencode --continue` (with initial ctx.session.id and no session.created) must claim the pane and write working.
test('opencode-foreman blocks nested opencode run and claims pane on resumed interactive session', async t => {
  const tmp = mkdtempSync(join(tmpdir(), 'oc-e1e2-'))
  t.after(() => rmSync(tmp, { recursive: true, force: true }))
  const sock = join(tmp, 'conveyor-term', 'tmux.sock')
  const optsDir = join(tmp, 'opts')
  const log = join(tmp, 'tmux.log')
  const data = join(tmp, 'data')
  const psDir = join(tmp, 'psbin')
  mkdirSync(join(tmp, 'conveyor-term'), { recursive: true })
  mkdirSync(optsDir, { recursive: true })
  mkdirSync(join(data, 'conveyor'), { recursive: true })
  mkdirSync(psDir, { recursive: true })
  childProcess.execFileSync('python3', [
    '-S', '-c',
    'import os, socket, sys; p = sys.argv[1]; os.path.exists(p) and os.unlink(p); s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); s.bind(p); s.close()',
    sock,
  ])
  const tmuxStub = join(REPO_ROOT, 'hooks/term-state-tmux.helpers.sh')
  const psStub = join(psDir, 'ps')
  writeFileSync(psStub, '#!/usr/bin/env bash\nprintf \'%s\\n\' "${TEST_PS_LINE}"\n')
  chmodSync(psStub, 0o755)
  const launcherPath = join(data, 'conveyor/opencode-hook.sh')
  writeFileSync(launcherPath, `#!/usr/bin/env bash\nexec bash ${JSON.stringify(join(REPO_ROOT, 'hooks/opencode-hook.sh'))} "$@"\n`)
  chmodSync(launcherPath, 0o755)

  const saved = {
    XDG_DATA_HOME: process.env.XDG_DATA_HOME,
    CONVEYOR_TERM_TMUX_BIN: process.env.CONVEYOR_TERM_TMUX_BIN,
    TERM_STATE_TEST_OPTS: process.env.TERM_STATE_TEST_OPTS,
    TERM_STATE_TEST_LOG: process.env.TERM_STATE_TEST_LOG,
    PATH: process.env.PATH,
    TEST_PS_LINE: process.env.TEST_PS_LINE,
  }
  t.after(() => {
    for (const [k, v] of Object.entries(saved)) {
      if (v === undefined) delete process.env[k]
      else process.env[k] = v
    }
  })
  withTmux(t, `${sock},1,0`, '%9')
  process.env.XDG_DATA_HOME = data
  process.env.CONVEYOR_TERM_TMUX_BIN = tmuxStub
  process.env.TERM_STATE_TEST_OPTS = optsDir
  process.env.TERM_STATE_TEST_LOG = log
  process.env.PATH = `${psDir}:${saved.PATH}`

  const origExecFile = childProcess.execFile
  const pending = []
  let stateCalls = 0
  t.mock.method(childProcess, 'execFile', (file, args, options, done) => {
    if (args?.[0] !== 'state') {
      return { kill() {}, stdin: { on() {}, end() { done(null, '') } } }
    }
    const p = Promise.withResolvers()
    pending.push(p.promise)
    stateCalls += 1
    return origExecFile(file, args, options, (err, stdout, stderr) => {
      p.resolve()
      done(err, stdout, stderr)
    })
  })
  const drainState = async () => {
    while (pending.length) {
      await pending.shift()
      await setImmediate()
    }
  }
  const opt = name => (existsSync(join(optsDir, name)) ? readFileSync(join(optsDir, name), 'utf8').trim() : '')

  // Seed pane as owned by an active Claude Code session.
  writeFileSync(join(optsDir, '@conveyor_agent_session'), 'claude-1\n')
  writeFileSync(join(optsDir, '@conveyor_agent_state'), 'working\n')

  // E1: nested headless `opencode run` receives both startup initialID and session.created without parentID.
  process.env.TEST_PS_LINE = '1 pts/1 opencode run "x"'
  const headlessCtl = new AbortController()
  t.after(() => headlessCtl.abort())
  const headlessDone = Promise.withResolvers()
  await plugin.setup({
    location: { directory: tmp },
    signal: headlessCtl.signal,
    session: { id: 'oc_nested', hook() {} },
    event: {
      async *subscribe() {
        yield { type: 'session.created', properties: { info: { id: 'oc_nested_2' } } }
        headlessDone.resolve()
      },
    },
  })
  await headlessDone.promise
  await drainState()
  assert.equal(stateCalls, 2)
  assert.equal(opt('@conveyor_agent_session'), 'claude-1')
  assert.equal(opt('@conveyor_agent_state'), 'working')
  assert.equal(existsSync(log), false)

  // E2: resumed interactive `opencode --continue` claims the pane from claude-1 and subsequent prompt writes working.
  process.env.TEST_PS_LINE = '1 pts/1 opencode --continue'
  const resumedHooks = {}
  const resumedCtl = new AbortController()
  t.after(() => resumedCtl.abort())
  await plugin.setup({
    location: { directory: tmp },
    signal: resumedCtl.signal,
    session: { id: 'ses_resumed', hook(name, fn) { resumedHooks[name] = fn } },
    event: { async *subscribe() {} },
  })
  await resumedHooks.prompt({ sessionID: 'ses_resumed', text: 'continue' })
  await drainState()
  assert.equal(opt('@conveyor_agent_session'), 'ses_resumed')
  assert.equal(opt('@conveyor_agent_state'), 'working')

  // --continue can expose only the session API and never send session.created.
  writeFileSync(join(optsDir, '@conveyor_agent_state'), 'idle\n')
  const hooks = {}
  await plugin.setup({
    session: { hook(name, fn) { hooks[name] = fn }, prompt() {} },
    event: { async *subscribe() {} },
  })
  // A child can omit its parent on later prompts. Neither prompt may take the pending claim.
  await hooks.prompt({ sessionID: 'child', parentID: 'ses_continue', text: 'child' })
  await hooks.prompt({ sessionID: 'child', text: 'again' })
  await hooks.prompt({ sessionID: 'ses_continue', text: 'continue' })
  await hooks.prompt({ sessionID: 'unrelated', text: 'other' })
  await drainState()
  assert.equal(opt('@conveyor_agent_session'), 'ses_continue')
  assert.equal(opt('@conveyor_agent_state'), 'working')
})

// Bug caught (#4515 slice 1): OpenCode permission.asked/question.asked must forward structured prompt JSON
// through opencode-hook.sh state, and permission.replied/question.replied must clear only the matching prompt ID
// (or ID-less auto prompt via clearPromptKind) so a late reply never clears a replacement prompt.
test('OpenCode forwards structured prompts and protects replacement prompts from late replies', async t => {
  const bodies = []
  const hooks = {}
  const toolHooks = {}
  const session = { id: 'ses_oc', hook(name, fn) { hooks[name] = fn }, prompt() {} }
  const tool = { hook(name, fn) { toolHooks[name] = fn } }
  const saved = { TMUX: process.env.TMUX, TMUX_PANE: process.env.TMUX_PANE }
  process.env.TMUX = '/tmp/conveyor-term/tmux.sock,1,0'
  process.env.TMUX_PANE = '%5'
  t.after(() => {
    for (const [k, v] of Object.entries(saved)) {
      if (v === undefined) delete process.env[k]
      else process.env[k] = v
    }
  })
  t.mock.method(childProcess, 'execFile', (_file, args, _options, done) => ({
    kill() {},
    stdin: {
      on() {},
      end(input) {
        if (args[0] === 'state') bodies.push(JSON.parse(input))
        done(null, '')
      },
    },
  }))
  const finished = Promise.withResolvers()
  async function* subscribe() {
    try {
      yield {
        type: 'permission.asked',
        properties: { sessionID: 'ses_oc', id: 'per_1', title: 'Run shell', permission: 'bash', patterns: ['ls -la'], metadata: { command: 'ls -la' } },
      }
      yield {
        type: 'question.asked',
        properties: {
          sessionID: 'ses_oc', requestID: 'que_2',
          questions: [{ header: 'Choice', question: 'Which?', options: [{ label: 'One', description: 'First' }, 'Two'], multiple: true, custom: false }],
        },
      }
      yield { type: 'permission.replied', properties: { sessionID: 'ses_oc', requestID: 'per_1' } }
      yield { type: 'question.replied', properties: { sessionID: 'ses_oc', requestID: 'que_2' } }
      yield {
        type: 'question.asked',
        properties: {
          sessionID: 'ses_oc', requestID: 'que_3',
          questions: [
            { header: 'Scope', question: 'Which?', options: [{ label: 'One' }, { label: 'Two' }] },
            { question: 'Tags?', options: ['A', 'B'], multiple: true, custom: false },
            { question: 'When?', options: ['Now', 'Later'] },
          ],
        },
      }
      yield { type: 'permission.replied', properties: { sessionID: 'ses_oc' } }
      await toolHooks['execute.after']({ sessionID: 'ses_oc', callID: 'call_9', tool: 'read', input: {} })
      await hooks.prompt({ sessionID: 'ses_oc', text: 'next' })
      finished.resolve()
    } catch (err) {
      finished.reject(err)
    }
  }
  const ctl = new AbortController()
  t.after(() => ctl.abort())
  await plugin.setup({ location: { directory: '/project' }, signal: ctl.signal, session, tool, event: { subscribe } })
  await finished.promise
  for (let i = 0; i < 12; i++) await Promise.resolve()

  const perm = bodies.find(b => b.prompt?.id === 'opencode:per_1')
  assert.ok(perm)
  assert.equal(perm.prompt.kind, 'permission')
  assert.equal(perm.prompt.cli, 'opencode')
  assert.equal(perm.prompt.command, 'ls -la')
  assert.equal(perm.prompt.choices.length, 3)

  const q = bodies.find(b => b.prompt?.id === 'opencode:que_2')
  assert.ok(q)
  assert.equal(q.prompt.kind, 'question')
  assert.equal(q.prompt.title, 'Choice')
  assert.equal(q.prompt.body, 'Which?')
  assert.equal(q.prompt.multiSelect, true)
  assert.equal(q.prompt.allowOther, false)
  assert.deepEqual(q.prompt.choices, [
    { id: '1', label: 'One', description: 'First' },
    { id: '2', label: 'Two', description: '' },
  ])
  assert.ok(bodies.some(b => b.clearPrompt === 'opencode:per_1'))
  assert.ok(bodies.some(b => b.clearPrompt === 'opencode:que_2'))
  const parts = bodies.find(b => b.prompt?.id === 'opencode:que_3').prompt.questions
  assert.deepEqual(parts.map(p => p.choices[1].label), ['Two', 'B', 'Later'])
  assert.equal(parts[1].multiSelect, true)
  assert.equal(parts[1].allowOther, false)
  assert.ok(bodies.some(b => b.clearPromptKind === 'opencode:permission'))
  assert.ok(bodies.some(b => b.clearPrompt === 'opencode:call_9'))
  assert.ok(bodies.some(b => b.clearPrompt === '*'))

  // End-to-end through opencode-hook.sh state -> term-state.sh with stateful tmux stub.
  const tmp = mkdtempSync(join(tmpdir(), 'oc-prompt-'))
  t.after(() => rmSync(tmp, { recursive: true, force: true }))
  const sock = join(tmp, 'conveyor-term', 'tmux.sock')
  const optsDir = join(tmp, 'opts')
  mkdirSync(join(tmp, 'conveyor-term'), { recursive: true })
  mkdirSync(optsDir, { recursive: true })
  childProcess.execFileSync('python3', [
    '-S', '-c',
    'import os, socket, sys; p = sys.argv[1]; s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); s.bind(p); s.close()',
    sock,
  ])
  const hookScript = join(REPO_ROOT, 'hooks/opencode-hook.sh')
  const tmuxStub = join(REPO_ROOT, 'hooks/term-state-tmux.helpers.sh')
  const runState = payload => childProcess.spawnSync('bash', [hookScript, 'state'], {
    env: {
      ...process.env,
      TMUX: `${sock},1,0`,
      TMUX_PANE: '%6',
      CONVEYOR_TERM_TMUX_BIN: tmuxStub,
      TERM_STATE_TEST_OPTS: optsDir,
      TERM_STATE_TEST_LOG: join(tmp, 'tmux.log'),
    },
    input: JSON.stringify(payload),
    encoding: 'utf8',
  })
  const opt = name => (existsSync(join(optsDir, name)) ? readFileSync(join(optsDir, name), 'utf8').trim() : '')
  runState({ session_id: 'oc-1', state: 'idle', start: true })
  runState({ session_id: 'oc-1', state: 'waiting', detail: 'permission', prompt: perm.prompt })
  runState({ session_id: 'oc-1', state: 'waiting', detail: 'question', prompt: q.prompt })
  const active = JSON.parse(opt('@conveyor_agent_prompt'))
  assert.equal(active.id, 'opencode:que_2')
  assert.equal(active.rev, 2)
  // Late reply for per_1 must not clear que_2.
  runState({ session_id: 'oc-1', state: 'working', clearPrompt: 'opencode:per_1' })
  assert.equal(JSON.parse(opt('@conveyor_agent_prompt')).id, 'opencode:que_2')
  // ID-less reply must not clear explicit-ID que_2.
  runState({ session_id: 'oc-1', state: 'working', clearPromptKind: 'opencode:question' })
  assert.equal(JSON.parse(opt('@conveyor_agent_prompt')).id, 'opencode:que_2')
  // Matching reply clears que_2 and preserves rev=2.
  runState({ session_id: 'oc-1', state: 'working', clearPrompt: 'opencode:que_2' })
  assert.equal(opt('@conveyor_agent_prompt'), '')
  assert.equal(opt('@conveyor_agent_prompt_rev'), '2')
})
