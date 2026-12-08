<div align="center">

<img src="docs/hero.png" alt="claude-touchbar-quota: your Claude quotas, right on your Touch Bar" width="100%">

# claude-touchbar-quota

**Your Claude 5-hour and weekly quotas on the MacBook Pro Touch Bar, a New session button, and Claude's questions answered with one tap.**

[![Claude Code](https://img.shields.io/badge/Claude%20Code-2.1.331%2B-d97757?logo=anthropic&logoColor=white)](https://claude.com/claude-code)
[![Mod](https://img.shields.io/badge/type-function%20hooks%20mod-262626)](#install)
[![macOS](https://img.shields.io/badge/macOS-Touch%20Bar-999999?logo=apple&logoColor=white)](#requirements)
[![Tests](https://img.shields.io/badge/tests-8%20passing-3fb950)](tests/register.test.ts)
[![License: MIT](https://img.shields.io/badge/license-MIT-4493f8)](LICENSE)

[Install](#install) · [What it shows](#what-it-shows) · [Claude's questions](#claudes-questions) · [Using it](#using-it) · [How it works](#how-it-works) · [Develop](#develop)

</div>

---

Claude Code knows how much of your plan you have burnt: the 5-hour window, the weekly one, how full the context is. It tells you in `/usage` and the status line, which you are not looking at when the limit hits. This mod puts those numbers on the strip of glass right above your keyboard, updated after every turn, colored as they climb. And since the strip is right there, it also starts a fresh conversation and answers Claude's multiple-choice questions.

## Install

In Claude Code, one line:

```
/plugin install touchbar-quota --marketplace briangtn/claude-touchbar-quota
```

Or in two steps (also from a terminal, with `claude plugin …`):

```
/plugin marketplace add briangtn/claude-touchbar-quota
/plugin install touchbar-quota@claude-touchbar-quota
```

The mod is then loaded in every session, terminal and desktop app alike. Restart open sessions to pick it up. To update: `/plugin marketplace update claude-touchbar-quota`; to remove: `/plugin uninstall touchbar-quota`.

<details>
<summary><b>From a clone (to hack on it)</b></summary>
<br>

```bash
git clone https://github.com/briangtn/claude-touchbar-quota.git ~/perso/claude-touchbar-quota
claude --plugin-dir ~/perso/claude-touchbar-quota
```

To load the clone in every session, add it to `~/.claude/settings.json` (several mods are separated by `:`), and uninstall the marketplace copy so it is not loaded twice:

```json
{
  "env": {
    "CLAUDE_CODE_PLUGIN_DIRS": "~/perso/claude-touchbar-quota"
  }
}
```

</details>

On first start the mod compiles its small native helper with `xcrun swiftc` (a few seconds, a toast tells you), then the Touch Bar switches to the Claude view.

> [!NOTE]
> Mods (function hooks) are an early-access API of Claude Code and may change between releases. Built and tested on Claude Code 2.1.331, on a 13" MacBook Pro (M1) running macOS 27.

### Requirements

- A Mac with a Touch Bar (MacBook Pro 2016 to 2022).
- Xcode Command Line Tools: `xcode-select --install`.
- Touch Bar set to show **App Controls** with the Control Strip (System Settings › Keyboard › Touch Bar Settings).
- A Claude Pro or Max subscription for the 5-hour and weekly windows. With an API key the bar shows the context.

## What it shows

The full view takes the whole Touch Bar, Control Strip included, as soon as a session starts:

<img src="docs/screenshots/full-ok.png" alt="Touch Bar: 5 h 23%, 7 d 8%, context 31%, New session">

| Item              | What it is                                        | Right side           |
| ----------------- | ------------------------------------------------- | -------------------- |
| **5 h**           | the rolling 5-hour usage window of your plan      | time until it resets |
| **7 d**           | the weekly window                                 | time until it resets |
| **Context**       | how full the current session's context window is |                      |
| **＋ New session** | Desktop app: one tap opens a new Code session in the same folder. Terminal: `/clear` in the session on display, tap then tap again within 3 s to confirm | |

Each bar fills with its percentage and turns orange at 70 %, red at 90 %:

<img src="docs/screenshots/full-warn.png" alt="5 h at 76% in orange">
<img src="docs/screenshots/full-crit.png" alt="5 h at 94% in red, 23 minutes before reset">

A Claude gateway's spend limit, when you use one, takes the weekly meter's place as **Spend**. Labels follow your macOS language (English or French); `TOUCHBAR_QUOTA_LANG=en` forces one.

## Claude's questions

When Claude asks you something with `AskUserQuestion`, the choices land on the Touch Bar at the same time as the dialog on screen. Answer wherever you like: a tap on the Touch Bar answers Claude and closes the dialog, an answer on screen takes the question off the Touch Bar.

<img src="docs/screenshots/question.png" alt="Touch Bar: Database 1/2, the question, PostgreSQL, SQLite, Redis">

Several questions come one after the other (`1/2`, `2/2`). Multiple-choice ones toggle their options, then **Done** sends them:

<img src="docs/screenshots/question-multi.png" alt="Touch Bar: Extras 2/2 with CI picked and a Done button">

**✕** (or the orange header) leaves the question to the dialog on screen. Free-text and number questions stay on screen only.

## Using it

- **Tap ✳︎ Claude** to fold the view. It leaves a compact item in the Control Strip, `5h·7d` in percent, colored like the meters:

  <img src="docs/screenshots/strip.png" alt="Control Strip with the 18·5 item" width="304">

- **Tap that item** to bring the full view back.
- **`/touchbar`** in Claude Code opens the full view, **`/touchbar off`** folds it.

## How it works

```mermaid
graph LR
  A[Claude Code session] -->|session.measure| B[mod: hooks/register.ts]
  B -->|status.json, question.json| C[~/.claude/touchbar-quota]
  C -->|read 4× a second| D[TouchBarQuota helper]
  D -->|draws| E[Touch Bar]
  E -->|tap| D
  D -->|inbox.json| C
  C -->|answer, /clear| B
```

- The mod hooks `session.measure`, which the engine fires after every turn and whenever a rate-limit window moves by a point, and writes the figures and the session id to `status.json`.
- A mod has no access to AppKit, so the drawing is done by `helper/TouchBarQuota.swift`, a single AppKit file with no dependencies. The mod compiles it on first use and keeps it running with `$.process.spawn`.
- **Questions**: a `tool.call` hook on `AskUserQuestion` writes the choices to `question.json`, then races the dialog (`next(e)`) against the Touch Bar. A tap lands in `inbox.json`; the hook answers the tool with `{ result }` while the dialog is still pending, which aborts it.
- **New session**: in the desktop app the helper opens `claude://code/new?folder=…` itself, the app's own link for a new Code session, in the folder `status.json` names (a `/clear` run by a mod is not shown there: the old conversation would stay on screen). In a terminal the second tap writes a `clear` to `inbox.json`, addressed to the session on display, whose mod runs `/clear` through `$.command.run` and writes the new session id to `status.json` at once.
- One helper serves every open session (a lock file keeps it single). The latest measure wins the meters; each session only acts on the taps addressed to its own id. The helper quits with the session that started it; another open session starts a new one at its next measure.
- The full-width view and the Control Strip item use the private `DFRFoundation` / `NSTouchBar` calls that [MTMR](https://github.com/Toxblh/MTMR) and [Pock](https://github.com/pock/pock) rely on, looked up at run time: nothing private is linked.

<details>
<summary><b>Limits</b></summary>
<br>

| Case                                                   | What you get                                                        |
| ------------------------------------------------------ | ------------------------------------------------------------------- |
| No Touch Bar, or not macOS                             | the mod does nothing                                                |
| API key instead of a subscription                      | no 5 h / 7 d figures: the Control Strip item shows the context fill |
| Several sessions at once                               | quotas are the account's, so they agree; context and New session follow the session that measured last |
| New session in the desktop app                         | opens a new session in the sidebar, in the same folder (none for the app's temporary folders); the current one stays as it is |
| A free-text or number question, or a question's preview | answered on screen only                                            |
| Very long question text                                | cut to two lines: the dialog on screen has it whole                 |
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

| File                         | Role                                                                         |
| ---------------------------- | ---------------------------------------------------------------------------- |
| `hooks/register.ts`          | the measure, `AskUserQuestion` and `/touchbar` hooks, the inbox, the helper's life |
| `helper/TouchBarQuota.swift` | the native helper: Control Strip item, full-width view, questions            |
| `tests/register.test.ts`     | status, helper started once, `/touchbar`, both ways of answering, text questions, New session routing (terminal and desktop app), off macOS |

Signals drive the helper from a shell too: `pkill -USR1 -f TouchBarQuota` opens the view, `-USR2` folds it. A test build (`swiftc -D DEBUG`) taps options by itself: `TOUCHBAR_QUOTA_TAP="SQLite;Tests,CI"`.

Issues and PRs welcome, especially captures from 15" and 16" Touch Bars.

## License

MIT
