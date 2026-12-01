import type { On } from 'claude-code'
import { expect, mock, test } from 'claude-code/testing'

const DIR = '/home/t/.claude/touchbar-quota'
const QUESTION = `${DIR}/question.json`
const INBOX = `${DIR}/inbox.json`

type File = { text: string; mtimeMs: number }

// The machine beneath the mod: a folder in memory, a helper that stays up,
// one session S1 on macOS.
function world(on: On, platform = 'macos', env: Record<string, string> = {}) {
  const files = new Map<string, File>()
  const spawned: string[][] = []
  const commands: string[] = []
  const ran: string[][] = []
  let tick = 10

  on('env.get', (_, e) => ({ value: env[e.name] ?? (e.name === 'HOME' ? '/home/t' : undefined) }))
  on('session.cwd', () => ({ value: '/Users/t/code/app' }) as never)
  on('fs.exists', (_, e) => ({ value: files.has(e.path) || !e.path.endsWith('.json') }))
  on('fs.stat', (_, e) => ({
    value: { kind: 'file', size: 1, mtimeMs: files.get(e.path)?.mtimeMs ?? (e.path.endsWith('.swift') ? 1 : 2) },
  }) as never)
  on('fs.read', (_, e) => {
    const file = files.get(e.path)
    if (!file) throw new Error(`ENOENT ${e.path}`)
    return { value: file.text } as never
  })
  on('fs.write', (_, e) => {
    files.set(e.path, { text: e.text, mtimeMs: ++tick })
    return { value: undefined }
  })
  on('process.run', (_, e) => {
    ran.push([...e.argv])
    return { value: { exitCode: 0, stdout: '', stderr: '' } } as never
  })
  on('process.spawn', async function* (_, e) {
    spawned.push([...e.argv])
    await new Promise(() => {}) // stays alive, as the helper does
    return { value: { code: 0, signal: null } }
  })
  on('session.id', () => ({ value: 'S1' }) as never)
  on('session.info', () => ({ value: { platform } }) as never)
  on('session.usage', () => ({ value: { startedAt: 0, context: { window: 200_000 }, rateLimits: [] } }) as never)
  on('command.register', () => ({ value: undefined }) as never)
  on('command.run', (_, e) => {
    commands.push(e.command)
    return { text: '' }
  })
  on('session.start', (_, e) => ({ cwd: e.cwd }))
  on('session.measure', (_, e) => ({ changed: e.changed }))

  const tap = (entry: object) => files.set(INBOX, { text: JSON.stringify(entry), mtimeMs: ++tick })
  return { files, spawned, commands, ran, tap }
}

const start = { cwd: '/w', surface: 'desktop', isInteractive: true } as never

const DB = {
  question: 'Which database should the job queue use?',
  header: 'Database',
  multiSelect: false,
  options: [
    { label: 'PostgreSQL', description: 'The main database' },
    { label: 'SQLite', description: 'A file beside the service' },
  ],
}

test('a measure writes the figures and starts the helper once', async ($, on) => {
  mock.clock(on, { now: 1_000 })
  const { files, spawned } = world(on)

  const figures = {
    context: { window: 200_000, tokens: 62_000, percent: 31 },
    rateLimits: [
      { kind: 'five_hour', percentUsed: 42, resetsAt: '2026-12-01T22:00:00Z' },
      { kind: 'seven_day', percentUsed: 18.5 },
    ],
    cost: { usd: 1.84 },
  }
  await $.session.measure({ ...figures, changed: ['rateLimits'] })
  await $.session.measure({ ...figures, changed: ['context'] })

  const status = JSON.parse(files.get(`${DIR}/status.json`)?.text ?? '{}')
  expect(status.sessionId).toBe('S1')
  expect(status.rateLimits).toEqual(figures.rateLimits)
  expect(status.contextPercent).toBe(31)
  expect(spawned).toEqual([[`${DIR}/TouchBarQuota`, DIR]])
})

test('/touchbar opens the view and /touchbar off folds it', async ($, on) => {
  const { ran } = world(on)

  const opened = await $.command.run({ command: 'touchbar', args: '' } as never)
  const folded = await $.command.run({ command: 'touchbar', args: 'off' } as never)

  expect(ran.filter(argv => argv[0] === 'pkill').map(argv => argv[1])).toEqual(['-USR1', '-USR2'])
  expect(opened.text).toBe('Touch Bar opened full width.')
  expect(folded.text).toBe('Touch Bar folded into the Control Strip.')
})

test('a Touch Bar answer closes the dialog and answers Claude', async ($, on) => {
  const clock = mock.clock(on, { now: 1_000 })
  const { files, tap } = world(on)
  let isDialogAborted = false
  on('tool.call', { tool: 'AskUserQuestion' }, async (_, e, next) => {
    await new Promise<void>(resolve => next.signal.addEventListener('abort', () => resolve()))
    isDialogAborted = true
    return { deny: 'dialog closed' }
  })

  await $.session.start(start)
  const call = $.tool.call({ tool: 'AskUserQuestion', questions: [DB] } as never)
  await clock.settle()

  const asked = JSON.parse(files.get(QUESTION)?.text ?? '{}')
  expect(asked.sessionId).toBe('S1')
  expect(asked.questions).toEqual([{ ...DB, options: ['PostgreSQL', 'SQLite'] }])

  tap({ seq: 5_000, sessionId: 'S1', action: 'answer', questionId: asked.id, answers: { [DB.question]: 'SQLite' } })
  await clock.advance(400)

  const answered = await call
  expect(answered.result).toEqual({ questions: [DB], answers: { [DB.question]: 'SQLite' } })
  expect(isDialogAborted).toBe(true)
  expect(files.get(QUESTION)?.text).toBe('{}')
})

test('an answer on screen takes the question off the Touch Bar', async ($, on) => {
  const clock = mock.clock(on, { now: 1_000 })
  const { files } = world(on)
  on('tool.call', { tool: 'AskUserQuestion' }, () => ({
    result: { questions: [DB], answers: { [DB.question]: 'PostgreSQL' } },
  }) as never)

  await $.session.start(start)
  const answered = await $.tool.call({ tool: 'AskUserQuestion', questions: [DB] } as never)
  await clock.settle()

  expect(answered.result).toEqual({ questions: [DB], answers: { [DB.question]: 'PostgreSQL' } })
  expect(files.get(QUESTION)?.text).toBe('{}')
})

test('a free-text question stays on screen only', async ($, on) => {
  mock.clock(on, { now: 1_000 })
  const { files } = world(on)
  on('tool.call', { tool: 'AskUserQuestion' }, () => ({ result: { questions: [], answers: {} } }) as never)

  await $.session.start(start)
  await $.tool.call({
    tool: 'AskUserQuestion',
    questions: [{ question: 'Name it?', header: 'Name', kind: 'text', multiSelect: false, options: [] }],
  } as never)

  expect(files.has(QUESTION)).toBe(false)
})

test('in a terminal, New session runs /clear in the session it names, only there', async ($, on) => {
  const clock = mock.clock(on, { now: 1_000 })
  const { commands, files, tap } = world(on)

  await $.session.start(start)
  expect(JSON.parse(files.get(`${DIR}/status.json`)!.text).newSession).toBe('clear')

  tap({ seq: 5_000, sessionId: 'S2', action: 'clear' })
  await clock.advance(400)
  expect(commands).toEqual([])

  tap({ seq: 6_000, sessionId: 'S1', action: 'clear' })
  await clock.advance(400)
  expect(commands).toEqual(['clear'])

  tap({ seq: 500, sessionId: 'S1', action: 'clear' }) // older than the session
  await clock.advance(400)
  expect(commands).toEqual(['clear'])
})

test('in the desktop app, the helper is told to open a session in this folder, never to /clear', async ($, on) => {
  const clock = mock.clock(on, { now: 1_000 })
  const { commands, files, tap } = world(on, 'macos', { HOME: '/home/t', CLAUDE_CODE_ENTRYPOINT: 'claude-desktop' })

  await $.session.start(start)
  const status = JSON.parse(files.get(`${DIR}/status.json`)!.text)
  expect(status.newSession).toBe('open')
  expect(status.folder).toBe('/Users/t/code/app')

  tap({ seq: 6_000, sessionId: 'S1', action: 'clear' }) // an older helper
  await clock.advance(400)
  expect(commands).toEqual([]) // the app would not show it
})

test('off macOS it writes nothing and starts nothing', async ($, on) => {
  const { files, spawned } = world(on, 'linux')

  await $.session.start(start)
  await $.session.measure({ context: { window: 200_000 }, rateLimits: [], changed: ['context'] })

  expect([...files.keys()]).toEqual([])
  expect(spawned).toEqual([])
})
