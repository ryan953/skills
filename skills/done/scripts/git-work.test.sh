#!/usr/bin/env bash
# Tests for git-work.sh, on throwaway repos with a fake `gh`.
#
# Run:  bash skills/done/scripts/git-work.test.sh
# Exit: 0 all pass, 1 any failure.
set -uo pipefail

SCRIPT="$(cd "$(dirname "$0")" && pwd)/git-work.sh"
TMP="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/git-work-test-XXXXXX")" && pwd -P)"
trap 'rm -rf "$TMP"' EXIT
export DONE_LOG="$TMP/done.log" GH_PRS="$TMP/prs" GH_STACKED="$TMP/stacked" PATH="$TMP/bin:$PATH"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
FAILS=0 N=0

# Prints the lines real `gh --jq` would: state, head sha, is-fork, url.
mkdir "$TMP/bin"
cat >"$TMP/bin/gh" <<'GH'
#!/usr/bin/env bash
[ -z "${GH_FAIL:-}" ] || exit 1
case " $* " in *" --base "*) cat "$GH_STACKED" ;; *) cat "$GH_PRS" ;; esac
GH
chmod +x "$TMP/bin/gh"

setup() { # fresh repo at $R, with worktree $W on branch feat holding one commit
  N=$((N + 1)); R="$TMP/$N/repo" W="$TMP/$N/feat"
  git init -q --bare -b main "$TMP/$N/origin.git"
  git init -q -b main "$R"
  git -C "$R" remote add origin "$TMP/$N/origin.git"
  echo .env >"$R/.gitignore"; git -C "$R" add .; git -C "$R" commit -qm init
  git -C "$R" push -q origin main; git -C "$R" remote set-head origin main
  git -C "$R" worktree add -q "$W" -b feat --track origin/main 2>/dev/null
  echo x >"$W/x"; git -C "$W" add .; git -C "$W" commit -qm x
  SHA="$(git -C "$W" rev-parse HEAD)"
  : >"$GH_PRS"; : >"$GH_STACKED"
}
push() { git -C "$W" push -q origin feat; }
pr() { printf '%s\t%s\t%s\thttps://pr\n' "$1" "${2:-$SHA}" "${3:-false}" >>"$GH_PRS"; }
run() { OUT="$(bash "$SCRIPT" "$@" 2>&1)"; }
has() { case "$OUT" in *"$1"*) echo "ok   $NAME: $1" ;; *) FAILS=$((FAILS + 1)); printf 'FAIL %s: wanted %s in:\n%s\n' "$NAME" "$1" "$OUT" ;; esac; }
yes() { if "$@" >/dev/null 2>&1; then echo "ok   $NAME: $*"; else FAILS=$((FAILS + 1)); echo "FAIL $NAME: $*"; fi; }
not() { ! "$@"; }
branch() { git -C "$R" rev-parse --verify -q refs/heads/feat; }
remote() { git -C "$TMP/$N/origin.git" rev-parse --verify -q refs/heads/feat; }

NAME="unpushed, tracking main"; setup
run check "$W"; has "COMMITS=local"; has "LEFTOVER=commits only on this machine"
run clean "$W"; has "KEPT="; yes test -d "$W"; yes branch

NAME="uncommitted file"; setup; push; pr MERGED; echo y >"$W/y"
run check "$W"; has "DIRTY=1"; has "LEFTOVER=1 uncommitted"
run clean "$W"; has "KEPT="; yes test -f "$W/y"

NAME="open PR"; setup; push; pr OPEN
run check "$W"; has "LEFTOVER=open PR"
run clean "$W"; has "REMOVED_WORKTREE"; has "KEPT_REMOTE"; yes not branch; yes remote

NAME="pushed, no PR"; setup; push
run check "$W"; has "LEFTOVER=pushed without a PR"

NAME="squash merged, branch kept on GitHub"; setup; push; pr MERGED
run check "$W"; has "COMMITS=merged"; has "LEFTOVER=none"
run clean "$W"; has "DELETED_REMOTE"; yes test ! -e "$W"; yes not branch; yes not remote
yes grep -q "worktree add '$W' $SHA" "$DONE_LOG"

NAME="squash merged, branch gone from GitHub"; setup; pr MERGED
run clean "$W"; has "REMOVED_WORKTREE"; has "DELETED_BRANCH"

NAME="new commit after the merge"; setup; push; pr MERGED; git -C "$W" commit -q --allow-empty -m more
run check "$W"; has "COMMITS=local"

NAME="someone pushed after the merge"; setup; push; pr MERGED
git -C "$W" commit -q --allow-empty -m more; push; git -C "$W" reset -q --hard "$SHA"
run clean "$W"; has "KEPT_REMOTE"; yes remote

NAME="base of a stacked PR"; setup; push; pr MERGED; echo https://stacked >"$GH_STACKED"
run clean "$W"; has "KEPT_REMOTE=origin/feat: base of https://stacked"; yes remote

NAME="same branch name in a fork"; setup; pr MERGED 1111111111111111111111111111111111111111 true
run check "$W"; has "COMMITS=local"; has "PR_STATE="$'\n'

NAME="gh fails"; setup; push
GH_FAIL=1 run check "$W"; has "LEFTOVER=PR state unknown"

NAME="discard"; setup; echo y >"$W/y"
run clean "$W" --discard 1234; has "check again"; yes test -d "$W"
run clean "$W" --discard "$SHA"; has "REMOVED_WORKTREE"; yes not branch

NAME="ignored file and stash"; setup; push; pr MERGED; echo s >"$W/.env"; echo z >>"$W/x"; git -C "$W" stash -q
run check "$W"; has "IGNORED=.env"; has "LEFTOVER=1 stash"

NAME="locked"; setup; pr MERGED; git -C "$R" worktree lock "$W"
run clean "$W"; has "worktree is locked"; yes test -d "$W"

NAME="process inside"; setup; pr MERGED; (cd "$W" && exec sleep 30) & holder=$!; sleep 0.3
run clean "$W"; has "in use by sleep"; yes test -d "$W"; kill "$holder"; wait "$holder" 2>/dev/null

NAME="run from inside the worktree"; setup; pr MERGED
OUT="$(cd "$W" && bash "$SCRIPT" clean "$W" 2>&1)"; has "REMOVED_WORKTREE"

NAME="branch only"; setup; pr MERGED; git -C "$R" worktree remove "$W"
run check "$R" feat; has "KIND=branch"; has "LEFTOVER=none"
run clean "$R" feat; has "DELETED_BRANCH=feat"; yes test -d "$R"

NAME="only on GitHub, merged"; setup; push; pr MERGED; git -C "$R" worktree remove "$W"; git -C "$R" branch -qD feat
run check "$R" feat; has "KIND=remote"; has "LEFTOVER=none"
run clean "$R" feat; has "DELETED_REMOTE"; yes not remote; yes grep -q "push origin $SHA:refs/heads/feat" "$DONE_LOG"

NAME="only on GitHub, open PR"; setup; push; pr OPEN; git -C "$R" worktree remove "$W"; git -C "$R" branch -qD feat
run clean "$R" feat; has "KEPT_REMOTE"; yes remote

NAME="branch with a slash"; setup; W2="$TMP/$N/wt/me/x"; mkdir -p "$TMP/$N/wt"; git -C "$R" worktree add -q "$W2" -b me/x origin/main 2>/dev/null
run clean "$W2"; has "REMOVED_WORKTREE"; yes test ! -e "$TMP/$N/wt/me"; yes test -d "$TMP/$N/wt"

NAME="main checkout on the branch"; setup; pr MERGED; git -C "$R" worktree remove "$W"; git -C "$R" switch -q feat
run clean "$R"; has "SWITCHED"; has "DELETED_BRANCH=feat"; yes test "$(git -C "$R" branch --show-current)" = main

NAME="main checkout on main"; setup
run clean "$R"; yes test -d "$R"; yes git -C "$R" rev-parse --verify refs/heads/main

echo; if [ "$FAILS" = 0 ]; then echo "all passed"; else echo "$FAILS failed"; exit 1; fi
