---
name: spawn
description: Find or start the Claude Desktop session for each topic in the prompt, with the brief written from what this session already knows. When the task names a Linear ticket or a GitHub PR, and a session already works on it, it sends the task to that session instead. Use when the user types /spawn <task> or /spawn new <task>, or asks to "spawn a session for", "split this off into a session", or "start a session to" do related work.
argument-hint: "[new] <task description>"
disable-model-invocation: true
---

# Spawn

For each topic in `$ARGUMENTS`, find the session that works on it or start one with `mcp__ccd_session__start_session`, then hand control back to the user. New sessions are top level, not children of this session: `/spawn` only finds or creates them, and the user drives them from there. The value is the brief: the new session has not seen this conversation, so give it what this session learned. The user already asked, so do not ask "New session or do it here?".

A ticket or PR usually has a session already. A second session on the same work repeats the research and fights over the same branch, so `/spawn` sends the task to the existing one. `/spawn new` skips that, and is the only way to start a parallel session.

**Every `/spawn` ends with the task sent to a session or a new session started.** Never end the turn with only a question. Ask only when no route can work: the input is empty, or the repository is not trusted. If `SendMessage` fails or the session refuses the message, start a new session with the brief from step 3 instead.

## 1. Read the input

- `$ARGUMENTS` is the task, in the user's words. Keep their wording in the brief.
- First word `new`: remove it from the task, skip step 2, and go to step 3.
- Empty input (or only `new`): ask "What should the new session do?" in one line, and stop.
- Several unrelated tasks in one line: handle each task on its own, each with its own lookup and brief. There is no limit on how many.

## 2. Look for an existing session

Do this only when the task names a ticket or a PR. Otherwise go to step 3.

1. **Collect the refs** from the task:
   - Linear IDs: `ABC-123`, or the ID in a `linear.app/<org>/issue/<ID>/…` URL.
   - PRs: `github.com/<owner>/<repo>/pull/<n>`, `<owner>/<repo>#<n>`, or `#<n>` (the repo this conversation works in).
   - For each PR, also read `gh pr view <n> --repo <owner>/<repo> --json title,body,headRefName`. Add its head branch and any Linear ID in its title, branch or `Fixes`/`Refs` lines.
2. **Match sessions.** Call `mcp__ccd_session_mgmt__list_sessions` with `include_archived: true` and `limit: 100`. A row matches when one of these is true:
   - its `title` contains a Linear ID (whole word, any case), or `#<n>` for a PR in the same repo
   - its `branch` contains the Linear ID in lower case (`vdy-418`), or equals a PR's head branch
   - its `prNumber` is the PR number, and its `cwd` is in that PR's repo
   - its `branch` is stacked on the PR's head branch: `gh pr list --repo <owner>/<repo> --head <branch> --json number,baseRefName` returns a PR whose `baseRefName` is that head branch
   - this conversation knows that the session made the PR

   `prNumber` shows only one PR, but a session often works on a stack of PRs. A session that moved to a later branch in the same stack still matches. Tell it which branch to use.
3. **Nothing matched:** go to step 3. Do not use `search_session_transcripts` to find matches. Many sessions mention a ticket only in passing (board and review sessions, for example), and they are not working on it.
4. **Only archived sessions matched:** reuse the newest one without asking. `/spawn` on a ticket or PR the user has worked on before means "carry on there", and an archived session still has the research, the branch and the PR.
   1. Restore it with `mcp__ccd_session_mgmt__unarchive_session`. If a hook error quotes an input with a `session` label, call it again with exactly that input.
   2. Send it the task with `SendMessage` (`to`: its `sessionId`). Use the user's words, then add the Landing rules from section 5 (ask before push, posts or PR changes; never merge; one line of status per stop). Its worktree is re-acquired on its next turn, so tell it to merge `origin/<base>` first if the branch is behind.
   3. Write one line: its link, that it was archived and is now restored with the task, and its branch and PR. Add "To start a parallel session anyway: `/spawn new <task>`." End the turn.

   If the restore or the send fails, start a new session with the brief from step 3, and name the archived session in `background`.
5. **A running or idle session matched:** send it the task. Do not ask, and do not start a session. Ignore archived matches.
   1. Pick one target: the running or idle matches, newest first. When more than one matches, pick the one whose branch or PR is the closest match to the task.
   2. Send it the task with `SendMessage` (`to`: its `sessionId`). Use the user's words, then add what this session knows: the PR, its head branch, the file the link points to, and recent state, such as new commits from other sessions. If it moved to a later branch in the stack, say which branch to use. Add the Landing rules from section 5. A busy session queues the message, which is fine.
   3. Show it. If its `startedBy` is this session's id (`get_session` with `self`), use `mcp__ccd_window__open_session_in` with `target: "split"`. If another session started it, `open_session_in` refuses it: give its link, `[title](#<sessionId>)`.
   4. If `SendMessage` fails or the session refuses the message, start a new session with the brief from step 3.
6. **Report and stop.** Write one line for the target: its link, whether it is running or idle, its branch and PR, and "To start a parallel session anyway: `/spawn new <task>`." Give each other live match only a link line. Do not ask anything. End the turn.

## 3. Pick the place

| Situation | Set |
|---|---|
| The work is in this session's repo | no `cwd` |
| The work is in a repo under this session's folder, or in a repo this conversation used (for example the session is in `~/code` and the work is in `~/code/skills`) | `cwd` to that repo |
| The task changes code or files | `use_worktree: true`, `source_branch` = the branch the related work lives on (often not `main`), `branch_name` = a short slug |
| The task only reads, reviews or answers a question | `use_worktree: false`, and a cheaper `model` when the work is mechanical |

Never let two writer sessions share one checkout. When the target checkout has uncommitted edits or other sessions are working in it, use a worktree.

`/spawn new` on a ticket or PR that has a session already: git lets only one worktree check out a branch. Tell the new session to work on its own branch, and to ask the user before it pushes to the PR's branch. Name the other sessions on that work in `background`, when this conversation knows them.

## 4. Pick the context

- `context: "fresh"` by default, with `prompt` and `background`. It costs less, and the brief makes you choose what matters.
- `context: "fork"` only while this conversation is short and the task depends on most of it. A fork cannot take `use_worktree`.

## 5. Write the brief

`prompt`, in imperative sentences, with paths and identifiers in backticks:

1. **Task:** the user's request, made concrete. Name what to change.
2. **Where:** the files, functions, branch and folder. Say what to read first.
3. **Done looks like:** the observable result, the tests to add, and the checks that must pass (use the project's own commands).
4. **Rules:** conventions this conversation set (commit style, tools, things to keep stable, such as test keys or public APIs), and constraints the user stated.
5. **Landing:** commit only on its own branch. Ask the user before it pushes, merges into a shared branch, posts anything others see, or opens a PR. Never merge a PR. End each stop with one line of status.

`background`, at least 80 characters: the overall goal, the decisions already made and why, the other sessions or branches that touch the same area, and how this task fits. Leave out what the new session can read from the repo.

Leave out: the history of this conversation, guesses that you did not check, and secrets or tokens.

## 6. Start it

1. If `mcp__ccd_session__start_session` is deferred, load it with ToolSearch (`select:mcp__ccd_session__start_session`), alone in its message.
2. In the same message as the call, write a bold title line and one sentence about what the session will do.
3. Call it with `initiation: "user_asked"`, a `title` under 60 characters, a short `name` (`[a-z0-9-]`, 24 characters or fewer), and the fields from steps 3 to 5. Put the ticket ID or PR number in the `title`, so the next `/spawn` can find this session.
4. After it starts, call `mcp__ccd_session_mgmt__detach_session` with its `sessionId`, so it moves to the top level and is not archived with this session. If the detach is refused, leave it nested and say so.
5. Write one line with its link, `[title](#local_<id>)`. End your turn. Do not wait for it, poll it, or repeat the brief.

## When the start fails

| Result | Do |
|---|---|
| The repository must be trusted | Tell the user to click **Trust repository** in this session, then make the same call again after they say it is done. |
| A folder or target is refused | Tell the user what the result said. Do not try another folder by yourself. |
| A turn that another session or an automated event started | Propose it with `initiation: "own_initiative"` instead, and say that it waits as a card. |

## Examples

`/spawn is this still valid? https://linear.app/getsentry/issue/VDY-418/…`, when a session titled "Rebase VDY-418 PR #132261 onto master" exists:

- The ref is `VDY-418`. The title matches, so no session starts.
- It sends the question to that session at once, with the ticket link, the PR and the Landing rules. It opens that session in split view if this session started it, and links it if not. It writes one line that ends with the `/spawn new` hint. It does not ask first.

`/spawn follow up on review comments https://github.com/getsentry/sentry/pull/134429`, when the only match is the archived session "VDY-430: You're All Set needs primary Go to Sentry" (`prNumber` 134429):

- It restores that session, sends it the task with the Landing rules, and writes one line with its link. It does not ask first.
- If the restore fails, it starts a new session with the brief, and names the archived session in `background`.

`/spawn review https://github.com/getsentry/sentry/pull/134606/files#diff-…` (a link to `useChecklistScmData.ts`), when the idle session that made #134606 now works on the stacked PR #134833:

- Its `prNumber` is 134833, but its branch is stacked on the head branch of #134606, so it matches.
- It sends the review task at once with the file path, the PR, its head branch and which branch to use. It writes one line with the link and the `/spawn new` hint. It does not ask first.

`/spawn make the taskboard tab have collapsible sections`, in a session that has been working on the taskboard mod on branch `taskboard`:

- It names no ticket or PR, so the lookup is skipped.
- `cwd: "~/code/skills"`, `use_worktree: true`, `source_branch: "taskboard"`, `branch_name: "taskboard-collapse"`, `context: "fresh"`
- `prompt`: the pane's render hook in `skills/taskboard/mod/hooks/register.tsx`; fold state in a `$.state` atom declared in `mod/types/index.d.ts`; keep the existing button keys; tests through the mod kit on terminal and desktop; `claude plugin test`, `validate` and `tsc` pass; commit on its own branch, then ask before it rebases onto `taskboard` and pushes.
- `background`: the mod loads in every session from the `~/code/skills` checkout and hot-reloads there, so worktree edits show only after they land; other sessions are editing the same file.

## Portability

This skill needs the Claude Desktop session tools (`mcp__ccd_session__*`, `mcp__ccd_session_mgmt__*`, `mcp__ccd_window__*`). Other hosts do not have them. There, say so and give the user the brief to paste into a new session.
