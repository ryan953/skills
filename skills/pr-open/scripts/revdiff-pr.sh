#!/usr/bin/env bash
# Opens a PR's diff in revdiff, in a new tmux window, and waits until it closes.
# Prints the window on the first line, then the notes made in revdiff.
#
# Usage: revdiff-pr.sh <pr-url>
set -euo pipefail

url="$1"
die() { echo "$*" >&2; exit 1; }

# The desktop app can start without the login shell's PATH, which is where Homebrew puts these.
PATH="$PATH:/opt/homebrew/bin:/usr/local/bin"
command -v gh > /dev/null || die "gh is not installed"
command -v tmux > /dev/null || die "tmux is not installed"
revdiff="$(command -v revdiff)" || die "revdiff is not installed"
tmux list-sessions > /dev/null 2>&1 || die "tmux is not running. Start it in a terminal first."

dir="$(mktemp -d "${TMPDIR:-/tmp}/revdiff-pr-XXXXXX")"
trap 'rm -rf "$dir"' EXIT
gh pr diff "$url" > "$dir/pr.diff"
[ -s "$dir/pr.diff" ] || die "The PR has no changes"

# The window gets its values as arguments, so nothing in them is read as shell code.
# shellcheck disable=SC2016
info="$(tmux new-window -d -P -F '#{window_id} #{session_name}:#{window_index}' -n "PR ${url##*/}" -- \
  sh -c '"$1" --stdin --output="$2/notes" < "$2/pr.diff" 2> "$2/err"; echo $? > "$2/exit"' sh "$revdiff" "$dir")"
id="${info%% *}"
echo "${info#* }"

# The window can also be killed, so its end is the signal, not a message from revdiff.
while tmux list-windows -a -F '#{window_id}' 2> /dev/null | grep -qxF "$id"; do sleep 1; done

code="$(cat "$dir/exit" 2> /dev/null || echo 0)"
[ "$code" = 0 ] || die "revdiff failed: $(head -c 300 "$dir/err")"
[ ! -f "$dir/notes" ] || cat "$dir/notes"
