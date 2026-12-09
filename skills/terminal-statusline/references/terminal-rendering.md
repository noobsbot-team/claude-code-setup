# Terminal rendering

## Colour levels

| Level | SGR | When |
|---|---|---|
| none | — | `NO_COLOR` non-empty (https://no-color.org) |
| 16 | `31`–`37`, `90`–`97` | Only if asked; themes remap these unpredictably. |
| 256 | `38;5;n` / `48;5;n` | **Default here.** Terminal.app (Sequoia) and VS Code. |
| truecolor | `38;2;r;g;b` | Only when `$COLORTERM` is `truecolor` or `24bit` (https://github.com/termstandard/colors). Terminal.app gets it in macOS 26 only, which this user won't install. |

`TERM_PROGRAM` (`Apple_Terminal`, `vscode`, `iTerm.app`) is a hint for features such as OSC 8 links, not proof of colour depth.

Always end each segment with `\e[0m`. Bold (`1`) and dim (`2`) render in both terminals; `2` can be too faint on some themes, so prefer an explicit grey (244).

## Palettes (256)

- Heat: 114 green → 221 yellow (≥50) → 208 orange (≥70) → 203 red (≥90).
- Colour-blind safe (Okabe-Ito approx., https://jfly.uni-koeln.de/color/): 32 blue → 214 orange → 166 vermillion.
- Neutral: 231 white, 250 labels, 244 dim text, 238 bar track (track only, too dark for text).
- Accents in use: 98 model pill background, 141 effort, 75 folder, 180 branch.

## Glyphs and width

East-Asian width (checked with Python `unicodedata.east_asian_width`):

| Glyph | Width class | Note |
|---|---|---|
| `█ ▉ ▊ ▋ ▌ ▍ ▎ ▏ ▕` | Ambiguous | Fine unless "ambiguous = wide" is on in the terminal. |
| `│ · … ↑ ↓ ○ ◔ ◑ ◕ ●` | Ambiguous | Same. |
| `░ ▰ ▱ ⎇ ↻ ✓ ✗ ▁▂▃▄▅▆▇` | Neutral / narrow | Safe. |
| Emoji (with or without VS16) | Wide, inconsistent | Avoid. |
| Nerd Font / Powerline (`U+E0A0`, `U+E0B0`…) | Private use | Only with a confirmed patched font; else tofu boxes. |

ASCII fallbacks: `█`→`#`, `░`→`-`, `▕▏`→`[ ]`, `│`→`|`, `·`→`-`, `⎇`→`@`, `↻`→`in`.

## Bars

Eighth-block smooth fill: levels = 8 × width. `full = floor(e/8)`, remainder picks from `["", "▏","▎","▍","▌","▋","▊","▉"]`, rest is track `░`. Frame with `▕ … ▏`. A threshold tick (`│`, colour 250) replaces a track cell at `floor(tick% × width / 100)` — used for the auto-compact point and could mark "pace" on rate-limit bars. See `bar()` in `~/.claude/statusline.sh`.

## Sparklines

`▁▂▃▄▅▆▇█` mapped from value range. Needs history: append one number per run to `~/.cache/claude-statusline/<session_id>.hist` using `printf >>` (no spawn) and read the last N with `read` in a loop, or let jq read it with `--rawfile`.

## Alignment and width

- Visible width = strip `\e\[[0-9;]*m` then count characters.
- Right-align: spacer = `$COLUMNS` − visible width of left − visible width of right (compute in jq; pass `--argjson cols "${COLUMNS:-120}"`).
- Truncate paths in the middle: keep the first and last component, `…` between.
- Narrow terminals: drop lowest-priority segments first, then shrink bars, then truncate text.

## Links

OSC 8 (`\e]8;;URL\e\\text\e]8;;\e\\`) works in VS Code, iTerm2, Kitty, WezTerm; Terminal.app prints the text without a link. Gate on `TERM_PROGRAM`.
