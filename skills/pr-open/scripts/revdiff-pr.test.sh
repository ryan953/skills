#!/usr/bin/env bash
# Runs revdiff-pr.sh in a tmux server of its own, with stand-ins for gh and revdiff.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tmp="$(mktemp -d)"
export TMUX_TMPDIR="$tmp" PATH="$tmp/bin:$PATH"
unset TMUX
trap 'tmux kill-server 2> /dev/null || true; rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }

mkdir "$tmp/bin"
printf '#!/bin/sh\necho "diff --git a/$3 b/$3"\n' > "$tmp/bin/gh"
cat > "$tmp/bin/revdiff" << 'FAKE'
#!/bin/sh
for a in "$@"; do case "$a" in --output=*) out="${a#--output=}" ;; esac; done
[ -e "$TMUX_TMPDIR/broken" ] && { echo "no terminal" >&2; exit 3; }
{ echo "## notes"; cat; } > "$out"
FAKE
chmod +x "$tmp"/bin/*
# macOS has no `timeout`, but it has perl.
run() { perl -e 'alarm shift; exec @ARGV' 30 bash "$here/revdiff-pr.sh" https://github.com/o/r/pull/7; }

run 2> "$tmp/err" && fail "it ran without tmux"
grep -q "tmux is not running" "$tmp/err" || fail "no reason given without tmux"

tmux new-session -d -s main
out="$(run)"
[[ "$out" == main:* ]] || fail "the first line is not the window: $out"
[[ "$out" == *"## notes"*"pull/7"* ]] || fail "the notes or the diff are missing: $out"

touch "$tmp/broken"
run > /dev/null 2> "$tmp/err" && fail "a revdiff failure was hidden"
grep -q "revdiff failed: no terminal" "$tmp/err" || fail "no reason given: $(cat "$tmp/err")"
echo "revdiff-pr.sh: all checks passed"
