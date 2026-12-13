// SPDX-License-Identifier: Apache-2.0
import childProcess from 'node:child_process'
import { homedir } from 'node:os'
import { join } from 'node:path'

export default { id: 'conveyor-foreman', setup }

async function setup(ctx) {
  if (!ctx.session?.hook || !ctx.event?.subscribe) return
  const data = process.env.XDG_DATA_HOME || join(homedir(), '.local/share')
  const launcher = join(data, 'conveyor/opencode-hook.sh')
  const cwd = ctx.location?.directory || ctx.directory || process.cwd()
  const queued = new Map()

  function run(action, session_id, prompt) {
    return new Promise(resolve => {
      const child = childProcess.execFile(launcher, [action], { timeout: 15000 },
        (error, stdout) => resolve(error ? '' : stdout.trimEnd()))
      child.stdin.on('error', () => {}) // The launcher can exit before reading stdin.
      child.stdin.end(JSON.stringify({ session_id, cwd, prompt, session_pid: process.pid }))
    })
  }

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
          queued.delete(id)
      }
    }
  }
  listen().catch(error => {
    if (!ctx.signal?.aborted) console.error('conveyor-foreman', error)
  })
}
