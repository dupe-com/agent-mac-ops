#!/usr/bin/env python3
"""Color iTerm tabs by worktree group, and keep them colored across tmux reattaches.

iTerm's Tab Groups don't survive a `tmux -CC` reattach (iTerm never stores them in
tmux, and its API can't create them), so this colors tabs instead: every tab in the
same "group" gets the same color, recomputed from what tmux already keeps — nothing
to remember, so nothing to lose on a reconnect.

A tab's group is the first word of its name, ignoring a leading emoji (tab names
live in tmux, so they survive a reattach). Nothing to configure per workstream:
  frag-quiz-mix, 🌸 frag-ask-holds, Frag Coordinator   → frag
  perfume-ranker, Perfume Coordinator                  → perfume
A group is colored once 2+ tabs share it (or one tab starts with an emoji), so plain
lone tabs stay plain. If any tab in a group starts with an emoji, the group takes that
emoji's color (EMOJI_COLORS: 🌸 pink, 🧊 ice blue, ⭐ yellow, ...); otherwise it gets a
palette slot. Only names you chose count: tmux window names, and titles you set on
non-tmux tabs, never the automatic ones (shell, process, Claude Code's status title).

Tabs whose name gives no group fall back to their worktree dir
(branches/<name> or .claude/worktrees/<name>):
  DUP-1234-fix-thing   → DUP-1234     (Linear ticket key)
  fragblitz-replay     → fragblitz    (first dash-separated word)
  haiku55              → haiku55
  main                 → no group (tab left alone)

Colors come from a fixed palette by hashing the group name, so a group usually keeps
its color; two groups open at once never share one (it steps to the next free slot). Override in ~/.config/iterm-tab-colors.json:
  {
    "colors":  {"fragblitz": "#ff8c00", "frag": "#ff8fb1"},  # pin a group's color
    "aliases": {"fragrance": "frag", "DUP-1234": "fragblitz"},  # merge groups
    "paths":   {"/Users/ramin/Work/dupe-mobile-app": "mobile"}, # non-worktree dirs
    "ignore":  ["main"]                              # never color these groups
  }

Runs as an iTerm AutoLaunch script (see install-iterm-tab-colors.sh). `--dry-run`
prints what it would do once and exits. `--group <dirname>` just prints a group.
"""
import asyncio
import hashlib
import json
import os
import re
import sys

CONFIG_PATH = os.path.expanduser("~/.config/iterm-tab-colors.json")
POLL_SECONDS = 3
WORKTREE_RE = re.compile(r"/(?:branches|\.claude/worktrees)/([^/]+)")
TICKET_RE = re.compile(r"^([A-Za-z][A-Za-z0-9]*-\d+)(?:-|$)")
# main/master, plus names tmux's automatic-rename gives a window (its running command).
DEFAULT_IGNORE = {"main", "master", "zsh", "bash", "fish", "sh", "ssh", "tmux", "login",
                  "node", "bun", "python", "claude", "codex", "vim", "nvim"}

# Agent attention colors win over the group color while they last (x-harness sets
# @agent_state on each agent pane). Brighter than any palette slot, so a blocked tab
# never reads as a group that happens to be red.
URGENCY_ORDER = ("blocked", "done", "working", "idle")
URGENCY_COLORS = {"blocked": "#ff1f1f", "done": "#1fe06a"}

# Distinct, saturated enough to read on a dark tab bar.
PALETTE = [
    "#e5534b", "#e0823d", "#c69026", "#57ab5a", "#2fa4a0",
    "#539bf5", "#6d6af0", "#b083f0", "#d46bb0", "#8ca34a",
]

# Default colors for emoji group markers, so a 🌸 group comes up pink, not a random slot.
EMOJI_COLORS = {
    "🌸": "#e86aa6", "🌷": "#e86aa6", "💖": "#e86aa6", "🩷": "#e86aa6",
    "🧊": "#5cc8e6", "💧": "#539bf5", "🌊": "#539bf5", "💙": "#539bf5", "🔵": "#539bf5", "🟦": "#539bf5",
    "⭐": "#e5c03a", "🌟": "#e5c03a", "💛": "#e5c03a", "🟡": "#e5c03a", "🟨": "#e5c03a", "🍋": "#e5c03a",
    "🔥": "#e5534b", "❤": "#e5534b", "🔴": "#e5534b", "🟥": "#e5534b", "🍎": "#e5534b",
    "🍊": "#e0823d", "🧡": "#e0823d", "🟠": "#e0823d", "🟧": "#e0823d",
    "🌿": "#57ab5a", "🍀": "#57ab5a", "🌱": "#57ab5a", "💚": "#57ab5a", "🟢": "#57ab5a", "🟩": "#57ab5a",
    "🔮": "#b083f0", "💜": "#b083f0", "🍇": "#b083f0", "🟣": "#b083f0", "🟪": "#b083f0",
}


def load_config():
    try:
        with open(CONFIG_PATH) as f:
            cfg = json.load(f)
    except (OSError, ValueError):
        cfg = {}
    return {
        "colors": cfg.get("colors", {}),
        "aliases": cfg.get("aliases", {}),
        "paths": cfg.get("paths", {}),
        "ignore": set(cfg.get("ignore", [])) | DEFAULT_IGNORE,
        # Agent alert colors and "done until seen" (x-harness @agent_state); false turns both off.
        "agent_alerts": cfg.get("agent_alerts", True) is not False,
    }


def group_of_name(name):
    m = TICKET_RE.match(name)
    if m:
        return m.group(1).upper()
    return name.split("-", 1)[0]


def emoji_of_title(title):
    """The emoji a tab name starts with ("🌸 frag-quiz" → "🌸"), or None."""
    token = (title or "").strip().split(" ", 1)[0].replace("\ufe0f", "")
    if not token or token.isascii() or any(c.isalnum() for c in token):
        return None
    # Real emoji only: Claude Code prefixes titles with symbols like ✳ ◐ ⠂ while it works.
    if token not in EMOJI_COLORS and not any(ord(c) >= 0x1F000 for c in token):
        return None
    return token


def group_of_title(title, cfg):
    """First word of the tab name, after any leading emoji ("🌸 Frag-quiz" → "frag")."""
    title = (title or "").strip()
    first = title.split(" ", 1)[0]
    if first and not first.isascii() and not any(c.isalnum() for c in first):
        if emoji_of_title(title) is None:
            return None  # a status symbol (Claude Code's ✳ ◐ ...), not a name we chose
        title = title[len(first):].strip()
    word = re.split(r"[\s\-_:/.]", title.lower(), maxsplit=1)[0]
    if len(word) < 2 or not any(c.isalpha() for c in word):
        return None
    group = cfg["aliases"].get(word, word)
    return None if group in cfg["ignore"] else group


def group_of_path(path, cfg):
    if not path:
        return None
    for prefix, group in cfg["paths"].items():
        if path == prefix or path.startswith(prefix.rstrip("/") + "/"):
            return group
    m = WORKTREE_RE.search(path)
    if not m:
        return None
    group = group_of_name(m.group(1))
    group = cfg["aliases"].get(group, group)
    return None if group in cfg["ignore"] else group


def hex_to_rgb(hexcolor):
    hexcolor = hexcolor.lstrip("#")
    return tuple(int(hexcolor[i:i + 2], 16) for i in (0, 2, 4))


def palette_slot(group):
    return hashlib.sha1(group.lower().encode()).digest()[0] % len(PALETTE)


def assign_colors(groups, cfg, previous=None, emoji=None):
    """group → rgb. Pinned colors first, then whatever each group had last time
    (so opening a new group never recolors existing tabs); new groups take their
    hashed palette slot, stepping to the next free one when an open group already
    has it, so two groups on screen never share a color (while slots last)."""
    colors, taken = {}, set()
    pinned = {g: EMOJI_COLORS[e] for g, e in (emoji or {}).items() if e in EMOJI_COLORS}
    pinned.update(cfg["colors"])
    for group in sorted(groups):
        if group in pinned:
            colors[group] = hex_to_rgb(pinned[group])
            taken.add(colors[group])
    for group in sorted(groups):
        if group not in colors and (previous or {}).get(group) not in (None, *taken):
            colors[group] = previous[group]
            taken.add(colors[group])
    for group in sorted(g for g in groups if g not in colors):
        slot = palette_slot(group)
        for step in range(len(PALETTE)):
            rgb = hex_to_rgb(PALETTE[(slot + step) % len(PALETTE)])
            if rgb not in taken:
                break
        else:
            rgb = hex_to_rgb(PALETTE[slot])
        colors[group] = rgb
        taken.add(rgb)
    return colors


def group_of_tab(paths_active_first, cfg):
    """First pane that resolves to a group decides — the active pane wins."""
    for path in paths_active_first:
        group = group_of_path(path, cfg)
        if group:
            return group
    return None


async def tmux_pane_paths(iterm2, connection):
    """Two maps across every tmux connection:
      pane id (no %) → (is_active, current path), as before;
      (connection id, pane id) → (agent state, tmux connection). Pane ids are only unique
      within one tmux server, so agent state is keyed by connection too. The agent state is
      the @agent_state x-harness hooks set on an agent's pane ("" for other panes)."""
    panes, agents = {}, {}
    for tmux in await iterm2.async_get_tmux_connections(connection):
        try:
            out = await tmux.async_send_command(
                "list-panes -a -F '#{pane_id}\t#{pane_active}\t#{@agent_state}\t#{pane_current_path}'")
        except Exception:
            continue
        for line in out.splitlines():
            parts = line.split("\t", 3)
            if len(parts) == 4:
                pane = parts[0].lstrip("%")
                panes[pane] = (parts[1] == "1", parts[3])
                agents[(tmux.connection_id, pane)] = (parts[2], tmux)
    return panes, agents


def tab_urgency(states):
    """The most urgent agent state in a tab: blocked > done > working > idle."""
    for state in URGENCY_ORDER:
        if state in states:
            return state
    return None


async def tab_agent_panes(tab, agents):
    """(session, pane id, agent state, tmux connection) for the tab's tmux panes."""
    found = []
    if tab.tmux_window_id in (None, "-1"):
        return found
    for session in tab.sessions:
        pane = await session.async_get_variable("tmuxWindowPane")
        key = (tab.tmux_connection_id, str(pane))
        if pane is not None and key in agents:
            state, tmux = agents[key]
            found.append((session, str(pane), state, tmux))
    return found


async def mark_seen(app, agents, focus):
    """Under tmux -CC the tmux server can't tell which tab you're looking at, so the
    "done until seen" rule is applied here: while iTerm is the active app, the focused
    pane of the front window's selected tab goes from done to idle. The check runs in
    tmux, so a pane that went blocked since the last poll is left alone."""
    if not focus["active"]:
        return
    window = app.current_terminal_window
    if window is None or window.current_tab is None:
        return
    tab = window.current_tab
    focused = tab.current_session
    for session, pane, state, tmux in await tab_agent_panes(tab, agents):
        if state == "done" and session is focused:
            try:
                await tmux.async_send_command(
                    f"if -F -t %{pane} '#{{==:#{{@agent_state}},done}}' 'set-option -p -t %{pane} @agent_state idle'")
            except Exception:
                pass


async def watch_app_focus(iterm2, connection, focus):
    """Keep focus["active"] in step with whether iTerm is the frontmost app."""
    try:
        async with iterm2.FocusMonitor(connection) as monitor:
            while True:
                update = await monitor.async_get_next_update()
                if update.application_active is not None:
                    focus["active"] = bool(update.application_active.application_active)
    except Exception:
        # Without focus updates, never clear anything: an unseen "done" must not vanish.
        focus["active"] = False


async def tmux_window_names(iterm2, connection):
    """window id (no @) → window name, across every tmux connection."""
    names = {}
    for tmux in await iterm2.async_get_tmux_connections(connection):
        try:
            out = await tmux.async_send_command("list-windows -a -F '#{window_id}\t#{window_name}'")
        except Exception:
            continue
        for line in out.splitlines():
            parts = line.split("\t", 1)
            if len(parts) == 2:
                names[parts[0].lstrip("@")] = parts[1]
    return names


async def tab_title(tab, tmux_names):
    if tab.tmux_window_id not in (None, "-1") and str(tab.tmux_window_id) in tmux_names:
        return tmux_names[str(tab.tmux_window_id)]
    return await tab.async_get_variable("titleOverride")  # only a title you set by hand


async def session_paths(tab, tmux_panes):
    """Current dirs of the tab's panes, active pane first."""
    active = tab.current_session
    paths = []
    for session in tab.sessions:
        path = None
        if tab.tmux_window_id not in (None, "-1"):
            pane = await session.async_get_variable("tmuxWindowPane")
            if pane is not None and str(pane) in tmux_panes:
                path = tmux_panes[str(pane)][1]
        if path is None:
            path = await session.async_get_variable("path")
        if path:
            paths.insert(0, path) if session is active else paths.append(path)
    return paths


async def session_color(session):
    profile = await session.async_get_profile()
    if not profile.use_tab_color or profile.tab_color is None:
        return None
    c = profile.tab_color
    return (round(c.red), round(c.green), round(c.blue))


async def set_tab_color(iterm2, tab, rgb):
    """Checks each pane's actual color rather than trusting what we set last time:
    Automatic Profile Switching (the Studio profile kicking in a few seconds after a
    reattach) swaps the pane's profile and silently drops our color."""
    profile = iterm2.LocalWriteOnlyProfile()
    if rgb is None:
        profile.set_use_tab_color(False)
    else:
        profile.set_tab_color(iterm2.Color(*rgb))
        profile.set_use_tab_color(True)
    for session in tab.sessions:
        if await session_color(session) != rgb:
            await session.async_set_profile_properties(profile)


async def run(connection, dry_run=False):
    import iterm2
    app = await iterm2.async_get_app(connection)
    applied = {}  # tab_id → color we last set (None = we cleared it)
    manual = {}  # tab_id → the tab's own color before an agent alert recolored it
    alerting = set()  # tab_ids currently showing an agent alert color
    # iTerm is usually in front when this starts (it launches with iTerm); the monitor
    # corrects it on the first app switch.
    focus = {"active": True}
    if not dry_run:
        asyncio.ensure_future(watch_app_focus(iterm2, connection, focus))
    group_colors = {}  # group → color, sticky for the life of the script
    while True:
        cfg = load_config()
        tmux_panes, agents = await tmux_pane_paths(iterm2, connection)
        if cfg["agent_alerts"] and not dry_run:
            await mark_seen(app, agents, focus)
            tmux_panes, agents = await tmux_pane_paths(iterm2, connection)
        tmux_names = await tmux_window_names(iterm2, connection)
        tab_groups = []
        group_emoji = {}
        for window in app.terminal_windows:
            for tab in window.tabs:
                paths = await session_paths(tab, tmux_panes)
                title = await tab_title(tab, tmux_names)
                group = group_of_title(title, cfg) or group_of_tab(paths, cfg)
                tab_groups.append((tab, group, paths))
                if group and emoji_of_title(title):
                    group_emoji.setdefault(group, emoji_of_title(title))
        counts = {}
        for _, group, _ in tab_groups:
            if group:
                counts[group] = counts.get(group, 0) + 1
        # A lone tab isn't a group yet, unless you marked it with an emoji or pinned it.
        groups = {g for g, n in counts.items()
                  if n >= 2 or g in cfg["colors"] or g in group_emoji}
        colors = assign_colors(groups, cfg, group_colors, group_emoji)
        group_colors.update(colors)
        for tab, group, paths in tab_groups:
            rgb = colors.get(group)
            urgency = None
            if cfg["agent_alerts"]:
                urgency = tab_urgency({st for _, _, st, _ in await tab_agent_panes(tab, agents)})
            if urgency in URGENCY_COLORS:
                if tab.tab_id not in alerting:
                    # Remember a hand-picked color so it comes back when the alert ends.
                    if rgb is None and applied.get(tab.tab_id) is None and tab.current_session:
                        manual[tab.tab_id] = await session_color(tab.current_session)
                    alerting.add(tab.tab_id)
                rgb = hex_to_rgb(URGENCY_COLORS[urgency])
            elif tab.tab_id in alerting:
                alerting.discard(tab.tab_id)
                saved = manual.pop(tab.tab_id, None)
                if rgb is None and saved is not None and not dry_run:
                    await set_tab_color(iterm2, tab, saved)
                    applied[tab.tab_id] = None  # the tab's own color again, not one of ours
                    continue
            if dry_run:
                print(f"tab {tab.tab_id} tmux={tab.tmux_window_id} group={group} color={rgb} paths={paths}")
                continue
            if rgb is None:
                # Only undo colors we set; leave hand-picked colors alone.
                if applied.get(tab.tab_id) is not None:
                    await set_tab_color(iterm2, tab, None)
                    applied[tab.tab_id] = None
            else:
                await set_tab_color(iterm2, tab, rgb)
                applied[tab.tab_id] = rgb
        live = {tab.tab_id for tab, _, _ in tab_groups}
        if dry_run:
            return
        for tab_id in list(applied):
            if tab_id not in live:
                del applied[tab_id]
        for tab_id in list(manual):
            if tab_id not in live:
                del manual[tab_id]
        alerting &= live
        await asyncio.sleep(POLL_SECONDS)


def main():
    if len(sys.argv) > 2 and sys.argv[1] == "--group":
        cfg = load_config()
        for name in sys.argv[2:]:
            group = group_of_path(f"/x/branches/{name}", cfg)
            print(f"{name} → {group} {assign_colors({group}, cfg)[group] if group else ''}")
        return
    import iterm2
    dry_run = "--dry-run" in sys.argv
    iterm2.run_until_complete(lambda c: run(c, dry_run)) if dry_run \
        else iterm2.run_forever(run)


if __name__ == "__main__":
    main()
