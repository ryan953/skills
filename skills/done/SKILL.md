---
name: done
description: Finish the current session. Checks it for leftover tasks; with none left, cleans up what the session made (worktrees, branches, temp files, processes) and archives it. With leftovers, asks first. Use only when the user types /done, or asks to "wrap up", "close out" or "clean up and archive" this session. Never run it on your own because a task looks finished.
argument-hint: '[what to keep or skip]'
allowed-tools: mcp__claude-code-remote__get_session, mcp__claude-code-remote__list_sessions, mcp__claude-code-remote__archive_session
---

# Done

`/done` is the user's yes to clean up and archive **when nothing is left**, so do not ask again. When something is left, ask once. `$ARGUMENTS` can narrow the run ("keep the worktree").

**Only touch what this session made.** Other sessions share these repos. If this conversation does not show that this session made a thing, leave it alone.

## 1. Look for leftovers

Go through the whole conversation, and change nothing yet. List what this session made: worktrees, branches, PRs, processes, schedules, temp files, published pages, cloud boxes and child sessions.

Check each worktree and branch, including merged branches that are left only on GitHub:

```bash
bash "${CLAUDE_SKILL_DIR}/scripts/git-work.sh" check <worktree-dir>
bash "${CLAUDE_SKILL_DIR}/scripts/git-work.sh" check <repo-dir> <branch>   # not checked out anywhere
```

Trust its `LEFTOVER` line over your own git commands. `IGNORED` files are deleted with the worktree, so one made by hand, such as `.env`, is a leftover. In a main checkout, count only uncommitted files this session made.

These are leftovers too:

- a request that is not finished, an open question, or a follow-up you promised
- a failing or skipped test, or a deploy or migration that is not done or not checked
- an open PR, even a ready one
- a subagent that is still working, or a process or schedule that still has a purpose
- a child session that is running or waits for the user. List them with `list_sessions` (`children: true`; in Claude Desktop, `startedBy` is this session). If you can't, say so.

These are not: ideas the user did not take up, and things they dropped or already decided. Steps only the user can do, such as deleting an API key, go in the report without a question. If you are not sure, it is a leftover.

If old edits or a branch look replaced by later work, compare them with the default branch and say what you found.

## 2. Ask, if something is left

List the leftovers, one line each with a link or path. Then ask once, with up to four options that fit:

- **Finish them first:** no cleanup, no archive. Best for uncommitted or unpushed work, which means a commit and a push.
- **Clean up and archive anyway:** best when PRs only wait for review, or a child can go on alone.
- **Clean up, keep the session**
- **Archive only**
- **Wait for the child sessions:** best when this session still needs their result.

In the same call, ask about each PR or old edit that may not be wanted any more ("Close #455?").

"Anyway" is not a yes to lose work: discard uncommitted or unpushed work only when the user names it. Without an answer, do nothing.

## 3. Clean up

If work goes on after this session, first save to memory what is done, what is left, and what must not be repeated.

Leave child sessions alone, with their worktrees, branches and PRs, and any file they still use. Stop or archive one only if the user names it.

1. **Processes and schedules:** stop each by its own id, never by name or port.
2. **Worktrees and branches:** run `git-work.sh clean <dir> [branch]`. It removes the worktree, the local branch and, if merged, the branch on GitHub. If it prints `KEPT`, report why. Never get around it with `--force`, `branch -D` or `rm -rf`. For work the user named to discard, add `--discard <HEAD from check>`. Then `git pull --ff-only` in a clean main checkout.

   Do this session's own worktree last. If Claude Desktop made it and you will archive, skip it: archiving removes it. If you used `EnterWorktree`, call `ExitWorktree` with `keep` first. Otherwise `cd` to the main checkout first.
3. **Temp files:** delete by exact path, including copies of keys. Keep and list backups, reports and anything the user asked for; say which hold secrets.
4. **Published pages and cloud boxes:** keep and list them. They can't be restored, so delete one only if the user says so.

## 4. Report, then archive

Archiving can end the session at once, so write the report first: **Removed**, **Kept** (with reasons) and **Left to do** (with links). Undo commands are in `~/.claude/done.log`.

Then archive this session as the last call:

| Where it runs | Do |
|---|---|
| claude.ai project thread | the project's `set_thread_resolved` |
| Claude Desktop | `mcp__ccd_session_mgmt__archive_session` with `session_id: "self"`. This also archives children, so first call `detach_session` for each unfinished one. If that fails, do not archive. |
| Cloud or Remote Control | `mcp__claude-code-remote__archive_session` with the id from `get_session` |
| Background session | tell the user to type `/stop` |
| Terminal | tell the user to type `/exit` |

If the tool is missing or refuses, such as for a pinned session, tell the user to use the session menu, then **Archive**. A call that comes back rejected or interrupted may still have worked: do not retry it, and do not say the session is archived. If the user writes again, archive only when they ask.
