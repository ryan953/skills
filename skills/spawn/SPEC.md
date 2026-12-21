# Spawn Specification

## Intent

Make it one command to start a Claude Desktop sub-session for a task related to the current conversation. The skill turns what the current session knows (repo, branch, files, decisions, conventions, how work lands) into a brief, so the new session starts with that context, without the user writing it.

## Scope

In scope:
- choosing the folder, the worktree and the source branch, and fresh or fork context
- writing `prompt` and `background` from the conversation
- starting the session with `mcp__ccd_session__start_session`, and handling the refusals that the tool reports
- for a task that names a Linear ticket or a GitHub PR: finding sessions already on that work (title, branch, PR number) and opening or linking them instead of starting one; `/spawn new` skips this lookup

Out of scope:
- watching, steering or merging the new session's work
- starting sessions the user did not ask for

## Users And Trigger Context

- Primary users: the owner of this machine, in a Claude Desktop Code session.
- Common requests: `/spawn <task>`, "spawn a session to ...", "split this off into a sub-session".
- Should not trigger for: background subagents that report back in the same turn, or a task to do in this session. The skill is manual-only (`disable-model-invocation: true`).

## Evidence Model

Written from live runs on 2026-11-24. That session started a worktree session from the `taskboard` branch of `~/code/skills`, after the user clicked Trust repository at the first refusal. The step to pass `cwd` for a repo below a folder that is not a git repo also comes from that run.

The existing-session lookup comes from a later run that day. `/spawn` on VDY-418 started a read-only check, and a rebase session for the ticket's PR started after it. The read-only session then also began the rebase and made a second worktree on the PR's branch, which git allows in only one worktree. Matching uses titles, branches and PR numbers from `list_sessions`. Transcript search is not used, because board and review sessions mention many tickets they are not working on.

## Validation

- `uv run scripts/quick_validate.py` (from skill-writer) passes.
- A manual run of `/spawn <task>` starts one session with a link and ends the turn.
- `/spawn <task naming a ticket that has a session>` starts nothing, and opens or links that session.
- `/spawn new <same task>` starts a session.

## Limitations

- It depends on the Claude Desktop `mcp__ccd_session__*` tools, and their fields can change.
- The quality of the brief depends on what the current conversation holds.
- `open_session_in` opens only sessions this session started. Other matches are links.
- A session whose title, branch and PR name no ref is not found.

## Maintenance

Update it when `start_session` changes its fields or its refusal results, or when a run shows a brief that left out something the new session needed.
