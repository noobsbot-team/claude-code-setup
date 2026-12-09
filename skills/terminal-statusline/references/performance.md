# Performance

## Budget

Measured on this machine (HP Kaby Lake hackintosh): starting any process costs 0.25–0.7 s (`jq -n 1` ≈ 0.5 s, `git branch --show-current` ≈ 0.7 s, `date` ≈ 0.25 s). The first status line (3 jq + git + date) took 5–6 s; the single-jq version takes 0.6–1.8 s depending on load. Target: **one spawn total**.

## Replace spawns with builtins

| Instead of | Use |
|---|---|
| `jq -r .x <<<"$input"` before the main jq | bash regex: `[[ $input =~ \"current_dir\":[[:space:]]*\"([^\"]*)\" ]] && d=${BASH_REMATCH[1]}` |
| `git branch --show-current` | walk up from the dir; `read -r head < "$d/.git/HEAD"`; strip `ref: refs/heads/`. If `.git` is a *file* (worktree/submodule), read its `gitdir: …` line and look for `HEAD` there. |
| `date +%s` | jq `now \| floor` (macOS `/bin/bash` is 3.2: no `$EPOCHSECONDS`, no `printf '%(%s)T'`). |
| `cat file` | `read -r x < file`, or `jq --slurpfile v file` / `--rawfile`. |
| `sed`/`cut`/`tr` | parameter expansion `${x#pre}`, `${x%suf}`, `${x/a/b}`, `${x:0:7}`. |
| `$(printf …)` | `printf -v var …` |
| `basename`/`dirname` | `${p##*/}`, `${p%/*}` |

Missing optional files: point the argument at `/dev/null` (`[ -f "$f" ] || f=/dev/null`) so `--slurpfile` yields `[]` instead of failing.

## Caching expensive data

For anything that needs a real command (git dirty count, ahead/behind, transcript scans):
- Cache file keyed by `session_id`: `~/.cache/claude-statusline/<session_id>.<what>`.
- Store the epoch it was written; jq compares with `now` and the script uses the cached value regardless.
- Refresh in the background without blocking: `( … > "$f.tmp" && mv "$f.tmp" "$f" ) &` only when stale. That still forks, so do it at most once per TTL (check the TTL with builtins first, e.g. a marker file and `[ marker -nt other ]`).
- Better: a separate long-lived process (like the menu bar app writing `usage.json`) writes the data and the status line only reads it.

## Measuring

`scripts/bench.sh [script]` runs every fixture 10 times and reports mean/max ms. Compare before and after each change; load on this machine varies, so look at the mean over several runs.
