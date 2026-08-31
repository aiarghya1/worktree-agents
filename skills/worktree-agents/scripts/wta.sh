#!/usr/bin/env bash
# wta.sh - run headless coding agents in isolated git worktrees, detached.
#
# Each run gets its own worktree and branch, so an agent can never disturb your
# working tree and several runs can share one repo. Runs are nohup-detached and
# outlive the session that started them. State lives under $WTA_HOME.
set -euo pipefail

WTA_HOME="${WTA_HOME:-$HOME/.claude/worktree-agents}"
RUNS="$WTA_HOME/runs"
TREES="$WTA_HOME/trees"
mkdir -p "$RUNS" "$TREES"

die() { printf 'wta: %s\n' "$*" >&2; exit 1; }
warn() { printf 'wta: %s\n' "$*" >&2; }
now_iso() { date -u +%Y-%m-%dT%H:%M:%SZ; }

slug() {
  printf '%s' "$1" | tr '[:upper:]' '[:lower:]' \
    | sed 's/[^a-z0-9]\{1,\}/-/g; s/^-//; s/-$//' | cut -c1-40
}

meta() { sed -n "s/.*\"$2\": \"\{0,1\}\([^\",]*\)\"\{0,1\},\{0,1\}$/\1/p" "$1/meta.json" 2>/dev/null | head -1; }

run_dir() { # full id, or any unique substring of the id
  local q="$1" hits
  [ -d "$RUNS/$q" ] && { printf '%s' "$RUNS/$q"; return 0; }
  hits=$(ls -1 "$RUNS" 2>/dev/null | grep -- "$q" || true)
  [ -z "$hits" ] && die "no run matching '$q' (try: wta list)"
  [ "$(printf '%s\n' "$hits" | wc -l | tr -d ' ')" -gt 1 ] &&
    die "'$q' matches several runs:"$'\n'"$hits"
  printf '%s' "$RUNS/$hits"
}

detect_agent() {
  for a in claude codex opencode; do
    command -v "$a" >/dev/null 2>&1 && { printf '%s' "$a"; return 0; }
  done
  die "no agent CLI on PATH (looked for: claude, codex, opencode)"
}

uniq_branch() { # $1=repo $2=wanted -> a branch name that does not exist yet
  local repo="$1" want="$2" try="$2" n=2
  while git -C "$repo" show-ref --verify --quiet "refs/heads/$try"; do
    try="$want-$n"; n=$((n+1))
  done
  printf '%s' "$try"
}

# ------------------------------------------------------------------- start
cmd_start() {
  local name="" dir="$PWD" agent="" model="" prompt="" prompt_file=""
  local branch="" base="" use_wt=1 yolo=1
  while [ $# -gt 0 ]; do
    case "$1" in
      --name)         name="$2"; shift 2 ;;
      --dir|-C)       dir="$2"; shift 2 ;;
      --agent)        agent="$2"; shift 2 ;;
      --model|-m)     model="$2"; shift 2 ;;
      --prompt|-p)    prompt="$2"; shift 2 ;;
      --prompt-file|-f) prompt_file="$2"; shift 2 ;;
      --branch|-b)    branch="$2"; shift 2 ;;
      --base)         base="$2"; shift 2 ;;
      --no-worktree)  use_wt=0; shift ;;
      --no-yolo)      yolo=0; shift ;;
      -h|--help)      usage; exit 0 ;;
      *) die "unknown flag for start: $1" ;;
    esac
  done

  [ -n "$prompt_file" ] && {
    [ -f "$prompt_file" ] || die "no such prompt file: $prompt_file"
    prompt="$(cat "$prompt_file")"
  }
  [ -n "$prompt" ] || die 'start needs --prompt "..." or --prompt-file FILE'
  dir="$(cd "$dir" 2>/dev/null && pwd)" || die "no such directory: $dir"
  case "$dir" in
    "$HOME/.claude"|"$HOME/.claude"/*) die "refusing to run an agent inside $HOME/.claude" ;;
  esac
  [ -n "$agent" ] || agent="$(detect_agent)"
  command -v "$agent" >/dev/null 2>&1 || die "agent '$agent' is not on PATH"
  [ -n "$name" ] || name="$(slug "$(printf '%s' "$prompt" | head -c 40)")"
  [ -n "$name" ] || name=run

  local id="$(slug "$name")-$(date +%Y%m%d-%H%M%S)" n=2
  while [ -d "$RUNS/$id" ]; do          # two runs in the same second
    id="$(slug "$name")-$(date +%Y%m%d-%H%M%S)-$n"; n=$((n + 1))
  done
  local rd="$RUNS/$id"
  mkdir -p "$rd"
  printf '%s' "$prompt" >"$rd/prompt.txt"

  # --- isolate: a worktree per run, unless explicitly opted out -------------
  local workdir="$dir" tree=""
  if [ "$use_wt" -eq 1 ]; then
    if ! git -C "$dir" rev-parse --git-dir >/dev/null 2>&1; then
      warn "$dir is not a git repo - running in place (no isolation)"
    elif ! git -C "$dir" rev-parse --verify -q HEAD >/dev/null 2>&1; then
      warn "$dir has no commits yet - running in place (no isolation)"
    else
      [ -n "$branch" ] || branch="agents/$(slug "$name")"
      branch="$(uniq_branch "$dir" "$branch")"
      tree="$TREES/$id"
      git -C "$dir" worktree add -b "$branch" "$tree" ${base:+"$base"} \
        >"$rd/worktree.log" 2>&1 || {
          cat "$rd/worktree.log" >&2
          git -C "$dir" branch -D "$branch" >/dev/null 2>&1 || true
          rm -rf "$rd" "$tree"
          die "git worktree add failed"
        }
      workdir="$tree"
    fi
  fi

  # --- per-agent headless invocation ---------------------------------------
  local -a cmd
  case "$agent" in
    claude)
      cmd=(claude --print)
      [ "$yolo" -eq 1 ] && cmd+=(--permission-mode bypassPermissions)
      [ -n "$model" ] && cmd+=(--model "$model") ;;
    codex)
      cmd=(codex exec)
      [ "$yolo" -eq 1 ] && cmd+=(--dangerously-bypass-approvals-and-sandbox)
      [ -n "$model" ] && cmd+=(-m "$model") ;;
    opencode)
      cmd=(opencode run --dir "$workdir")
      [ "$yolo" -eq 1 ] && cmd+=(--dangerously-skip-permissions)
      [ -n "$model" ] && cmd+=(-m "$model") ;;
    *) die "unsupported agent '$agent' (claude | codex | opencode)" ;;
  esac

  # wrapper records the exit status so `status` works after we are long gone
  {
    printf '#!/usr/bin/env bash\ncd %q || exit 127\n' "$workdir"
    printf 'printf running > %q\n' "$rd/status"
    printf '%q ' "${cmd[@]}"
    printf '"$(cat %q)"\n' "$rd/prompt.txt"
    printf 'rc=$?\nprintf "%%s" "$rc" > %q\n' "$rd/exit_code"
    printf 'if [ "$rc" -eq 0 ]; then printf done > %q; else printf failed > %q; fi\n' \
      "$rd/status" "$rd/status"
    printf 'date -u +%%Y-%%m-%%dT%%H:%%M:%%SZ > %q\n' "$rd/finished_at"
  } >"$rd/run.sh"
  chmod +x "$rd/run.sh"

  printf 'starting' >"$rd/status"
  nohup "$rd/run.sh" >"$rd/out.log" 2>&1 </dev/null &
  local pid=$!
  disown "$pid" 2>/dev/null || true
  printf '%s' "$pid" >"$rd/pid"

  cat >"$rd/meta.json" <<META
{
  "id": "$id",
  "name": "$name",
  "agent": "$agent",
  "model": "${model:-default}",
  "repo": "$dir",
  "workdir": "$workdir",
  "tree": "${tree:-}",
  "branch": "${branch:-}",
  "pid": $pid,
  "started_at": "$(now_iso)"
}
META

  echo "started  $id"
  echo "  agent  $agent${model:+ ($model)}"
  if [ -n "$tree" ]; then
    echo "  tree   $tree"
    echo "  branch $branch  (from ${base:-HEAD} of $dir)"
  else
    echo "  cwd    $workdir  (in place, NOT isolated)"
  fi
  echo "  log    $rd/out.log"
  echo
  echo "watch:  wta status $id  |  wta logs $id  |  wta wait $id"
}

# ------------------------------------------------------------------ status
live_status() { # -> starting|running|stopped|done|failed
  local rd="$1" s p
  s="$(cat "$rd/status" 2>/dev/null || echo unknown)"
  case "$s" in
    starting|running)
      p="$(cat "$rd/pid" 2>/dev/null || echo 0)"
      if kill -0 "$p" 2>/dev/null; then printf 'running'; else printf 'stopped'; fi ;;
    *) printf '%s' "$s" ;;
  esac
}

cmd_list() {
  local n=0 rd
  printf '%-9s %-9s %-38s %s\n' STATUS AGENT ID BRANCH
  for rd in $(ls -1dt "$RUNS"/*/ 2>/dev/null); do
    rd="${rd%/}"; n=$((n + 1))
    printf '%-9s %-9s %-38s %s\n' \
      "$(live_status "$rd")" "$(meta "$rd" agent)" "$(basename "$rd")" \
      "$(meta "$rd" branch)"
  done
  [ "$n" -eq 0 ] && echo "(no runs yet)"
  return 0
}

cmd_status() {
  local rd; rd="$(run_dir "${1:?usage: wta status <id>}")"
  local k
  echo "status     $(live_status "$rd")"
  [ -f "$rd/exit_code" ] && echo "exit_code  $(cat "$rd/exit_code")"
  for k in id agent model repo workdir branch pid started_at; do
    printf '%-10s %s\n' "$k" "$(meta "$rd" "$k")"
  done
  echo "log        $rd/out.log ($(wc -l <"$rd/out.log" | tr -d ' ') lines)"
  echo
  echo "--- last 15 lines ---"
  tail -n 15 "$rd/out.log" 2>/dev/null || true
}

cmd_logs() {
  local n=60 id=""
  while [ $# -gt 0 ]; do
    case "$1" in
      -n) n="$2"; shift 2 ;;
      --all) n=1000000; shift ;;
      *) id="$1"; shift ;;
    esac
  done
  local rd; rd="$(run_dir "${id:?usage: wta logs <id> [-n N] [--all]}")"
  tail -n "$n" "$rd/out.log"
}

cmd_wait() {
  local timeout=1800 id="" waited=0 st
  while [ $# -gt 0 ]; do
    case "$1" in
      --timeout) timeout="$2"; shift 2 ;;
      *) id="$1"; shift ;;
    esac
  done
  local rd; rd="$(run_dir "${id:?usage: wta wait <id> [--timeout SECONDS]}")"
  while :; do
    st="$(live_status "$rd")"
    case "$st" in starting|running) ;; *) break ;; esac
    [ "$waited" -ge "$timeout" ] && {
      echo "timeout after ${timeout}s: $(basename "$rd") is still running"; return 2; }
    sleep 5; waited=$((waited + 5))
  done
  cmd_status "$(basename "$rd")"
  [ "$(live_status "$rd")" = done ]
}

cmd_diff() {
  local rd; rd="$(run_dir "${1:?usage: wta diff <id>}")"
  local wd repo br; wd="$(meta "$rd" workdir)"; repo="$(meta "$rd" repo)"; br="$(meta "$rd" branch)"
  git -C "$wd" --no-pager status --short
  echo
  if [ -n "$br" ]; then
    echo "--- committed on $br ---"
    git -C "$repo" --no-pager log --oneline "$br" --not HEAD 2>/dev/null || true
    echo
  fi
  echo "--- uncommitted ---"
  git -C "$wd" --no-pager diff --stat
}

cmd_merge() {
  local rd; rd="$(run_dir "${1:?usage: wta merge <id>}")"
  local repo br; repo="$(meta "$rd" repo)"; br="$(meta "$rd" branch)"
  [ -n "$br" ] || die "run had no branch (--no-worktree); nothing to merge"
  echo "run: git -C $repo merge --no-ff $br"
  echo "(review it first: wta diff $(basename "$rd"))"
}

cmd_rm() {
  local rd; rd="$(run_dir "${1:?usage: wta rm <id>}")"
  local repo tree; repo="$(meta "$rd" repo)"; tree="$(meta "$rd" tree)"
  [ "$(live_status "$rd")" = running ] &&
    die "still running - stop it first: wta stop $(basename "$rd")"
  [ -n "$tree" ] && [ -d "$tree" ] &&
    { git -C "$repo" worktree remove --force "$tree" 2>/dev/null || rm -rf "$tree"; }
  rm -rf "$rd"
  echo "removed $(basename "$rd")  (branch $(meta "$rd" branch) kept)"
}

cmd_stop() {
  local rd; rd="$(run_dir "${1:?usage: wta stop <id>}")"
  local p; p="$(cat "$rd/pid" 2>/dev/null || echo 0)"
  if kill -0 "$p" 2>/dev/null; then
    pkill -P "$p" 2>/dev/null || true
    kill "$p" 2>/dev/null || true
    printf 'stopped' >"$rd/status"
    echo "stopped $(basename "$rd") (pid $p)"
  else
    echo "$(basename "$rd") is not running ($(live_status "$rd"))"
  fi
}

cmd_prune() {
  local n=0 rd
  for rd in "$RUNS"/*/; do
    rd="${rd%/}"; [ -d "$rd" ] || continue
    case "$(live_status "$rd")" in running|starting) continue ;; esac
    cmd_rm "$(basename "$rd")" >/dev/null && n=$((n + 1))
  done
  echo "pruned $n finished run(s); branches were kept"
}

usage() {
  cat <<'USAGE'
wta - headless coding agents in isolated git worktrees

  start  -p "TASK" [-C REPO] [--name N] [--agent claude|codex|opencode]
         [-m MODEL] [-b BRANCH] [--base REF] [-f PROMPT_FILE]
         [--no-worktree] [--no-yolo]
  list                       every run, newest first
  status <id>                state, exit code, last 15 log lines
  logs   <id> [-n N|--all]   tail the agent's output
  wait   <id> [--timeout S]  block until it ends (exit 0 = success)
  diff   <id>                what the agent changed and committed
  merge  <id>                print the merge command for its branch
  stop   <id>                kill a running agent
  rm     <id>                drop the run and its worktree (branch survives)
  prune                      rm every finished run

By default each run gets its own worktree on branch agents/<name>, branched
from HEAD. <id> may be any unique substring of a run id.
USAGE
}

case "${1:-}" in
  start)        shift; cmd_start "$@" ;;
  list|ls)      shift; cmd_list "$@" ;;
  status|st)    shift; cmd_status "$@" ;;
  logs|log)     shift; cmd_logs "$@" ;;
  wait)         shift; cmd_wait "$@" ;;
  diff)         shift; cmd_diff "$@" ;;
  merge)        shift; cmd_merge "$@" ;;
  stop|kill)    shift; cmd_stop "$@" ;;
  rm|remove)    shift; cmd_rm "$@" ;;
  prune|clean)  shift; cmd_prune "$@" ;;
  ""|-h|--help|help) usage ;;
  *) die "unknown command '$1' (see: wta --help)" ;;
esac
