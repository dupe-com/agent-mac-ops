# Run Claude projects on the remote (optional)

## What it does

A project in the Claude app can hand work to your always-on Mac instead of the cloud. For
that, a program called `claude remote-control` has to be running on that Mac. Started by
hand, it stops when its window closes, when the Mac restarts, or after about 10 minutes
without internet.

This installs it as a background service. It starts when you log in on the remote, and
macOS starts it again if it stops. Each thread works in its own git worktree.

## Turning it on

Needs Claude Code 2.1.302 or later on the remote, signed in to the same Claude account as
the project. Run `claude` once in the folder first and accept the trust question.

In `config.env`, on your laptop:

```bash
CLAUDE_PROJECTS_DIR="~/Work/my-app"   # git repo on the remote; blank = WORK_DIR
CLAUDE_PROJECTS_CAPACITY="10"         # most threads open at once
```

Then:

```bash
control/bin/claude-projects.sh install
```

If a hand-started `claude remote-control` is already serving that folder, the service waits
and takes over after you stop it with Ctrl+C.

## Everyday commands

`./setup.sh render` adds the shortcut `<alias>-projects` (`box-projects`, for example).

| Command | What it does |
|---|---|
| `box-projects` | says if it is ready and how many threads are open |
| `box-projects logs` | shows the last 40 log lines |
| `box-projects restart` | restarts it, for example to pick up a Claude Code update |
| `box-projects install` | applies changed settings |
| `box-projects uninstall` | stops and removes it; keeps worktrees |

`restart`, `install` and `uninstall` end open threads, so they ask first. Claude Code
archives those threads. Their worktrees and branches stay.

## Good to know

- **After a restart of the Mac, someone has to log in at its screen.** With FileVault on,
  the disk stays locked until then, so nothing can start earlier.
- **A crash or power cut takes about 4 minutes to clear.** Claude still counts the old run as
  connected, so new starts are refused until that expires. The service keeps retrying, and
  `box-projects` shows ⚠️ until it is ready. A normal restart takes a few seconds.
- **A finished thread keeps its slot** and some memory while it stays open. If new threads
  won't start, check `box-projects` against the limit. To limit how many *work* at the same
  time, say so in the project's instructions.
- **Worktrees are not deleted for you.** `cleanup.sh` lists candidates.
