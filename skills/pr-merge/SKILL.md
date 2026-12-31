---
name: pr-merge
description: Merge a GitHub PR, or turn on auto-merge so that it lands when its checks and reviews are done. Use for "merge 2", "merge this PR", "merge when ready", "enable auto-merge", or "land it". To approve a PR as well, use pr-approve.
argument-hint: '<pr link, owner/name#N or list number>'
---

# PR merge

Get the PR's full link first. A bare number is a row of the most recent `pr-list` in
this chat; with no list, it is a PR in the current repo.

```bash
MERGE="${CLAUDE_SKILL_DIR}/scripts/pr-merge.sh"
bash "$MERGE" status <link>                                          # reads only
bash "$MERGE" merge <link> --expected-head <sha> [--despite-ci]
bash "$MERGE" wait <link>                                            # until CI ends
```

1. Run `status`.
2. If it says `STOP`, tell me and stop.
3. Decide if you must ask. For a PR that is `mine`, my request is the yes, unless a line
   starts with `ASK`. For any other PR, always ask.
4. Run `merge` with the head from `status`. The script picks merge or auto-merge.

Ask one question. Name the PR, its author, the head commit, the CI state, who approved
it, and each `ASK` line. A yes covers only the PRs and commits that the question lists.
If the head moves, ask again. Use `--despite-ci` only when I say yes to a question that
names the failing or pending checks.

`ASK: nobody approved it` does not apply in a repo where I merge my own PRs.

## Merge when ready

With auto-merge, GitHub waits for its required checks and reviews. `merge` refuses when
GitHub would merge at once although CI still runs. Then run `wait` in the background,
and run `merge` with the same head when it ends green. If it ends another way, tell me.

Never use `--admin`, and never change branch protection.

Finish with one line: the link, and merged, waiting (and for what), or the error.
