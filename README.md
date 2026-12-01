<div align="center">

<img src="docs/hero.png" alt="claude-touchbar-quota: your Claude quotas, right on your Touch Bar" width="100%">

# claude-touchbar-quota

**Your Claude 5-hour and weekly quotas, context fill and session cost, live on the MacBook Pro Touch Bar.**

[![Claude Code](https://img.shields.io/badge/Claude%20Code-2.1.331%2B-d97757?logo=anthropic&logoColor=white)](https://claude.com/claude-code)
[![Mod](https://img.shields.io/badge/type-function%20hooks%20mod-262626)](#install)
[![macOS](https://img.shields.io/badge/macOS-Touch%20Bar-999999?logo=apple&logoColor=white)](#requirements)
[![Tests](https://img.shields.io/badge/tests-3%20passing-3fb950)](tests/register.test.ts)
[![License: MIT](https://img.shields.io/badge/license-MIT-4493f8)](LICENSE)

[Install](#install) · [What it shows](#what-it-shows) · [Using it](#using-it) · [How it works](#how-it-works) · [Develop](#develop)

</div>

---

Claude Code knows how much of your plan you have burnt: the 5-hour window, the weekly one, how full the context is, what the session cost. It tells you in `/usage` and the status line, which you are not looking at when the limit hits. This mod puts those numbers on the strip of glass right above your keyboard, updated after every turn, colored as they climb.

## Install

```bash
git clone https://github.com/briangtn/claude-touchbar-quota.git ~/perso/claude-touchbar-quota
claude --plugin-dir ~/perso/claude-touchbar-quota
```

To load it in every session, terminal and desktop app alike, add it to `~/.claude/settings.json` (several mods are separated by `:`):

```json
{
  "env": {
    "CLAUDE_CODE_PLUGIN_DIRS": "~/perso/claude-touchbar-quota"
  }
}
```

On first start the mod compiles its small native helper with `xcrun swiftc` (a few seconds, a toast tells you), then the Touch Bar switches to the Claude view.

> [!NOTE]
> Mods (function hooks) are an early-access API of Claude Code and may change between releases. Built and tested on Claude Code 2.1.331, on a 13" MacBook Pro (M1) running macOS 27.

### Requirements

- A Mac with a Touch Bar (MacBook Pro 2016 to 2022).
- Xcode Command Line Tools: `xcode-select --install`.
- Touch Bar set to show **App Controls** with the Control Strip (System Settings › Keyboard › Touch Bar Settings).
- A Claude Pro or Max subscription for the 5-hour and weekly windows. With an API key the bar shows context and cost.

## What it shows

The full view takes the whole Touch Bar, Control Strip included, as soon as a session starts:

<img src="docs/screenshots/full-ok.png" alt="Touch Bar: 5 h 23%, 7 d 8%, context 31%, session $1.42">

| Meter       | What it is                                               | Right side          |
| ----------- | -------------------------------------------------------- | ------------------- |
| **5 h**     | the rolling 5-hour usage window of your plan             | time until it resets |
| **7 d**     | the weekly window                                        | time until it resets |
| **Context** | how full the current session's context window is         |                     |
| **Session** | what this session has cost so far, as `/cost` counts it | estimate, not a bill |

Each bar fills with its percentage and turns orange at 70 %, red at 90 %:

<img src="docs/screenshots/full-warn.png" alt="5 h at 76% in orange">
<img src="docs/screenshots/full-crit.png" alt="5 h at 94% in red, 23 minutes before reset">

A Claude gateway's spend limit, when you use one, takes the weekly meter's place as **Spend**. Labels follow your macOS language (English or French); `TOUCHBAR_QUOTA_LANG=en` forces one.

## Using it

- **Tap ✳︎ Claude** to fold the view. It leaves a compact item in the Control Strip, `5h·7d` in percent, colored like the meters:

  <img src="docs/screenshots/strip.png" alt="Control Strip with the 18·5 item" width="304">

- **Tap that item** to bring the full view back.
- **`/touchbar`** in Claude Code opens the full view, **`/touchbar off`** folds it.

## How it works

```mermaid
graph LR
  A[Claude Code session] -->|session.measure| B[mod: hooks/register.ts]
  B -->|writes| C[~/.claude/touchbar-quota/status.json]
  B -->|spawns once| D[TouchBarQuota helper]
  C -->|read every second| D
  D -->|draws| E[Touch Bar]
```

- The mod hooks `session.measure`, which the engine fires after every turn and whenever a rate-limit window moves by a point, and writes the figures to `~/.claude/touchbar-quota/status.json`.
- A mod has no access to AppKit, so the drawing is done by `helper/TouchBarQuota.swift`, a ~350-line AppKit program with no dependencies. The mod compiles it on first use and keeps it running with `$.process.spawn`.
- One helper serves every open session (a lock file keeps it single), and the latest measure wins. It quits with the session that started it; another open session starts a new one at its next measure.
- The full-width view and the Control Strip item use the private `DFRFoundation` / `NSTouchBar` calls that [MTMR](https://github.com/Toxblh/MTMR) and [Pock](https://github.com/pock/pock) rely on, looked up at run time: nothing private is linked.

<details>
<summary><b>Limits</b></summary>
<br>

| Case                                                   | What you get                                                        |
| ------------------------------------------------------ | ------------------------------------------------------------------- |
| No Touch Bar, or not macOS                             | the mod does nothing                                                |
| API key instead of a subscription                      | no 5 h / 7 d figures: the Control Strip item shows the context fill |
| Several sessions at once                               | quotas are the account's, so they agree; context and cost are those of the session that measured last |
| The full view is up                                    | it covers other apps' Touch Bar controls until you fold it          |
| A macOS update changes the private Touch Bar calls     | the helper may stop drawing: please open an issue                   |
| Touch Bar width other than 1004 pt                     | set `TOUCHBAR_QUOTA_WIDTH` in the environment Claude Code runs in   |

</details>

## Develop

```bash
npm test               # claude plugin test .
npm run validate       # claude plugin validate .
npm run build:helper   # recompile the helper by hand
```

The folder is watched by Claude Code when loaded with `--plugin-dir`: an edit to the mod reloads it in the running session, and an edit to the Swift source rebuilds the helper on the next load.

| File                        | Role                                                                     |
| --------------------------- | ------------------------------------------------------------------------ |
| `hooks/register.ts`         | the `session.measure` hook, the helper's build and life, `/touchbar`    |
| `helper/TouchBarQuota.swift` | the native helper: Control Strip item, full-width view, meters          |
| `tests/register.test.ts`    | status written, helper started once, `/touchbar`, nothing off macOS     |

Signals drive the helper from a shell too: `pkill -USR1 -f TouchBarQuota` opens the view, `-USR2` folds it.

Issues and PRs welcome, especially captures from 15" and 16" Touch Bars.

## License

MIT
