#!/usr/bin/env bash
# ready.sh — mark a draft PR ready for review, and show or request its reviewers.
#
# Usage:
#   ready.sh status <pr>
#   ready.sh ready <pr> --expected-head <sha>
#   ready.sh request <pr> <login|org/team>...
#
# <pr> is anything that pr-approve's pr-facts.sh takes.

# REPO and the other upper-case facts are set by eval'ing pr-facts.sh.
# shellcheck disable=SC2153
set -euo pipefail

SHARED="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../pr-approve/scripts" && pwd)"
# shellcheck source=../../pr-approve/scripts/lib.sh
. "$SHARED/lib.sh"

CMD="${1:-}" TARGET="${2:-}"
[ -n "$TARGET" ] || die "usage: ready.sh status|ready|request <pr> ..."
shift 2

FACTS="$("$SHARED/pr-facts.sh" "$TARGET")" || exit 1
eval "$FACTS"
[ "$PR_STATE" = OPEN ] || die "$PR_URL is not open."

# People and teams asked for a review, and people who already gave one, on one line.
reviewers() {
    local asked gave
    asked="$(gh api "repos/$REPO/pulls/$PR_NUMBER/requested_reviewers" \
        --jq '[.users[].login] + [.teams[] | "team " + .slug] | join(", ")')" || die "could not load the reviewers"
    gave="$(gh api "repos/$REPO/pulls/$PR_NUMBER/reviews?per_page=100" \
        --jq "[.[] | select(.user.type == \"User\" and .state != \"PENDING\") | .user.login] | unique | map(select(. != \"${AUTHOR}\")) | join(\", \")")" || die "could not load the reviews"
    printf 'Reviewers asked: %s\nAlready reviewed: %s\n' "${asked:-nobody}" "${gave:-nobody}"
}

status() {
    printf '%s %s\n' "$PR_URL" "$PR_TITLE"
    printf 'Author: %s (%s)   Draft: %s   Head: %s\n' "$AUTHOR" "$AUTHOR_CLASS" "$IS_DRAFT" "${HEAD_SHA:0:8}"
    printf 'CI: %s   Open review threads: %s\n' "$CI_STATE" "$UNRESOLVED"
    reviewers
}

ready() {
    local head="" try
    [ "${1:-}" = --expected-head ] && head="${2:-}"
    [ -n "$head" ] || die "ready needs --expected-head"
    case "$HEAD_SHA" in "$head"*) ;; *) die "PR head moved from $head to ${HEAD_SHA:0:8}; look at the new commits first." ;; esac
    if [ "$IS_DRAFT" != true ]; then
        echo "It is not a draft."
    elif [ "$GH_API" = rest ]; then
        gh api -X POST "repos/$REPO/pulls/$PR_NUMBER/ccr/ready_for_review" --silent
        echo "Marked ready."
    else
        gh pr ready "$PR_NUMBER" --repo "$REPO" >/dev/null
        echo "Marked ready."
    fi
    # GitHub tags the code owners a few seconds after the change.
    for try in 1 2 3 4 5; do
        case "$(reviewers)" in "Reviewers asked: nobody"*) [ "$try" = 5 ] || sleep "${READY_WAIT:-2}" ;; *) break ;; esac
    done
    reviewers
}

request() {
    local name args=()
    [ $# -gt 0 ] || die "who should review it?"
    for name in "$@"; do
        name="${name#@}"
        case "$name" in
            */*) args+=(-f "team_reviewers[]=${name#*/}") ;;
            *) args+=(-f "reviewers[]=$name") ;;
        esac
    done
    gh api -X POST "repos/$REPO/pulls/$PR_NUMBER/requested_reviewers" --silent "${args[@]}" || die "GitHub refused these reviewers"
    reviewers
}

case "$CMD" in
    status|ready|request) "$CMD" "$@" ;;
    *) die "usage: ready.sh status|ready|request <pr> ..." ;;
esac
