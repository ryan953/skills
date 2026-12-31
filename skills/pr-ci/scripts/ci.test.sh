#!/usr/bin/env bash
# ci.test.sh — ci.sh against a fake gh. No network. Run: bash skills/pr-ci/scripts/ci.test.sh
# shellcheck disable=SC2016
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DIR="$(mktemp -d)"
trap 'rm -rf "$DIR"' EXIT
FAIL=0 COUNT=0
has() { COUNT=$((COUNT + 1)); case "$3" in *"$2"*) ;; *) FAIL=$((FAIL + 1)); printf 'FAIL %s\n  want: %s\n  got:  %s\n' "$1" "$2" "$3" ;; esac; }
hasnt() { COUNT=$((COUNT + 1)); case "$3" in *"$2"*) FAIL=$((FAIL + 1)); printf 'FAIL %s\n  do not want: %s\n  got:  %s\n' "$1" "$2" "$3" ;; esac; }

mkdir "$DIR/bin"
cat > "$DIR/bin/gh" <<'GH'
#!/usr/bin/env bash
# Logs each call, refuses GraphQL, and answers REST from fixed data with --jq like gh.
set -o pipefail
printf '%s\n' "$*" >> "$FAKE/log"
blocked() { echo 'gh: GitHub GraphQL is not available (HTTP 403)' >&2; exit 1; }
[ "$1" = pr ] && blocked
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
    graphql) blocked ;;
    repos/getsentry/sentry) echo '{"full_name":"getsentry/sentry"}' ;;
    user) echo '{"login":"me","name":"My Name"}' ;;
    */ccr/review_threads|*/reviews*|*/commits\?*) echo '[]' ;;
    */labels/nope) exit 1 ;;
    */pulls/5) echo '{"number":5,"title":"T","html_url":"https://github.com/getsentry/sentry/pull/5","state":"open","merged":false,"draft":false,"mergeable_state":"blocked","labels":'"$(cat "$FAKE/labels")"',"user":{"login":"renovate[bot]","type":"Bot"},"head":{"ref":"x","sha":"headsha1234"}}' ;;
    */check-runs*) echo '{"check_runs":[
        {"id":1,"name":"jest","status":"completed","conclusion":"failure","started_at":"1","check_suite":{"id":10},"app":{"slug":"github-actions"}},
        {"id":2,"name":"getsentry dispatch","status":"completed","conclusion":"failure","started_at":"1","check_suite":{"id":11},"app":{"slug":"github-actions"}},
        {"id":3,"name":"codecov","status":"completed","conclusion":"failure","started_at":"1","check_suite":{"id":12},"app":{"slug":"codecov"}},
        {"id":4,"name":"slow","status":"queued","conclusion":null,"started_at":null,"check_suite":{"id":10},"app":{"slug":"github-actions"}}]}' ;;
    */actions/runs\?*) echo '{"workflow_runs":[
        {"id":99,"workflow_id":1,"name":"frontend","event":"pull_request","status":"completed","conclusion":"failure","run_attempt":1,"html_url":"https://x/99","check_suite_id":9},
        {"id":100,"workflow_id":1,"name":"frontend","event":"pull_request","status":"completed","conclusion":"failure","run_attempt":1,"html_url":"https://x/100","check_suite_id":10},
        {"id":101,"workflow_id":2,"name":"getsentry dispatcher","event":"pull_request_target","status":"completed","conclusion":"failure","run_attempt":1,"html_url":"https://x/101","check_suite_id":11},
        {"id":102,"workflow_id":3,"name":"tired","event":"pull_request","status":"completed","conclusion":"timed_out","run_attempt":3,"html_url":"https://x/102","check_suite_id":13},
        {"id":103,"workflow_id":4,"name":"broken file","event":"pull_request","status":"completed","conclusion":"startup_failure","run_attempt":1,"html_url":"https://x/103","check_suite_id":14},
        {"id":104,"workflow_id":5,"name":"fork ci","event":"pull_request","status":"completed","conclusion":"action_required","run_attempt":1,"html_url":"https://x/104","check_suite_id":15}]}' ;;
    */actions/runs/100/jobs*) echo '{"jobs":[{"id":7,"name":"jest","conclusion":"failure"},{"id":8,"name":"lint","conclusion":"success"}]}' ;;
    */actions/runs/101/jobs*) echo '{"jobs":[{"id":9,"name":"getsentry dispatch","conclusion":"failure"}]}' ;;
    */jobs*) echo '{"jobs":[]}' ;;
    */status*) echo '{"statuses":[]}' ;;
    *) echo '{}' ;;
esac | jq -r "$jq"
GH
chmod +x "$DIR/bin/gh"
export PATH="$DIR/bin:$PATH" FAKE="$DIR"
PR=https://github.com/getsentry/sentry/pull/5
run() { : > "$DIR/log"; bash "$HERE/ci.sh" "$@" 2>&1; }

echo '[]' > "$DIR/labels"
OUT="$(run status "$PR")"
has "counts the checks" "0 pass, 3 fail, 0 cancelled, 1 pending" "$OUT"
has "names pending checks" "Pending: slow" "$OUT"
has "sees that the label is missing" "MISSING LABEL: Trigger: getsentry tests" "$OUT"
has "gives the job id for the log" "job 7: jest (failure)" "$OUT"
hasnt "leaves out jobs that passed" "lint" "$OUT"
hasnt "leaves out a run that was replaced" "https://x/99" "$OUT"
has "names checks from other services" "Failed outside GitHub Actions: codecov" "$OUT"
hasnt "and only those" "Failed outside GitHub Actions: jest" "$OUT"
has "shows a run that waits for approval" "NEEDS APPROVAL: fork ci https://x/104" "$OUT"
hasnt "status changes nothing" "-X POST" "$(cat "$DIR/log")"

OUT="$(run rerun "$PR")"
LOG="$(cat "$DIR/log")"
has "runs the failed jobs again" "runs/100/rerun-failed-jobs" "$LOG"
has "runs all of a run that had no jobs" "runs/103/rerun --silent" "$LOG"
hasnt "does not run the dispatch without its label" "runs/101/rerun" "$LOG"
has "and says why" 'getsentry dispatcher needs the label' "$OUT"
hasnt "stops after three attempts" "runs/102/rerun" "$LOG"
hasnt "never approves a workflow" "/approve" "$LOG"

echo '[{"name":"Trigger: getsentry tests"}]' > "$DIR/labels"
hasnt "no missing label once it is there" "MISSING LABEL" "$(run status "$PR")"
run rerun "$PR" >/dev/null
has "then the dispatch can run again" "runs/101/rerun-failed-jobs" "$(cat "$DIR/log")"

OUT="$(run label "$PR" "Trigger: x" --expected-head headsha1)"
has "adds a label" "issues/5/labels --silent -f labels[]=Trigger: x" "$(cat "$DIR/log")"
OUT="$(run label "$PR" "Trigger: x" --expected-head older)"
has "a moved head stops the label" "head moved" "$OUT"
hasnt "and adds nothing" "-X POST" "$(cat "$DIR/log")"
has "the head is required" "needs --expected-head" "$(run label "$PR" "Trigger: x")"
OUT="$(run label "$PR" nope --expected-head headsha1)"
has "a label that does not exist is not created" "has no label 'nope'" "$OUT"
hasnt "and nothing is sent" "-X POST" "$(cat "$DIR/log")"

printf '%s checks, %s failed\n' "$COUNT" "$FAIL"
[ "$FAIL" = 0 ]
