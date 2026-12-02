# Lets Ctrl+V paste screenshots into agy (Antigravity CLI) over SSH.
# Installed on the remote by control/bin/install-clip-watch.sh and sourced from
# ~/.zshrc.local (or ~/.zshrc).
#
# Over SSH, agy never reads this Mac's clipboard. If it sees LC_TERMINAL=iTerm2 it
# asks iTerm2 to upload a file, which opens a file picker on the laptop. Otherwise
# it refuses ("Can't read your clipboard over SSH"). clip-watch already copies
# laptop screenshots onto this Mac's clipboard, so we hide the SSH and terminal
# variables from agy and it reads the clipboard the way it does locally.
agy() {
  if [[ ( -n $SSH_CONNECTION || -n $SSH_CLIENT || -n $SSH_TTY ) && $OSTYPE == darwin* ]]; then
    env -u SSH_CONNECTION -u SSH_CLIENT -u SSH_TTY \
        -u LC_TERMINAL -u LC_TERMINAL_VERSION -u ITERM_SESSION_ID \
        -u TERM_PROGRAM -u TERM_PROGRAM_VERSION agy "$@"
  else
    command agy "$@"
  fi
}
