#!/bin/bash
# Install/refresh the clipboard-image auto-mirror on THIS control Mac (launchd).
# Keeps clip-watch.sh running so screenshots you copy here land on the remote's
# clipboard automatically — no manual `<alias>-clip`. Re-run to apply config changes.
#   uninstall:  launchctl unload ~/Library/LaunchAgents/com.agent-mac-ops.clip-watch.plist
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$ROOT/config.env"
command -v pngpaste >/dev/null || { echo "needs pngpaste — brew install pngpaste" >&2; exit 1; }

LABEL="com.agent-mac-ops.clip-watch"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
LOG="$HOME/Library/Logs/agent-mac-ops-clip-watch.log"
mkdir -p "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"

cat > "$PLIST" <<PEOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>/bin/bash</string>
    <string>$ROOT/control/bin/clip-watch.sh</string>
  </array>
  <key>EnvironmentVariables</key>
  <dict><key>CLIP_WATCH_INTERVAL</key><string>${CLIP_WATCH_INTERVAL:-1.5}</string></dict>
  <key>KeepAlive</key><true/>
  <key>RunAtLoad</key><true/>
  <key>StandardOutPath</key><string>$LOG</string>
  <key>StandardErrorPath</key><string>$LOG</string>
</dict>
</plist>
PEOF

# Modern launchctl (bootout/enable/bootstrap/kickstart) instead of legacy load/unload,
# which can leave a job loaded-but-never-started after repeated reloads (runs=0). Then
# verify it's actually running rather than blindly reporting success.
DOMAIN="gui/$(id -u)"
launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null || true
launchctl enable "$DOMAIN/$LABEL" 2>/dev/null || true
# Right after a bootout, bootstrap can fail with "5: Input/output error" while
# launchd is still tearing the old job down. Retry briefly instead of exiting with
# the watcher stopped.
for i in 1 2 3 4 5; do
  launchctl bootstrap "$DOMAIN" "$PLIST" 2>/dev/null && break
  [ "$i" = 5 ] && { echo "launchctl bootstrap failed 5 times; run this script again" >&2; exit 1; }
  sleep 1
done
launchctl kickstart -k "$DOMAIN/$LABEL" 2>/dev/null || true

sleep 0.3
if launchctl print "$DOMAIN/$LABEL" 2>/dev/null | grep -q 'state = running'; then
  echo "installed $LABEL — clipboard images auto-mirror to $REMOTE_HOST; log: $LOG"
else
  echo "installed $LABEL but it is NOT running — check $LOG" >&2
fi
echo "  stop/disable: launchctl bootout $DOMAIN/$LABEL"

# agy (Antigravity CLI) won't read the remote's clipboard over SSH unless it can't
# tell it's over SSH. Push a small zsh wrapper and source it from the remote's rc
# file, so Ctrl+V in agy picks up the images this watcher mirrors.
# Opt out: AGY_CLIPBOARD_FIX=false.
if [ "${AGY_CLIPBOARD_FIX:-true}" = "true" ]; then
  if ssh -o ConnectTimeout=8 "$REMOTE_HOST" 'mkdir -p ~/.agent-mac-ops && cat > ~/.agent-mac-ops/agy-clipboard.zsh' \
       < "$ROOT/remote/agy-clipboard.zsh" \
     && ssh -o ConnectTimeout=8 "$REMOTE_HOST" '
       line="[ -f ~/.agent-mac-ops/agy-clipboard.zsh ] && source ~/.agent-mac-ops/agy-clipboard.zsh"
       rc=~/.zshrc; [ -f ~/.zshrc.local ] && rc=~/.zshrc.local
       grep -qF "agent-mac-ops/agy-clipboard.zsh" ~/.zshrc ~/.zshrc.local 2>/dev/null \
         || printf "\n# agent-mac-ops: let agy paste clipboard images over SSH\n%s\n" "$line" >> "$rc"'; then
    echo "installed agy clipboard fix on $REMOTE_HOST (new shells pick it up; restart agy)"
  else
    echo "couldn't install the agy clipboard fix on $REMOTE_HOST (unreachable?); re-run later" >&2
  fi
else
  ssh -o ConnectTimeout=8 "$REMOTE_HOST" 'rm -f ~/.agent-mac-ops/agy-clipboard.zsh' 2>/dev/null || true
fi
