import type { EngineInterface, Register, SessionContextUsage, SessionCost, SessionRateLimit } from 'claude-code'

// touchbar-quota: puts Claude's usage on the Mac Touch Bar, with a New session
// button and Claude's questions answerable from there.
//
// The mod and a small native helper (helper/TouchBarQuota.swift, compiled on
// first use) share three files in ~/.claude/touchbar-quota:
//   status.json    figures and session id, written here at each measure
//   question.json  the question Claude is asking, written here
//   inbox.json     what was tapped (an answer, or New session), written by the helper
// One helper serves every session; the latest measure wins the meters, and
// each session acts only on the taps addressed to it.

type Figures = {
  context: SessionContextUsage
  rateLimits: SessionRateLimit[]
  cost?: SessionCost
}

type Paths = { dir: string; bin: string; status: string; question: string; inbox: string; src: string }

type Answers = Record<string, string>

type InboxEntry = {
  seq?: number
  sessionId?: string
  action?: 'answer' | 'clear'
  questionId?: string
  answers?: Answers
}

const helper = {
  isRunning: false,
  isUnavailable: false,
  build: undefined as Promise<boolean> | undefined,
}

// Taps older than this module are not ours to act on.
const inbox = {
  lastSeq: 0,
  lastMtime: 0,
  isPolling: false,
  waiters: new Map<string, (answers: Answers) => void>(),
}

async function paths($: EngineInterface): Promise<Paths> {
  const home = (await $.env.get('HOME')) ?? ''
  const dir = `${home}/.claude/touchbar-quota`
  return {
    dir,
    bin: `${dir}/TouchBarQuota`,
    status: `${dir}/status.json`,
    question: `${dir}/question.json`,
    inbox: `${dir}/inbox.json`,
    src: `${$.plugin.root}/helper/TouchBarQuota.swift`,
  }
}

// Compiles the helper when it is missing or older than its source.
async function ensureBinary($: EngineInterface, p: Paths): Promise<boolean> {
  const src = await $.fs.stat(p.src)
  if ((await $.fs.exists(p.bin)) && (await $.fs.stat(p.bin)).mtimeMs >= src.mtimeMs) return true
  $.ui.toast('Touch Bar: building the helper…')
  await $.fs.write(`${p.dir}/.keep`, '')
  const r = await $.process.run(['xcrun', 'swiftc', '-O', p.src, '-o', p.bin], { timeoutMs: 300_000 })
  if (r.exitCode !== 0) {
    $.ui.log(`touchbar-quota: swiftc failed\n${r.stderr}`, { to: 'debug' })
    $.ui.toast('Touch Bar: the helper did not build (are the Xcode Command Line Tools installed?)')
    return false
  }
  return true
}

// Runs the helper until it exits, then marks it stopped.
async function runHelper($: EngineInterface, p: Paths): Promise<void> {
  try {
    for await (const { text } of $.process.spawn({ argv: [p.bin, p.dir] })) {
      $.ui.log(`touchbar-quota: ${text.trim()}`, { to: 'debug' })
    }
  } catch (err) {
    $.ui.log(`touchbar-quota: helper failed: ${String(err)}`, { to: 'debug' })
  } finally {
    helper.isRunning = false
  }
}

// Starts the helper unless this module's own is alive. A helper that finds
// another session's instance exits at once; the next measure tries again,
// so the Touch Bar outlives whichever session started it first.
async function startHelper($: EngineInterface): Promise<void> {
  if (helper.isRunning || helper.isUnavailable) return
  const p = await paths($)
  helper.build ??= ensureBinary($, p)
  if (!(await helper.build)) {
    helper.isUnavailable = true
    return
  }
  helper.isRunning = true
  void runHelper($, p)
}

// In the desktop app a /clear run by a mod is not shown: the old conversation
// stays on screen while Claude has forgotten it. There the helper opens a real
// new session itself, through the app's own link, in the folder named here.
async function isDesktopApp($: EngineInterface): Promise<boolean> {
  return (await $.env.get('CLAUDE_CODE_ENTRYPOINT')) === 'claude-desktop'
}

async function writeStatus($: EngineInterface, f: Figures): Promise<void> {
  const p = await paths($)
  const isDesktop = await isDesktopApp($)
  const cwd = isDesktop ? await $.session.cwd() : ''
  const status = {
    updatedAt: await $.clock.now(),
    sessionId: await $.session.id(),
    rateLimits: f.rateLimits,
    contextPercent: f.context.percent ?? null,
    costUSD: f.cost?.usd ?? null,
    // 'open': one tap and the helper opens a new session in the app;
    // 'clear': two taps and this mod runs /clear.
    newSession: isDesktop ? 'open' : 'clear',
    // Where the new session opens; none for the app's throwaway workspaces.
    folder: isDesktop && !cwd.includes('/Application Support/Claude/scratch-workspaces/') ? cwd : null,
  }
  await $.fs.write(p.status, JSON.stringify(status))
}

// Terminal: /clear, then the new session id goes to status.json, so the next
// tap reaches it before any new measure. The desktop app never sends this.
async function newSession($: EngineInterface): Promise<void> {
  if (await isDesktopApp($)) return
  await $.command.run({ command: 'clear' })
  await writeStatus($, await $.session.usage()).catch(() => {})
}

// Reads what the helper wrote since the last look, and acts on it when it is
// addressed to this session: an answer wakes its waiting question, a clear
// (New session, in a terminal) runs /clear.
async function pollInbox($: EngineInterface): Promise<void> {
  if (inbox.isPolling) return
  inbox.isPolling = true
  try {
    const p = await paths($)
    if (!(await $.fs.exists(p.inbox))) return
    const { mtimeMs } = await $.fs.stat(p.inbox)
    if (mtimeMs === inbox.lastMtime) return
    inbox.lastMtime = mtimeMs
    const entry = JSON.parse(await $.fs.read(p.inbox)) as InboxEntry
    if (!entry.seq || entry.seq <= inbox.lastSeq) return
    inbox.lastSeq = entry.seq
    if (entry.sessionId !== (await $.session.id())) return
    if (entry.action === 'answer' && entry.questionId && entry.answers) {
      inbox.waiters.get(entry.questionId)?.(entry.answers)
    } else if (entry.action === 'clear') {
      await newSession($)
    }
  } catch (err) {
    $.ui.log(`touchbar-quota: inbox: ${String(err)}`, { to: 'debug' })
  } finally {
    inbox.isPolling = false
  }
}

// Takes the question off the Touch Bar, unless another one replaced it.
async function clearQuestion($: EngineInterface, id: string): Promise<void> {
  const p = await paths($)
  const current = (await $.fs.read(p.question).catch(() => '{}')) || '{}'
  if ((JSON.parse(current) as { id?: string }).id === id) await $.fs.write(p.question, '{}')
}

export const register: Register = on => {
  on('session.start', async ($, e, next) => {
    const started = await next(e)
    const { platform } = await $.session.info()
    if (platform !== 'macos') {
      helper.isUnavailable = true
      return started
    }
    await $.command.register({
      name: 'touchbar',
      description: 'Show your Claude quotas full width on the Touch Bar (/touchbar off to fold it)',
    })
    inbox.lastSeq = await $.clock.now()
    $.clock.every(300, () => void pollInbox($))
    const usage = await $.session.usage()
    await writeStatus($, usage).catch(() => {})
    void startHelper($).catch(err => $.ui.log(`touchbar-quota: ${String(err)}`, { to: 'debug' }))
    return started
  })

  // SIGUSR1 opens the full view, SIGUSR2 reduces it to the Control Strip.
  on('command.run', { command: 'touchbar' }, async ($, e) => {
    if (helper.isUnavailable) return { text: 'No Touch Bar here: this mod needs macOS on a Mac with a Touch Bar.' }
    await startHelper($)
    const isOff = /^(off|close|fold|hide)$/i.test(e.args.trim())
    const r = await $.process.run(['pkill', isOff ? '-USR2' : '-USR1', '-f', 'touchbar-quota/TouchBarQuota'])
    if (r.exitCode !== 0) return { text: 'The Touch Bar helper is not running yet: try again in a few seconds.' }
    return { text: isOff ? 'Touch Bar folded into the Control Strip.' : 'Touch Bar opened full width.' }
  })

  on('session.measure', async ($, e, next) => {
    if (!helper.isUnavailable) {
      await writeStatus($, e).catch(() => {})
      void startHelper($).catch(() => {})
    }
    return next(e)
  })

  // Claude's multiple-choice questions go to the Touch Bar too. The dialog on
  // screen and the Touch Bar race: the first answer wins, and answering on the
  // Touch Bar returns the tool's result here, which closes the dialog.
  on('tool.call', { tool: 'AskUserQuestion' }, async ($, e, next) => {
    if (e.tool !== 'AskUserQuestion' || helper.isUnavailable || e.answers) return next(e)
    const isChoiceOnly = e.questions.every(
      q => ((q as { kind?: string }).kind ?? 'choice') === 'choice' && q.options.length >= 2,
    )
    if (!isChoiceOnly) return next(e)

    const id = e.tool_use_id ?? `q${await $.clock.now()}`
    const p = await paths($)
    const fromTouchBar = new Promise<Answers>(resolve => inbox.waiters.set(id, resolve))
    await $.fs.write(p.question, JSON.stringify({
      id,
      sessionId: await $.session.id(),
      questions: e.questions.map(q => ({
        question: q.question,
        header: q.header,
        multiSelect: q.multiSelect,
        options: q.options.map(o => o.label),
      })),
    }))
    void startHelper($).catch(() => {})

    const onScreen = next(e)
    onScreen.catch(() => {}) // aborted when the Touch Bar answers first
    try {
      const first = await Promise.race([
        onScreen.then(result => ({ result })),
        fromTouchBar.then(answers => ({ answers })),
      ])
      if ('result' in first) return first.result
      return { result: { questions: e.questions, answers: first.answers } }
    } finally {
      inbox.waiters.delete(id)
      await clearQuestion($, id).catch(() => {})
    }
  })
}
