#!/bin/bash
# Health probe for your always-on Mac. Runs ON the remote (shipped over SSH by
# remote-run.sh, which prepends WORK_DIR/TMUX_SESSION). Plain text, one fact per
# line, always exits 0 (report, don't fail). ⚠️ marks unambiguously-bad signals
# only — so a daily digest stays green unless action is genuinely needed.
export PATH=/opt/homebrew/bin:/usr/local/bin:$PATH   # shipped as non-login `bash -s`: Homebrew tmux isn't on PATH otherwise
SESSION="${TMUX_SESSION:-dev}"
WORK_DIR="${WORK_DIR:-~}"; WORK_DIR="${WORK_DIR/#\~/$HOME}"

echo "host: $(hostname -s)   $(date '+%F %T %Z')"
echo "uptime:$(uptime | sed 's/.*up //; s/, [0-9]* user.*//')"
echo "load:  $(uptime | sed -E 's/.*load averages?: //')"

# Disk — the one thing that silently kills an always-on host. Measure the data
# volume: `df /` is the sealed system volume and reads ~12% however full the disk is.
disk=$(df -h /System/Volumes/Data | awk 'NR==2{print $5" used ("$4" free)"}')
pct=$(df /System/Volumes/Data | awk 'NR==2{gsub("%","",$5); print $5}')
flag=""; [ "${pct:-0}" -ge 85 ] && flag="  ⚠️ LOW — run cleanup.sh"
echo "disk:  $disk$flag"

# Memory — swap plus the fseventsd leak seen in Nov 2026 (control/ops/AGENTS.md).
swap=$(sysctl -n vm.swapusage | awk '{for(i=1;i<=NF;i++) if($i=="used"){v=$(i+2); sub("M","",v); printf "%.0f", v/1024}}')
fse=$(ps -Ao rss=,comm= | awk '$2 ~ /fseventsd$/ {r+=$1} END{printf "%.0f", r/1048576}')
flag=""; [ "${fse:-0}" -ge 10 ] && flag="  ⚠️ fseventsd leak — see AGENTS.md"
echo "mem:   swap ${swap} GB used, fseventsd ${fse} GB$flag"

# Persistent dev session (informational — you may not always want it up).
tmux has-session -t "$SESSION" 2>/dev/null \
  && echo "tmux:  $SESSION up ($(tmux list-windows -t "$SESSION" 2>/dev/null | wc -l | tr -d ' ') windows)" \
  || echo "tmux:  $SESSION down"

# Repo state, if WORK_DIR is a git checkout (informational).
if [ -d "$WORK_DIR/.git" ]; then
  cd "$WORK_DIR" || exit 0
  echo "repo:  $(git branch --show-current 2>/dev/null) | $(git status --porcelain 2>/dev/null | wc -l | tr -d ' ') dirty files"
fi

# Optional Claude sync (docs/CLAUDE-SYNC.md). Prints nothing for a user who has not
# installed it; ⚠️ only for conflict copies, folder errors, or a stopped service.
# The other Mac being asleep is normal and is reported without a warning.
cs="$HOME/.agent-mac-ops/claude-sync-node.sh"
[ -f "$cs" ] && bash "$cs" status --brief 2>/dev/null

# Optional Claude projects service (docs/CLAUDE-PROJECTS.md). Prints nothing when not
# installed; ⚠️ only when it is installed but not running.
cp="$HOME/.agent-mac-ops/claude-projects-node.sh"
[ -f "$cp" ] && bash "$cp" status --brief 2>/dev/null

# Optional: drop an executable ~/.agent-mac-ops/health-hook.sh on the remote for
# project-specific checks (services, queues, GPU temp…). Its output is appended.
hook="$HOME/.agent-mac-ops/health-hook.sh"
[ -x "$hook" ] && { echo "--- health-hook ---"; "$hook"; }

exit 0   # always report, never fail — daily-check.sh treats nonzero as "unreachable"
