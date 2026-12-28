# Always-on Mac — ops runbook

Context for any AI coding agent (Claude Code, Codex, Cursor…) opened on this folder.
The job of this folder: let an agent operate an always-on Mac **without the human
typing SSH commands**. Open this folder and say *"check on the box"* — read this
file, run the scripts over SSH, and report back in plain language.

The remote is configured in `../../config.env` as `REMOTE_HOST` (an SSH host/alias).
All commands below reach it through that alias; you never need its IP.

## How to check on it

Run these from the repo (they ship the script to the remote over SSH via `remote-run.sh`,
so they always use the remote's environment, and the remote needs nothing installed):

```bash
control/ops/bin/remote-run.sh status.sh   # uptime, load, disk, tmux dev session, repo
control/ops/bin/remote-run.sh logs.sh     # recent dev-session output + check log + extra log
control/ops/bin/remote-run.sh revive.sh   # recreate the dev tmux session
control/ops/bin/remote-run.sh stop-dev.sh # stop the dev stack (window-safe — signals dev.ts, leaves tmux up)
```

Usage history (for "how many more people can this box carry?"): `install-usage-sampler.sh`
installs a LaunchAgent on the remote that appends CPU, memory, swap, disk and per-user Claude
session counts to `~/Library/Logs/agent-mac-ops-usage.csv` every 5 minutes. Read it with
`control/ops/bin/remote-run.sh usage-report.sh` (per-day average / peak; prefix `USAGE_DAYS=30` to widen).

Claude sync (optional, per user; docs/CLAUDE-SYNC.md): `status.sh` prints a `sync:` line
for a user who installed it. Details and conflict copies: `control/bin/claude-sync.sh status`
and `control/bin/claude-sync.sh conflicts` (both read-only; `conflicts --park` moves files).

Claude projects (optional; docs/CLAUDE-PROJECTS.md): `status.sh` prints a `projects:` line if
the service that runs project threads is installed. Details: `control/bin/claude-projects.sh logs`.
`restart` and `uninstall` there interrupt every open thread, so ask the human first.

When asked to "check on the box": run `status.sh`, summarize in one or two sentences,
and only surface lines with `⚠️`. If something looks down, propose `revive.sh` before
escalating.

`stop-dev.sh` and `cleanup.sh --apply` / `--kill-orphans` are the mutating commands here.
`stop-dev.sh` (an explicit "stop my dev servers" action) — it SIGTERMs the `bun scripts/dev.ts` multiplexer so its own shutdown reaps
every child, then sweeps any orphan and reports which ports (if any) are still held.
It deliberately does NOT touch the tmux session, so it's safe to run without dropping
the human's interactive `-CC` window. Use it instead of sending `q` to the pane.

## Check and clean the box ("check the studio", "clean up the studio", "it feels slow")

`cleanup.sh` runs on the box. With no flags it is a dry run and deletes nothing.

```bash
control/ops/bin/remote-run.sh cleanup.sh                 # full dry run (~1-2 min): health, safe set with sizes, orphans, worktrees
control/ops/bin/remote-run.sh cleanup.sh --brief         # short dry run (what the daily digest includes)
control/ops/bin/remote-run.sh cleanup.sh --apply         # delete the safe set
control/ops/bin/remote-run.sh cleanup.sh --kill-orphans  # stop orphaned dev processes
```

(On the box itself, run `control/ops/bin/cleanup.sh` directly. The flags are the same.)

Steps for an agent:

1. Run the full dry run. Summarize it in plain words with the numbers: disk %, swap, fseventsd, recrawls, what `--apply` would free.
2. Show the user the "safe" list and the orphan list, with sizes. Run `--apply` or `--kill-orphans` only after a yes.
3. Never delete a worktree, `dupe-runs`, package caches (`~/.npm`, `~/.bun`, playwright), `~/.claude`, `~/.ssh`, `~/.aws` or `.env` files. The script never does. Worktree "candidates" are a report for a human.
4. Never kill tmux `dev` panes, agents, dev servers or Postgres, and never reboot or restart system daemons, without asking. Explain the effect on running agents first.
5. Report before and after numbers ("free disk went from 115 GB to 259 GB").

What each part covers:

- **Safe set** (`--apply`, also run weekly by `install-cleanup.sh`, Sundays 04:30): Xcode DerivedData folders unused for 14+ days, the Homebrew download cache, simulators whose runtime is gone, and the watchman log when it passes 200 MB.
- **Orphans** (`--kill-orphans`, manual only): node/bun/npm processes whose parent died and whose working folder was deleted or moved to `.trash`. In Nov 2026, five jest workers from a deleted worktree had each used a full CPU core for 3 days.
- **fseventsd leak:** fseventsd is the macOS service that reports file changes. If it holds more than 10 GB, look for a watchman recrawl storm first. The dry run prints "recrawl storm, mostly <folder>". Stop the storm with `watchman watch-del <folder>`, which is safe: tools ask for the watch again if they need it. Watch `watchman watch-list` afterwards to see whether the big root comes back. The memory only comes back after a restart of fseventsd or a reboot. Both need the human.
  - Restarting fseventsd (`sudo killall fseventsd`; launchd starts it again) needs the admin password. Agents keep running, but file watchers that were already open may stop seeing changes until they are restarted. That covers watchman, hot-reload dev servers and Storybook. This has not been tested on this box yet.
  - A reboot ends every agent and tmux pane.

Background, Nov 2026: on Nov 16 at 08:50, watchman's watch on the whole `~/Work/dupe-com` folder (all worktrees plus 103 GB of `dupe-runs`) started dropping events. After that it rescanned the tree 100–375 times a day; the normal rate is about 20. fseventsd started growing that same minute. Over the next 14 days it went from 0.1 GB to 64 GB resident, and swap filled to 45 of 46 GB. On Nov 30, removing that watch stopped the recrawls, but fseventsd kept using a full CPU core. So the watch may have set it off without being the whole cause. Use the daily digest to see whether it keeps growing.

## What "healthy" looks like

| Signal | Healthy | Investigate when |
|--------|---------|------------------|
| disk | < 85% used on `/System/Volumes/Data` | ≥ 85% (`⚠️`): run `cleanup.sh`. (`df /` is the sealed system volume and always reads ~12%; don't use it.) |
| swap / fseventsd | swap a few GB, fseventsd < 2 GB | fseventsd ≥ 10 GB (`⚠️`): see "fseventsd leak" above |
| watchman recrawls | ~20 a day | ≥ 80 in 24h (`⚠️`): a watch on a huge folder is overflowing |
| load | roughly ≤ core count | sustained high with no active work |
| tmux session | up | down — run `revive.sh` |
| daily-check log | recent `✅` line | old timestamp, or `🚨 could not reach` — SSH/network |

## Escalation (cheapest first)

1. Report back from `status.sh`.
2. SSH in and look directly: `ssh "$REMOTE_HOST"` (read `REMOTE_HOST` from `config.env`).
3. `revive.sh` for a wedged dev session.
4. Screen share (macOS Screen Sharing / `open vnc://<host>`) only if something graphical is broken.

## User provisioning

Two-step flow — generate the invite first, provision after you have their key:

```bash
# Step 1: generate a personalized setup script for the new user
./control/bin/generate-invite.sh <username> <index>
# → creates onboard/<username>-setup.sh — send this file to them

# They run it on their laptop: it generates their SSH key and shows it to them.
# They paste their public key to you (via Slack etc.).

# Step 2: provision them on the remote Mac (paste their key when prompted)
./control/bin/provision-user.sh <username> <index>

# Tell them to press Enter in their setup script — it connects and configures their Mac.
```

Each user gets their own Unix account, loopback IP (`127.0.0.<index>`), and named
host (`<username>.studio`). A LaunchDaemon keeps the loopback alias alive across reboots.
Everyone's dev servers run on standard ports (web :3000, api :8080) — no port offsets.

Taken indices are recorded in `docs/host-registry.md`. Index 1 is reserved for the
admin user (127.0.0.1 already exists; no alias or LaunchDaemon needed).

When asked to "add a user to the box": ask for their username, a port offset not in
`docs/port-registry.md`, and their SSH public key — then run the script above.

## Notes

- The human connects interactively with the `ALIAS_NAME` shell command (a `tmux -CC`
  session). For ops checks prefer the scripts above (plain `ssh`) so you don't hijack
  that interactive session.
- No secrets live in this folder. The only optional secret is the notify webhook in
  `config.env` (gitignored).
- Don't trigger anything destructive on the remote without asking. Apart from `stop-dev.sh`
  and the explicit `cleanup.sh` flags above, this runbook is read/observe/revive only.
