#!/usr/bin/env bash
# ci.sh — show why a PR's CI is not green, run failed jobs again, or add a label.
#
# Usage:
#   ci.sh status <pr>
#   ci.sh rerun <pr>
#   ci.sh label <pr> <label> --expected-head <sha>
#
# <pr> is anything that pr-approve's pr-facts.sh takes. Everything here is REST, so it
# works the same where GraphQL is blocked.

# REPO and the other upper-case facts are set by eval'ing pr-facts.sh.
# shellcheck disable=SC2153
set -euo pipefail

SHARED="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../pr-approve/scripts" && pwd)"
# shellcheck source=../../pr-approve/scripts/lib.sh
. "$SHARED/lib.sh"
# shellcheck source=../../pr-approve/scripts/rest.sh
. "$SHARED/rest.sh"

# A third try of the same code rarely helps, and it hides a real failure.
MAX_ATTEMPTS=3
DISPATCH="getsentry dispatch"

CMD="${1:-}" TARGET="${2:-}"
[ -n "$TARGET" ] || die "usage: ci.sh status|rerun|label <pr> ..."
shift 2

FACTS="$("$SHARED/pr-facts.sh" "$TARGET")" || exit 1
eval "$FACTS"
[ "$PR_STATE" = OPEN ] || die "$PR_URL is not open."

# The newest run of each workflow and event; older ones were replaced.
latest_runs() {
    rest_list "repos/$REPO/actions/runs?head_sha=$HEAD_SHA" \
        '.workflow_runs | map({id, workflow_id, name, event, status, conclusion, attempt: .run_attempt, url: .html_url})' \
        | jq -c 'group_by([.workflow_id, .event]) | map(max_by(.id))'
}

BAD='select(.conclusion == "failure" or .conclusion == "timed_out" or .conclusion == "cancelled" or .conclusion == "startup_failure")'

# Without the label, the dispatch job fails again however often it runs.
label_missing() {
    [ "$IS_SENTRY" = yes ] && [ "$HAS_TEST_LABEL" = no ] \
        && printf '%s' "$1" | jq -e --arg n "$DISPATCH" 'any(.name == $n and (.bucket == "fail" or .bucket == "cancel"))' >/dev/null
}

status() {
    local checks runs run id jobs
    checks="$(rest_checks "$REPO" "$HEAD_SHA")" || die "could not load the checks of $PR_URL"
    runs="$(latest_runs)" || die "could not load the workflow runs of $PR_URL"
    printf '%s %s\n' "$PR_URL" "$PR_TITLE"
    printf 'Author: %s (%s)   Draft: %s   Head: %s   Merge state: %s\n' "$AUTHOR" "$AUTHOR_CLASS" "$IS_DRAFT" "${HEAD_SHA:0:8}" "$MERGE_STATE"
    printf '%s' "$checks" | jq -r 'def n(b): map(select(.bucket == b)) | length;
        "Checks: \(n("pass")) pass, \(n("fail")) fail, \(n("cancel")) cancelled, \(n("pending")) pending, \(n("skipping")) skipped"'
    printf '%s' "$checks" | jq -r 'map(select(.bucket == "pending") | .name) | if length > 0 then "Pending: " + join(", ") else empty end'
    if label_missing "$checks"; then printf 'MISSING LABEL: %s\n' "$TEST_LABEL"; fi

    printf '%s' "$runs" | jq -r '.[] | select(.conclusion == "action_required") | "NEEDS APPROVAL: \(.name) \(.url)"'
    local named='[]'
    while IFS= read -r run; do
        [ -n "$run" ] || continue
        id="$(printf '%s' "$run" | jq -r .id)"
        jobs="$(rest_list "repos/$REPO/actions/runs/$id/jobs?filter=latest" ".jobs | map($BAD | {id, name, conclusion})")" || die "could not load the jobs of run $id"
        printf '%s' "$run" | jq -r '"Failed run: \(.name) (attempt \(.attempt)) \(.url)"'
        printf '%s' "$jobs" | jq -r '.[] | "  job \(.id): \(.name) (\(.conclusion))"'
        named="$(printf '%s\n%s' "$named" "$jobs" | jq -cs '.[0] + (.[1] | map(.name))')"
    done <<<"$(printf '%s' "$runs" | jq -c ".[] | $BAD")"
    # Checks from other services have no job here, and only their own site can run them again.
    printf '%s\n%s' "$checks" "$named" | jq -rs '.[1] as $named | .[0][]
        | select((.bucket == "fail" or .bucket == "cancel") and (.name as $n | $named | index([$n]) | not))
        | "Failed outside GitHub Actions: \(.name)"'
}

rerun() {
    local checks run id name attempt path missing=no count=0
    checks="$(rest_checks "$REPO" "$HEAD_SHA")" || die "could not load the checks of $PR_URL"
    label_missing "$checks" && missing=yes
    while IFS= read -r run; do
        [ -n "$run" ] || continue
        id="$(printf '%s' "$run" | jq -r .id)"
        name="$(printf '%s' "$run" | jq -r .name)"
        attempt="$(printf '%s' "$run" | jq -r .attempt)"
        if [ "$missing" = yes ] && [ "$name" = "getsentry dispatcher" ]; then
            printf 'skipped: %s needs the label "%s"\n' "$name" "$TEST_LABEL"; continue
        fi
        if [ "$attempt" -ge "$MAX_ATTEMPTS" ]; then
            printf 'skipped: %s already ran %s times\n' "$name" "$attempt"; continue
        fi
        path=rerun-failed-jobs
        # This run never got as far as having jobs.
        [ "$(printf '%s' "$run" | jq -r .conclusion)" = startup_failure ] && path=rerun
        gh api -X POST "repos/$REPO/actions/runs/$id/$path" --silent || die "could not run $name again"
        printf 'started again: %s\n' "$name"
        count=$((count + 1))
    done <<<"$(latest_runs | jq -c ".[] | $BAD")"
    [ "$count" -gt 0 ] || printf 'nothing started\n'
}

label() {
    local name="$1" head=""
    shift
    [ "${1:-}" = --expected-head ] && head="${2:-}"
    [ -n "$head" ] || die "label needs --expected-head"
    case "$HEAD_SHA" in "$head"*) ;; *) die "PR head moved from $head to ${HEAD_SHA:0:8}; look at the new commits first." ;; esac
    # Adding a label that the repo does not have would create it.
    gh api "repos/$REPO/labels/$(jq -rn --arg n "$name" '$n | @uri')" --silent 2>/dev/null || die "$REPO has no label '$name'"
    gh api -X POST "repos/$REPO/issues/$PR_NUMBER/labels" --silent -f "labels[]=$name" || die "could not add '$name'"
    printf 'added: %s\n' "$name"
}

case "$CMD" in
    status|rerun) "$CMD" ;;
    label) [ -n "${1:-}" ] || die "which label?"; label "$@" ;;
    *) die "usage: ci.sh status|rerun|label <pr> ..." ;;
esac
