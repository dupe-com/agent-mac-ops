#!/bin/bash
# Check-and-clean for the shared Mac. Runs ON the box (directly, or shipped over SSH
# by remote-run.sh). Self-contained, bash 3.2, always exits 0 (report, don't fail).
#
#   cleanup.sh                  dry run: health, what --apply would delete (with sizes),
#                               orphaned processes, worktree candidates. Deletes nothing.
#   cleanup.sh --brief          short dry run for the daily digest (skips slow parts)
#   cleanup.sh --apply          delete the "safe, regenerable" set listed in the dry run
#   cleanup.sh --kill-orphans   stop orphaned dev processes (parent gone, cwd deleted)
#
# The safe set is deliberately small: Xcode DerivedData not used for N days, the
# Homebrew download cache, unavailable simulators, an oversized watchman log.
# Never touched: worktrees, dupe-runs, package caches that live agents and CI use
# (~/.npm/_npx, bun, playwright), ~/.claude, ~/.ssh, ~/.aws, .env files.
export PATH=/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:$PATH
set -u

APPLY=0 BRIEF=0 KILL=0
for a in "$@"; do
  case "$a" in
    --apply) APPLY=1 ;;
    --brief) BRIEF=1 ;;
    --kill-orphans) KILL=1 ;;
    -h|--help) echo "usage: cleanup.sh [--brief] [--apply] [--kill-orphans]  (default: dry run)"; exit 0 ;;
    *) echo "unknown option: $a (try --help)"; exit 0 ;;
  esac
done

DD_DAYS="${CLEANUP_DERIVEDDATA_DAYS:-14}"
WT_ROOT="${CLEANUP_WORKTREE_ROOT:-$HOME/Work/dupe-com/branches}"
WT_IDLE_DAYS="${CLEANUP_WORKTREE_IDLE_DAYS:-3}"
WATCHMAN_LOG_MAX_MB="${CLEANUP_WATCHMAN_LOG_MAX_MB:-200}"
DD="$HOME/Library/Developer/Xcode/DerivedData"
DATA_VOL=/System/Volumes/Data   # `df /` is the sealed system volume and always looks nearly empty

gb() { awk -v k="$1" 'BEGIN{printf "%.1f GB", k/1048576}'; }
kb_of() { du -sk "$@" 2>/dev/null | awk '{s+=$1} END{print s+0}'; }
mode="dry run (nothing deleted)"; [ $APPLY -eq 1 ] && mode="APPLY"

# ---------------------------------------------------------------- health
free_kb=$(df -k "$DATA_VOL" | awk 'NR==2{print $4}')
pct=$(df -k "$DATA_VOL" | awk 'NR==2{gsub("%","",$5); print $5}')
swap_used=$(sysctl -n vm.swapusage | awk '{for(i=1;i<=NF;i++) if($i=="used"){v=$(i+2); sub("M","",v); printf "%.0f", v/1024}}')
swap_total=$(sysctl -n vm.swapusage | awk '{for(i=1;i<=NF;i++) if($i=="total"){v=$(i+2); sub("M","",v); printf "%.0f", v/1024}}')
procs=$(ps -Ao pid=,ppid=,rss=,comm=)
fse_gb=$(awk '$4 ~ /fseventsd$/ {r+=$3} END{printf "%.0f", r/1048576}' <<<"$procs")
wm_gb=$(awk '$4 ~ /watchman$/ {r+=$3} END{printf "%.1f", r/1048576}' <<<"$procs")

wm_log=""
if command -v watchman >/dev/null 2>&1; then
  sock=$(watchman get-sockname 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin)["sockname"])' 2>/dev/null)
  [ -n "$sock" ] && wm_log="$(dirname "$sock")/log"
fi
recrawls=0; top_root=""
if [ -f "$wm_log" ]; then
  since=$(date -v-1d '+%Y-%m-%dT%H:%M')
  recrawls=$(tail -n 300000 "$wm_log" | awk -v s="$since" '$1>=s && /scheduling a tree recrawl/' | wc -l | tr -d ' ')
  top_root=$(tail -n 300000 "$wm_log" | awk -v s="$since" '$1>=s && /scheduling a tree recrawl/' \
    | grep -oE '\[notify [0-9]+ [^]]+\]' | awk '{sub("]$","",$3); print $3}' | sort | uniq -c | sort -nr | head -1 | awk '{print $2" ("$1")"}')
fi

echo "== studio check — $(hostname -s) $(date '+%F %T') — $mode"
f=""; [ "${pct:-0}" -ge 85 ] && f="  ⚠️ over 85%"
echo "disk:      ${pct}% used, $(gb "$free_kb") free on the data volume$f"
f=""; [ "${swap_total:-0}" -gt 0 ] && [ "$swap_used" -ge $(( swap_total / 2 )) ] && [ "$swap_used" -ge 8 ] && f="  ⚠️ heavy swapping"
echo "swap:      ${swap_used} of ${swap_total} GB used$f"
f=""; [ "${fse_gb:-0}" -ge 10 ] && f="  ⚠️ leak: only a reboot or fseventsd restart gives this back (see AGENTS.md)"
echo "fseventsd: ${fse_gb} GB memory$f"
# Healthy is ~20 a day; each recrawl rescans a whole watched tree (node_modules and all).
f=""; [ "$recrawls" -ge 80 ] && f="  ⚠️ recrawl storm, mostly $top_root"
echo "watchman:  ${wm_gb} GB memory, ${recrawls} tree recrawls in the last 24h$f"
# Hourly S3 backup of ~/.claude-memory (dotfiles bin/claude-memory-backup.sh). Only
# shown on a Mac where that job is installed; warns once the last good run is 3h old.
MB_PLIST="$HOME/Library/LaunchAgents/com.ramin.claude-memory-backup.plist"
MB_STAMP="$HOME/.claude-sync/claude-memory-backup.last-ok"
if [ -f "$MB_PLIST" ]; then
  if [ -f "$MB_STAMP" ]; then
    mb_age=$(( ($(date +%s) - $(stat -f %m "$MB_STAMP")) / 3600 ))
    f=""; [ "$mb_age" -ge 3 ] && f="  ⚠️ stale, see ~/Library/Logs/claude-memory-backup.log"
    echo "memory backup: last S3 upload $(cat "$MB_STAMP") (${mb_age}h ago)$f"
  else
    echo "memory backup: never succeeded  ⚠️ see ~/Library/Logs/claude-memory-backup.log"
  fi
fi

# ---------------------------------------------------------------- safe, regenerable
echo
echo "-- safe, regenerable ($( [ $APPLY -eq 1 ] && echo deleting || echo 'would delete with --apply'))"
total=0

# 1. Xcode DerivedData folders nobody has opened for DD_DAYS days.
dd_list=()
if [ -d "$DD" ]; then
  if pgrep -x xcodebuild >/dev/null 2>&1; then
    echo "  DerivedData: skipped, xcodebuild is running"
  else
    cutoff=$(date -v-"${DD_DAYS}"d +%s)
    for d in "$DD"/*/; do
      d="${d%/}"; [ -d "$d" ] || continue
      # Newest of Xcode's LastAccessedDate and the folder's mtime; anything unreadable counts as recent.
      ts=$(stat -f %m "$d" 2>/dev/null); ts="${ts:-9999999999}"
      last=""
      [ -f "$d/info.plist" ] && last=$(plutil -extract LastAccessedDate raw "$d/info.plist" 2>/dev/null)
      if [ -n "$last" ]; then
        la=$(date -j -u -f '%Y-%m-%dT%H:%M:%SZ' "${last%.*Z}" +%s 2>/dev/null || date -j -u -f '%Y-%m-%dT%H:%M:%SZ' "$last" +%s 2>/dev/null || echo 9999999999)
        [ "$la" -gt "$ts" ] && ts=$la
      fi
      [ "$ts" -lt "$cutoff" ] && dd_list+=("$d")
    done
    n_all=$(find "$DD" -mindepth 1 -maxdepth 1 -type d | wc -l | tr -d ' ')
    if [ ${#dd_list[@]} -gt 0 ]; then
      k=$(kb_of "${dd_list[@]}"); total=$((total + k))
      echo "  $(gb "$k")  Xcode DerivedData: ${#dd_list[@]} of $n_all build folders unused for ${DD_DAYS}+ days"
    else
      echo "  0.0 GB  Xcode DerivedData: nothing unused for ${DD_DAYS}+ days ($n_all folders)"
    fi
  fi
fi

# 2. Homebrew download cache.
brew_cache=""
if command -v brew >/dev/null 2>&1; then
  brew_cache=$(brew --cache 2>/dev/null)
  if [ -d "$brew_cache" ]; then
    k=$(kb_of "$brew_cache"); total=$((total + k))
    echo "  $(gb "$k")  Homebrew download cache ($brew_cache)"
  fi
fi

# 3. Simulators whose runtime is gone (Xcode can never boot them again).
unavail=0
command -v xcrun >/dev/null 2>&1 && unavail=$(xcrun simctl list devices unavailable 2>/dev/null | grep -c '(unavailable')
echo "  ?       unavailable simulators: $unavail"

# 4. Oversized watchman log (it is append-only and never rotated).
wm_log_big=0
if [ -f "$wm_log" ]; then
  k=$(kb_of "$wm_log")
  if [ "$k" -ge $(( WATCHMAN_LOG_MAX_MB * 1024 )) ]; then
    wm_log_big=1; total=$((total + k))
    echo "  $(gb "$k")  watchman log, over ${WATCHMAN_LOG_MAX_MB} MB (emptied, not deleted)"
  fi
fi
echo "  total: $(gb "$total")"

if [ $APPLY -eq 1 ]; then
  before=$(df -k "$DATA_VOL" | awk 'NR==2{print $4}')
  for d in ${dd_list[@]+"${dd_list[@]}"}; do
    case "$d" in "$DD"/?*) rm -rf "$d" ;; esac
  done
  # Only the download cache that was sized above, not `brew cleanup` (which also removes old installed versions).
  case "$brew_cache" in */Caches/Homebrew) find "$brew_cache" -mindepth 1 -maxdepth 1 -exec rm -rf {} + 2>/dev/null ;; esac
  [ "$unavail" -gt 0 ] && xcrun simctl delete unavailable >/dev/null 2>&1
  [ $wm_log_big -eq 1 ] && : > "$wm_log"
  after=$(df -k "$DATA_VOL" | awk 'NR==2{print $4}')
  echo "  done: free space went from $(gb "$before") to $(gb "$after")"
fi

# ---------------------------------------------------------------- orphaned processes
# Dev processes whose parent died (ppid 1) and whose working folder was deleted or
# moved to a .trash folder. Live agents and their servers never match this.
echo
echo "-- orphaned dev processes ($( [ $KILL -eq 1 ] && echo stopping || echo 'stop with --kill-orphans'))"
orphans=()
while read -r pid cwd; do
  ppid=$(awk -v p="$pid" '$1==p{print $2}' <<<"$procs")
  [ "$ppid" = "1" ] || continue
  case "$cwd" in */.trash/*) ;; *) [ -d "$cwd" ] && continue ;; esac
  kids=$(pgrep -P "$pid" | tr '\n' ' ')
  orphans+=("$pid") ; for k in $kids; do orphans+=("$k"); done
  ps -o pid=,etime=,%cpu=,rss=,command= -p "$pid" | awk -v k="$kids" '{printf "  pid %s%s  up %s  cpu %s%%  %.1f GB  ", $1, (k!=""?" (+children "k")":""), $2,$3,$4/1048576; $1=$2=$3=$4=""; print substr($0,5,100)}'
done < <(lsof -a -u "$(id -un)" -d cwd -c node -c bun -c npm -Fpn 2>/dev/null | awk '/^p/{p=substr($0,2)} /^n/{print p, substr($0,2)}')
[ ${#orphans[@]} -eq 0 ] && echo "  none"
if [ $KILL -eq 1 ] && [ ${#orphans[@]} -gt 0 ]; then
  kill "${orphans[@]}" 2>/dev/null; sleep 3
  for p in "${orphans[@]}"; do kill -0 "$p" 2>/dev/null && kill -9 "$p" 2>/dev/null; done
  echo "  stopped ${#orphans[@]} process(es)"
fi

[ $BRIEF -eq 1 ] && exit 0

# ---------------------------------------------------------------- worktrees (report only)
# Never deleted here. A worktree is only a "candidate" when every check passes;
# any unknown answer means keep.
echo
echo "-- worktrees in $WT_ROOT (report only, never deleted by this script)"
if [ -d "$WT_ROOT" ]; then
  busy=$(lsof -a -u "$(id -un)" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p')
  open_prs=""; pr_ok=0
  first=$(find "$WT_ROOT" -mindepth 2 -maxdepth 2 -name .git | head -1)
  if command -v gh >/dev/null 2>&1 && [ -n "$first" ]; then
    open_prs=$(cd "$(dirname "$first")" && gh pr list --state open --limit 500 --json headRefName -q '.[].headRefName' 2>/dev/null) && pr_ok=1
  fi
  idle_cut=$(date -v-"${WT_IDLE_DAYS}"d +%s)
  cand=0
  for w in "$WT_ROOT"/*/; do
    w="${w%/}"; [ -e "$w/.git" ] || continue
    name=$(basename "$w"); why=""
    br=$(git -C "$w" branch --show-current 2>/dev/null)
    grep -q "^$w\(/\|$\)" <<<"$busy" && why="in use"
    [ -z "$why" ] && [ "$name" = "main" ] && why="main checkout"
    [ -z "$why" ] && [ -n "$(git -C "$w" status --porcelain 2>/dev/null | head -1)" ] && why="uncommitted changes"
    if [ -z "$why" ]; then
      if git -C "$w" rev-parse -q --verify '@{u}' >/dev/null 2>&1; then
        n=$(git -C "$w" rev-list --count '@{u}..HEAD' 2>/dev/null || echo x)
      else
        n=$(git -C "$w" rev-list --count origin/main..HEAD 2>/dev/null || echo x)
      fi
      [ "$n" != "0" ] && why="commits not on GitHub ($n)"
    fi
    [ -z "$why" ] && [ $pr_ok -ne 1 ] && why="PR status unknown"
    [ -z "$why" ] && [ -n "$br" ] && grep -qx "$br" <<<"$open_prs" && why="open PR"
    [ -z "$why" ] && [ "$(git -C "$w" log -1 --format=%ct 2>/dev/null || echo 9999999999)" -gt "$idle_cut" ] && why="active in last ${WT_IDLE_DAYS}d"
    if [ -z "$why" ]; then cand=$((cand+1)); printf '  candidate  %-34s %s\n' "$name" "$br"
    else printf '  keep       %-34s %s\n' "$name" "$why"; fi
  done
  echo "  $cand candidate(s). Remove through dupe-com's own worktree tooling, after a human check."
  echo "  Sizes are not shown: node_modules are APFS clones, so removing a worktree frees far less than du says."
fi

# ---------------------------------------------------------------- needs a decision
echo
echo "-- needs a decision (not touched by --apply)"
for p in "$HOME/.Trash" "$HOME/Library/Developer/CoreSimulator/Devices" "$HOME/Work/dupe-com/dupe-runs"; do
  [ -d "$p" ] && echo "  $(gb "$(kb_of "$p")")  $p"
done
echo "  also: package caches (~/.npm, ~/.bun, ms-playwright) are left alone; live agents and CI use them."
exit 0
