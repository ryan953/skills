---
name: pr-view
description: View a GitHub PR - print its links, or show its diff in revdiff and bring my notes back. Use for "view PR 3", "open PR 3", "give me the link", "open this PR in revdiff", or "show me the PR". For local branch changes, use the diff skill.
argument-hint: '<pr link, owner/name#N or list number> [github | revdiff]'
---

# PR view

Get the PR's full link first. A bare number is a row of the most recent `pr-list` in
this chat; with no list, it is a PR in the current repo.

| Viewer | Do |
|--------|----|
| GitHub (default) | Reply with `[owner/name#N](<link>)` and `[Files changed](<link>/files)`. Run nothing. |
| revdiff | Run the script below. |

## revdiff

Run this in the background. It needs no checkout, and it ends when I close revdiff:

```bash
bash "${CLAUDE_SKILL_DIR}/scripts/revdiff-pr.sh" <link>
```

Its first line is the tmux window. Tell me that window at once. The other lines are my
notes, one block for each `## file:line`. Answer the questions in them. Change code or
post comments on the PR only when I ask for it.

If it fails because `tmux` or `revdiff` is missing or tmux is not running, this machine
is probably not the one I sit at. Give me the GitHub links and this command to paste:

```bash
gh pr diff <link> | revdiff --stdin
```
