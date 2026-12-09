---
name: terminal-statusline
description: Design, build, debug or speed up a Claude Code status line (statusLine in settings.json, ~/.claude/statusline.sh, /statusline, subagentStatusLine) or any compact terminal UI — ANSI colour, 256 vs truecolor, progress/usage/context bars, sparklines, powerline segments, glyph width, NO_COLOR, narrow terminals. Use when the user wants to add, change or fix something on their status line, prompt bar, context or rate-limit/usage display, cost display, or asks why it is slow, garbled, misaligned or empty.
---

# Terminal status line design

The working reference is `~/.claude/statusline.sh` (bash + one jq call). Current look (user's choice, 2026-10-05, modelled on the "claude-statusline" project): line 1 `Opus 5.5 │ ◔ 23% │ folder (branch) │ ● thinking`; then `current` and `weekly` rows with 10 ●/○ dots, %, ▲ when ahead of pace, and `⟳` reset as a clock time (`7:00pm`, or `mar 10, 10:00am` if not today). Fits `$COLUMNS` via `fit()` with drop priorities; honours `NO_COLOR`. Previous two-line bar version with CTX/compact tick, cache TTL, lines changed: `~/.claude/statusline.sh.bak-*-bars`. Read the current script before changing anything; extend it rather than starting over.

References (load when relevant):
- `references/input-schema.md` — every stdin field seen, which can be null, gotchas.
- `references/terminal-rendering.md` — colour levels, palettes, glyph widths, bars, sparklines, alignment.
- `references/performance.md` — spawn budget, bash-builtin tricks, cache-with-TTL.
- `references/feature-ideas.md` — ranked ideas with jq snippets.

## How Claude Code runs the script

- Stdin is one JSON object; stdout is the status line (each line = one row; ANSI SGR is rendered).
- Re-run on: session start/resume, each new assistant message, after `/compact`, permission/vim mode changes, when a `rate_limits.*.resets_at` or `prompt_cache.expires_at` time passes, and every `refreshInterval` if set. Countdowns therefore stay right without a timer.
- Runs are debounced (~300 ms) and a new trigger cancels the in-flight run, so a slow script can be cancelled over and over while output streams. Speed is a correctness issue.
- stdout is captured, so `tput cols` is useless; use `$COLUMNS`.
- Hidden during permission prompts and help screens. `claude --debug` shows the script's stderr.
- Fields can be null before the first response — every read needs `// default`.

(Per https://code.claude.com/docs/en/statusline — re-check there if behaviour looks different.)

## Workflow

1. **Capture real stdin** — never design against a guessed schema. Temporarily add, right after `input=$(cat)`:
   `printf '%s' "$input" > "$HOME/.cache/claude-statusline-last.json"` (a redirect, no spawn). Wait for one refresh, read it with `jq .`, then remove the line. Copy useful shapes into `fixtures/`. Note `version`.
2. **Design** — rank by glance value: context %, rate limits + reset, then model/dir/branch, then cost/time. Give each segment a drop priority for narrow widths. Colour carries meaning only (heat, state), never decoration alone.
3. **Implement** — bash, exactly one `jq` process, no network, no `git`/`date`/`sed` spawns (see performance.md). Reset SGR after every segment.
4. **Preview** — `~/.claude/skills/terminal-statusline/scripts/preview.sh [script]` renders every fixture at COLUMNS 80/120/200 plus `NO_COLOR=1`, shows ANSI-stripped output and flags lines wider than COLUMNS.
5. **Time it** — `scripts/bench.sh [script]`. Budget on this machine: one spawn, mean under ~700 ms (bash and jq each cost 150–300 ms to start; the old 3-spawn version took 5–6 s). Check `uptime` first: browser video/WhatsApp calls push load to 20–45 and double every number, so compare old vs new in the same run.
6. **Install** — `cp` a backup of the script first. Settings key: `"statusLine": {"type": "command", "command": "~/.claude/statusline.sh", "padding": 0}`. Edit settings.json with jq to a temp file, validate, then move — never clobber other keys. Leave `refreshInterval` unset unless something shows wall-clock time (each tick costs a jq spawn). Changes to the script apply on the next refresh; no restart.

## Hard rules for this user's machine

- **256-colour only by default** (`38;5;n`). Terminal.app on Sequoia has no truecolor and sets no `COLORTERM`; VS Code supports both. Use truecolor only when `$COLORTERM` is `truecolor`/`24bit`. The user stays on Sequoia — don't plan around Tahoe's truecolor.
- **Honour `NO_COLOR`** (non-empty → no SGR at all).
- **Spawns cost 0.25–0.7 s each.** Count every `$(…)`, pipe and external command.
- **Never call `api.anthropic.com/api/oauth/usage`** (429 → ~30 min lockout). Use stdin `rate_limits`; fall back to `~/.claude-accounts/.usage/<account>.json` ("main" for plain `claude`; written by the status line itself and by the menu bar/tray apps).
- **No Nerd Font / Powerline private-use glyphs and no emoji** unless the user confirms their font; provide ASCII fallbacks.
- Auto-compact point = `settings.json` → `modelSettings.<model.id>.autoCompactWindow` (Opus 5.5 = 500k of a 1M window), not 100%.

## Colour and accessibility

- Current heat ramp (256): 114 green < 50%, 221 yellow ≥ 50, 208 orange ≥ 70, 203 red ≥ 90. Track 238, dim text 244, labels 250.
- Never colour-only: always print the number next to a bar; add a marker (`!`) at ≥ 90%.
- Colour-blind alternative (Okabe-Ito approx.): blue 32 → orange 214 → vermillion 166.
- Text must read on light and dark backgrounds: don't use 238 for text, only for bar tracks.

## Layout

- Keep it to the user's chosen layout (currently three lines). Line 1 = identity (model, context, dir, branch, mode flags); following lines = gauges.
- Visible width = ANSI-stripped character count, not bytes. Fit within `$COLUMNS` by dropping segments in priority order, then shrinking bars (14 → 8 cells), then middle-truncating the path (`~/a/…/z`).
- Consistent separators (`·` dim, or three spaces between gauges).

## Troubleshooting

- **Empty line**: script crashed — run it with a fixture by hand; jq syntax errors print to stderr. Common ones: `label` is a reserved jq keyword (don't use it as a parameter name); object values that are expressions need parentheses (`{p: 1, t: (fg(1) + "x")}`, `{a: (now + 1)}`).
- **Bars double-width / misaligned**: block elements and `│ · …` are East-Asian *Ambiguous*; Terminal.app → Settings → Profiles → Advanced → "Unicode East Asian Ambiguous characters are wide" must be off.
- **Stale or frozen**: script too slow and getting cancelled — run bench.sh.
- **Rate limits missing**: `rate_limits` is absent for API-key users and before the first response; the usage.json fallback covers it if the menu bar app is running.
