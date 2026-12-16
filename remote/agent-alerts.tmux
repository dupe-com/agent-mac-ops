# agent-mac-ops: which agents need you, in the tmux status bar.
# Pushed to the remote's ~/.agent-mac-ops/ by `./setup.sh remote`; tmux-persist.sh
# sources it on every connect, and splices the two formats below into your own
# status-right / window-status formats (your ~/.tmux.conf is never edited).
#
# x-harness hooks set each agent pane's user option @agent_state:
#   blocked  waiting at a permission prompt or input dialog
#   done     finished a turn you haven't looked at yet
#   working  running
#   idle     waiting for your next message, already seen
# Everything below is plain tmux formats over those options: no script, no polling.

# Status bar: "8 agents · 2 need you" (need you = blocked + done). Hidden with no agents.
set -g @agent_alerts_status "#{?#{n:#{S:#{W:#{P:#{?@agent_state,x,}}}}},#[fg=#cdd6f4]#{n:#{S:#{W:#{P:#{?@agent_state,x,}}}}} agent#{?#{==:#{n:#{S:#{W:#{P:#{?@agent_state,x,}}}}},1},,s}#{?#{n:#{S:#{W:#{P:#{?#{m/r:^(blocked|done)$,#{@agent_state}},x,}}}}}, · #[fg=#f38ba8#,bold]#{n:#{S:#{W:#{P:#{?#{m/r:^(blocked|done)$,#{@agent_state}},x,}}}}} need you#[default],}  ,}"

# Tab color by the window's most urgent agent: blocked (red) > done (green) > working (amber text) > idle (unchanged).
set -g @agent_alerts_window "#{?#{n:#{P:#{?#{==:#{@agent_state},blocked},x,}}},#[bg=#e5534b#,fg=#1e1e2e#,bold],#{?#{n:#{P:#{?#{==:#{@agent_state},done},x,}}},#[bg=#57ab5a#,fg=#1e1e2e#,bold],#{?#{n:#{P:#{?#{==:#{@agent_state},working},x,}}},#[fg=#e0a03d],}}}"

# "done" stays until you look at the pane. Looking = selecting its window or pane, or
# (with focus-events on) the terminal focusing it. Indexed hooks so other hooks survive.
set-hook -g after-select-window[71] "if -F '#{==:#{@agent_state},done}' 'set -p @agent_state idle'"
set-hook -g after-select-pane[71] "if -F '#{==:#{@agent_state},done}' 'set -p @agent_state idle'"
set-hook -g session-window-changed[71] "if -F '#{==:#{@agent_state},done}' 'set -p @agent_state idle'"
set-hook -g client-session-changed[71] "if -F '#{==:#{@agent_state},done}' 'set -p @agent_state idle'"
set-hook -g pane-focus-in[71] "if -F '#{==:#{@agent_state},done}' 'set -p @agent_state idle'"

# Plain (non -CC) clients get iTerm notifications through DCS passthrough.
# "on" only forwards for visible panes; "all" also lets background panes alert.
set -g allow-passthrough all
