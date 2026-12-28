#!/bin/bash
# Keeps `claude remote-control` running so Claude projects can start threads on this
# Mac. Runs ON the remote; control/bin/claude-projects.sh copies it to
# ~/.agent-mac-ops/ and calls it over SSH. Guide: docs/CLAUDE-PROJECTS.md.
#
#   claude-projects-node.sh install <dir> <capacity>   write + load the LaunchAgent
#   claude-projects-node.sh run                        what launchd starts (don't run by hand)
#   claude-projects-node.sh status [--brief]
#   claude-projects-node.sh sessions                   number of open threads
#   claude-projects-node.sh restart | logs | uninstall
set -uo pipefail
LABEL="com.agent-mac-ops.claude-projects"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
LOG="$HOME/Library/Logs/agent-mac-ops-claude-projects.log"
SELF="$HOME/.agent-mac-ops/claude-projects-node.sh"
CLAUDE="$HOME/.local/bin/claude"
# The login (gui) domain, not user/: Claude's sign-in is in the login keychain, which
# is only unlocked once this user has logged in at the screen.
DOMAIN="gui/$(id -u)"

die() { echo "claude-projects: $*" >&2; exit 1; }
job_pid() { launchctl print "$DOMAIN/$LABEL" 2>/dev/null | awk '$1=="pid" && $2=="="{print $3; exit}'; }
plist_env() { /usr/libexec/PlistBuddy -c "Print :EnvironmentVariables:$1" "$PLIST" 2>/dev/null; }

# Other `claude remote-control` servers already working in folder $1 (started by hand).
others_in() {
  local p cwd
  for p in $(pgrep -u "$(id -u)" -f '/claude remote-control( |$)'); do
    [ "$p" = "$$" ] && continue
    cwd="$(lsof -a -p "$p" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p')"
    [ "$cwd" = "$1" ] && echo "$p"
  done
  return 0
}

# Threads work in their own worktree. The idle session the server opens for itself sits
# in the main folder, so leave that one out.
live_sessions() {
  local pid p dir cwd n=0; pid="$(job_pid)"
  [ -n "$pid" ] || { echo 0; return; }
  dir="$(cd "$(plist_env CLAUDE_PROJECTS_DIR)" 2>/dev/null && pwd -P)"
  for p in $(pgrep -P "$pid" -f -- '--sdk-url'); do
    cwd="$(lsof -a -p "$p" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p')"
    [ "$cwd" = "$dir" ] || n=$((n + 1))
  done
  echo "$n"
}

is_serving() {  # the job's process has become claude, not the script still waiting
  local pid; pid="$(job_pid)"
  [ -n "$pid" ] && ps -o command= -p "$pid" | grep -q '/claude remote-control'
}

# What claude last said since it was started: "ready", its error line, or nothing yet.
# A running process is not proof: it can sit on an error for a minute before exiting.
last_word() {
  LC_ALL=C grep -aoE '\] starting remote-control|\] Ready$|Connected [^ ]+ https|Error: .*' "$LOG" 2>/dev/null | tail -n 1 \
    | sed -e 's/^\] Ready$/ready/' -e 's/^Connected .*/ready/' -e '/^\] starting/d'
}

cmd_run() {
  local dir cap told=""
  cap="${CLAUDE_PROJECTS_CAPACITY:-10}"
  cd "${CLAUDE_PROJECTS_DIR:?}" || die "no such folder: $CLAUDE_PROJECTS_DIR"
  dir="$(pwd -P)"
  # launchd never rotates logs.
  [ "$(stat -f %z "$LOG" 2>/dev/null || echo 0)" -gt 10485760 ] && : > "$LOG"
  # Two servers on one folder would both offer it to projects. Wait for a hand-started
  # one to end, then take over.
  while [ -n "$(others_in "$dir")" ]; do
    [ -z "$told" ] && echo "[$(date '+%F %T')] another remote-control is running in $dir; waiting for it to end" && told=1
    sleep 10
  done
  echo "[$(date '+%F %T')] starting remote-control in $dir (up to $cap open threads)"
  ulimit -n 65536 2>/dev/null || true   # launchd's default of 256 is too low for bun/node
  # Don't add --no-create-session-in-dir. With it every start registers under a new
  # environment ID, and a project keeps sending threads to the old one.
  # Through an interactive login shell so threads and worktree hooks get the PATH
  # (bun, node, gh) that a hand-started server would have.
  export POWERLEVEL9K_DISABLE_GITSTATUS=true
  exec "${SHELL:-/bin/zsh}" -lic 'exec "$@"' claude-projects \
    "$CLAUDE" remote-control --spawn worktree --capacity "$cap"
}

cmd_install() {
  local dir="${1:?folder}" cap="${2:?capacity}"
  dir="${dir/#\~/$HOME}"
  case "$cap" in ''|*[!0-9]*|0*) die "capacity must be a whole number of 1 or more" ;; esac
  case "$dir" in *[\&\<\>]*) die "folder can't contain & < >" ;; esac
  [ -d "$dir" ] || die "no such folder on $(hostname -s): $dir"
  git -C "$dir" rev-parse --git-dir >/dev/null 2>&1 || die "$dir is not a git repo (each thread needs its own worktree)"
  [ -x "$CLAUDE" ] || die "Claude Code is not installed at $CLAUDE"
  launchctl print "$DOMAIN" >/dev/null 2>&1 || die "nobody is logged in at the screen of $(hostname -s); log in there first"
  mkdir -p "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"
  cat > "$PLIST" <<PEOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array><string>/bin/bash</string><string>$SELF</string><string>run</string></array>
  <key>EnvironmentVariables</key>
  <dict>
    <key>CLAUDE_PROJECTS_DIR</key><string>$dir</string>
    <key>CLAUDE_PROJECTS_CAPACITY</key><string>$cap</string>
  </dict>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ThrottleInterval</key><integer>30</integer>
  <key>ExitTimeOut</key><integer>45</integer>
  <key>ProcessType</key><string>Interactive</string>
  <key>StandardOutPath</key><string>$LOG</string>
  <key>StandardErrorPath</key><string>$LOG</string>
</dict>
</plist>
PEOF
  plutil -lint -s "$PLIST" || die "bad plist: $PLIST"
  unload
  launchctl bootstrap "$DOMAIN" "$PLIST" || die "launchd refused the job"
  echo "installed on $(hostname -s): $dir, up to $cap open threads"
}

unload() {  # bootout returns before the old job is gone; bootstrap fails until it is
  launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null
  local _; for _ in $(seq 1 60); do
    launchctl print "$DOMAIN/$LABEL" >/dev/null 2>&1 || return 0; sleep 1
  done
  die "the old job did not stop within 60 seconds"
}

cmd_status() {
  local dir other word
  if [ ! -f "$PLIST" ]; then
    [ "${1:-}" = "--brief" ] || echo "projects: not installed"
    return 0
  fi
  dir="$(plist_env CLAUDE_PROJECTS_DIR)"
  if is_serving; then
    word="$(last_word)"
    case "$word" in
      ready) echo "projects: ready, $(live_sessions) of $(plist_env CLAUDE_PROJECTS_CAPACITY) threads open ($dir)" ;;
      "")    echo "projects: starting ($dir)" ;;
      *"already served"*) echo "projects: ⚠️ not ready: Claude still counts the last run as connected, as after a crash or power cut. It retries by itself; allow about 5 minutes" ;;
      *)     echo "projects: ⚠️ not ready: $word" ;;
    esac
  elif [ -n "$(job_pid)" ]; then
    other="$(others_in "$(cd "$dir" 2>/dev/null && pwd -P)" | tr '\n' ' ')"
    if [ -n "$other" ]; then echo "projects: a hand-started remote-control is serving $dir (pid ${other% }); the service takes over when it ends"
    else echo "projects: starting ($dir)"; fi
  else
    echo "projects: ⚠️ installed but not running; see $LOG"
  fi
  return 0
}

case "${1:-status}" in
  run)       cmd_run ;;
  install)   shift; cmd_install "$@" ;;
  status)    cmd_status "${2:-}" ;;
  sessions)  live_sessions ;;
  restart)   [ -f "$PLIST" ] || die "not installed"
             unload; launchctl bootstrap "$DOMAIN" "$PLIST" || die "launchd refused the job"; echo "restarted" ;;
  logs)      tail -n 40 "$LOG" 2>/dev/null || echo "no log yet" ;;
  uninstall) unload; rm -f "$PLIST" "$SELF"; echo "uninstalled (worktrees and the log are kept)" ;;
  *)         die "unknown command: $1" ;;
esac
