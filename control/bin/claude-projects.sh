#!/bin/bash
# Lets Claude projects (claude.ai / the desktop app) run threads on the remote, all the
# time: installs a login service there that keeps `claude remote-control` running.
# Guide: docs/CLAUDE-PROJECTS.md.
#
#   claude-projects.sh [status]          is it running, and how many threads are open
#   claude-projects.sh install [--yes]   install, or apply changed settings
#   claude-projects.sh restart [--yes]   restart it (interrupts open threads; asks first)
#   claude-projects.sh logs              last 40 log lines
#   claude-projects.sh uninstall [--yes] stop and remove it (keeps worktrees)
#
# Settings (config.env): CLAUDE_PROJECTS_DIR (default WORK_DIR), CLAUDE_PROJECTS_CAPACITY.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$ROOT/config.env"
DIR="${CLAUDE_PROJECTS_DIR:-$WORK_DIR}"
CAP="${CLAUDE_PROJECTS_CAPACITY:-10}"
# shellcheck disable=SC2088  # expanded by the remote shell, not here
NODE='~/.agent-mac-ops/claude-projects-node.sh'
SSH=(ssh -o BatchMode=yes -o ConnectTimeout=10 -o ClearAllForwardings=yes "$REMOTE_HOST")
YES=0; for a in "$@"; do [ "$a" = "--yes" ] && YES=1; done

die() { echo "claude-projects: $*" >&2; exit 1; }
node() { "${SSH[@]}" "bash $NODE $(printf '%q ' "$@")"; }
installed() { "${SSH[@]}" "test -f $NODE"; }

# Stopping the server interrupts the threads it runs, so say how many and ask.
confirm_stop() {
  local n r
  n="$(node sessions)" || die "could not count open threads on $REMOTE_HOST"
  [ "$n" = 0 ] && return 0
  [ $YES = 1 ] && { echo "interrupting $n open thread(s)"; return 0; }
  read -r -p "This interrupts $n open thread(s) on $REMOTE_HOST. Continue? [y/N] " r </dev/tty || r=n
  case "$r" in y|Y) ;; *) echo "cancelled"; exit 1 ;; esac
}

cmd="${1:-status}"
case "$cmd" in
  install)
    installed && confirm_stop
    # Write then rename: bash reads a running script as it goes, so never edit it in place.
    "${SSH[@]}" "mkdir -p ~/.agent-mac-ops && cat > $NODE.new && chmod 755 $NODE.new && mv -f $NODE.new $NODE" \
      < "$ROOT/remote/claude-projects-node.sh" || die "could not copy the script to $REMOTE_HOST"
    node install "$DIR" "$CAP" || exit 1
    sleep 5; node status ;;
  status|logs|restart|uninstall)
    if ! installed; then
      "${SSH[@]}" true || die "could not reach $REMOTE_HOST"
      echo "not installed on $REMOTE_HOST; run: claude-projects.sh install"; exit 1
    fi
    case "$cmd" in restart|uninstall) confirm_stop ;; esac
    node "$cmd" ;;
  *) sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; exit 1 ;;
esac
