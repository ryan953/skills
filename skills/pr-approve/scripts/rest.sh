#!/usr/bin/env bash
# rest.sh — GitHub over REST, for machines that refuse GraphQL. Sourced, never run.
#
# Claude's cloud sessions sign gh in as me but answer GraphQL, and every `gh pr`
# command, with a 403. They serve the few things REST lacks (review threads, ready
# for review, automerge) at repos/{owner}/{repo}/pulls/{n}/ccr/, used below.
# Needs lib.sh.

# graphql_blocked <gh output> -> exit status
graphql_blocked() { grep -qi 'GraphQL is not available' <<<"$1"; }

# rest_list <path> [jq filter to the array] -> one JSON array of every page.
# Pages by number: in these sessions `--paginate` can stop after the first page.
rest_list() {
    local path="$1" filter="${2:-.}" page=1 sep='?' batch all='[]'
    case "$path" in *\?*) sep='&' ;; esac
    while :; do
        batch="$(gh api "$path${sep}per_page=100&page=$page" --jq "$filter")" || return 1
        all="$(printf '%s\n%s' "$all" "$batch" | jq -cs '.[0] + .[1]')" || return 1
        [ "$(printf '%s' "$batch" | jq length)" -eq 100 ] || break
        page=$((page + 1))
    done
    printf '%s' "$all"
}

# rest_find_pr <target> [repo] -> PR URL. For a bare number, a branch, or nothing.
rest_find_pr() {
    local target="${1#\#}" repo="${2:-}" remote
    if [ -z "$repo" ]; then
        remote="$(git remote get-url origin 2>/dev/null)" || return 1
        repo="$(printf '%s' "$remote" | sed -nE 's#.*[/:]([^/:]+/[^/]+)$#\1#p')"
        repo="${repo%.git}"
    fi
    [ -n "$target" ] || target="$(git symbolic-ref --short HEAD 2>/dev/null)" || return 1
    case "$target" in
        *[!0-9]*) gh api -X GET "repos/$repo/pulls" -f state=all -f "head=${repo%%/*}:$target" --jq '.[0].html_url // empty' | grep . ;;
        *) gh api "repos/$repo/pulls/$target" --jq .html_url ;;
    esac
}

# rest_checks <repo> <head_sha> -> [{name, bucket}], like `gh pr checks`.
#
# A rerun by a new event leaves the old result behind, so only the newest check of
# each name in the same workflow and event counts.
rest_checks() {
    local runs flows statuses
    runs="$(rest_list "repos/$1/commits/$2/check-runs" '.check_runs | map({name, status, conclusion, started_at, id, suite: .check_suite.id, app: .app.slug})')" || return 1
    flows="$(rest_list "repos/$1/actions/runs?head_sha=$2" '.workflow_runs | map({suite: .check_suite_id, flow: "\(.name)/\(.event)"})')" || return 1
    statuses="$(rest_list "repos/$1/commits/$2/status" '.statuses | map({context, state})')" || return 1
    printf '%s\n%s\n%s' "$runs" "$flows" "$statuses" | jq -cs '
        (.[1] | map({key: (.suite | tostring), value: .flow}) | from_entries) as $flow
        | (.[0] | group_by([.name, ($flow[.suite | tostring] // .app)]) | map(max_by([.started_at // "", .id])) | map({name,
            bucket: (if .status != "completed" then "pending"
                elif .conclusion == "success" then "pass"
                elif .conclusion == "skipped" or .conclusion == "neutral" then "skipping"
                elif .conclusion == "cancelled" then "cancel"
                elif .conclusion == "stale" then "pending"
                else "fail" end)}))
        + (.[2] | map({name: .context, bucket: (if .state == "success" then "pass" elif .state == "pending" then "pending" else "fail" end)}))'
}

# rest_commits <repo> <number> <me: {login, name}> -> commit nodes.
#
# REST names only the main author, so my co-author trailers are matched by login or
# name. Sizes take one more call each, so only my commits get them.
rest_commits() {
    local commits sha stats
    commits="$(rest_list "repos/$1/pulls/$2/commits")" || return 1
    commits="$(printf '%s\n%s' "$commits" "$3" | jq -cs '.[1] as $me | .[0] | map(
        (.commit.message | [scan("(?im)^co-authored-by:[^\\n]*")] | join("\n") | ascii_downcase) as $co
        | ([$me.login, $me.name] | map(select(. != null and . != "") | ascii_downcase)) as $names
        | {oid: .sha, messageHeadline: (.commit.message | split("\n")[0]), additions: 0, deletions: 0,
           mine: (.author.login == $me.login or any($names[]; . as $n | $co | contains($n)))})')" || return 1
    for sha in $(printf '%s' "$commits" | jq -r '.[] | select(.mine) | .oid'); do
        stats="$(gh api "repos/$1/commits/$sha" --jq '{additions: .stats.additions, deletions: .stats.deletions, changedFilesIfAvailable: (.files | length)}')" || return 1
        commits="$(printf '%s\n%s' "$commits" "$stats" | jq -cs --arg sha "$sha" '.[1] as $s | .[0] | map(if .oid == $sha then . + $s else . end)')"
    done
    printf '%s' "$commits" | jq -c --argjson me "$3" 'map({commit: (. + {authors: {nodes: (if .mine then [{user: {login: $me.login}}] else [] end)}})})'
}

# rest_threads <repo> <number> -> unresolved thread nodes, each with its first comment
rest_threads() {
    local threads id comment out='[]'
    threads="$(gh api "repos/$1/pulls/$2/ccr/review_threads")" || return 1
    threads="$(printf '%s' "$threads" | jq -c 'map(select(.resolved | not))')" || return 1
    for id in $(printf '%s' "$threads" | jq -r '.[] | .comment_ids[0] // empty'); do
        comment="$(gh api "repos/$1/pulls/comments/$id" --jq '{author: {login: (.user.login // "ghost")}, body, url: .html_url}')" || return 1
        out="$(printf '%s\n%s' "$out" "$comment" | jq -cs --arg id "$id" '.[0] + [{key: $id, value: .[1]}]')"
    done
    printf '%s\n%s' "$threads" "$out" | jq -cs '(.[1] | from_entries) as $c | .[0] | map({isResolved: false, isOutdated: .outdated, path, line,
        comments: {nodes: [$c[.comment_ids[0] | tostring] // {body: "", url: "", author: null}]}})'
}

# rest_facts <owner> <name> <number> -> the shape of the GraphQL answer in pr-facts.sh
rest_facts() {
    local repo="$1/$2" number="$3" me repo_json pull reviews commits threads
    me="$(gh api user --jq '{login, name}')" || return 1
    repo_json="$(gh api "repos/$repo" --jq '{full_name, allow_auto_merge, allow_squash_merge, allow_merge_commit, allow_rebase_merge}')" || return 1
    pull="$(gh api "repos/$repo/pulls/$number")" || return 1
    reviews="$(rest_list "repos/$repo/pulls/$number/reviews" 'map({login: .user.login, type: .user.type, state})')" || return 1
    commits="$(rest_commits "$repo" "$number" "$me")" || return 1
    threads="$(rest_threads "$repo" "$number")" || return 1
    printf '%s\n' "$me" "$repo_json" "$pull" "$reviews" "$commits" "$threads" | jq -cs '
        . as [$me, $repo, $pull, $reviews, $commits, $threads]
        | {data: {viewer: {login: $me.login}, repository: {
            nameWithOwner: $repo.full_name,
            autoMergeAllowed: ($repo.allow_auto_merge // false),
            squashMergeAllowed: ($repo.allow_squash_merge // false),
            mergeCommitAllowed: ($repo.allow_merge_commit // false),
            rebaseMergeAllowed: ($repo.allow_rebase_merge // false),
            pullRequest: {
                number: $pull.number, title: $pull.title, url: $pull.html_url,
                state: (if $pull.merged then "MERGED" else ($pull.state | ascii_upcase) end),
                isDraft: $pull.draft, headRefName: $pull.head.ref, headRefOid: $pull.head.sha,
                mergeStateStatus: ($pull.mergeable_state // "unknown" | ascii_upcase),
                author: {__typename: ($pull.user.type // "User"), login: ($pull.user.login // "ghost" | rtrimstr("[bot]"))},
                labels: {nodes: ($pull.labels | map({name}))},
                autoMergeRequest: $pull.auto_merge,
                latestOpinionatedReviews: {nodes: ($reviews
                    | map(select(.state == "APPROVED" or .state == "CHANGES_REQUESTED" or .state == "DISMISSED"))
                    | group_by(.login) | map({author: {__typename: (.[-1].type // "User"), login: .[-1].login}, state: .[-1].state}))},
                commits: {nodes: $commits},
                reviewThreads: {nodes: $threads}
            }}}}'
}

# merge_action <mergeable_state> <auto_allowed> -> merge | auto | blocked
#
# REST merges for an admin even when a rule blocks the PR, which `gh pr merge`
# refuses to do without --admin. So merge only in the states where gh would.
merge_action() {
    case "$1" in
        clean|unstable|has_hooks) printf 'merge' ;;
        *) if [ "$2" = true ]; then printf 'auto'; else printf 'blocked'; fi ;;
    esac
}

# rest_merge <repo> <number> <method> <head_sha> <auto_allowed>
#   -> merged | auto-enabled on stdout; the reason on stderr when it fails
rest_merge() {
    local pull state='' head='' try
    # GitHub works the state out again after an approval and says "unknown" meanwhile.
    for try in 1 2 3 4 5; do
        pull="$(gh api "repos/$1/pulls/$2" --jq '"\(.mergeable_state) \(.head.sha)"')" || return 1
        read -r state head <<<"$pull"
        [ "$state" = unknown ] || break
        [ "$try" = 5 ] || sleep "${REST_WAIT:-2}"
    done
    [ "$head" = "$4" ] || { echo "PR head moved to ${head:0:8}" >&2; return 1; }
    case "$(merge_action "$state" "$5")" in
        merge)
            gh api -X PUT "repos/$1/pulls/$2/merge" -f "merge_method=$3" -f "sha=$4" >/dev/null || return 1
            printf 'merged' ;;
        auto)
            gh api -X PUT "repos/$1/pulls/$2/ccr/auto_merge" -f "merge_method=$3" >/dev/null || return 1
            printf 'auto-enabled' ;;
        *) echo "GitHub does not allow merging this PR now (state: $state)" >&2; return 1 ;;
    esac
}
