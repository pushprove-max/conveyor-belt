// SPDX-License-Identifier: Apache-2.0
import childProcess from 'node:child_process'
import { existsSync } from 'node:fs'
import { homedir } from 'node:os'
import { isAbsolute, join, resolve } from 'node:path'
import timers from 'node:timers/promises'

export default { id: 'conveyor-foreman', setup }

// Same path normalization as conveyor/opencode/screen.mjs (this plugin is copied standalone to OpenCode's plugins dir).
const abs = (dir, p) => (typeof p === 'string' && p !== '' && !isAbsolute(p) ? resolve(dir, p) : p)

// OpenCode 2.x guarded tools mapped to Claude hook shapes (conveyor/opencode/v2/server.mjs). Read-only tools are omitted
// so they skip subprocess calls with zero overhead.
const GUARDED_TOOLS = {
  shell: ['Bash', a => {
    const mapped = { command: a.command, timeout: a.timeout, run_in_background: a.background === true }
    if (typeof a.workdir === 'string' && a.workdir !== '') mapped.workdir = a.workdir
    return mapped
  }],
  edit: ['Edit', (a, d) => ({
    file_path: abs(d, a.path ?? a.file_path),
    old_string: a.oldString ?? a.old_string,
    new_string: a.newString ?? a.new_string,
    replace_all: (a.replaceAll ?? a.replace_all) === true,
  })],
  write: ['Write', (a, d) => ({
    file_path: abs(d, a.path ?? a.file_path),
    content: a.content,
  })],
  patch: ['patch', a => ({ patchText: a.patchText ?? a.input ?? a.patch ?? a.command })],
}

async function setup(ctx) {
  if (!ctx.session?.hook || !ctx.event?.subscribe) return
  const data = process.env.XDG_DATA_HOME || join(homedir(), '.local/share')
  const launcher = join(data, 'conveyor/opencode-hook.sh')
  const cwd = ctx.location?.directory || ctx.directory || process.cwd()
  const queued = new Map()
  const waiters = new Map()
  const topLevel = new Set()
  const initialID = ctx.session?.id ?? ctx.sessionID ?? ctx.session_id
  const initialParent = ctx.session?.parentID ?? ctx.parentID ?? ctx.info?.parentID
  // With --continue the first prompt can be the only source of the session ID.
  let resumeChildren = !initialID && !initialParent ? new Set() : null
  let stateQueue = null

  function exec(action, session_id, fields, waiter) {
    return new Promise(resolve => {
      const options = waiter ? { maxBuffer: Infinity }
        : { timeout: action === 'pretool' || action === 'posttool' ? 120000 : 15000 }
      const child = childProcess.execFile(launcher, [action], options,
        (error, stdout, stderr) => resolve({ error, stdout: stdout.trimEnd(), stderr }))
      if (waiter) waiter.child = child
      child.stdin.on('error', () => {}) // The launcher can exit before reading stdin.
      child.stdin.end(JSON.stringify({ session_id, cwd, ...fields, session_pid: process.pid }))
    })
  }

  function emitState(id, state, detail = '', parentID, isStart = false, extra = null) {
    if (typeof id !== 'string' || !id || /[\t\r\n]/.test(id)) return
    if (parentID) {
      resumeChildren?.add(id)
      topLevel.delete(id)
      return
    }
    if (isStart) {
      resumeChildren = null
      topLevel.add(id)
    }
    if (!topLevel.has(id) || !process.env.TMUX || !process.env.TMUX_PANE) return
    const fields = isStart ? { state, detail, start: true } : { state, detail }
    if (extra && typeof extra === 'object') {
      if (extra.stop === true) fields.stop = true
      if (typeof extra.note === 'string' && extra.note) fields.note = extra.note
      if (extra.prompt && typeof extra.prompt === 'object' && !Array.isArray(extra.prompt)) fields.prompt = extra.prompt
      if (typeof extra.clearPrompt === 'string' && extra.clearPrompt) fields.clearPrompt = extra.clearPrompt
      if (typeof extra.clearPromptKind === 'string' && extra.clearPromptKind) fields.clearPromptKind = extra.clearPromptKind
      if (Number.isInteger(extra.promptRev) && extra.promptRev > 0) fields.promptRev = extra.promptRev
    }
    const send = () => exec('state', id, fields).catch(() => {})
    // Serialize state writes so a startup claim finishes before later events check @conveyor_agent_session.
    const p = (stateQueue ? stateQueue.then(send) : send()).finally(() => {
      if (stateQueue === p) stateQueue = null
    })
    stateQueue = p
  }

  const PROMPT_ID_RE = /^[A-Za-z0-9._:-]{1,120}$/

  function rawPromptID(props) {
    const raw = props?.id ?? props?.requestID ?? props?.permissionID ?? props?.questionID ?? props?.callID
    return typeof raw === 'string' && PROMPT_ID_RE.test(raw) ? raw : ''
  }

  function permissionPrompt(props) {
    const rid = rawPromptID(props)
    const title = typeof props?.title === 'string' && props.title
      ? props.title
      : (typeof props?.permission === 'string' && props.permission
        ? props.permission
        : (typeof props?.type === 'string' && props.type ? props.type : 'Permission requested'))
    const patterns = Array.isArray(props?.patterns) ? props.patterns.filter(p => typeof p === 'string' && p) : []
    const meta = props?.metadata && typeof props.metadata === 'object' ? props.metadata : {}
    const command = typeof meta.command === 'string' && meta.command
      ? meta.command
      : (typeof props?.permission === 'string' && /bash|shell/i.test(props.permission) ? (patterns[0] || '') : '')
    const body = typeof props?.message === 'string' && props.message
      ? props.message
      : (typeof meta.filepath === 'string' && meta.filepath ? meta.filepath : patterns.join(', '))
    return {
      id: rid ? `opencode:${rid}` : '',
      kind: 'permission',
      cli: 'opencode',
      title,
      command,
      body,
      choices: [
        { id: 'allow_once', label: 'Allow once', description: '' },
        { id: 'allow_session', label: 'Allow session', description: '' },
        { id: 'deny', label: 'Deny', description: '' },
      ],
      multiSelect: false,
      allowOther: false,
    }
  }

  function questionPart(q) {
    const rawOpts = Array.isArray(q?.options) && q.options.length <= 12 ? q.options : []
    const choices = rawOpts.map((opt, idx) => {
      if (typeof opt === 'string') return { id: String(idx + 1), label: opt, description: '' }
      if (opt && typeof opt === 'object' && typeof opt.label === 'string') {
        return {
          id: String(idx + 1),
          label: opt.label,
          description: typeof opt.description === 'string' ? opt.description : '',
        }
      }
      return null
    })
    return {
      header: typeof q?.header === 'string' ? q.header : '',
      body: typeof q?.question === 'string' ? q.question : '',
      choices: choices.every(opt => opt?.label.trim()) ? choices : [],
      multiSelect: q?.multiple === true || q?.multiSelect === true,
      allowOther: q?.custom !== false,
    }
  }

  function questionPrompt(props) {
    const rid = rawPromptID(props)
    const qs = Array.isArray(props?.questions) ? props.questions : []
    const { header, body, choices, ...flags } = questionPart(qs[0])
    return {
      id: rid ? `opencode:${rid}` : '',
      kind: 'question',
      cli: 'opencode',
      title: header || 'Question',
      command: '',
      body: body || (typeof props?.title === 'string' ? props.title : ''),
      ...flags,
      choices: qs.length === 1 ? choices : [],
      ...(qs.length >= 2 && qs.length <= 4 ? { questions: qs.map(questionPart) } : {}),
    }
  }

  function toolNote(tool, input) {
    if (typeof tool !== 'string' || !tool) return ''
    const a = input && typeof input === 'object' ? input : {}
    if (tool === 'shell' && typeof a.command === 'string' && a.command) return `Bash: ${a.command}`
    if (tool === 'edit' || tool === 'write' || tool === 'read') {
      const p = a.path ?? a.file_path ?? ''
      if (typeof p === 'string' && p) {
        const base = p.split('/').pop()
        if (base) return `${tool[0].toUpperCase()}${tool.slice(1)}: ${base}`
      }
    }
    return tool
  }

  emitState(initialID, 'idle', '', initialParent, true)

  async function run(action, id, prompt) {
    // Skip per-step checks until a prompt or the end of a turn that can include a picker claim.
    if (action === 'check' && waiters.get(id)?.inactive) return ''
    if (!ctx.signal?.aborted && !waiters.has(id)) {
      waiters.set(id, { controller: new AbortController() })
    }
    const waiter = waiters.get(id)
    const { error, stdout } = await exec(action, id, { prompt })
    if (waiter && (action === 'prompt' || action === 'drain')) {
      waiter.inactive = false
      // A wait started before the claim may still report the previous role.
      waiter.recheck = waiter.running
    }
    if (waiter && !waiter.running && !waiter.inactive && !waiter.controller.signal.aborted) {
      waiter.running = true
      listenForWakes(id, waiter).catch(error => {
        if (error.name !== 'AbortError') console.error('conveyor-foreman', error)
      }).then(inactive => {
        if (!inactive && waiters.get(id) === waiter) waiters.delete(id)
      })
    }
    return error ? '' : stdout
  }

  async function listenForWakes(id, waiter) {
    const { signal } = waiter.controller
    const pause = ms => timers.setTimeout(ms, undefined, { signal })
    let failures = 0
    while (!signal.aborted) {
      waiter.recheck = false
      const { error, stderr } = await exec('wait', id, {}, waiter)
      waiter.child = null
      if (!error) {
        if (waiter.recheck) continue
        waiter.running = false
        waiter.inactive = true
        return true
      }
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
      if (sent) emitState(id, 'working')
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
    const id = payload.sessionID
    emitState(id, 'working', '', payload.parentID ?? payload.info?.parentID, resumeChildren?.has(id) === false, { clearPrompt: '*' })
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

  if (ctx.tool?.hook) {
    await ctx.tool.hook('execute.before', async call => {
      const tool = call?.tool
      const sessionID = call.sessionID ?? call.session_id ?? ''
      const actionNote = toolNote(tool, call.input)
      emitState(sessionID, 'working', '', call?.parentID ?? call?.info?.parentID, false, actionNote ? { note: actionNote } : null)
      if (typeof tool !== 'string' || !Object.hasOwn(GUARDED_TOOLS, tool)) return
      const input = call.input && typeof call.input === 'object' ? call.input : {}
      const [tool_name, mapInput] = GUARDED_TOOLS[tool]
      const tool_input = mapInput(input, cwd)
      const tool_use_id = call.callID ?? call.id ?? ''
      const pretoolFields = {
        tool_use_id,
        tool_name,
        tool_input,
      }
      if (tool !== 'shell') pretoolFields.posttool_html = true
      const { error, stdout, stderr } = await exec('pretool', sessionID, pretoolFields)
      let parsed = null
      if (stdout) {
        try {
          const value = JSON.parse(stdout)
          if (value && typeof value === 'object' && !Array.isArray(value)) parsed = value
          else if (!error) throw new Error(`conveyor: pretool hook returned non-object JSON: ${stdout.slice(0, 200)}`)
        } catch (err) {
          if (!error) {
            throw err instanceof SyntaxError
              ? new Error(`conveyor: pretool hook returned invalid JSON: ${stdout.slice(0, 200)}`)
              : err
          }
        }
      }
      const decision = parsed?.hookSpecificOutput?.permissionDecision ?? parsed?.decision
      if (decision === 'deny' || decision === 'block') {
        const reason = parsed?.hookSpecificOutput?.permissionDecisionReason || parsed?.reason ||
          stderr?.trimEnd() || 'Refused by Conveyor guard.'
        throw new Error(reason)
      }
      if (error) {
        const reason = parsed?.hookSpecificOutput?.permissionDecisionReason || parsed?.reason ||
          stderr?.trimEnd() || stdout || error.message || 'Refused by Conveyor guard.'
        throw new Error(reason)
      }
      const updated = parsed?.hookSpecificOutput?.updatedInput ?? parsed?.updatedInput
      if (updated && typeof updated === 'object') {
        if (tool_name === 'Bash' && typeof updated.command === 'string') {
          call.input = { ...input, command: updated.command }
        } else {
          throw new Error(`conveyor: a shared guard rewrote this ${tool} call, and only a command's rewrite can be applied here: refused`)
        }
      }
      const note = typeof parsed?.hookSpecificOutput?.additionalContext === 'string' && parsed.hookSpecificOutput.additionalContext
        ? parsed.hookSpecificOutput.additionalContext
        : (typeof parsed?.systemMessage === 'string' ? parsed.systemMessage : '')
      if (note && sessionID) enqueue(sessionID, note)
    })

    await ctx.tool.hook('execute.after', async (call, extra) => {
      const sessionID = call?.sessionID ?? call?.session_id ?? ''
      const callID = call?.callID ?? call?.id ?? ''
      const clearExtra = typeof callID === 'string' && PROMPT_ID_RE.test(callID) ? { clearPrompt: `opencode:${callID}` } : null
      emitState(sessionID, 'working', '', call?.parentID ?? call?.info?.parentID, false, clearExtra)
      const tool = call?.tool
      if (tool !== 'shell') {
        if (!process.env.CONVEYOR_CARD && (process.env.CB_BROWSER_URL || process.env.TMUX_PANE)
            && typeof tool === 'string' && Object.hasOwn(GUARDED_TOOLS, tool)) {
          const input = call.input && typeof call.input === 'object'
            ? call.input
            : (call.args && typeof call.args === 'object' ? call.args : {})
          const [tool_name, mapInput] = GUARDED_TOOLS[tool]
          const tool_input = mapInput(input, cwd)
          const raw = tool === 'patch' ? tool_input.patchText : tool_input.file_path
          const htmlHit = typeof raw === 'string' && (tool === 'patch'
            ? /(?:^|\r?\n)\*\*\*[ \t]+(?:(?:Add|Update)[ \t]+File|Move[ \t]+to):[ \t]*[^\r\n]*\.html[ \t]*(?:\r?\n|$)/i.test(raw)
            : /\.html$/i.test(raw))
          if (htmlHit) {
            await exec('posttool', sessionID, { tool_use_id: callID, tool_name, tool_input })
          }
        }
        return
      }
      const input = call.input && typeof call.input === 'object'
        ? call.input
        : (call.args && typeof call.args === 'object' ? call.args : {})
      const [, mapInput] = GUARDED_TOOLS.shell
      const tool_input = mapInput(input, cwd)
      const tool_use_id = call.callID ?? call.id ?? ''
      const rawResponse = call.tool_response ?? call.output ?? call.result ?? extra
      const tool_response = typeof rawResponse === 'string'
        ? { stdout: rawResponse, output: rawResponse }
        : (rawResponse && typeof rawResponse === 'object' && !Array.isArray(rawResponse) &&
           typeof rawResponse.stdout !== 'string' && typeof rawResponse.output === 'string'
            ? { ...rawResponse, stdout: rawResponse.output }
            : rawResponse)
      const rawError = call.error ?? (extra && typeof extra === 'object' ? extra.error : undefined)
      const fields = { tool_use_id, tool_name: 'Bash', tool_input }
      if (tool_response !== undefined) fields.tool_response = tool_response
      if (rawError !== undefined && rawError !== null) {
        fields.error = rawError instanceof Error ? rawError.message : rawError
      }
      const { error, stdout, stderr } = await exec('posttool', sessionID, fields)
      let msg = ''
      if (stdout) {
        try {
          const parsed = JSON.parse(stdout)
          if (parsed && typeof parsed === 'object' && !Array.isArray(parsed)) {
            msg = parsed.reason || parsed.hookSpecificOutput?.additionalContext || parsed.systemMessage || ''
          } else {
            msg = stdout
          }
        } catch {
          msg = stdout
        }
      }
      if (!msg && error) {
        msg = stderr?.trimEnd() || `The post-filing hold check failed (${error.message || 'unknown error'}). Check and hold any issues you filed in Conveyor.`
      }
      if (msg && sessionID) enqueue(sessionID, msg)
    })
  }

  async function listen() {
    for await (const event of ctx.event.subscribe({ signal: ctx.signal })) {
      const props = event.properties ?? event.data ?? event
      const info = props.info ?? props
      const id = props.sessionID ?? info.id
      if (!id) continue
      const parentID = props.parentID ?? info.parentID
      switch (event.type) {
        case 'session.created':
          emitState(id, 'idle', '', parentID, true)
          if (!parentID) enqueue(id, run('start', id))
          break
        case 'session.next.tool.called':
        case 'session.next.step.started':
        case 'session.tool.called':
        case 'session.step.started':
          emitState(id, 'working', '', parentID)
          await run('check', id)
          break
        case 'permission.asked':
        case 'permission.updated': {
          const note = typeof props.title === 'string' && props.title
            ? props.title
            : (typeof props.permission === 'string' ? props.permission : '')
          const extra = { prompt: permissionPrompt(props) }
          if (note) extra.note = note
          emitState(id, 'waiting', 'permission', parentID, false, extra)
          break
        }
        case 'question.asked': {
          const q = Array.isArray(props.questions) ? props.questions[0] : null
          const note = typeof q?.header === 'string' && q.header
            ? `Ask: ${q.header}`
            : (typeof q?.question === 'string' && q.question ? `Ask: ${q.question}` : '')
          const extra = { prompt: questionPrompt(props) }
          if (note) extra.note = note
          emitState(id, 'waiting', 'question', parentID, false, extra)
          break
        }
        case 'permission.replied':
        case 'question.replied': {
          const rid = rawPromptID(props)
          const extra = rid
            ? { clearPrompt: `opencode:${rid}` }
            : { clearPromptKind: event.type === 'permission.replied' ? 'opencode:permission' : 'opencode:question' }
          emitState(id, 'working', '', parentID, false, extra)
          break
        }
        case 'session.idle': {
          const text = await run('drain', id)
          if (!text) {
            emitState(id, 'idle', '', parentID, false, { stop: true })
            break
          }
          try {
            if (ctx.session.prompt) {
              await ctx.session.prompt({ sessionID: id, text })
              emitState(id, 'working', '', parentID)
              break
            }
          } catch {
            // A busy session can refuse the prompt after the wake has left the waiter.
          }
          enqueue(id, text)
          emitState(id, 'idle', '', parentID, false, { stop: true })
          break
        }
        case 'session.deleted':
          stop(id)
          queued.delete(id)
          emitState(id, 'clear', '', parentID)
          topLevel.delete(id)
          break
      }
    }
  }
  listen().catch(error => {
    if (!ctx.signal?.aborted) console.error('conveyor-foreman', error)
  })
}
