---
name: pr-ready
description: Change a draft GitHub PR to ready for review, and make sure that it has reviewers. Use for "mark 2 ready", "this PR is ready for review", "take it out of draft", "tag reviewers on this PR", or "who reviews this?".
argument-hint: '<pr link, owner/name#N or list number> [reviewers]'
---

# PR ready

Get the PR's full link first. A bare number is a row of the most recent `pr-list` in
this chat; with no list, it is a PR in the current repo.

```bash
READY="${CLAUDE_SKILL_DIR}/scripts/ready.sh"
bash "$READY" status <link>                         # reads only
bash "$READY" ready <link> --expected-head <sha>    # then waits for GitHub to tag code owners
bash "$READY" request <link> <login or org/team>...
```

1. Run `status`.
2. If the PR is not `mine`, ask me before you change it. Name the author, the head
   commit and the CI state. My yes covers only what the question names.
3. If it is `mine` and CI fails or review threads are open, tell me and ask if I want it
   ready now. If not, go on without a question.
4. Run `ready` for a draft. It prints the reviewers that GitHub tagged.
5. If the list is empty, ask me who to tag, then run `request`. Suggest names only from
   the repo's CODEOWNERS or from recent authors of the changed files. Do not ask in a
   repo where I merge my own PRs.

Never tag a person or a team that I did not name or agree to. GitHub tags the code
owners itself, and that is fine.

Finish with one line: the link, and who reviews it.
