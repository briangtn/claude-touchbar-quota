import type { EngineInterface, Register, SessionContextUsage, SessionCost, SessionRateLimit } from 'claude-code'

// touchbar-quota: puts Claude's usage in the Mac Touch Bar.
//
// The mod writes the figures to ~/.claude/touchbar-quota/status.json each time
// the engine measures the session, and keeps a small native helper running
// (helper/TouchBarQuota.swift, compiled on first use) that draws them in the
// Control Strip. One helper serves every session; the latest measure wins.

type Figures = {
  context: SessionContextUsage
  rateLimits: SessionRateLimit[]
  cost?: SessionCost
}

type Paths = { dir: string; bin: string; status: string; src: string }

const helper = {
  isRunning: false,
  isUnavailable: false,
  build: undefined as Promise<boolean> | undefined,
}

async function paths($: EngineInterface): Promise<Paths> {
  const home = (await $.env.get('HOME')) ?? ''
  const dir = `${home}/.claude/touchbar-quota`
  return {
    dir,
    bin: `${dir}/TouchBarQuota`,
    status: `${dir}/status.json`,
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

async function writeStatus($: EngineInterface, f: Figures): Promise<void> {
  const p = await paths($)
  const status = {
    updatedAt: await $.clock.now(),
    rateLimits: f.rateLimits,
    contextPercent: f.context.percent ?? null,
    costUSD: f.cost?.usd ?? null,
  }
  await $.fs.write(p.status, JSON.stringify(status))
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
}
