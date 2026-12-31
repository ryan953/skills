#!/usr/bin/env bash
# ready.test.sh — ready.sh against a fake gh. No network. Run: bash skills/pr-ready/scripts/ready.test.sh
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
# Logs each call, refuses GraphQL, and tags a code owner on the second look after "ready".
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
    repos/o/r) echo '{"full_name":"o/r"}' ;;
    user) echo '{"login":"me","name":"My Name"}' ;;
    */requested_reviewers)
        if [ -f "$FAKE/owners" ] && [ "$(grep -c requested_reviewers "$FAKE/log")" -ge 2 ]; then
            echo '{"users":[{"login":"ann"}],"teams":[{"slug":"web"}]}'
        else echo '{"users":[],"teams":[]}'; fi ;;
    */pulls/5/reviews*) echo '[{"user":{"login":"bob","type":"User"},"state":"COMMENTED"},{"user":{"login":"me","type":"User"},"state":"COMMENTED"},{"user":{"login":"x[bot]","type":"Bot"},"state":"COMMENTED"}]' ;;
    */ccr/review_threads|*/commits\?*) echo '[]' ;;
    */pulls/5) echo '{"number":5,"title":"T","html_url":"https://github.com/o/r/pull/5","state":"open","merged":false,"draft":true,"mergeable_state":"draft","labels":[],"user":{"login":"me","type":"User"},"head":{"ref":"x","sha":"headsha1234"}}' ;;
    */check-runs*) echo '{"check_runs":[]}' ;;
    */actions/runs*) echo '{"workflow_runs":[]}' ;;
    */status*) echo '{"statuses":[]}' ;;
    *) echo '{}' ;;
esac | jq -r "$jq"
GH
chmod +x "$DIR/bin/gh"
export PATH="$DIR/bin:$PATH" FAKE="$DIR" READY_WAIT=0
PR=https://github.com/o/r/pull/5
run() { : > "$DIR/log"; bash "$HERE/ready.sh" "$@" 2>&1; }

OUT="$(run status "$PR")"
has "shows a draft of mine" "Author: me (mine)   Draft: true" "$OUT"
has "shows that nobody was asked" "Reviewers asked: nobody" "$OUT"
has "names only other people who reviewed" "Already reviewed: bob" "$OUT"
hasnt "status changes nothing" "-X POST" "$(cat "$DIR/log")"

touch "$DIR/owners"
OUT="$(run ready "$PR" --expected-head headsha1)"
has "marks it ready" "pulls/5/ccr/ready_for_review" "$(cat "$DIR/log")"
has "waits until GitHub tags the code owners" "Reviewers asked: ann, team web" "$OUT"
rm "$DIR/owners"
has "says it when nobody is tagged" "Reviewers asked: nobody" "$(run ready "$PR" --expected-head headsha1)"

OUT="$(run ready "$PR" --expected-head older)"
has "a moved head stops" "head moved" "$OUT"
hasnt "and changes nothing" "-X POST" "$(cat "$DIR/log")"

run request "$PR" @ann o/web >/dev/null
has "asks people and teams" "requested_reviewers --silent -f reviewers[]=ann -f team_reviewers[]=web" "$(cat "$DIR/log")"
has "needs a name" "who should review it?" "$(run request "$PR")"

printf '%s checks, %s failed\n' "$COUNT" "$FAIL"
[ "$FAIL" = 0 ]
