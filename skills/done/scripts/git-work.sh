#!/usr/bin/env bash
# git-work - check whether a worktree or branch still holds work, and remove it.
#
#   git-work.sh check <dir> [branch]
#   git-work.sh clean <dir> [branch] [--discard <head-sha>]
#
# <dir> is a worktree or a repo's main checkout. Pass [branch] for a branch that
# is not checked out anywhere, or that is only on origin.
# `check` changes nothing except fetching origin.
# `clean` checks again first, and refuses work that is only on this machine unless
# --discard names the exact commit that `check` printed.
set -uo pipefail

LOG="${DONE_LOG:-$HOME/.claude/done.log}"

die() { echo "error: $*" >&2; exit 2; }
contains() { git -C "$DIR" merge-base --is-ancestor "$1" "$2" 2>/dev/null; } # is $1 in $2?

CMD="${1:-}"
case "$CMD" in check|clean) shift ;; *) sed -n '2,12s/^# \{0,1\}//p' "$0"; exit 2 ;; esac

DIR="" BRANCH_ARG="" DISCARD=""
while [ $# -gt 0 ]; do
  case "$1" in
    --discard) [ $# -ge 2 ] || die "--discard needs the commit from check"; DISCARD="$2"; shift ;;
    -*) die "unknown option: $1" ;;
    *) if [ -z "$DIR" ]; then DIR="$1"; elif [ -z "$BRANCH_ARG" ]; then BRANCH_ARG="$1"; else die "too many arguments"; fi ;;
  esac
  shift
done
[ -n "$DIR" ] || die "which directory?"
DIR="$(git -C "$DIR" rev-parse --path-format=absolute --show-toplevel 2>/dev/null)" || die "not a git checkout"

WORKTREES="$(git -C "$DIR" worktree list --porcelain)"
MAIN="$(printf '%s\n' "$WORKTREES" | sed -n '1s/^worktree //p')"
CURRENT="$(git -C "$DIR" symbolic-ref -q --short HEAD || true)"

if [ -n "$BRANCH_ARG" ] && [ "$BRANCH_ARG" != "$CURRENT" ]; then
  KIND=branch BRANCH="$BRANCH_ARG"
  grep -qxF "branch refs/heads/$BRANCH" <<<"$WORKTREES" && die "$BRANCH is checked out in a worktree; pass that directory"
  if ! HEAD="$(git -C "$DIR" rev-parse --verify -q "refs/heads/$BRANCH")"; then
    KIND=remote # the local branch is already gone; HEAD is set after the fetch
  fi
else
  BRANCH="$CURRENT"
  if [ "$DIR" = "$MAIN" ]; then KIND=main; else KIND=worktree; fi
  HEAD="$(git -C "$DIR" rev-parse --verify -q HEAD)" || die "no commits yet"
fi

# --- facts -------------------------------------------------------------------
NOTES=""
note() { NOTES="${NOTES:+$NOTES; }$1"; }

git -C "$DIR" fetch -q --prune origin 2>/dev/null || note "could not fetch origin, remote facts may be old"
if [ "$KIND" = remote ]; then
  HEAD="$(git -C "$DIR" rev-parse --verify -q "refs/remotes/origin/$BRANCH")" || die "no branch $BRANCH here or on origin"
fi
DEFAULT="$(git -C "$DIR" symbolic-ref -q --short refs/remotes/origin/HEAD | sed 's|^origin/||')"
if [ -z "$DEFAULT" ]; then
  for b in main master; do
    git -C "$DIR" rev-parse --verify -q "refs/remotes/origin/$b" >/dev/null && { DEFAULT="$b"; break; }
  done
fi

DIRTY=0 IGNORED="" LOCKED=no HELD_BY=""
if [ "$KIND" = worktree ] || [ "$KIND" = main ]; then
  STATUS="$(git -C "$DIR" status --porcelain)" || die "git status failed"
  [ -z "$STATUS" ] || DIRTY="$(printf '%s\n' "$STATUS" | wc -l | tr -d ' ')"
fi
if [ "$KIND" = worktree ]; then
  # Removing a worktree also deletes its ignored files, and git does not warn.
  IGNORED="$(git -C "$DIR" status --porcelain --ignored | sed -n 's/^!! //p' \
    | grep -vE '(^|/)(node_modules|\.venv|dist|build|__pycache__|\.DS_Store|[^/]*\.pyc|\.[a-z]+_cache)/?$' \
    | head -10 | paste -sd ' ' -)"
  printf '%s\n' "$WORKTREES" | awk -v d="$DIR" '
    /^worktree /{ here = (substr($0, 10) == d) } here && /^locked/{ found = 1 } END{ exit !found }' && LOCKED=yes

  # Someone else working in it? This script and the session that runs it do not count.
  mine=" " pid=$$
  while [ -n "$pid" ] && [ "$pid" -gt 1 ]; do mine="$mine$pid "; pid="$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')"; done
  if [ -d /proc/self/cwd ]; then
    cwds="$(for p in /proc/[0-9]*; do c="$(readlink "$p/cwd" 2>/dev/null)" && printf '%s\t%s\n' "${p#/proc/}" "$c"; done)"
  elif command -v lsof >/dev/null; then
    cwds="$(lsof -d cwd -F pn 2>/dev/null | awk '/^p/{p=substr($0,2)} /^n/{print p "\t" substr($0,2)}')"
  else
    cwds=""; note "could not check for processes in the worktree"
  fi
  while IFS=$'\t' read -r p c; do
    case "$c/" in "$DIR"/*) ;; *) continue ;; esac
    case "$mine" in *" $p "*) continue ;; esac
    kill -0 "$p" 2>/dev/null || [ -d "/proc/$p" ] || continue # already gone, e.g. our own subshell
    name="$(ps -o comm= -p "$p" 2>/dev/null)"
    HELD_BY="${HELD_BY:+$HELD_BY, }${name:-process} (pid $p)"
  done <<<"$cwds"
fi

STASHES=0
[ -z "$BRANCH" ] || STASHES="$(git -C "$DIR" stash list --format=%gs | awk -v b="$BRANCH" '
  { sub(/^(WIP on|On) /, "") } index($0, b ":") == 1 { n++ } END{ print n + 0 }')"

# Where the commits are: merged, pushed, or local (only on this machine).
# Never use @{upstream}: a branch often tracks origin/main, which says nothing
# about whether the branch itself was pushed.
COMMITS=local PR="" PR_STATE="" MERGED_OID=""
if [ -n "$DEFAULT" ] && contains "$HEAD" "refs/remotes/origin/$DEFAULT"; then
  COMMITS=merged
elif [ -n "$(git -C "$DIR" for-each-ref --count=1 --contains "$HEAD" refs/remotes/origin)" ]; then
  COMMITS=pushed
fi
if [ -n "$BRANCH" ] && [ "$BRANCH" != "$DEFAULT" ]; then
  if prs="$(cd "$DIR" && gh pr list --head "$BRANCH" --state all --limit 20 \
      --json number,state,url,headRefOid,isCrossRepository \
      --jq 'sort_by(.number)[] | [.state, .headRefOid, .isCrossRepository, .url] | @tsv' 2>/dev/null)"; then
    while IFS=$'\t' read -r state oid cross url; do
      [ -n "$state" ] || continue
      # Another fork can use the same branch name; that PR is not this work.
      [ "$cross" = false ] || [ "$oid" = "$HEAD" ] || continue
      if [ "$PR_STATE" != OPEN ] || [ "$state" = OPEN ]; then PR="$url" PR_STATE="$state"; fi
      if [ "$oid" = "$HEAD" ] || contains "$HEAD" "$oid"; then
        # GitHub deletes the branch on merge, so the PR is the only proof left.
        if [ "$state" = MERGED ]; then COMMITS=merged MERGED_OID="$oid"
        elif [ "$COMMITS" = local ]; then COMMITS=pushed; fi
      fi
    done <<<"$prs"
  else
    PR_STATE=UNKNOWN
    note "PR lookup failed"
  fi
fi

LEFT=""
left() { LEFT="${LEFT:+$LEFT; }$1"; }
[ "$DIRTY" = 0 ] || left "$DIRTY uncommitted file(s)"
[ "$COMMITS" != local ] || left "commits only on this machine"
[ "$PR_STATE" != OPEN ] || left "open PR"
[ "$PR_STATE" != UNKNOWN ] || left "PR state unknown"
[ "$COMMITS" != pushed ] || [ -n "$PR_STATE" ] || left "pushed without a PR"
[ "$STASHES" = 0 ] || left "$STASHES stash(es)"

if [ "$CMD" = check ]; then
  printf '%s=%s\n' DIR "$DIR" KIND "$KIND" BRANCH "${BRANCH:-(detached)}" HEAD "$HEAD" DIRTY "$DIRTY" \
    COMMITS "$COMMITS" PR "$PR" PR_STATE "$PR_STATE" STASHES "$STASHES" IGNORED "$IGNORED" \
    LOCKED "$LOCKED" HELD_BY "$HELD_BY" NOTES "$NOTES" LEFTOVER "${LEFT:-none}"
  exit 0
fi

# --- clean -------------------------------------------------------------------
refuse() { echo "KEPT=$DIR${BRANCH:+ ($BRANCH)}: $1"; exit 1; }

[ "$LOCKED" = no ] || refuse "worktree is locked"
[ -z "$HELD_BY" ] || refuse "in use by $HELD_BY"
FORCE=""
if [ "$DIRTY" != 0 ] || [ "$COMMITS" = local ]; then
  [ -n "$DISCARD" ] || refuse "$LEFT"
  [ "$DISCARD" = "$HEAD" ] || refuse "HEAD is now $HEAD, not $DISCARD; check again"
  FORCE=--force
fi
[ "$KIND" != main ] || [ "$DIRTY" = 0 ] || refuse "main checkout has uncommitted files; restore those by hand"

mkdir -p "$(dirname "$LOG")"
case "$KIND" in
  worktree) restore="git -C '$MAIN' worktree add '$DIR' $HEAD" ;;
  remote) restore="git -C '$MAIN' push origin $HEAD:refs/heads/$BRANCH" ;;
  *) restore="git -C '$MAIN' branch '$BRANCH' $HEAD" ;;
esac
printf '%s\t%s\t%s\tundo: %s\n' "$(date -u +%FT%TZ)" "$DIR" "${BRANCH:-(detached)}" "$restore" >>"$LOG"

if [ "$KIND" = worktree ]; then
  err="$(git -C "$MAIN" worktree remove $FORCE "$DIR" 2>&1)" || refuse "$err"
  echo "REMOVED_WORKTREE=$DIR"
  # feat/x lives in a folder feat/ that is now empty.
  case "$DIR" in */"$BRANCH") (cd "${DIR%/"$BRANCH"}" && rmdir -p "$(dirname "$BRANCH")") 2>/dev/null ;; esac
elif [ "$KIND" = main ] && [ -n "$BRANCH" ] && [ "$BRANCH" != "$DEFAULT" ]; then
  [ -n "$DEFAULT" ] || refuse "no default branch to switch to"
  err="$(git -C "$MAIN" switch -q "$DEFAULT" 2>&1)" || refuse "$err"
  echo "SWITCHED=$MAIN to $DEFAULT"
fi
[ -n "$BRANCH" ] && [ "$BRANCH" != "$DEFAULT" ] || exit 0
DIR="$MAIN"

if [ "$KIND" = remote ]; then :
elif err="$(git -C "$MAIN" branch -D "$BRANCH" 2>&1)"; then echo "DELETED_BRANCH=$BRANCH (was $HEAD)"; else echo "KEPT_BRANCH=$BRANCH: $err"; fi

# The branch on GitHub goes only when all of it is merged and no open PR needs it.
remote="$(git -C "$MAIN" rev-parse --verify -q "refs/remotes/origin/$BRANCH")" || exit 0
if [ "$COMMITS" != merged ] || { [ "$remote" != "$MERGED_OID" ] && ! contains "$remote" "refs/remotes/origin/$DEFAULT"; }; then
  echo "KEPT_REMOTE=origin/$BRANCH: not merged"
elif [ "$PR_STATE" = OPEN ] || [ "$PR_STATE" = UNKNOWN ]; then
  echo "KEPT_REMOTE=origin/$BRANCH: PR is $PR_STATE"
elif ! stacked="$(cd "$MAIN" && gh pr list --base "$BRANCH" --state open --json url --jq '.[].url' 2>/dev/null)"; then
  echo "KEPT_REMOTE=origin/$BRANCH: could not check for stacked PRs"
elif [ -n "$stacked" ]; then
  echo "KEPT_REMOTE=origin/$BRANCH: base of $(printf '%s' "$stacked" | paste -sd ' ' -)"
elif err="$(git -C "$MAIN" push -q --no-verify --force-with-lease="refs/heads/$BRANCH:$remote" origin ":refs/heads/$BRANCH" 2>&1)"; then
  echo "DELETED_REMOTE=origin/$BRANCH"
else
  echo "KEPT_REMOTE=origin/$BRANCH: $err"
fi
