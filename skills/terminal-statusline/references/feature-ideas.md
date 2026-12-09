# Feature ideas (ranked)

**Done (2026-10-05):** 1 width-aware layout, 2 pace marker, 3 prompt-cache state, 4 tokens until auto-compact, 5 lines changed, 9 NO_COLOR (not ASCII/colour-blind toggles yet). Remaining: 6, 7, 8, 9 (partial), 10.

All computed inside the single jq program from stdin; `$now = now | floor`.

1. **Width-aware layout** — pass `--argjson cols "${COLUMNS:-120}"`; build segments as `[{text, prio}]`, measure visible width (`gsub("\u001b\\[[0-9;]*m"; "") | length`), drop highest `prio` until it fits; then bars 14→8 cells. Drop order: 7D → token counts → duration → effort.

2. **Pace marker on 5H/7D** — are you burning faster than time passes?
   ```jq
   def pace(reset; win): ((win - (reset - $now)) * 100 / win) | [., 0] | max | [., 100] | min;
   # win: 18000 (5h) or 604800 (7d); pass as tick to bar(); show "▲" in heat colour when used > pace
   ```

3. **Prompt cache state** — `if .prompt_cache.warm then "cache " + left(.prompt_cache.expires_at) else "cold " + tok(.prompt_cache.recache_tokens_if_cold) end`. Claude Code re-runs at `expires_at`, so it stays correct.

4. **Tokens until auto-compact** — `($compact - $used)` → `⇥ 49k`, heat-coloured as the gap shrinks (e.g. pct = used*100/compact).

5. **Lines changed** — `"+\(.cost.total_lines_added)"` in 114, `"-\(.cost.total_lines_removed)"` in 203, both dim-ish.

6. **Burn rate** — `.cost.total_cost_usd / (.cost.total_duration_ms / 3600000)` → `$x.xx/h` (guard duration < 60 s).

7. **PR badge** — only if captured input actually contains `pr.*` (not seen in v2.1.289). `#123 ✓` approved / `✗` changes requested / dim draft; OSC 8 link only when `TERM_PROGRAM=vscode`.

8. **Mode flags, shown only when non-default** — `fast_mode` → `⚡`-free text `fast`, `thinking.enabled == false` → `no-think`, `output_style.name != "default"`, `session_name` truncated to ~24 chars. (`vim.mode`, `agent.name`, `worktree.name` if they appear in captured input.)

9. **NO_COLOR / ASCII / colour-blind toggles** — env vars `NO_COLOR`, `STATUSLINE_ASCII=1`, `STATUSLINE_CB=1` passed to jq with `--arg`.

10. **Context sparkline** — append `used_percentage` per run to `~/.cache/claude-statusline/<session_id>.hist` (`printf '%s\n' "$pct" >> f`, needs pct via bash regex), read with `--rawfile`, render last 12 with `▁▂▃▄▅▆▇█`.

## Prior art (2026)

- ccstatusline (github.com/sirmalloc/ccstatusline) — Ink TUI configurator, multi-line, powerline + flex separators, 16/256/truecolor, git cached with TTL.
- claude-powerline (github.com/Owloops/claude-powerline) — minimal/powerline/capsule/tui styles, themes, auto colour depth, NO_COLOR/FORCE_COLOR, ASCII charset, auto-wrap.
- CCometixLine (github.com/Haleclipse/CCometixLine) — Rust, fast, needs Nerd Font.
- ccusage statusline (ccusage.com/guide/statusline) — burn rate, 5h block cost/time left, daily cost.
- claude-hud — context health bar, active tools, subagents, todos from the transcript.
- starship-claude (github.com/martinemde/starship-claude) — reuses starship.

What people value most: context %, rate limits + reset, cost/burn, git, themes, multi-line. Top complaint: slowness — the reason the Rust/offline options exist.
