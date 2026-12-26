---
name: done
description: Finish the current session. Checks it for leftover tasks; with none left, it cleans up what the session made (worktrees, branches, temp files, background processes) and archives the session. With leftovers, it asks what to do first. Use only when the user types /done, or asks to "wrap up", "close out" or "clean up and archive" this session. Never run it on your own because a task looks finished.
argument-hint: '[what to keep or skip]'
allowed-tools: mcp__claude-code-remote__get_session, mcp__claude-code-remote__list_sessions, mcp__claude-code-remote__archive_session
---

# Done

Check this session for leftover work, clean up what it made, then archive it.

`/done` is the user's yes to clean up and archive **when nothing is left**. So do not ask "shall I?" in that case. When something is left, ask once and do what the answer says. `$ARGUMENTS`, and what the user said just before, can narrow the run: "don't deploy", "keep the worktree". Something they already decided is not a leftover.

**Only touch what this session made.** Other sessions share these repos, and their worktrees and branches can look abandoned. If this conversation does not show that this session made a thing, leave it alone.

## 1. List what this session made

Go through the conversation, not only your latest messages. After a compaction, use the summary too. List:

- repos, worktrees and branches, and the PRs opened from them
- background commands, dev servers, containers, subagents, monitors, scheduled tasks and loops
- temp files, screenshots and downloads outside the repos
- published artifacts (claude.ai pages, docs), cloud boxes, and sessions this one started

## 2. Look for leftovers

Run these checks in parallel. Change nothing yet.

**Git.** For each worktree and branch, including merged branches whose local copy is already gone (some repos keep them on GitHub):

```bash
bash "${CLAUDE_SKILL_DIR}/scripts/git-work.sh" check <worktree-dir>
bash "${CLAUDE_SKILL_DIR}/scripts/git-work.sh" check <repo-dir> <branch>   # no worktree has it checked out, or it is only on GitHub
```

`LEFTOVER` is the script's answer: `none`, or what is left. Do not replace it with your own git commands; the script handles squash merges, wrong upstreams and forks. `IGNORED` lists ignored files that go away with the worktree. One that holds work or settings made by hand, such as a `.env`, is a leftover. In a main checkout, uncommitted files count only if this session made them.

**The conversation.** Each of these is a leftover:

- something the user asked for that is not done, or was done only in part
- a question from the user without an answer, or your question that still matters
- a follow-up you promised or the user agreed to, and open items on the task list
- a failing test or check, or a "not tested yet" that nobody came back to
- an open PR, even one that is ready: the user may want it merged, closed or left
- a merged change that still needs a step, such as a deploy or a migration, or a deploy nobody checked
- background work that is still running, a child session that is not finished (see below), and a schedule that still has a purpose

Ideas you offered that the user did not take up are not leftovers. Neither is anything the user dropped or moved elsewhere. If you are not sure, it is a leftover.

**Child sessions.** List the sessions this one started: `mcp__claude-code-remote__list_sessions` with `children: true`, or `mcp__ccd_session_mgmt__list_sessions` in Claude Desktop, where `startedBy` is this session. An archived child is finished. One that is running, or waits for the user, is a leftover: name it, link it, and say what it is doing. If you can't list them, use the ones this conversation shows and say that you could not check. Subagents are not sessions: they stop with this one, so wait for them or ask.

**Steps only the user can do**, such as deleting an API key in a web UI or checking their phone, do not need a question. Put them in the report under "Left to do".

**Replaced work.** Old uncommitted edits or an unmerged branch are often replaced by a later PR. Before you ask, compare them with the default branch, and say what you found ("the same edit is in #23").

## 3. Decide

**Nothing left:** go to step 4 without asking.

**Something left:** list the leftovers, one line each, with the PR link or path and what is missing. Then ask once (AskUserQuestion, or the host's own way to ask), with the options that fit, the best one first:

| Option | Then |
|---|---|
| Finish them first | Do the work. Do not clean up or archive. The user runs `/done` again. |
| Clean up and archive anyway | Steps 4 and 5. Anything that exists only on this machine stays. |
| Clean up, keep the session | Step 4 only. |
| Archive only | Step 5 only. |
| Wait for the child sessions | Do nothing now. The user runs `/done` again when they finish. |
| Leave everything | Stop. |

Offer at most four. In the same call, add one question for each open PR or replaced piece of work that may not be wanted any more, such as a one-off script that has done its job: "Close #455?", "Discard the old edit in `remove-zx`?". Four questions at most; put the rest in the list.

With an unfinished child, put "Wait for the child sessions" first if this session still has to use or check its result. Otherwise the child can go on alone, so put "Clean up and archive anyway" first.

For a PR that only waits for review or merge, put "Clean up and archive anyway" first: its commits are on GitHub. For uncommitted or unpushed work, put "Finish them first" first, and say that finishing means a commit and a push.

"Anyway" is not a yes to lose work. Discard uncommitted files or unpushed commits only when the user says to discard that worktree or branch by name.

If nobody answers, do nothing: no cleanup and no archive.

## 4. Clean up

First save what a later session needs, if work goes on after this one: what is done, what is left, and what must not be done again. Use memory, if the host has it, and correct notes this session made out of date.

**Never clean up for a child session.** Its worktree, branch, PR and files are its own, also when it is idle. Never stop or archive it unless the user names it. Keep files of this session that a child still uses.

Then, in this order:

1. **Processes:** stop the background commands, servers, containers, monitors, loops and schedules this session started, by their own id. Never stop by name or port.
2. **Worktrees and branches:** for each one from step 1:

   ```bash
   bash "${CLAUDE_SKILL_DIR}/scripts/git-work.sh" clean <dir> [branch]
   ```

   It removes the worktree and the local branch. It also deletes the branch on GitHub if all of it is merged. It refuses when work exists only on this machine, when the worktree is locked, or when another process is in it. If it prints `KEPT`, report the reason and move on. Then bring a clean main checkout on the default branch up to date with `git pull --ff-only`. Never get around it with `git worktree remove --force`, `git branch -D` or `rm -rf`. Only for work the user told you to discard by name, add `--discard <HEAD from check>`.

   Do the worktree this session runs in last:
   - Claude Desktop made it for this session (`<repo>/.claude/worktrees/…`), and step 5 will archive: skip it, because archiving removes it.
   - The session entered it with `EnterWorktree`: call `ExitWorktree` with `keep` first, then run `clean`.
   - Otherwise `cd` to the main checkout first, then run `clean`.
3. **Temp files:** delete the ones this session made, by exact path, including copies of keys and passwords. Keep backups, reports and anything the user asked for, and anything a session that is still running uses. List those with their paths, and say which hold secrets. If a delete is blocked, give the user the command.
4. **Published artifacts and boxes:** these can't be restored, so keep them and list them with links. Delete one only if it was a throwaway test, or the user said so. For a box from `box-task`, offer its `rm` command.

## 5. Report, then archive

Archiving can end the session at once, so write the report **before** the archive call:

- **Removed:** worktrees, branches, processes, files
- **Kept:** each thing with its reason
- **Left to do:** leftovers the user chose to leave, with links

Leave out empty lines. Undo commands for removed worktrees and branches are in `~/.claude/done.log`.

If unfinished child sessions stay, make sure they outlive this one. In Claude Desktop, archiving a parent also archives its children, so call `mcp__ccd_session_mgmt__detach_session` for each first. If a detach fails, do not archive: say why. Elsewhere, list the children again right before the archive call, and link them in the report.

Then archive **this** session, as the last call, with the first row that fits. Load the tool with ToolSearch if it is deferred.

| Where the session runs | Do |
|---|---|
| A thread of a claude.ai project | Resolve the thread with the project's `set_thread_resolved` tool |
| Claude Desktop | `mcp__ccd_session_mgmt__archive_session` with `session_id: "self"`. It refuses a pinned session. |
| Cloud or Remote Control | `mcp__claude-code-remote__get_session` without an id gives this session's id. Pass that id to `mcp__claude-code-remote__archive_session`. |
| Background session (`claude agents`) | It can't archive itself: tell the user to type `/stop` |
| Terminal | There is no archive: tell the user to type `/exit` |

If the tool is missing or refuses, say so in one line and say how to do it by hand (session menu, then **Archive**). A call that comes back as rejected or interrupted may still have archived the session, because archiving stops the turn. Do not call it again. If the user writes after that, they reopened the session: do what they ask, and archive again only when they say so. Never say the session is archived unless the call worked. Do not try another session's id, and do not edit the app's session files.

## Scripts

| Script | Changes things | Notes |
|---|---|---|
| `scripts/git-work.sh check` | only fetches | prints facts as `KEY=value`; needs `git` and `gh` |
| `scripts/git-work.sh clean` | yes | checks again first; logs undo commands to `~/.claude/done.log` |
| `scripts/git-work.test.sh` | no | tests on throwaway repos with a fake `gh` |
