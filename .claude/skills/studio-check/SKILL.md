---
name: studio-check
description: Check and clean up the shared always-on Mac (the Studio) — disk, swap, the fseventsd/watchman leak, orphaned dev processes. Use when asked to "check the studio", "clean up the studio", "free disk on the box", or when the box feels slow.
---

# Check and clean the Studio

The steps live in one place so every agent (Claude, Codex, Cursor) follows the same
rules: read `control/ops/AGENTS.md`, section "Check and clean the box", and follow it.

In short:

1. Dry run: `control/ops/bin/remote-run.sh cleanup.sh` (on the box itself: `control/ops/bin/cleanup.sh`).
   Needs `config.env`; if it is missing, run the script directly on the box.
2. Report in plain words with numbers, keeping lists to 5 items or splitting them into tiers.
3. Show the safe list and the orphan list with sizes. Run `--apply` or `--kill-orphans` only after a yes.
4. Anything else (worktrees, `dupe-runs`, fseventsd restart, reboot, tmux panes) needs a decision from the human.
   Explain the effect on running agents first.
5. Finish with before and after numbers.
