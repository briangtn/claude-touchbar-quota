import { expect, test } from 'claude-code/testing'

const DIR = '/home/t/.claude/touchbar-quota'

test('a measure writes the figures and starts the helper once', async ($, on) => {
  const writes: Record<string, string> = {}
  const spawned: string[][] = []
  const ran: string[][] = []

  on('env.get', () => ({ value: '/home/t' }))
  on('fs.exists', () => ({ value: true }))
  on('fs.stat', (_, e) => ({ value: { kind: 'file', size: 1, mtimeMs: e.path.endsWith('.swift') ? 1 : 2 } }) as never)
  on('fs.write', (_, e) => {
    writes[e.path] = e.text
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

  on('clock.now', () => ({ value: 1_000 }))
  on('session.measure', (_, e) => ({ changed: e.changed }))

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

  const status = JSON.parse(writes[`${DIR}/status.json`] ?? '{}')
  expect(status.rateLimits).toEqual(figures.rateLimits)
  expect(status.contextPercent).toBe(31)
  expect(status.costUSD).toBe(1.84)
  expect(ran).toEqual([]) // binary newer than its source: no rebuild
  expect(spawned).toEqual([[`${DIR}/TouchBarQuota`, DIR]])
})

test('/touchbar opens the view and /touchbar off folds it', async ($, on) => {
  const signals: string[] = []

  on('env.get', () => ({ value: '/home/t' }))
  on('fs.exists', () => ({ value: true }))
  on('fs.stat', (_, e) => ({ value: { kind: 'file', size: 1, mtimeMs: e.path.endsWith('.swift') ? 1 : 2 } }) as never)
  on('process.spawn', async function* () {
    await new Promise(() => {})
    return { value: { code: 0, signal: null } }
  })
  on('process.run', (_, e) => {
    if (e.argv[0] === 'pkill') signals.push(e.argv[1] ?? '')
    return { value: { exitCode: 0, stdout: '', stderr: '' } } as never
  })

  const opened = await $.command.run({ command: 'touchbar', args: '' } as never)
  const folded = await $.command.run({ command: 'touchbar', args: 'off' } as never)

  expect(signals).toEqual(['-USR1', '-USR2'])
  expect(opened.text).toBe('Touch Bar opened full width.')
  expect(folded.text).toBe('Touch Bar folded into the Control Strip.')
})

test('off macOS it writes nothing and starts nothing', async ($, on) => {
  const touched: string[] = []

  on('session.start', (_, e) => ({ cwd: e.cwd }))
  on('session.info', () => ({ value: { platform: 'linux' } }) as never)
  on('command.register', () => ({ value: undefined }) as never)
  on('fs.write', (_, e) => {
    touched.push(e.path)
    return { value: undefined }
  })
  on('process.spawn', async function* (_, e) {
    touched.push(e.argv.join(' '))
    return { value: { code: 0, signal: null } }
  })
  on('session.measure', (_, e) => ({ changed: e.changed }))

  await $.session.start({ cwd: '/w', surface: 'terminal', isInteractive: true } as never)
  await $.session.measure({ context: { window: 200_000 }, rateLimits: [], changed: ['context'] })

  expect(touched).toEqual([])
})
