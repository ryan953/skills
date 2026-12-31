#!/usr/bin/env bash
# pr-facts.sh — everything pr-approve needs to ask its questions, in one
# read-only pass. Never approves, labels, or merges; apply.sh does that, and calls
# this first so it acts on fresh facts.
#
# Usage:
#   pr-facts.sh [<pr>] [--repo owner/name]
#
# <pr> is a number, #number, owner/name#number, URL, or branch. With none it uses
# the current branch's PR. A URL or owner/name#N (or a number plus --repo) is
# resolved without an extra API call, which matters because SKILL.md runs this
# before the first question is shown.
#
# Output: eval-safe KEY='value' lines (see the emit calls at the bottom).

# GraphQL and jq variables ($owner, $c) are meant for those tools, not the shell.
# shellcheck disable=SC2016

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
. "$HERE/lib.sh"
# shellcheck source=rest.sh
. "$HERE/rest.sh"

command -v gh >/dev/null 2>&1 || die "gh (GitHub CLI) not found on PATH"
command -v jq >/dev/null 2>&1 || die "jq not found on PATH"

REPO_ARG=""
TARGET=""
while [ $# -gt 0 ]; do
    case "$1" in
        --repo) REPO_ARG="$2"; shift 2 ;;
        -*) die "unknown flag: $1" ;;
        *) TARGET="$1"; shift ;;
    esac
done

PARSED="$(parse_target "$TARGET" "$REPO_ARG")"
if [ -z "$PARSED" ]; then
    if ! URL="$(gh pr view ${TARGET:+"${TARGET#\#}"} ${REPO_ARG:+--repo "$REPO_ARG"} --json url -q .url 2>&1)"; then
        graphql_blocked "$URL" || die "no PR found for '${TARGET:-current branch}': $URL"
        URL="$(rest_find_pr "$TARGET" "$REPO_ARG")" || die "no PR found for '${TARGET:-current branch}'"
    fi
    PARSED="$(parse_target "$URL")"
fi
read -r OWNER NAME NUMBER <<<"$PARSED"

# Checks come from a separate gh call; run it alongside the GraphQL query.
CHECKS_FILE="$(mktemp)"
GRAPHQL_ERR="$(mktemp)"
trap 'rm -f "$CHECKS_FILE" "$GRAPHQL_ERR"' EXIT
{ gh pr checks "$NUMBER" --repo "$OWNER/$NAME" --json name,bucket 2>/dev/null || printf '[]'; } \
    > "$CHECKS_FILE" &
CHECKS_PID=$!

QUERY='query($owner: String!, $name: String!, $number: Int!) {
  viewer { login }
  repository(owner: $owner, name: $name) {
    nameWithOwner autoMergeAllowed squashMergeAllowed mergeCommitAllowed rebaseMergeAllowed
    pullRequest(number: $number) {
      number title url state isDraft headRefName mergeStateStatus
      author { __typename login }
      labels(first: 50) { nodes { name } }
      autoMergeRequest { mergeMethod }
      latestOpinionatedReviews(first: 100) { nodes { author { __typename login } state } }
      headRefOid
      commits(last: 100) { nodes { commit { oid messageHeadline additions deletions changedFilesIfAvailable
        authors(first: 5) { nodes { user { login } } } } } }
      reviewThreads(first: 100) {
        nodes { isResolved isOutdated path line
          comments(first: 1) { nodes { author { login } body url } } }
      }
    }
  }
}'
GH_API=graphql
if ! RAW="$(gh api graphql -F owner="$OWNER" -F name="$NAME" -F number="$NUMBER" -f query="$QUERY" 2>"$GRAPHQL_ERR")"; then
    graphql_blocked "$RAW$(cat "$GRAPHQL_ERR")" || die "could not load $OWNER/$NAME#$NUMBER: $(cat "$GRAPHQL_ERR")"
    GH_API=rest
    RAW="$(rest_facts "$OWNER" "$NAME" "$NUMBER")" || die "could not load $OWNER/$NAME#$NUMBER"
fi
ME="$(printf '%s' "$RAW" | jq -r '.data.viewer.login')"
DATA="$(printf '%s' "$RAW" | jq '.data.repository')"
pr() { printf '%s' "$DATA" | jq -r ".pullRequest | $1"; }
repo() { printf '%s' "$DATA" | jq -r "$1"; }

REPO="$(repo .nameWithOwner)"
LOGIN="$(pr .author.login)"
STATE="$(pr .state)"
CLASS="$(classify_author "$ME" "$LOGIN" "$(pr .author.__typename)" "$(pr .headRefName)")"

# A dismissed approval reads as DISMISSED here, so it counts as not approved.
MY_APPROVAL="$(printf '%s' "$DATA" | jq -r --arg me "$ME" \
    '[.pullRequest.latestOpinionatedReviews.nodes[] | select(.author.login == $me and .state == "APPROVED")]
     | if length > 0 then "yes" else "no" end')"

# People only: a bot's approval is not a review.
reviewers_with() {
    printf '%s' "$DATA" | jq -r --arg s "$1" '[.pullRequest.latestOpinionatedReviews.nodes[]
        | select(.state == $s and .author != null and (.author.__typename // "User") != "Bot") | .author.login] | join(", ")'
}

# My fixup commits on someone else's PR mean my approval covers my own changes
# too, so the question has to say so before I answer it.
MY_COMMITS="$(printf '%s' "$DATA" | jq -r --arg me "$ME" \
    '[.pullRequest.commits.nodes[] | select(any(.commit.authors.nodes[]; .user.login == $me))] | length')"
MY_COMMIT_LIST="$(printf '%s' "$DATA" | jq -r --arg me "$ME" \
    '.pullRequest.commits.nodes[] | select(any(.commit.authors.nodes[]; .user.login == $me))
     | "\(.commit.oid[0:8]) \(.commit.messageHeadline) (+\(.commit.additions)/-\(.commit.deletions), \(.commit.changedFilesIfAvailable // "?") files)"')"

# Only sentry has the getsentry dispatch workflow behind this label.
TEST_LABEL="Trigger: getsentry tests"
IS_SENTRY=no
[ "$REPO" = getsentry/sentry ] && IS_SENTRY=yes
HAS_TEST_LABEL="$(pr '.labels.nodes | map(.name) | if index("'"$TEST_LABEL"'") then "yes" else "no" end')"
LABEL_WILL_QUEUE=no
[ "$CLASS" = bot ] && [ "$IS_SENTRY" = yes ] && [ "$HAS_TEST_LABEL" = no ] && LABEL_WILL_QUEUE=yes

# First allowed method in squash > merge > rebase order; sentry is squash-only.
MERGE_METHOD="$(repo 'if .squashMergeAllowed then "squash" elif .mergeCommitAllowed then "merge" elif .rebaseMergeAllowed then "rebase" else "" end')"
AUTO_MERGE_ALLOWED="$(repo .autoMergeAllowed)"
AUTO_MERGE_ON="$(pr 'if .autoMergeRequest then "yes" else "no" end')"
MERGE_STATE="$(pr .mergeStateStatus)"

wait "$CHECKS_PID" || true
if [ "$GH_API" = rest ]; then
    rest_checks "$REPO" "$(pr .headRefOid)" > "$CHECKS_FILE" || die "could not load the checks of $REPO#$NUMBER"
fi
RAW_CHECKS="$(cat "$CHECKS_FILE")"
CHECKS="$(requeue_dispatch "$RAW_CHECKS" "$LABEL_WILL_QUEUE")"
LABEL_NOTE="$LABEL_WILL_QUEUE"
[ "$CHECKS" = "$(printf '%s' "$RAW_CHECKS" | jq -c .)" ] || LABEL_NOTE=rerun
count() { printf '%s' "$CHECKS" | jq "map(select(.bucket == \"$1\")) | length"; }
CI_PASS="$(count pass)"
CI_FAIL="$(count fail)"
CI_PENDING="$(count pending)"
CI_SKIPPING="$(count skipping)"
CI_CANCEL="$(count cancel)"
CI_FAILING="$(printf '%s' "$CHECKS" | jq -r 'map(select(.bucket == "fail" or .bucket == "cancel") | .name) | join(", ")')"
CI_STATE="$(ci_state "$(printf '%s' "$CHECKS" | jq length)" "$CI_FAIL" "$CI_CANCEL" "$CI_PENDING")"

# Outdated threads stay in the list: an unresolved comment on a line that has
# since moved may still be unanswered.
THREADS="$(pr '.reviewThreads.nodes | map(select(.isResolved | not)) | .[]
    | .comments.nodes[0] as $c
    | "- \(.path):\(.line // "?") @\($c.author.login // "ghost")\(if .isOutdated then " (outdated)" else "" end): \($c.body | gsub("\\s+"; " ") | .[0:120]) \($c.url)"')"
UNRESOLVED="$(pr '.reviewThreads.nodes | map(select(.isResolved | not)) | length')"

MERGE_CHOICE="$(merge_choice "$CI_STATE" "$MERGE_STATE" "$AUTO_MERGE_ALLOWED" "$LABEL_WILL_QUEUE")"
RECOMMEND="$(recommend "$UNRESOLVED" "$CI_STATE" "$MERGE_STATE" "$AUTO_MERGE_ALLOWED" "$LABEL_WILL_QUEUE")"

emit GH_API             "$GH_API"
emit REPO               "$REPO"
emit PR_NUMBER          "$NUMBER"
emit PR_TITLE           "$(pr .title)"
emit PR_URL             "$(pr .url)"
emit PR_STATE           "$STATE"
emit IS_DRAFT           "$(pr .isDraft)"
# GraphQL drops the `[bot]` suffix GitHub shows for App authors; put it back so
# the PR line in the transcript says plainly that a bot wrote it.
AUTHOR="$LOGIN"
if [ "$(pr .author.__typename)" = Bot ] && [ "${LOGIN%\[bot\]}" = "$LOGIN" ]; then AUTHOR="${LOGIN}[bot]"; fi
emit AUTHOR             "$AUTHOR"
emit AUTHOR_CLASS       "$CLASS"
emit MY_APPROVAL        "$MY_APPROVAL"
emit MY_COMMITS         "$MY_COMMITS"
emit MY_COMMIT_LIST     "$MY_COMMIT_LIST"
emit APPROVED_BY        "$(reviewers_with APPROVED)"
emit CHANGES_BY         "$(reviewers_with CHANGES_REQUESTED)"
emit HEAD_SHA           "$(pr .headRefOid)"
emit NEXT               "$(next_step "$STATE" "$CLASS" "$MY_APPROVAL" "$AUTO_MERGE_ON")"
emit STOP_REASON        "$(stop_reason "$STATE" "$CLASS" "$MY_APPROVAL")"
emit ASK_COMMENT        "$([ "$MY_APPROVAL" = no ] && printf yes || printf no)"
emit ASK_MERGE          "$(ask_merge "$CLASS" "$AUTO_MERGE_ON")"
emit IS_SENTRY          "$IS_SENTRY"
emit TEST_LABEL         "$TEST_LABEL"
emit HAS_TEST_LABEL     "$HAS_TEST_LABEL"
emit LABEL_WILL_QUEUE   "$LABEL_WILL_QUEUE"
emit MERGE_STATE        "$MERGE_STATE"
emit MERGE_METHOD       "$MERGE_METHOD"
emit AUTO_MERGE_ALLOWED "$AUTO_MERGE_ALLOWED"
emit AUTO_MERGE_ON      "$AUTO_MERGE_ON"
emit CI_FAILING         "$CI_FAILING"
emit CI_STATE           "$CI_STATE"
emit UNRESOLVED         "$UNRESOLVED"
emit RECOMMEND          "$RECOMMEND"
emit MERGE_OPTIONS      "$(merge_options "$RECOMMEND" "$MERGE_CHOICE")"
emit SUMMARY            "$(summary "$CI_STATE" "$CI_PASS" "$CI_FAIL" "$CI_PENDING" "$CI_SKIPPING" \
                            "$CI_FAILING" "$UNRESOLVED" "$THREADS" "$LABEL_NOTE")"
