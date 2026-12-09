# Linux: several Claude accounts on one machine

Run more than one Claude subscription side by side on Linux. Each account keeps its own login,
and all accounts share one history, settings, skills, plugins and memory. You can `--resume`
a conversation started on one account from another, and it stays the same session (see
"Same session on every account" in the main README).

`claude-acc` and the status line are the shared ones in `../shared/` (the same scripts run on
macOS, Linux and Windows); this folder adds the Linux installer and tray icon.

| File | What it does |
|---|---|
| `../shared/claude-acc` | Adds, logs in, lists, runs and removes accounts |
| `../shared/statusline.sh` | Optional status line that names the account and records its usage |
| `claude-tray` | Optional tray icon: every account's usage at a glance, and a menu to open Claude on any of them |
| `install.sh` | Installs the above |

## Install

Needs Claude Code, `jq` and bash.

```sh
cd claude-code-setup
./linux/install.sh                # just claude-acc
./linux/install.sh --statusline   # also the account-aware status line
./linux/install.sh --tray         # also the tray icon (starts now and at login)
./linux/install.sh --share        # also share project skills/plugins with every project/account
```

`claude-acc` goes into `~/.local/bin`. Fish users run `fish_add_path ~/.local/bin` once.

## Use

```sh
claude-acc add work               # creates launcher `claude-work` and opens the login
claude-work                       # Claude Code on the work account
claude                            # still your main account, unchanged
claude-acc list                   # who each account is logged in as, plan, usage
claude-acc login work             # log in again if a login expired
claude-acc run work --resume      # same as: claude-work --resume
claude-acc rm work                # log out and delete the account
claude-acc share                  # make project skills/plugins available everywhere (below)
```

When a login asks you to paste a code, `claude-acc` shows a `*` for each character so you can
see the paste arrived. It also refuses a code from an older login tab, which Claude Code would
otherwise reject with a bare "400".

When logging in, the browser may already be signed in to claude.ai as your main account.
Sign out there first, or open the login link in a private window.
`claude-acc` warns you if two accounts end up on the same email.

Two accounts can run at the same time in different terminals.

## Tray icon (optional)

A ring in the panel shows the 5-hour usage of the account you're using, with its name and
percentage next to it. Click it for the menu:

- **Accounts.** Each card shows the plan, the 5-hour and weekly bars with a pace marker (where
  you'd be if you spent evenly), when each resets, and how long ago the account was used.
- **Account submenu.** Hover a card to continue your last session on that account, open Claude in
  a recent folder or any folder, copy its command, log in again, or remove it.
- **Today.** API-equivalent cost of all accounts today, with prompts, active time and lines
  changed.
- **Best account now.** The account with the most room left. Click it to continue your last
  session there.
- **Running sessions.** Which Claude sessions are open, which account each one uses, and which
  are working right now.
- **Add account…** asks for a name, then logs it in through the browser. No code to paste.

Usage comes from the status line while Claude Code runs. When an account sits idle, the tray asks
Anthropic's usage endpoint every 5 minutes instead, with that account's own login.

**Settings** picks what the panel shows (session %, weekly too, or only the ring; account name,
reset countdown, today's cost). It also turns usage alerts on or off: a notification at 80% and
95%, and when a full limit resets. You can hide emails and turn off the API checks there too.

Needs Python 3 with GTK 3 bindings (`python-gobject` on Arch, `python3-gi` on Debian and Ubuntu).
On Cinnamon it uses XApp's status icon, which can show text in the panel. Elsewhere it falls back
to a plain tray icon. Run `claude-tray --test` to print what it sees without opening anything.
Errors and crashes go to `~/.cache/claude-tray/tray.log`. After a crash it restarts itself.

## Share skills and plugins across projects (optional)

Every account already shares user-level skills and plugins (`~/.claude/skills`, `~/.claude/plugins`
and `settings.json` are links into `~/.claude`). What isn't shared is something added to **one
project** — a skill in `<project>/.claude/skills/`, or a plugin turned on in that project's
`.claude/settings.json` / `settings.local.json`. `claude-acc share` promotes those to user level:

```sh
claude-acc share           # share what's new now
claude-acc share --auto    # also do it at the start of every Claude session, any account
claude-acc share --no-auto # stop doing it automatically
```

- Skills get a link in `~/.claude/skills/<name>` pointing at the project's copy, so edits in the
  project show up everywhere. A name already used by another skill or by an enabled plugin is
  skipped and reported. If the project folder is deleted, its link is removed.
- Plugins are installed (if needed) and enabled at user scope with `claude plugin`. If the project
  names a marketplace you don't have yet, it is added first. A plugin enabled at user level is on
  in every project.
- Projects are found from your Claude history, each account's `.claude.json`, and any `.claude/`
  folder under `~/Projects` (change with `CLAUDE_ACC_PROJECTS=dir1:dir2`).
- Each item is shared once and remembered in `~/.claude-accounts/.shared`. If you later remove a
  shared skill or disable a shared plugin, it stays that way. `--auto` runs log to
  `~/.claude-accounts/.shared.log`.
- Something shared at the start of a session is available from the next session on.

## How it works

- `claude` uses `~/.claude` as before. That is the **main** account.
- Each extra account is a folder `~/.claude-accounts/<name>`. Its launcher sets
  `CLAUDE_CONFIG_DIR` to that folder, plus `CLAUDE_ACCOUNT=<name>` for the status line.
- On Linux, Claude Code keeps the login in `.credentials.json` inside that folder. So each
  account's login is separate with no keyring involved.
- Shared items are symlinks into `~/.claude`: `projects`, `history.jsonl`, `settings.json`,
  `skills`, `plugins`, `agents`, `commands`, `hooks`, `CLAUDE.md`, `plans`, `tasks`, `todos` and a
  few caches. Anything not on that list stays per account.
- A new account starts with a copy of main's `~/.claude.json` minus the login and
  subscription caches. Onboarding, theme and trusted folders carry over. Later changes there, like
  trusting a new folder or adding a user-scoped MCP server, stay per account.

## Status line (optional)

```
Opus 5.5 │ ◉ work │ ◔ 23% │ my-project (main) │ ● thinking
current  ●●●○○○○○○○ 28%   ⟳ 7:00pm
weekly   ●●●●●●●●○○ 79%   ⟳ oct 14, 10:00am
```

It names the account once extra accounts exist, so you know which subscription a window is
spending. It saves each account's 5-hour and weekly usage to `~/.claude-accounts/.usage/`,
which fills the usage column in `claude-acc list`. It never calls the API.

## If something looks off

- `claude-acc sync` re-links shared items and rewrites launchers. It warns about a real file
  where a link should be. That happens if Claude Code replaced a link. Merge that file into
  `~/.claude`, delete it, and sync again.
- Removing everything: `claude-acc rm <name>` for each account, then `./linux/install.sh --uninstall`.
  That also removes the tray icon and its autostart entry.
