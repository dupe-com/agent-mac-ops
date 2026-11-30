#!/bin/bash
# Install/refresh the weekly safe cleanup ON the remote (a LaunchAgent for the SSH
# user). Copies cleanup.sh to ~/.agent-mac-ops/ there and runs `cleanup.sh --apply`
# once a week: only the "safe, regenerable" set (old Xcode DerivedData, Homebrew
# download cache, unavailable simulators, an oversized watchman log). It never stops
# processes and never touches worktrees; those stay manual.
# Output: ~/Library/Logs/agent-mac-ops-cleanup.log on the remote.
#   CLEANUP_WEEKDAY (0=Sun, default 0), CLEANUP_HOUR (default 4), CLEANUP_MIN (default 30)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
. "$ROOT/config.env"
LABEL="com.agent-mac-ops.cleanup"
WEEKDAY="${CLEANUP_WEEKDAY:-0}"; HOUR="${CLEANUP_HOUR:-4}"; MIN="${CLEANUP_MIN:-30}"

ssh -o BatchMode=yes -o ConnectTimeout=10 -o ClearAllForwardings=yes "$REMOTE_HOST" \
  "mkdir -p ~/.agent-mac-ops ~/Library/LaunchAgents ~/Library/Logs && cat > ~/.agent-mac-ops/cleanup.sh && chmod +x ~/.agent-mac-ops/cleanup.sh" \
  < "$ROOT/control/ops/bin/cleanup.sh"

ssh -o BatchMode=yes -o ConnectTimeout=10 -o ClearAllForwardings=yes "$REMOTE_HOST" "bash -s" <<REOF
set -e
PLIST="\$HOME/Library/LaunchAgents/$LABEL.plist"
cat > "\$PLIST" <<PEOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>/bin/bash</string>
    <string>\$HOME/.agent-mac-ops/cleanup.sh</string>
    <string>--apply</string>
    <string>--brief</string>
  </array>
  <key>StartCalendarInterval</key>
  <dict><key>Weekday</key><integer>$WEEKDAY</integer><key>Hour</key><integer>$HOUR</integer><key>Minute</key><integer>$MIN</integer></dict>
  <key>LowPriorityIO</key><true/>
  <key>Nice</key><integer>10</integer>
  <key>StandardOutPath</key><string>\$HOME/Library/Logs/agent-mac-ops-cleanup.log</string>
  <key>StandardErrorPath</key><string>\$HOME/Library/Logs/agent-mac-ops-cleanup.log</string>
</dict>
</plist>
PEOF
domain=gui/\$(id -u)
launchctl print "\$domain" >/dev/null 2>&1 || domain=user/\$(id -u)
launchctl bootout "\$domain/$LABEL" 2>/dev/null || true
launchctl bootstrap "\$domain" "\$PLIST"
echo "installed $LABEL on \$(hostname -s) in \$domain — weekday $WEEKDAY at $(printf '%02d:%02d' "$HOUR" "$MIN"); log: ~/Library/Logs/agent-mac-ops-cleanup.log"
REOF
