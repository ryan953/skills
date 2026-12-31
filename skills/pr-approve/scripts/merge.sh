#!/usr/bin/env bash
# merge.sh — merge a PR or turn on automerge. Sourced by apply.sh and by pr-merge.
#
# Needs lib.sh, rest.sh, DRY (yes | no), and the facts of pr-facts.sh.
# shellcheck disable=SC2034,SC2153

run() {
    if [ "$DRY" = yes ]; then
        local a out=""
        for a in "$@"; do out="$out $(sq "$a")"; done
        printf 'would run:%s\n' "$out" >&2
    else
        "$@" >&2
    fi
}
did() { if [ "$DRY" = yes ]; then printf 'would'; else printf 'yes'; fi; }

# merge_pr <now|auto|none> -> sets RESULT and ERROR
#
# RESULT is none, merged, auto-enabled, auto-already, would or failed. The merge is
# pinned to HEAD_SHA, and --admin is never used: a PR that GitHub blocks stays blocked.
merge_pr() {
    local mode="$1" ok err_file cmd
    RESULT=none ERROR=""
    if [ "$mode" = auto ] && [ "$AUTO_MERGE_ON" = yes ]; then
        RESULT=auto-already
    elif [ "$mode" != none ]; then
        [ -n "$MERGE_METHOD" ] || die "$REPO allows no merge method."
        [ "$mode" = now ] || [ "$AUTO_MERGE_ALLOWED" = true ] || die "$REPO does not allow automerge."
        cmd=(gh pr merge "$PR_NUMBER" --repo "$REPO" "--$MERGE_METHOD" --match-head-commit "$HEAD_SHA")
        # The approval and label above can queue checks or leave GitHub recomputing
        # the merge state, so a plain merge fails on requirements that were met a
        # moment ago. `--auto` lets gh decide from the state after them: it merges at
        # once when nothing blocks, and otherwise waits for the requirements.
        [ "$AUTO_MERGE_ALLOWED" = true ] && cmd+=(--auto)
        if [ "$DRY" = yes ] && [ "$GH_API" = rest ]; then
            printf 'would merge over REST, or turn on automerge if GitHub blocks the merge and the repo allows it\n' >&2
            RESULT=would
        elif [ "$DRY" = yes ]; then
            run "${cmd[@]}"
            RESULT=would
        elif [ "$GH_API" = rest ]; then
            err_file="$(mktemp)"
            if RESULT="$(rest_merge "$REPO" "$PR_NUMBER" "$MERGE_METHOD" "$HEAD_SHA" "$AUTO_MERGE_ALLOWED" 2>"$err_file")"; then
                :
            else
                RESULT=failed ERROR="$(cat "$err_file")"
            fi
            rm -f "$err_file"
        else
            ok=yes
            ERROR="$("${cmd[@]}" 2>&1 >/dev/null)" || ok=no
            # gh trusts a merge state that can lag, and GitHub refuses automerge for
            # a PR that can already merge.
            if [ "$ok" = no ] && [ "$AUTO_MERGE_ALLOWED" = true ] && printf '%s' "$ERROR" | grep -qi 'clean status'; then
                unset 'cmd[${#cmd[@]}-1]'
                ok=yes
                ERROR="$("${cmd[@]}" 2>&1 >/dev/null)" || ok=no
            fi
            if [ "$ok" = yes ]; then
                ERROR=""
                RESULT="$(gh pr view "$PR_NUMBER" --repo "$REPO" --json state,autoMergeRequest \
                    -q 'if .state == "MERGED" then "merged" elif .autoMergeRequest then "auto-enabled" else "merged" end')"
            else
                RESULT=failed
            fi
        fi
    fi
}
