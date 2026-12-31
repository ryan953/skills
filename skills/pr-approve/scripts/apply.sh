#!/usr/bin/env bash
# apply.sh — carry out every answer in one call: approve, then for bot PRs mark a
# draft ready and add the getsentry label, then merge or turn on automerge.
#
# Usage:
#   apply.sh [<pr>] [--repo owner/name] [--body-file <path|->] \
#            [--merge now|auto|none] [--expected-head <sha>] [--dry-run]
#
# --expected-head is the head commit the user saw when they answered. If the PR
# has moved since (a bot rebased or pushed), nothing is done: the user would be
# approving code they never saw. A merge is also pinned to that commit.
#
# --body-file is the comment exactly as the user wrote it; `-` reads stdin. Leave
# it out (or pass an empty body) to approve without a comment. An existing approval
# from me is never repeated, so the body is ignored then. --merge defaults to none.
# Where the repo allows automerge, `now` and `auto` both merge at once if GitHub
# allows it and otherwise turn on automerge; RESULT says which happened.
# Never passes --admin: a PR that GitHub blocks stays blocked.
#
# Output: eval-safe KEY='value' lines:
#   APPROVED        yes | already | would
#   READIED         yes | no | would
#   LABEL_ADDED     yes | no | would
#   RESULT          none | merged | auto-enabled | auto-already | would | failed
#   ERROR           gh's error text when RESULT=failed
#   PR_URL
# Exits 1 when RESULT=failed, after printing the keys.

# REPO, PR_NUMBER and the other upper-case facts are set by eval'ing pr-facts.sh.
# shellcheck disable=SC2153

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
. "$HERE/lib.sh"
# shellcheck source=rest.sh
. "$HERE/rest.sh"

FACT_ARGS=()
BODY_FILE=""
MERGE=none
EXPECTED_HEAD=""
DRY=no
while [ $# -gt 0 ]; do
    case "$1" in
        --repo) FACT_ARGS+=(--repo "$2"); shift 2 ;;
        --expected-head) EXPECTED_HEAD="$2"; shift 2 ;;
        --body-file) BODY_FILE="$2"; shift 2 ;;
        --merge) MERGE="$2"; shift 2 ;;
        --dry-run) DRY=yes; shift ;;
        -*) die "unknown flag: $1" ;;
        *) FACT_ARGS+=("$1"); shift ;;
    esac
done
case "$MERGE" in now|auto|none) ;; *) die "--merge must be now, auto, or none" ;; esac

run() {
    if [ "$DRY" = yes ]; then
        local a out=""
        for a in "$@"; do out="$out $(sq "$a")"; done
        printf 'would run:%s\n' "$out" >&2
    else
        "$@" >&2
    fi
}
did() { if [ "$DRY" = yes ]; then printf 'would'; else printf 'yes'; fi; }

# Captured before eval: `eval "$(...)"` would swallow a pr-facts.sh failure.
FACTS="$("$HERE/pr-facts.sh" ${FACT_ARGS[0]+"${FACT_ARGS[@]}"})" || exit 1
eval "$FACTS"
[ "$NEXT" = stop ] && die "$STOP_REASON"
[ "$(fixup_approval_ok "$AUTHOR" "$REPO" "$MY_COMMITS")" = yes ] \
    || die "PR has $MY_COMMITS commit(s) from you, and $AUTHOR in $REPO is not an allowlisted bot PR in getsentry; review and approve it by hand."
case "$HEAD_SHA" in
    "$EXPECTED_HEAD"*) ;;
    *) die "PR head moved from ${EXPECTED_HEAD} to ${HEAD_SHA:0:8} since the question was asked; run /pr-approve again." ;;
esac

if [ "$MY_APPROVAL" = yes ]; then
    APPROVED=already
else
    BODY_ARGS=()
    if [ -n "$BODY_FILE" ]; then
        TMP="$(mktemp)"
        trap 'rm -f "$TMP"' EXIT
        cat -- "$BODY_FILE" > "$TMP"
        # A body of only whitespace is the same as no comment.
        if grep -q '[^[:space:]]' "$TMP"; then BODY_ARGS=(--body-file "$TMP"); fi
        [ "$(comment_ok "$(cat "$TMP")")" = yes ] \
            || die "the comment has a bot command, @sentry mention, or issue-closing keyword; post it by hand."
    fi
    if [ "$GH_API" = rest ]; then
        run gh api -X POST "repos/$REPO/pulls/$PR_NUMBER/reviews" --silent -f event=APPROVE -f "commit_id=$HEAD_SHA" \
            ${BODY_ARGS[0]+-F "body=@$TMP"}
    else
        run gh pr review "$PR_NUMBER" --repo "$REPO" --approve ${BODY_ARGS[0]+"${BODY_ARGS[@]}"}
    fi
    APPROVED="$(did)"
fi

READIED=no LABEL_ADDED=no
if [ "$AUTHOR_CLASS" = bot ]; then
    # A draft cannot merge, and the approval is what vouches for it.
    if [ "$IS_DRAFT" = true ]; then
        if [ "$GH_API" = rest ]; then
            run gh api -X POST "repos/$REPO/pulls/$PR_NUMBER/ccr/ready_for_review" --silent
        else
            run gh pr ready "$PR_NUMBER" --repo "$REPO"
        fi
        READIED="$(did)"
    fi
    if [ "$IS_SENTRY" = yes ] && [ "$HAS_TEST_LABEL" = no ]; then
        if [ "$GH_API" = rest ]; then
            run gh api -X POST "repos/$REPO/issues/$PR_NUMBER/labels" --silent -f "labels[]=$TEST_LABEL"
        else
            run gh pr edit "$PR_NUMBER" --repo "$REPO" --add-label "$TEST_LABEL"
        fi
        LABEL_ADDED="$(did)"
    fi
fi

emit APPROVED    "$APPROVED"
emit READIED     "$READIED"
emit LABEL_ADDED "$LABEL_ADDED"

RESULT=none ERROR=""
if [ "$MERGE" = auto ] && [ "$AUTO_MERGE_ON" = yes ]; then
    RESULT=auto-already
elif [ "$MERGE" != none ]; then
    [ -n "$MERGE_METHOD" ] || die "$REPO allows no merge method."
    [ "$MERGE" = now ] || [ "$AUTO_MERGE_ALLOWED" = true ] || die "$REPO does not allow automerge."
    CMD=(gh pr merge "$PR_NUMBER" --repo "$REPO" "--$MERGE_METHOD" --match-head-commit "$HEAD_SHA")
    # The approval and label above can queue checks or leave GitHub recomputing
    # the merge state, so a plain merge fails on requirements that were met a
    # moment ago. `--auto` lets gh decide from the state after them: it merges at
    # once when nothing blocks, and otherwise waits for the requirements.
    [ "$AUTO_MERGE_ALLOWED" = true ] && CMD+=(--auto)
    if [ "$DRY" = yes ] && [ "$GH_API" = rest ]; then
        printf 'would merge over REST, or turn on automerge if GitHub blocks the merge and the repo allows it\n' >&2
        RESULT=would
    elif [ "$DRY" = yes ]; then
        run "${CMD[@]}"
        RESULT=would
    elif [ "$GH_API" = rest ]; then
        ERR_FILE="$(mktemp)"
        if RESULT="$(rest_merge "$REPO" "$PR_NUMBER" "$MERGE_METHOD" "$HEAD_SHA" "$AUTO_MERGE_ALLOWED" 2>"$ERR_FILE")"; then
            :
        else
            RESULT=failed ERROR="$(cat "$ERR_FILE")"
        fi
        rm -f "$ERR_FILE"
    else
        OK=yes
        ERROR="$("${CMD[@]}" 2>&1 >/dev/null)" || OK=no
        # gh trusts a merge state that can lag, and GitHub refuses automerge for
        # a PR that can already merge.
        if [ "$OK" = no ] && [ "$AUTO_MERGE_ALLOWED" = true ] && printf '%s' "$ERROR" | grep -qi 'clean status'; then
            unset 'CMD[${#CMD[@]}-1]'
            OK=yes
            ERROR="$("${CMD[@]}" 2>&1 >/dev/null)" || OK=no
        fi
        if [ "$OK" = yes ]; then
            ERROR=""
            RESULT="$(gh pr view "$PR_NUMBER" --repo "$REPO" --json state,autoMergeRequest \
                -q 'if .state == "MERGED" then "merged" elif .autoMergeRequest then "auto-enabled" else "merged" end')"
        else
            RESULT=failed
        fi
    fi
fi

emit RESULT "$RESULT"
[ "$RESULT" = failed ] && emit ERROR "$ERROR"
emit PR_URL "$PR_URL"
[ "$RESULT" != failed ]
