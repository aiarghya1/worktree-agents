---
name: worktree-agents
description: Hand a coding task to a headless agent (Claude Code, Codex, or opencode) running detached in its own git worktree, then poll it, read its log, review its diff, and merge or throw it away. Use when asked to run work "in the background", to kick off a build/refactor/review and keep going, to fan several coding tasks out in parallel, or to start a job that must outlive this session. Not for edits you can just make yourself.
---

# Worktree agents

One task, one worktree, one detached process. The agent gets its own checkout and
branch, so it cannot touch the user's working tree, and several runs can share a
repo without colliding. Runs are `nohup`-detached and survive this conversation
ending. State lives in `~/.claude/worktree-agents/runs/<id>/`.

Everything goes through one script:

```bash
"${CLAUDE_PLUGIN_ROOT:-$HOME/.claude/skills}/skills/worktree-agents/scripts/wta.sh"
```

If that path does not resolve, find it once with
`ls ~/.claude/skills/worktree-agents/scripts/wta.sh` and use what you find.

## Reach for this when

| Situation | Use |
|---|---|
| A long shell command — tests, build, deploy | `Bash(run_in_background: true)`; the harness already notifies you |
| Work needing a *whole agent* — read the repo, decide, edit, re-check | **this skill** |
| Several independent coding tasks at once | **this skill**, one run each |
| Must keep running after this session closes | **this skill** |
| A one- or two-file edit you already understand | just make it yourself |

The cost of a run is a full agent session, so it has to be worth one. Do not
delegate what you could finish in the time it takes to write the brief.

## Starting a run

```bash
wta.sh start --name add-oauth -C ~/code/myapp \
  -p "Add Google OAuth to the Expo app. Follow the patterns in src/auth/. \
      Run npm test and make it pass before you stop. Do not touch app.json."
```

That branches `agents/add-oauth` from HEAD, checks it out in its own worktree,
and starts the agent there. Useful flags: `--agent claude|codex|opencode`
(auto-detected otherwise), `-m MODEL`, `-b BRANCH` and `--base REF` to control
branching, `-f FILE` for a long brief, `--no-worktree` to run in the live
checkout (say so out loud — it removes the isolation), `--no-yolo` to leave
permission prompts on, which will hang a detached run and is only for debugging.

## Writing the brief

The agent gets exactly one message and cannot ask a follow-up. A vague brief
burns a whole session. Include all five:

1. **A finished condition**, not a direction — "`npm test` passes and the route is
   registered in `src/router.ts`", not "improve the auth flow".
2. **Where to look** — the two or three files that matter.
3. **What to imitate** — point at an existing file rather than describing style.
4. **The command it must run** to check its own work before stopping.
5. **What is off limits.**

More than a few lines: write it to the scratchpad and pass `-f`.

## While it runs

```bash
wta.sh list              # all runs, newest first, live status
wta.sh status <id>       # state, exit code, last 15 log lines
wta.sh logs <id> -n 200
```

To be woken when it finishes, run `wait` as a **background** Bash command — the
harness re-invokes you when it exits:

```bash
wta.sh wait add-oauth --timeout 1800
```

Never poll in a foreground loop. Either background a `wait`, or check `status`
once at a natural pause and tell the user it is still going.

## Landing the work

1. `wta.sh status <id>` — exit code 0, or read the log to find out why not.
2. `wta.sh diff <id>` — **never merge unread.** Review it as a PR: does it do what
   was asked, and nothing else?
3. `wta.sh merge <id>` prints the merge command; run it yourself once satisfied.
4. `wta.sh rm <id>` drops the run and its worktree. The branch survives, so
   nothing is lost. `wta.sh prune` clears every finished run.

Report what actually happened. A run that failed or half-finished gets said
plainly, with the log — never smoothed over.

## Rules

- Never point a run at `~/.claude` or any agent state directory. The script refuses.
- `--no-worktree` against a dirty checkout risks the user's uncommitted work.
  Ask first.
- Untrusted code — a fork's PR branch, a repo you just cloned — gets a worktree
  and no blanket permissions. `--yolo` lets its build scripts run as the user.
- One goal per run. Two unrelated tasks in one brief make a diff nobody can review.
- Always tell the user the run id, so they can follow it without you.
