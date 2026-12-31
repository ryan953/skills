#!/usr/bin/env bash
# rest.test.sh — pr-facts.sh and apply.sh against a fake gh, with GraphQL blocked
# and allowed. No network. Run: bash skills/pr-approve/scripts/rest.test.sh
# shellcheck disable=SC2016
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DIR="$(mktemp -d)"
trap 'rm -rf "$DIR"' EXIT
PASS=0 FAIL=0
check() {
    if [ "$2" = "$3" ]; then PASS=$((PASS + 1)); else
        FAIL=$((FAIL + 1)); printf 'FAIL %s\n  want: %s\n  got:  %s\n' "$1" "$2" "$3"; fi
}
has() { case "$3" in *"$2"*) check "$1" y y ;; *) check "$1" "...$2..." "$3" ;; esac; }
hasnt() { case "$3" in *"$2"*) check "$1" "no $2" "$3" ;; *) check "$1" y y ;; esac; }

mkdir "$DIR/bin"
cat > "$DIR/bin/gh" <<'GH'
#!/usr/bin/env bash
# Logs each call, answers from the state in $FAKE, and applies --jq like gh.
set -o pipefail
printf '%s\n' "$*" >> "$FAKE/log"
state="$(cat "$FAKE/state")"
blocked() { echo '{"message":"GitHub GraphQL is not available from Claude Code sessions"}'; echo 'gh: GitHub GraphQL is not available from Claude Code sessions (HTTP 403)' >&2; exit 1; }
[ "$1" = pr ] && [ -f "$FAKE/blocked" ] && blocked
if [ "$1" = pr ]; then
    [ "$2" = checks ] && echo '[]'
    [ "$2" = view ] && echo merged
    exit 0
fi
jq=. path=""
shift
while [ $# -gt 0 ]; do
    case "$1" in
        --jq) jq="$2"; shift ;;
        -X|-f|-F) shift ;;
        -*) ;;
        *) [ -n "$path" ] || path="$1" ;;
    esac
    shift
done
case "$path" in
    graphql) [ -f "$FAKE/blocked" ] && blocked; cat "$FAKE/graphql" ;;
    user) echo '{"login":"me","name":"My Name"}' ;;
    repos/getsentry/sentry) echo '{"full_name":"getsentry/sentry","allow_auto_merge":true,"allow_squash_merge":true}' ;;
    */ccr/review_threads) echo '[{"resolved":true,"outdated":false,"path":"a","line":1,"comment_ids":[1]},{"resolved":false,"outdated":false,"path":"b.ts","line":7,"comment_ids":[2]}]' ;;
    */pulls/comments/2) echo '{"user":{"login":"ann"},"body":"why?","html_url":"https://x/2"}' ;;
    */check-runs*) echo '{"check_runs":[
        {"id":1,"name":"jest","status":"completed","conclusion":"failure","started_at":"1","check_suite":{"id":10},"app":{"slug":"github-actions"}},
        {"id":2,"name":"jest","status":"completed","conclusion":"success","started_at":"2","check_suite":{"id":11},"app":{"slug":"github-actions"}},
        {"id":3,"name":"jest","status":"completed","conclusion":"timed_out","started_at":"1","check_suite":{"id":12},"app":{"slug":"github-actions"}},
        {"id":4,"name":"docs","status":"completed","conclusion":"skipped","started_at":"1","check_suite":{"id":13},"app":{"slug":"other"}},
        {"id":5,"name":"slow","status":"in_progress","conclusion":null,"started_at":"1","check_suite":{"id":13},"app":{"slug":"other"}}]}' ;;
    */actions/runs*) echo '{"workflow_runs":[{"check_suite_id":10,"name":"ci","event":"push"},{"check_suite_id":11,"name":"ci","event":"push"},{"check_suite_id":12,"name":"nightly","event":"push"}]}' ;;
    */commits/*/status*) echo '{"statuses":[{"context":"cov","state":"error"}]}' ;;
    */pulls/5/reviews*) echo '[{"user":{"login":"me"},"state":"APPROVED"},{"user":{"login":"me"},"state":"DISMISSED"},{"user":{"login":"me"},"state":"COMMENTED"}]' ;;
    */pulls/5/commits*) echo '[{"sha":"aaaaaaaaaa","author":{"login":"junior[bot]"},"commit":{"message":"one"}},{"sha":"bbbbbbbbbb","author":{"login":"junior[bot]"},"commit":{"message":"two\n\nCo-authored-by: My Name <me@work.test>"}}]' ;;
    */commits/bbbbbbbbbb) echo '{"stats":{"additions":3,"deletions":1},"files":[1,2]}' ;;
    */pulls/5) echo '{"number":5,"title":"T","html_url":"https://github.com/getsentry/sentry/pull/5","state":"open","merged":false,"draft":true,"mergeable_state":"'"$state"'","auto_merge":null,"labels":[],"user":{"login":"sentry-junior[bot]","type":"Bot"},"head":{"ref":"x","sha":"headsha1234"}}' ;;
    *) echo '{}' ;;
esac | jq -r "$jq"
GH
chmod +x "$DIR/bin/gh"
export PATH="$DIR/bin:$PATH" FAKE="$DIR" REST_WAIT=0
reset() { : > "$DIR/log"; printf '%s' "$1" > "$DIR/state"; }
PR=https://github.com/getsentry/sentry/pull/5

# --- GraphQL blocked: facts
touch "$DIR/blocked"
reset clean
FACTS="$("$HERE/pr-facts.sh" "$PR")"
has "says which API it used" "GH_API='rest'" "$FACTS"
has "keeps the bot suffix" "AUTHOR='sentry-junior[bot]'" "$FACTS"
has "a dismissed approval does not count" "MY_APPROVAL='no'" "$FACTS"
has "a co-author trailer makes the commit mine" "MY_COMMIT_LIST='bbbbbbbb two (+3/-1, 2 files)'" "$FACTS"
has "a rerun replaces its old result, another workflow's failure stays" "CI: failing (1 pass, 2 fail, 1 pending, 1 skipping)" "$FACTS"
has "shows only unresolved threads" 'Unresolved review threads: 1
- b.ts:7 @ann: why? https://x/2' "$FACTS"

# --- GraphQL blocked: actions
reset clean
OUT="$(printf "it's good\n" | "$HERE/apply.sh" "$PR" --merge now --expected-head headsha1 --body-file - 2>&1)"
LOG="$(cat "$DIR/log")"
has "approves the commit I saw" "pulls/5/reviews --silent -f event=APPROVE -f commit_id=headsha1234 -F body=@" "$LOG"
has "marks a draft ready" "pulls/5/ccr/ready_for_review" "$LOG"
has "adds the label" "issues/5/labels --silent -f labels[]=Trigger: getsentry tests" "$LOG"
has "merges the commit I saw" "pulls/5/merge -f merge_method=squash -f sha=headsha1234" "$LOG"
has "reports the merge" "RESULT='merged'" "$OUT"

reset blocked
OUT="$("$HERE/apply.sh" "$PR" --merge now --expected-head headsha1 2>&1)"
LOG="$(cat "$DIR/log")"
hasnt "never merges a PR that GitHub blocks" "pulls/5/merge" "$LOG"
has "turns on automerge instead" "pulls/5/ccr/auto_merge -f merge_method=squash" "$LOG"
has "reports automerge" "RESULT='auto-enabled'" "$OUT"

reset clean
"$HERE/apply.sh" "$PR" --merge now --expected-head headsha1 --dry-run >/dev/null 2>&1
hasnt "a dry run changes nothing" "-X P" "$(cat "$DIR/log")"

reset clean
OUT="$("$HERE/apply.sh" "$PR" --expected-head other 2>&1)"
has "a moved head stops" "PR head moved" "$OUT"
hasnt "and approves nothing" "-X P" "$(cat "$DIR/log")"

. "$HERE/lib.sh"; . "$HERE/rest.sh"
reset blocked
check "blocked without automerge fails" 1 "$(rest_merge getsentry/sentry 5 squash headsha1234 false >/dev/null 2>&1; echo $?)"
hasnt "and does not merge" "/merge" "$(cat "$DIR/log")"
reset clean
check "a head that moved before the merge fails" 1 "$(rest_merge getsentry/sentry 5 squash older true >/dev/null 2>&1; echo $?)"

# --- GraphQL allowed: unchanged
"$HERE/pr-facts.sh" "$PR" >/dev/null
rest_facts getsentry sentry 5 > "$DIR/graphql"
rm "$DIR/blocked"
reset clean
OUT="$("$HERE/apply.sh" "$PR" --merge now --expected-head headsha1 2>&1)"
LOG="$(cat "$DIR/log")"
has "uses gh pr review" "pr review 5 --repo getsentry/sentry --approve" "$LOG"
has "uses gh pr merge" "pr merge 5 --repo getsentry/sentry --squash --match-head-commit headsha1234 --auto" "$LOG"
hasnt "makes no REST calls" "api repos/" "$LOG"

printf 'passed: %s   failed: %s\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]
