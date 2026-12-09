# claude-code-setup

Several Claude Code accounts on one machine, with one shared history, plus a usage menu bar / tray app and a status line. For Mac, Windows and Linux.

| Path | What it is |
|---|---|
| `macos/menubar/` | Menu bar app (Swift + SwiftUI), same look as the Linux tray: a ring with the 5-hour % in the menu bar; a panel with every account's 5h/7d usage and pace, today's API-equivalent cost, best account now, running sessions, and per-account actions (continue last session, recent or any folder, log in, remove); usage alerts |
| `windows/ClaudeUsageTray.ps1` | The same app as a Windows tray icon (PowerShell, nothing to compile) |
| `linux/` | Linux installer and tray icon (`claude-tray`, Python + GTK) — see [linux/README.md](linux/README.md) |
| `shared/statusline.sh` | Claude Code status line (same script on all three); names the account and saves its usage to `~/.claude-accounts/.usage/<account>.json` |
| `shared/claude-acc` | Several Claude accounts, one shared history: `claude-acc add work` → `claude-work` (macOS, Linux, Windows/Git Bash) |
| `skills/terminal-statusline` | Claude Code skill for status line work |

Usage comes from what Claude Code already reports to the status line, so the apps rarely call the
usage API (which rate-limits hard). They ask it only for an account whose numbers are over a few
minutes old, and save the answer to the same `.usage` file. On macOS that works for the main account
so far; extra accounts keep their logins in the Keychain under a name not yet wired in.

## Mac

Needs Xcode Command Line Tools (`xcode-select --install`), jq (built into macOS 15) and Claude Code.

```sh
git clone https://github.com/noobsbot-team/claude-code-setup.git ~/claude-code-setup
~/claude-code-setup/macos/install.sh
```

Builds the app into `~/claude-usage-menubar/`, installs a LaunchAgent (starts at login), copies the
status line / `claude-acc` / skill, and points `~/.claude/settings.json` at the status line.

## Windows

Needs [Git for Windows](https://git-scm.com/download/win) and Claude Code. The installer adds jq with winget.
For multiple accounts turn on **Developer Mode** (Settings → System → For developers): shared history
uses symlinks, and Windows only lets normal users make them in Developer Mode.

```powershell
git clone https://github.com/noobsbot-team/claude-code-setup.git $HOME\claude-code-setup
powershell -ExecutionPolicy Bypass -File $HOME\claude-code-setup\windows\install.ps1
```

The tray icon shows your 5-hour % (orange ≥70, red ≥90) with a weekly bar under it. Right-click (or
left-click) for accounts, today's cost and settings. If it's hidden, drag it out of the `^` overflow.

## Linux

```sh
./linux/install.sh --statusline --tray
```
Details, including `claude-acc share`, in [linux/README.md](linux/README.md).

## Accounts

```sh
claude-acc add work      # or "Add Account…" in the menu bar / tray menu; logs it in
claude-work              # Claude Code on that account; history, settings, skills shared
claude-acc list          # who each account is logged in as, plan, usage
claude-acc login work    # log in again
claude-acc run work --resume
claude-acc share         # make skills/plugins added to one project available everywhere
claude-acc rm work
```

If the browser is already signed in to claude.ai as another account, sign out there first (or use
a private window) when logging a new account in. `claude-acc` warns if two accounts end up on the
same email.

Each account is its own `CLAUDE_CONFIG_DIR` (`~/.claude-accounts/<name>`) with its own login, so
Remote Control works on all of them. Plain `claude` stays the main account.

### Same session on every account

You can start a session on one account and continue it on another with `--resume` or
`--continue`. It stays the same session.

Since Claude Code 2.1.333, Claude Code asks "This session belongs to another account" when you
do this. Its copy choice starts a new "(Branch)" session. `claude-acc` turns this question off
for you. It adds this to `~/.claude/settings.json`, which every account shares:

```json
"env": { "CLAUDE_CODE_DISABLE_ACCOUNT_DIALOG": "1" }
```

`claude-acc add`, `claude-acc sync` and every install or update add it. If you want the question
back, set the value to `"0"`. `claude-acc` keeps a value that is already there.

The other account gets the whole conversation, including the files Claude read. Use it with
accounts you own.

## Moving to a new machine

The installers set up the tools. Your data is separate: copy `~/.claude/projects` and
`~/.claude/history.jsonl` if you want old sessions, then log in again (`claude`, and
`claude-<name>` → `/login` for each extra account; `claude-acc sync` re-creates launchers if you
copied `~/.claude-accounts`).
