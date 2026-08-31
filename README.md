# worktree-agents

A [Claude Code](https://claude.com/claude-code) skill for handing a coding task to
a headless agent that runs **detached, in its own git worktree** — then polling it,
reading its diff, and merging or throwing it away.

One task, one worktree, one branch, one process. The agent can't touch your
working tree, several runs can share a repo without colliding, and a run keeps
going after you close the session that started it.

```
$ wta start --name add-oauth -C ~/code/myapp \
    -p "Add Google OAuth. Follow src/auth/. Run npm test before you stop."

started  add-oauth-20260831-143002
  agent  claude
  tree   ~/.claude/worktree-agents/trees/add-oauth-20260831-143002
  branch agents/add-oauth  (from HEAD of ~/code/myapp)
  log    ~/.claude/worktree-agents/runs/add-oauth-20260831-143002/out.log

watch:  wta status add-oauth  |  wta logs add-oauth  |  wta wait add-oauth
```

## Why a worktree

The usual way to background an agent is to let it loose in your checkout and hope.
That means you can't touch the repo while it works, two agents can't run at once,
and a bad run leaves you sorting its edits out of your own.

A worktree per run makes the isolation structural rather than hopeful. Review is a
branch diff. Discarding a run is deleting a directory. Nothing you were doing is
ever at risk.

## Install

As a plugin:

```
/plugin marketplace add aiarghya1/worktree-agents
/plugin install worktree-agents@aiarghya1
```

Or by hand:

```bash
git clone https://github.com/aiarghya1/worktree-agents.git
cp -r worktree-agents/skills/worktree-agents ~/.claude/skills/
```

Restart Claude Code — skills load at startup. Then just ask for something to be
done in the background and the skill triggers itself.

You'll also want `wta` on your PATH for driving it directly:

```bash
ln -s ~/.claude/skills/worktree-agents/scripts/wta.sh /usr/local/bin/wta
```

## Requirements

- `git` and `bash`
- at least one agent CLI on PATH — [Claude Code](https://claude.com/claude-code)
  (`claude`), [Codex](https://developers.openai.com/codex/cli) (`codex`), or
  [opencode](https://opencode.ai) (`opencode`). The first one found is used unless
  you pass `--agent`.

No tmux, no daemon, no server.

## Commands

| | |
|---|---|
| `wta start -p "TASK" [-C REPO]` | branch, isolate, launch |
| `wta list` | every run, newest first, live status |
| `wta status <id>` | state, exit code, last 15 log lines |
| `wta logs <id> [-n N \| --all]` | tail the agent's output |
| `wta wait <id> [--timeout S]` | block until it ends; exit 0 means success |
| `wta diff <id>` | what it changed and committed |
| `wta merge <id>` | print the merge command for its branch |
| `wta stop <id>` | kill a running agent |
| `wta rm <id>` | drop the run and its worktree — the branch survives |
| `wta prune` | `rm` every finished run |

`<id>` is any unique substring of a run id, so `wta status oauth` is usually enough.

### start flags

| | |
|---|---|
| `-p, --prompt` / `-f, --prompt-file` | the brief (one of these is required) |
| `-C, --dir` | repo to work in (default: cwd) |
| `--name` | run name; also the branch name (default: slug of the prompt) |
| `--agent` | `claude` \| `codex` \| `opencode` |
| `-m, --model` | passed through to the agent |
| `-b, --branch` / `--base` | branch to create / ref to branch from |
| `--no-worktree` | run in the live checkout, unisolated |
| `--no-yolo` | keep permission prompts on (hangs a detached run; debugging only) |

## How it works

`start` creates `agents/<name>` and a worktree for it, writes the brief to disk,
generates a small wrapper script, and launches it under `nohup`. The wrapper runs
the agent, then records the exit code — so `status` still tells the truth hours
later, from a different shell, after the launching session is gone.

Everything lives in plain files under `~/.claude/worktree-agents/`:

```
runs/<id>/  meta.json  prompt.txt  run.sh  out.log  pid  status  exit_code
trees/<id>/ the worktree
```

Override the root with `WTA_HOME`. There's no database and no background service;
if something goes wrong you can read the whole state with `cat`.

## Notes

Runs are launched with the agent's permission prompts bypassed — that's what makes
an unattended run possible, and it means the agent can run arbitrary commands as
you inside its worktree. The worktree bounds what it can *edit*, not what it can
*execute*. Point it at code you trust, or don't use `--yolo` behavior on a fork's
PR branch.

`rm` and `prune` delete the run and its worktree but never the branch, so a run
you cleaned up too early is still recoverable with `git checkout agents/<name>`.

## License

MIT
