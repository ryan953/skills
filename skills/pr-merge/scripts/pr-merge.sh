#!/usr/bin/env bash
# pr-merge.sh — show if a PR can merge, merge it or turn on automerge, or wait for CI.
#
# Usage:
#   pr-merge.sh status <pr>
#   pr-merge.sh merge <pr> --expected-head <sha> [--despite-ci] [--dry-run]
#   pr-merge.sh wait <pr>
#
# <pr> is anything that pr-approve's pr-facts.sh takes.

# REPO and the other upper-case facts are set by eval'ing pr-facts.sh.
# shellcheck disable=SC2034,SC2153
set -euo pipefail

SHARED="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../pr-approve/scripts" && pwd)"
# shellcheck source=../../pr-approve/scripts/lib.sh
. "$SHARED/lib.sh"
# shellcheck source=../../pr-approve/scripts/rest.sh
. "$SHARED/rest.sh"
# shellcheck source=../../pr-approve/scripts/merge.sh
. "$SHARED/merge.sh"

CMD="${1:-}" TARGET="${2:-}"
[ -n "$TARGET" ] || die "usage: pr-merge.sh status|merge|wait <pr> ..."
shift 2

load() {
    local facts
    facts="$("$SHARED/pr-facts.sh" "$TARGET")" || exit 1
    eval "$facts"
}

# Why no merge is possible here, whatever I answer. Empty when one is.
stopper() {
    if [ "$PR_STATE" != OPEN ]; then echo "it is not open"
    elif [ "$IS_DRAFT" = true ] && [ "$AUTHOR_CLASS" != mine ]; then echo "it is a draft of $AUTHOR"
    elif [ "$MERGE_STATE" = DIRTY ]; then echo "it has merge conflicts"
    elif [ -z "$MERGE_METHOD" ]; then echo "$REPO allows no merge method"
    else
        case "$REPO" in
            # These deploy from the merge, so GitHub must decide when a PR is ready.
            getsentry/sentry|getsentry/getsentry) [ "$AUTO_MERGE_ALLOWED" = true ] || echo "$REPO merges only through automerge, which is off" ;;
        esac
    fi
}

# True when GitHub itself holds the merge, so that automerge waits for CI.
github_waits() {
    [ "$AUTO_MERGE_ALLOWED" = true ] && { [ "$MERGE_STATE" = BLOCKED ] || [ "$MERGE_STATE" = BEHIND ]; }
}

status() {
    local stop
    load
    printf '%s %s\n' "$PR_URL" "$PR_TITLE"
    printf 'Author: %s (%s)   Draft: %s   Head: %s   Merge state: %s\n' "$AUTHOR" "$AUTHOR_CLASS" "$IS_DRAFT" "${HEAD_SHA:0:8}" "$MERGE_STATE"
    printf 'CI: %s   Approved by: %s   Automerge: %s\n' "$CI_STATE" "${APPROVED_BY:-nobody}" \
        "$(if [ "$AUTO_MERGE_ON" = yes ]; then echo on; elif [ "$AUTO_MERGE_ALLOWED" = true ]; then echo off; else echo 'not allowed in this repo'; fi)"
    stop="$(stopper)"
    if [ -n "$stop" ]; then printf 'STOP: %s\n' "$stop"; return; fi
    [ "$CI_STATE" != failing ] || printf 'ASK: CI fails (%s)\n' "$CI_FAILING"
    [ "$UNRESOLVED" -eq 0 ] || printf 'ASK: %s open review threads\n' "$UNRESOLVED"
    [ -z "$CHANGES_BY" ] || printf 'ASK: changes requested by %s\n' "$CHANGES_BY"
    [ -n "$APPROVED_BY" ] || printf 'ASK: nobody approved it\n'
}

merge() {
    local head="" despite=no stop
    DRY=no
    while [ $# -gt 0 ]; do
        case "$1" in
            --expected-head) head="${2:-}"; shift 2 ;;
            --despite-ci) despite=yes; shift ;;
            --dry-run) DRY=yes; shift ;;
            *) die "unknown flag: $1" ;;
        esac
    done
    [ -n "$head" ] || die "merge needs --expected-head"
    load
    case "$HEAD_SHA" in "$head"*) ;; *) die "PR head moved from $head to ${HEAD_SHA:0:8}; look at the new commits first." ;; esac
    stop="$(stopper)"
    [ -z "$stop" ] || die "not merged: $stop"
    if [ "$despite" = no ] && ! github_waits; then
        case "$CI_STATE" in failing|pending) die "not merged: CI is $CI_STATE, and GitHub would not wait for it" ;; esac
    fi
    if [ "$IS_DRAFT" = true ]; then
        if [ "$GH_API" = rest ]; then
            run gh api -X POST "repos/$REPO/pulls/$PR_NUMBER/ccr/ready_for_review" --silent
        else
            run gh pr ready "$PR_NUMBER" --repo "$REPO"
        fi
    fi
    merge_pr "$(if [ "$AUTO_MERGE_ALLOWED" = true ]; then echo auto; else echo now; fi)"
    printf '%s: %s\n' "$RESULT" "$PR_URL"
    [ "$RESULT" != failed ] || die "$ERROR"
}

# Ends when no check is pending. A new commit also ends it, because nobody has seen that code.
wait_ci() {
    local head="" tries=0
    while :; do
        load
        [ -n "$head" ] || head="$HEAD_SHA"
        [ "$HEAD_SHA" = "$head" ] || die "PR head moved from ${head:0:8} to ${HEAD_SHA:0:8}"
        [ "$PR_STATE" = OPEN ] || die "$PR_URL is not open."
        [ "$CI_STATE" = pending ] || break
        tries=$((tries + 1))
        [ "$tries" -lt 120 ] || die "CI is still pending after an hour"
        sleep "${MERGE_WAIT:-30}"
    done
    printf 'CI: %s   Head: %s   %s\n' "$CI_STATE" "${HEAD_SHA:0:8}" "$PR_URL"
    [ "$CI_STATE" != failing ] || printf 'Failing: %s\n' "$CI_FAILING"
}

case "$CMD" in
    status) status ;;
    merge) merge "$@" ;;
    wait) wait_ci ;;
    *) die "usage: pr-merge.sh status|merge|wait <pr> ..." ;;
esac
