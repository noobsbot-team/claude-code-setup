# Status line stdin schema

Captured from Claude Code v2.1.289 on this machine (2026-10-05). Re-capture after upgrades (see SKILL.md workflow step 1).

| Field | Example | Notes |
|---|---|---|
| `session_id` | uuid | Key for per-session cache files (not `$$`, which changes every run). |
| `transcript_path` | `~/.claude/projects/…/<id>.jsonl` | Parsing it is expensive; cache results. |
| `cwd` | `/Users/…` | Same as `workspace.current_dir` in practice. |
| `scratchpad_dir` | `/private/tmp/…/scratchpad` | |
| `prompt_id` | uuid | |
| `session_name` | `"Claude usage monitor nav bar"` | Truncate before showing. |
| `effort.level` | `medium` | |
| `model.id` / `model.display_name` | `claude-opus-5-5` / `Opus 5.5` | Use `id` to look up `modelSettings` in settings.json. |
| `workspace.current_dir` / `project_dir` / `added_dirs` | | |
| `version` | `2.1.289` | |
| `output_style.name` | `default` | Show only when not default. |
| `cost.total_cost_usd` | `1.15` | |
| `cost.total_duration_ms` / `total_api_duration_ms` | | Wall clock vs API time. |
| `cost.total_lines_added` / `total_lines_removed` | `19` / `0` | |
| `context_window.context_window_size` | `1000000` | |
| `context_window.used_percentage` / `remaining_percentage` | `7` / `93` | Input tokens only. Can be null before first response. |
| `context_window.current_usage.{input_tokens, output_tokens, cache_creation_input_tokens, cache_read_input_tokens}` | | Used tokens = input + cache_creation + cache_read. |
| `context_window.total_input_tokens` / `total_output_tokens` | | Session totals. |
| `exceeds_200k_tokens` | `false` | |
| `prompt_cache.{warm, ttl, expires_at, hit_ratio, requests, misses, recache_tokens_if_cold, last_miss_cause, …}` | `true`, `"1h"`, epoch, `0.975` | `expires_at` also triggers a re-run. |
| `fast_mode` | `false` | |
| `thinking.enabled` | `true` | |
| `rate_limits.five_hour.{used_percentage, resets_at}` | `30`, epoch | Absent for API-key users / before first response. |
| `rate_limits.seven_day.{used_percentage, resets_at}` | `4`, epoch | Same. |

## Mentioned in docs/other projects but NOT seen in the capture above

`vim.mode`, `agent.name`, `worktree.*`, `workspace.git_worktree`, `workspace.repo`, `pr.{number,url,review_state}`. They may appear only in certain states (vim mode on, inside a worktree, PR open) or newer versions. Capture real input in that state before relying on them, and always read with `// empty`.

## Usage files

`~/.claude-accounts/.usage/<account>.json` (`main.json` for plain `claude`, `<name>.json` for `claude-<name>` launchers, which set `CLAUDE_ACCOUNT`):
```json
{"updated": 1791139833, "session": {"pct": 30, "resets_at": 1791150600}, "weekly": {"pct": 4, "resets_at": 1791280800}}
```
The status line writes it whenever Claude Code sends `rate_limits`, and reads it back as the fallback when it doesn't. The menu bar / tray apps also write usage API answers there with `"source": "api"` and `"live"` (epoch of the last Claude Code report). Treat as stale after ~15 min.
