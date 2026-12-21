---
name: box-task
description: Give a coding task its own box (Sentry cloud dev VM) with a matching local worktree, open VS Code on the box over Remote-SSH, and start the devserver so Claude can open the site in the browser pane. Use when /spawn offloads coding work, or when the user asks to "put this on a box", "open this worktree on a box" or "open VS Code on the box".
argument-hint: "[up|sync|back|code|serve|status|rm] [name]"
---

# box-task

One task = one worktree = one box. `box-task.mjs` (zx, beside this file) does the steps.

| Thing | Name |
|---|---|
| Local worktree | `<repo>/.claude/worktrees/<name>` |
| Branch | `ryan953/<name>` |
| Box | `<name>` (lower case, `[a-z0-9-]`, 40 chars) |
| SSH host (VS Code, Claude SSH sessions) | `box-<name>` |
| Checkout on the box | `/workspace/<repo>` (`/workspace/sentry`, `/workspace/getsentry`) |
| Devserver | `https://8000--<name>.box.getsentry.net` |

A sentry and a getsentry worktree with the same name share one box, which holds both repos.

## Commands

Run from the repo, or from inside the worktree (then `name` is optional):

```sh
~/.claude/skills/box-task/box-task.mjs up <name> [--base origin/master] [--no-code] [--no-serve] [--json]
~/.claude/skills/box-task/box-task.mjs sync|back|code|serve|status|rm [name]
```

- `up`: makes or reuses the worktree (git hooks off, so no local `devenv sync`), creates or wakes the box, `box sync`s the worktree to it, opens VS Code at `ssh-remote+box-<name>` `/workspace/<repo>`, runs `box serve` and prints its links. Takes about 1 minute without `serve`; `serve` can take up to 10 minutes on a new box, so agents run it in the background.
- `sync`: worktree → box again. `back`: box → worktree (`box sync --back`; stops if the worktree has uncommitted edits).
- `rm`: asks, then `box kill`. `--worktree` also removes the local worktree. Never run it without the user's yes.

## Where the work happens

Two ways, pick one per task and do not mix them:

1. **Claude on the box (preferred for coding).** After `up --no-serve`, start the session with `start_session` `target: "ssh"`, `host: "box-<name>"`, `cwd: "/workspace/<repo>"`. Claude and VS Code edit the same files, and the box has `gh` signed in, so the session commits and pushes from the box. The local worktree is only the seed; refresh it with `back` when you want the work locally.
2. **Claude local, box as runner.** Edit in the worktree, `sync` after each change, run tests with `box exec <name> '…'`. VS Code shows the box copy, so edits made there are overwritten by the next `sync` (box keeps them on a backup branch).

## Browser pane

Open the secret link `box serve` prints (it opens without Google sign-in) with `mcp__Claude_Browser__preview_start` `url`. Keep that link out of PRs, issues and messages. Signed in as `admin@sentry.io`.

## Sleep

A box sleeps after 30 idle minutes (90 after the user last typed in a shell). Files stay; processes stop. Opening the devserver link, `box exec` or `box sync` wakes it, and the devserver restarts on wake. VS Code reconnects only when you use its window. Boxes asleep 7 days are deleted (30 for the 5 most recent), so push or `back` work you want to keep.
