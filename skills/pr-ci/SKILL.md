---
name: pr-ci
description: Get a GitHub PR's CI to green - find why it is not, add a missing trigger label, run failed jobs again, or fix the code. Use for "kick CI on 2", "why does CI fail on this PR", "rerun the failed jobs", "run all the tests on 3", or "get this PR green".
argument-hint: '<pr link, owner/name#N or list number>'
---

# PR CI

Get the PR's full link first. A bare number is a row of the most recent `pr-list` in
this chat; with no list, it is a PR in the current repo.

```bash
CI="${CLAUDE_SKILL_DIR}/scripts/ci.sh"
bash "$CI" status <link>                       # reads only
bash "$CI" rerun <link>                        # failed jobs of the latest runs
bash "$CI" label <link> '<label>' --expected-head <sha>
```

Start with `status`, then take the first row that fits:

| Status shows | Do |
|--------------|----|
| `MISSING LABEL` | Add that label. |
| A failed job | Read its log. Decide if the PR caused the failure. |
| - not caused by the PR (flaky test, runner or network problem) | `rerun`, and tell me why you think so |
| - caused by the PR | Fix it, as below |
| `NEEDS APPROVAL` | Give me the link of the run. Only I approve workflows from forks. |
| Only pending checks | Say what is pending, and stop. If I asked for green, check again in the background. |

Read a log with `gh api repos/<owner/name>/actions/jobs/<job id>/logs`. Search it for the
first error, because the end is often only cleanup.

## Labels in getsentry/sentry

- `Trigger: getsentry tests` runs the getsentry tests. A PR needs it when its author has
  no write access. A new commit removes it, so check again after each push.
- `Trigger: Override Selective Testing` runs the backend and acceptance tests in full.
  Add it only when I ask for all tests.

In other repos, use the label that I name.

## When to ask

- **A label on a PR that is not `mine`:** ask first, and name the head commit. The label
  runs that code in internal CI, so say in one line what the PR changes.
- **A commit on a PR that is not `mine`:** ask first, with the fix you want to push.
- Do not ask before `rerun`, or before a label or a clear fix on my own PR.

## Fix the code

Work on the PR's branch in its own worktree. Find the cause in the log, run the failing
test locally, fix it, then push. `iterate-pr` has the full loop, also for review
comments; its scripts need `uv` and `gh pr`. Where those do not work, use `status` and
the job logs. Never skip, delete or weaken a test to make CI green. Stop and tell me
when the same check fails after two fixes.

Finish with one line: what failed, what you did, and what is still running. Never say
that CI is green before `status` shows it.
