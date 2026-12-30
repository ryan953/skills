#!/usr/bin/env python3
"""Print GitHub PRs from one or more searches as one numbered Markdown list.

Reads from GitHub only. Saved searches live outside the repo, in
~/.config/pr-skills/searches.json, because they can name private work.
"""

import json
import os
import re
import shutil
import subprocess
import sys
import urllib.request
from pathlib import Path

CONFIG = Path(os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config") / "pr-skills" / "searches.json"
PAGE = 50
OPEN = "is:pr is:open archived:false"
BUILT_IN = {
    "me": ("For me", f"(user-review-requested:@me OR assignee:@me) {OPEN}"),
    "teams": ("My teams", f"review-requested:@me -user-review-requested:@me {OPEN}"),
    "mine": ("My own PRs", f"author:@me {OPEN}"),
}
QUERY = """query($q: String!) {
  search(query: $q, type: ISSUE_ADVANCED, first: %d) {
    issueCount
    nodes { ... on PullRequest {
      number title url isDraft additions deletions reviewDecision headRefOid
      repository { nameWithOwner }
      author { __typename login }
      viewerLatestReview { state commit { oid } }
      commits(last: 1) { nodes { commit { statusCheckRollup { state } } } }
    } }
  }
}""" % PAGE
CI = {"SUCCESS": "CI green", "FAILURE": "CI fails", "ERROR": "CI fails", "PENDING": "CI runs", "EXPECTED": "CI runs"}
GROUPS = [("todo", None), ("draft", "Drafts"), ("approved", "Already approved"), ("reviewed", "Reviewed by you")]
VIEW_LINK = re.compile(r"https://github\.com/([\w.-]+/[\w.-]+)/issues/views/[\w=-]+/?")


class Problem(Exception):
    pass


def only_prs(query):
    return query if re.search(r"(^|[\s(])(is|type):pr\b", query) else f"is:pr {query}"


def load():
    return json.loads(CONFIG.read_text()) if CONFIG.exists() else {}


def save(searches):
    CONFIG.parent.mkdir(parents=True, exist_ok=True)
    CONFIG.write_text(json.dumps(searches, indent=2, sort_keys=True) + "\n")


def resolve(arg, saved):
    """A built-in key, a saved name, or a raw GitHub search -> (title, query)."""
    if arg in BUILT_IN:
        return BUILT_IN[arg]
    for name, query in saved.items():
        if name.lower() == arg.lower():
            return name, query
    if ":" not in arg:
        raise Problem(f"No saved search is named '{arg}'. Saved: {', '.join(sorted(saved)) or 'none'}")
    return arg, only_prs(arg)


def parse_view(html, repo):
    """GitHub has no API for saved views. The page of one in a public repo holds it as JSON."""
    match = re.search(r'"savedView":(\{[^{}]*\})', html)
    try:
        view = json.loads(match[1]) if match else {}
    except ValueError:
        view = {}
    if not view.get("name") or not view.get("query"):
        raise Problem("Could not read that view. Copy its search from the filter box, and add it with a name.")
    # On the page, the repo is implied by where the view lives.
    return view["name"], f"repo:{repo} {only_prs(view['query'])}"


def parse_response(stdout, stderr):
    """`gh api -i` output -> (total, PR nodes, warnings).

    gh exits 1 when some PRs are blocked and still prints the others, so the exit
    code decides nothing here.
    """
    headers, _, text = stdout.replace("\r\n", "\n").partition("\n\n")
    try:
        body = json.loads(text)
    except ValueError:
        raise Problem((stderr.strip().splitlines() or ["gh gave no answer"])[0]) from None
    errors = body.get("errors") or []
    search = (body.get("data") or {}).get("search")
    if not search:
        raise Problem(errors[0]["message"] if errors else "GitHub gave no results")

    blocked = [e for e in errors if (e.get("extensions") or {}).get("saml_failure")]
    warnings = [e["message"] for e in errors if e not in blocked]
    sso = re.search(r"^x-github-sso:(.*)$", headers, re.I | re.M)
    if blocked or sso:
        # A search in one blocked repo comes back empty with no error, only this header.
        count = f"{len(blocked)} PRs are hidden" if blocked else "PRs can be missing"
        link = re.search(r"url=(https://github\.com/\S+)", sso[1]) if sso else None
        fix = f" [Give gh access]({link[1]})" if link else ""
        warnings.append(f"{count}: gh has no SSO access to an organization.{fix}")
    return search["issueCount"], [n for n in search["nodes"] if n and "number" in n], warnings


def group_of(pr):
    review = pr.get("viewerLatestReview")
    if review and review["state"] != "PENDING" and (review.get("commit") or {}).get("oid") == pr["headRefOid"]:
        return "reviewed"
    if pr["isDraft"]:
        return "draft"
    return "approved" if pr["reviewDecision"] == "APPROVED" else "todo"


def ci_of(pr):
    nodes = pr["commits"]["nodes"]
    rollup = nodes[0]["commit"]["statusCheckRollup"] if nodes else None
    return CI.get(rollup["state"], "no CI") if rollup else "no CI"


def line(number, pr):
    # Titles are other people's text: keep them from becoming links or markup.
    title = re.sub(r"([\\`*_\[\]<>|@])", r"\\\1", " ".join(pr["title"].split()))
    author = pr["author"] or {"login": "ghost", "__typename": "User"}
    who = author["login"] + (" (bot)" if author["__typename"] == "Bot" else "")
    ref = f"{pr['repository']['nameWithOwner']}#{pr['number']}"
    return f"{number}. [{ref}]({pr['url']}) {title} · +{pr['additions']} -{pr['deletions']} · {who} · {ci_of(pr)}"


def render(results):
    """[(title, total, prs, warnings)] -> Markdown. Numbers run through all lists, and each PR shows once."""
    out, seen, number = [], set(), 0
    for title, total, prs, warnings in results:
        new = [p for p in prs if p["url"] not in seen]
        seen.update(p["url"] for p in new)
        repeated = f", {len(prs) - len(new)} already above" if len(new) < len(prs) else ""
        out.append(f"**{title}** ({total}{repeated})\n")
        out += [f"⚠️ {w}\n" for w in warnings]
        # Quick ones first: green CI, then the smallest change.
        new.sort(key=lambda p: (ci_of(p) != "CI green", p["additions"] + p["deletions"]))
        for key, name in GROUPS:
            rows = [p for p in new if group_of(p) == key]
            if rows and name:
                out.append(f"{name}:\n")
            for pr in rows:
                number += 1
                out.append(line(number, pr))
            if rows:
                out.append("")
        if total > PAGE:
            out.append(f"Only the first {PAGE} of {total} are here. Use a narrower search.\n")
    return "\n".join(out).rstrip()


def fetch(query):
    # The desktop app can start without the login shell's PATH, which is where Homebrew puts gh.
    gh = shutil.which("gh", path=os.environ.get("PATH", "") + ":/opt/homebrew/bin:/usr/local/bin")
    if not gh:
        raise Problem("gh is not installed")

    def api(*args):
        return subprocess.run([gh, "api", *args], capture_output=True, text=True)

    done = api("graphql", "-i", "-f", f"query={QUERY}", "-f", f"q={query}")
    total, prs, warnings = parse_response(done.stdout, done.stderr)
    if not prs and not warnings:
        # A search in a repo that gh cannot read is empty, with no error.
        for repo in re.findall(r"(?<!\S)repo:([\w.-]+/[\w.-]+)", query):
            check = api(f"repos/{repo}", "--silent")
            if check.returncode:
                reason = (check.stderr.strip().splitlines() or ["no reason given"])[0]
                warnings.append(f"PRs can be missing: gh cannot read {repo} ({reason})")
    return total, prs, warnings


def main(argv):
    command, args = (argv[0], argv[1:]) if argv else ("list", [])
    saved = load()
    if command == "list":
        searches = [resolve(a, saved) for a in args or ["me", "teams"]]
        print(render([(title, *fetch(query)) for title, query in searches]))
    elif command == "add" and len(args) in (1, 2):
        if len(args) == 2:
            name, query = args[0], only_prs(args[1])
        else:
            link = VIEW_LINK.fullmatch(args[0])
            if not link:
                raise Problem("Give a name and a search, or the link of a saved GitHub view.")
            with urllib.request.urlopen(args[0], timeout=20) as page:
                name, query = parse_view(page.read().decode(), link[1])
        if name.lower() in BUILT_IN:
            raise Problem(f"'{name}' is a built-in list. Use another name.")
        save({**saved, name: query})
        print(f"Saved '{name}': {query}")
    elif command == "remove" and len(args) == 1:
        if args[0] not in saved:
            raise Problem(f"No saved search is named '{args[0]}'.")
        del saved[args[0]]
        save(saved)
        print(f"Removed '{args[0]}'")
    elif command == "searches":
        print("\n".join(f"{n}: {q}" for n, q in sorted(saved.items())) or "No saved searches.")
    else:
        raise Problem("Usage: pr_list.py list [name|search]... | add <name> <search> | add <view link> | remove <name> | searches")


if __name__ == "__main__":
    try:
        main(sys.argv[1:])
    except (Problem, OSError) as err:
        sys.exit(f"error: {err}")
