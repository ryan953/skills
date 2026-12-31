#!/usr/bin/env bash
# pr-merge.test.sh — pr-merge.sh against a fake gh. No network.
# Run: bash skills/pr-merge/scripts/pr-merge.test.sh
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
# Logs each call, refuses GraphQL, and answers REST from the variables in $FAKE/pr.
set -o pipefail
printf '%s\n' "$*" >> "$FAKE/log"
blocked() { echo 'gh: GitHub GraphQL is not available (HTTP 403)' >&2; exit 1; }
[ "$1" = pr ] && blocked
. "$FAKE/pr"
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
# CI ends on the second look, for `wait`.
[ "$ci" = soon ] && { if [ "$(grep -c check-runs "$FAKE/log")" -ge 2 ]; then ci=success; else ci=pending; fi; }
case "$ci" in pending) check='"status":"queued","conclusion":null' ;; *) check='"status":"completed","conclusion":"'"$ci"'"' ;; esac
case "$path" in
    graphql) blocked ;;
    user) echo '{"login":"me","name":"My Name"}' ;;
    repos/*/*/*) case "$path" in
        */ccr/review_threads|*/commits\?*) echo '[]' ;;
        */reviews*) echo '[{"user":{"login":"rev[bot]","type":"Bot"},"state":"APPROVED"}'"$review"']' ;;
        */check-runs*) echo '{"check_runs":[{"id":1,"name":"jest",'"$check"',"started_at":"1","check_suite":{"id":10},"app":{"slug":"x"}}]}' ;;
        */actions/runs*) echo '{"workflow_runs":[]}' ;;
        */status*) echo '{"statuses":[]}' ;;
        */pulls/5) echo '{"number":5,"title":"T","html_url":"https://github.com/'"$repo"'/pull/5","state":"open","merged":false,"draft":'"$draft"',"mergeable_state":"'"$state"'","labels":[],"user":{"login":"'"$author"'","type":"User"},"head":{"ref":"x","sha":"headsha1234"}}' ;;
        *) echo '{}' ;;
    esac ;;
    repos/*) echo '{"full_name":"'"$repo"'","allow_auto_merge":'"$auto"',"allow_squash_merge":true}' ;;
esac | jq -r "$jq"
GH
chmod +x "$DIR/bin/gh"
export PATH="$DIR/bin:$PATH" FAKE="$DIR" REST_WAIT=0 MERGE_WAIT=0
ANN=',{"user":{"login":"ann","type":"User"},"state":"APPROVED"}'
# pr <name=value>... sets the PR that the fake gh shows: mine, green and approved by default.
pr() {
    printf '%s\n' repo=o/r author=me draft=false state=clean auto=false ci=success "review='$ANN'" "$@" > "$DIR/pr"
}
run() { : > "$DIR/log"; . "$DIR/pr"; local c="$1"; shift; bash "$HERE/pr-merge.sh" "$c" "https://github.com/$repo/pull/5" "$@" 2>&1; }
go() { run merge --expected-head headsha1 "$@"; }
log() { cat "$DIR/log"; }

pr
OUT="$(run status)"
has "names the people who approved, not bots" "Approved by: ann " "$OUT"
hasnt "a good PR of mine needs no question" "ASK" "$OUT"
hasnt "status changes nothing" "-X P" "$(log)"
OUT="$(go)"
has "merges the commit I saw" "pulls/5/merge -f merge_method=squash -f sha=headsha1234" "$(log)"
has "says so" "merged: https://github.com/o/r/pull/5" "$OUT"

pr ci=failure review= state=unstable
OUT="$(run status)"
has "asks about failing CI" "ASK: CI fails (jest)" "$OUT"
has "asks when only a bot approved" "ASK: nobody approved it" "$OUT"
OUT="$(go)"
has "does not merge over failing CI" "CI is failing, and GitHub would not wait" "$OUT"
hasnt "and sends nothing" "-X P" "$(log)"
go --despite-ci >/dev/null
has "unless I said so" "pulls/5/merge" "$(log)"

pr ci=pending state=unstable auto=true
has "automerge that would not wait is refused" "CI is pending" "$(go)"
pr ci=pending state=blocked auto=true
has "automerge is used when GitHub waits" "auto-enabled" "$(go)"
hasnt "and it does not merge itself" "pulls/5/merge" "$(log)"

pr draft=true
go >/dev/null
has "marks my own draft ready first" "ccr/ready_for_review" "$(log)"
pr draft=true author=bob
has "stops at another person's draft" "STOP: it is a draft of bob" "$(run status)"
go >/dev/null
hasnt "and does not change it" "-X P" "$(log)"

pr repo=getsentry/sentry auto=false
has "sentry merges only through automerge" "STOP: getsentry/sentry merges only through automerge" "$(run status)"
go >/dev/null
hasnt "also when asked directly" "-X P" "$(log)"
pr state=dirty
has "stops at conflicts" "STOP: it has merge conflicts" "$(run status)"

pr
has "a moved head stops" "head moved" "$(run merge --expected-head older)"
has "the head is required" "needs --expected-head" "$(run merge)"
go --dry-run >/dev/null
hasnt "a dry run changes nothing" "-X P" "$(log)"

pr ci=soon
has "wait ends when CI does" "CI: green   Head: headsha1" "$(run wait)"

printf '%s checks, %s failed\n' "$COUNT" "$FAIL"
[ "$FAIL" = 0 ]
