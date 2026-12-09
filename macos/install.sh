#!/bin/bash
# Install everything on a Mac: menu bar app (+ LaunchAgent), status line, claude-acc, skill.
# Safe to re-run; it rebuilds and replaces. Needs: Xcode Command Line Tools (swiftc), jq, Claude Code.
set -euo pipefail
cd "$(dirname "$0")/.."
REPO=$PWD
DATA="$HOME/claude-usage-menubar"   # app binary, alerts.json, run/ (usage lives in ~/.claude-accounts/.usage)
LABEL=com.noobsbot.claude-usage-menubar
OLD_LABEL=com.sandesh.claude-usage-menubar   # name used by older versions
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"

command -v swiftc >/dev/null || { echo "Install Xcode Command Line Tools first: xcode-select --install"; exit 1; }
command -v jq >/dev/null || { echo "jq is missing (it ships with macOS 15+, else: brew install jq)"; exit 1; }
command -v claude >/dev/null || echo "note: Claude Code isn't on PATH yet; install it, then log in with: claude"

echo "• building menu bar app"
mkdir -p "$DATA" "$HOME/.local/bin" "$HOME/.claude/skills" "$HOME/Library/LaunchAgents"
swiftc -O macos/menubar/*.swift -o "$DATA/ClaudeUsage"

echo "• status line, claude-acc, skill"
backup() { [ -f "$1" ] && ! cmp -s "$1" "$2" && cp "$1" "$1.bak-$(date +%Y%m%d-%H%M%S)" || true; }
backup "$HOME/.claude/statusline.sh" shared/statusline.sh
install -m 755 shared/statusline.sh "$HOME/.claude/statusline.sh"
install -m 755 shared/claude-acc "$HOME/.local/bin/claude-acc"
rm -rf "$HOME/.claude/skills/terminal-statusline"
cp -R skills/terminal-statusline "$HOME/.claude/skills/"

# Point Claude Code at the status line (keeps every other setting).
settings="$HOME/.claude/settings.json"
[ -f "$settings" ] || echo '{}' > "$settings"
tmp=$(mktemp)
jq '.statusLine = {type: "command", command: "~/.claude/statusline.sh", padding: 0}' "$settings" > "$tmp" && mv "$tmp" "$settings"

# Re-create claude-<name> launchers for accounts that already exist (e.g. restored ~/.claude-accounts).
[ -d "$HOME/.claude-accounts" ] && "$HOME/.local/bin/claude-acc" sync >/dev/null

echo "• LaunchAgent (starts at login, restarts on crash)"
cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key><array><string>$DATA/ClaudeUsage</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
  <key>ProcessType</key><string>Interactive</string>
  <key>StandardErrorPath</key><string>$DATA/error.log</string>
</dict></plist>
EOF
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
# Older versions used another label: stop that one and remove its file, so the app doesn't run twice.
launchctl bootout "gui/$(id -u)/$OLD_LABEL" 2>/dev/null || true
rm -f "$HOME/Library/LaunchAgents/$OLD_LABEL.plist"
launchctl bootstrap "gui/$(id -u)" "$PLIST"

case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) echo "note: add ~/.local/bin to PATH so claude-acc and claude-<name> work";; esac
echo "Done. Look for the ring in the menu bar; click it for every account. Add accounts there or: claude-acc add <name>"
