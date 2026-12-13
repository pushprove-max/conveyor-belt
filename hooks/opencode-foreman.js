// SPDX-License-Identifier: Apache-2.0
import childProcess from 'node:child_process'
import { accessSync, constants, existsSync, statSync } from 'node:fs'
import { homedir } from 'node:os'
import { join } from 'node:path'
import timers from 'node:timers/promises'

export default { id: 'conveyor-foreman', setup }

function inOrca({ ORCA_CLI_COMMAND: cli, ORCA_AGENT_SESSION_ID, ORCA_TERMINAL_HANDLE }) {
  if (!cli || !(ORCA_AGENT_SESSION_ID || ORCA_TERMINAL_HANDLE)) return false
  try {
    accessSync(cli, constants.X_OK)
    return statSync(cli).isFile()
  } catch {
    return false
  }
}

async function setup(ctx) {
  if (!ctx.session?.hook || !ctx.event?.subscribe) return
  const data = process.env.XDG_DATA_HOME || join(homedir(), '.local/share')
  const launcher = join(data, 'conveyor/opencode-hook.sh')
  const cwd = ctx.location?.directory || ctx.directory || process.cwd()
  const queued = new Map()
  const waiters = new Map()
  const native = !inOrca(process.env)

  function exec(action, session_id, fields, waiter) {
    return new Promise(resolve => {
      const options = waiter ? { maxBuffer: Infinity } : { timeout: 15000 }
      const child = childProcess.execFile(launcher, [action], options,
        (error, stdout, stderr) => resolve({ error, stdout: stdout.trimEnd(), stderr }))
      if (waiter) waiter.child = child
      child.stdin.on('error', () => {}) // The launcher can exit before reading stdin.
      child.stdin.end(JSON.stringify({ session_id, cwd, ...fields, session_pid: process.pid }))
    })
  }

  async function run(action, id, prompt) {
    if (native && !ctx.signal?.aborted && !waiters.has(id)) {
      waiters.set(id, { controller: new AbortController() })
    }
    const waiter = waiters.get(id)
    const { error, stdout } = await exec(action, id, { prompt })
    if (waiter && !waiter.running && !waiter.controller.signal.aborted) {
      waiter.running = true
      listenForWakes(id, waiter).catch(error => {
        if (error.name !== 'AbortError') console.error('conveyor-foreman', error)
      }).finally(() => {
        if (waiters.get(id) === waiter) waiters.delete(id)
      })
    }
    return error ? '' : stdout
  }

  async function listenForWakes(id, waiter) {
    const { signal } = waiter.controller
    const pause = ms => timers.setTimeout(ms, undefined, { signal })
    let failures = 0
    while (!signal.aborted) {
      const { error, stderr } = await exec('wait', id, {}, waiter)
      waiter.child = null
      if (!error) return
      const text = stderr?.trimEnd()
      if (error.code !== 2 || !text) {
        if (++failures === 5) return
        await pause(5000)
        continue
      }
      failures = 0
      let sent = false
      for (let attempt = 1; attempt <= 3 && !signal.aborted; attempt++) {
        try {
          await ctx.session.prompt({ sessionID: id, text })
          sent = true
          break
        } catch {
          if (attempt < 3) await pause(5000).catch(() => {})
        }
      }
      const result = sent ? await exec('ack', id) : await exec('requeue', id, { wake: text })
      if (result.error) throw result.error
      if (!sent && !result.stdout) throw new Error('Could not requeue OpenCode wake')
      do {
        await pause(2000)
      } while (!sent && existsSync(result.stdout))
    }
  }

  function stop(id) {
    const waiter = waiters.get(id)
    waiters.delete(id)
    waiter?.controller.abort()
    waiter?.child?.kill()
  }
  ctx.signal?.addEventListener('abort', () => waiters.forEach((_, id) => stop(id)), { once: true })

  function enqueue(id, reply) {
    if (!queued.has(id)) queued.set(id, [])
    queued.get(id).push(reply)
  }

  await ctx.session.hook('prompt', async payload => {
    const text = payload.prompt?.text ?? payload.text ?? payload.prompt
    const reply = run('prompt', payload.sessionID, text)
    enqueue(payload.sessionID, reply)
    await reply
  })
  await ctx.session.hook('context', async ({ sessionID, system }) => {
    const replies = queued.get(sessionID) || []
    queued.delete(sessionID)
    for (const text of await Promise.all(replies)) if (text) system.push({ text })
  })

  async function listen() {
    for await (const event of ctx.event.subscribe({ signal: ctx.signal })) {
      const props = event.properties ?? event.data ?? event
      const info = props.info ?? props
      const id = props.sessionID ?? info.id
      if (!id) continue
      switch (event.type) {
        case 'session.created':
          if (!info.parentID) enqueue(id, run('start', id))
          break
        case 'session.next.tool.called':
        case 'session.next.step.started':
        case 'session.tool.called':
        case 'session.step.started':
          await run('check', id)
          break
        case 'session.idle': {
          const text = await run('drain', id)
          if (!text) break
          try {
            if (ctx.session.prompt) {
              await ctx.session.prompt({ sessionID: id, text })
              break
            }
          } catch {
            // A busy session can refuse the prompt after the wake has left the waiter.
          }
          enqueue(id, text)
          break
        }
        case 'session.deleted':
          stop(id)
          queued.delete(id)
      }
    }
  }
  listen().catch(error => {
    if (!ctx.signal?.aborted) console.error('conveyor-foreman', error)
  })
}
