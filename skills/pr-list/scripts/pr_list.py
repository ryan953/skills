#!/usr/bin/env python3
"""Print GitHub PRs from one or more searches as one numbered Markdown list.

Reads from GitHub only. Saved searches live outside the repo, in
~/.config/pr-skills/searches.json, because they can name private work.
"""

import html
import json
import os
import re
import shlex
import shutil
import subprocess
import sys
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
from pathlib import Path

# The skills install side by side. resolve() follows the link to where they do.
sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "pr-review" / "scripts"))
import risk

CONFIG = Path(os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config") / "pr-skills" / "searches.json"
PAGE = 50
HEIMDALL = 6048640  # The GitHub app ID of sentry-heimdall.
MOST_TYPES = 10  # Files to compile for one PR. More would make the list slow.
BAD = {"failure", "timed_out", "cancelled", "action_required", "startup_failure"}
RANK = {"low": 0, "normal": 1, "high": 2}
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
      number title url isDraft additions deletions reviewDecision headRefOid baseRefOid
      changedFiles files(first: 100) { nodes { path changeType } }
      repository { nameWithOwner }
      author { __typename login }
      viewerLatestReview { state commit { oid } }
      commits(last: 1) { nodes { commit {
        statusCheckRollup { state }
        checkSuites(last: 1, filterBy: { appId: %d }) { nodes { checkRuns(last: 5) { nodes {
          databaseId status conclusion title summary
        } } } }
      } } }
    } }
  }
}""" % (PAGE, HEIMDALL)
CI = {"SUCCESS": "CI green", "FAILURE": "CI fails", "ERROR": "CI fails", "PENDING": "CI runs", "EXPECTED": "CI runs"}
GROUPS = [("todo", None), ("draft", "Drafts"), ("approved", "Already approved"), ("reviewed", "Reviewed by you")]
VIEW_LINK = re.compile(r"https://github\.com/([\w.-]+/[\w.-]+)/issues/views/[\w=-]+/?")


class Problem(Exception):
    pass


class GraphqlBlocked(Problem):
    """This machine lets gh use the REST API only, as Claude's cloud sessions do."""


def only_prs(query):
    return query if re.search(r"(^|[\s(])(is|type):pr\b", query) else f"is:pr {query}"


def load():
    return json.loads(CONFIG.read_text()) if CONFIG.exists() else {}


def save(searches):
    CONFIG.parent.mkdir(parents=True, exist_ok=True)
    CONFIG.write_text(json.dumps(searches, indent=2, sort_keys=True) + "\n")


def resolve(arg, saved):
    """A built-in key, a saved name, a view link, or a raw GitHub search -> (title, query)."""
    if arg in BUILT_IN:
        return BUILT_IN[arg]
    if VIEW_LINK.fullmatch(arg):
        return fetch_view(arg)
    for name, query in saved.items():
        if name.lower() == arg.lower():
            return name, query
    if ":" not in arg:
        raise Problem(f"No saved search is named '{arg}'. Saved: {', '.join(sorted(saved)) or 'none'}")
    return arg, only_prs(arg)


def parse_view(text, repo):
    """GitHub has no API for saved views. The page of one in a public repo holds it as JSON."""
    match = re.search(r'"savedView":(\{[^{}]*\})', text)
    try:
        view = json.loads(match[1]) if match else {}
    except ValueError:
        view = {}
    if not view.get("name") or not view.get("query"):
        raise Problem("Could not read that view. Copy its search from the filter box, and add it with a name.")
    # On the page, the repo is implied by where the view lives.
    return view["name"], f"repo:{repo} {only_prs(view['query'])}"


def fetch_view(link):
    with urllib.request.urlopen(link, timeout=20) as page:
        return parse_view(page.read().decode(), VIEW_LINK.fullmatch(link)[1])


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
    if re.search(r"GraphQL is not available", body.get("message") or "", re.I):
        raise GraphqlBlocked(body["message"])
    errors = body.get("errors") or []
    search = (body.get("data") or {}).get("search")
    if not search:
        raise Problem(errors[0]["message"] if errors else body.get("message") or "GitHub gave no results")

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


def size_of(pr):
    """Lines changed, or None when REST could not read the PR's repo."""
    return None if pr["additions"] is None else pr["additions"] + pr["deletions"]


def ci_of(pr):
    nodes = pr["commits"]["nodes"]
    rollup = nodes[0]["commit"]["statusCheckRollup"] if nodes else None
    if rollup and rollup["state"] == "UNFINISHED":
        return "CI runs or none"
    return CI.get(rollup["state"], "no CI") if rollup else "no CI"


def risk_facts(pr):
    """A GraphQL PR in the REST shape that risk.py reads: (the PR, its files, its Heimdall checks)."""
    status = {"ADDED": "added", "DELETED": "removed", "RENAMED": "renamed"}
    files = [{"filename": f["path"], "status": status.get(f["changeType"], "modified"),
              # GraphQL does not give the old path, so a move cannot count as low risk.
              **({"previous_filename": "unknown"} if f["changeType"] == "RENAMED" else {})}
             for f in (pr["files"] or {}).get("nodes") or []]
    commits = pr["commits"]["nodes"]
    suites = (commits[0]["commit"].get("checkSuites") or {}).get("nodes") or [] if commits else []
    checks = [{"id": run["databaseId"], "app": {"slug": "sentry-heimdall"}, "status": run["status"].lower(),
               "conclusion": (run["conclusion"] or "").lower(), "output": {"title": run["title"], "summary": run["summary"]}}
              for suite in suites for run in suite["checkRuns"]["nodes"]]
    return {"head": {"sha": pr["headRefOid"]}, "base": {"sha": pr["baseRefOid"]}, "changed_files": pr["changedFiles"]}, files, checks


def other_ci(repo, head):
    """The CI state of a commit without Heimdall, whose failure the list shows as "high risk"."""
    runs, page = [], 1
    while True:
        part = risk.api(f"repos/{repo}/commits/{head}/check-runs?per_page=100&page={page}")
        runs += part["check_runs"]
        if not part["check_runs"] or len(runs) >= part["total_count"]:
            break
        page += 1
    runs = [r for r in runs if (r.get("app") or {}).get("slug") != "sentry-heimdall"]
    states = {s["state"] for s in risk.api(f"repos/{repo}/commits/{head}/status?per_page=100")["statuses"]}
    if states & {"failure", "error"} or any(r["conclusion"] in BAD for r in runs):
        return "FAILURE"
    return "PENDING" if "pending" in states or any(r["status"] != "completed" for r in runs) else "SUCCESS"


def add_risk(prs):
    """Sets pr["risk"] to (level, why), or None when the PR's files could not be read.

    Where Heimdall says "high", its own failed check no longer counts as failed CI.
    """
    def rate(pr):
        repo = pr["repository"]["nameWithOwner"]
        if "changedFiles" in pr:
            facts = risk_facts(pr)
        elif pr.get("rest"):
            try:
                facts = risk.read(repo, pr["number"], pr["rest"])
            except risk.Problem:
                return None
        else:
            return None
        pull, files, checks = facts
        level, label, said = risk.rate(repo, files, pull["changed_files"], checks, *risk.check_types(repo, pull, files, MOST_TYPES))
        if level == "high" and ci_of(pr) == "CI fails":
            try:
                pr["commits"]["nodes"][0]["commit"]["statusCheckRollup"]["state"] = other_ci(repo, pull["head"]["sha"])
            except risk.Problem:
                pass  # Then it stays "CI fails", which is what GitHub shows.
        return level, said if level == "high" else label

    with ThreadPoolExecutor(4) as pool:
        for pr, rated in zip(prs, pool.map(rate, prs)):
            pr["risk"] = rated


def risk_of(pr):
    """What the list shows. "normal" is most PRs, so it shows nothing."""
    level, why = pr.get("risk") or ("normal", None)
    return "" if level == "normal" else f"{level} risk: {why}"


def line(number, pr):
    # Titles are other people's text: keep them from becoming links or markup.
    title = re.sub(r"([\\`*_\[\]<>|@])", r"\\\1", " ".join(pr["title"].split()))
    author = pr["author"] or {"login": "ghost", "__typename": "User"}
    who = author["login"] + (" (bot)" if author["__typename"] == "Bot" else "")
    ref = f"{pr['repository']['nameWithOwner']}#{pr['number']}"
    size = "" if size_of(pr) is None else f"+{pr['additions']} -{pr['deletions']} · "
    return f"{number}. [{ref}]({pr['url']}) {title} · {size}{who} · {ci_of(pr)}" + (f" · **{risk_of(pr)}**" if risk_of(pr) else "")


def ordered(results):
    """[(title, total, prs, warnings)] -> the same, with prs as [(number, group, pr)].

    Numbers run through all lists, and each PR shows once.
    """
    out, seen, number = [], set(), 0
    for title, total, prs, warnings in results:
        new = [p for p in prs if p["url"] not in seen]
        seen.update(p["url"] for p in new)
        repeated = f", {len(prs) - len(new)} already above" if len(new) < len(prs) else ""
        # Quick ones first: green CI, then the lowest risk, then the smallest change.
        new.sort(key=lambda p: (ci_of(p) != "CI green", RANK.get((p.get("risk") or ("normal",))[0], 2), size_of(p) is None, size_of(p) or 0))
        rows = []
        for key, _ in GROUPS:
            for pr in (p for p in new if group_of(p) == key):
                number += 1
                rows.append((number, key, pr))
        more = [f"Only the first {PAGE} of {total} are here. Use a narrower search."] if total > PAGE else []
        out.append((title, f"{total}{repeated}", rows, warnings, more))
    return out


def render(lists):
    out = []
    for title, count, rows, warnings, more in lists:
        out.append(f"**{title}** ({count})\n")
        out += [f"⚠️ {w}\n" for w in warnings]
        for key, name in GROUPS:
            lines = [line(number, pr) for number, group, pr in rows if group == key]
            if lines and name:
                out.append(f"{name}:\n")
            if lines:
                out += [*lines, ""]
        out += [f"{m}\n" for m in more]
    return "\n".join(out).rstrip()


def simple_searches(query):
    """The searches that together give this one, without parentheses or OR, or [] if there is no such split.

    The page searches through GitHub's MCP server, whose search does not know either.
    """
    group = re.fullmatch(r"\(([^()]+)\)([^()]*)", query)
    if group and not re.search(r"\bOR\b", group[2]):
        return [part.strip() + group[2] for part in re.split(r"\bOR\b", group[1])]
    return [] if re.search(r"[()]|\bOR\b", query) else [query]


def page_title(args, searches):
    """A page of one list of my own has that list's name, so that I can keep one page for each."""
    return f"PR list: {searches[0][0]}" if len(args) == 1 and args[0] not in BUILT_IN else "PR list"


def html_page(lists, when, queries, title="PR list", args=()):
    """One self-contained HTML page of the same lists, with the same numbers."""
    def row(number, group, pr):
        author = pr["author"] or {"login": "ghost", "__typename": "User"}
        return {
            "n": number, "group": group, "url": pr["url"], "title": pr["title"], "add": pr["additions"], "del": pr["deletions"],
            "ref": f"{pr['repository']['nameWithOwner']}#{pr['number']}", "head": pr["headRefOid"],
            "who": author["login"], "bot": author["__typename"] == "Bot", "ci": ci_of(pr),
            "risk": risk_of(pr),
        }

    data = {
        "when": when, "title": title,
        # What to paste in a chat to make this page again.
        "command": f"/pr-list {shlex.join(args)} as a page",
        "groups": dict(GROUPS),
        # The page shows plain text, so a warning's Markdown link becomes its bare text.
        "lists": [{"title": name, "count": count, "searches": simple_searches(query), "rows": [row(*r) for r in rows],
                   "notes": [re.sub(r"\s*\[([^\]]*)\]\([^)]*\)", "", n) for n in warnings + more]}
                  for (name, count, rows, warnings, more), query in zip(lists, queries)],
    }
    # PR titles are other people's text: "<" must not be able to end the script element.
    text = json.dumps(data).replace("<", "\\u003c")
    return (Path(__file__).parent / "page.html").read_text().replace("__TITLE__", html.escape(title)).replace("__DATA__", text)


def fetch_rest(api, query):
    """The same answer as the GraphQL search, from REST: (total, PR nodes, warnings).

    REST search says nothing about CI or approval, but can filter on them, so each
    is one more search. All use one order, so a match in the first PAGE of the full
    list is also in the first PAGE of the filtered one. Sizes and my reviews need
    the PR itself, which a cloud session can read only in the repos attached to it.
    """
    def get(path, *fields):
        done = api("-X", "GET", path, *[x for f in fields for x in ("-f", f)])
        if done.returncode:
            raise Problem((done.stderr.strip().splitlines() or ["gh gave no answer"])[0])
        return json.loads(done.stdout)

    def search(extra=""):
        # is:pr is repeated because REST wants it outside the parentheses.
        q = f"({query}) is:pr {extra}".strip()
        return get("search/issues", f"q={q}", "advanced_search=true", "sort=created", "order=desc", f"per_page={PAGE}")

    def can_read(repo):
        return api(f"repos/{repo}", "--silent").returncode == 0

    def details(repo, number):
        path = f"repos/{repo}/pulls/{number}"
        pull, reviews, page = get(path), [], 1
        while True:
            batch = get(f"{path}/reviews", "per_page=100", f"page={page}")
            reviews += batch
            if len(batch) < 100:
                return pull, reviews
            page += 1

    with ThreadPoolExecutor(8) as pool:
        found, green, red, approved = pool.map(search, ["", "status:success", "status:failure", "review:approved"])
        green, red, approved = ({i["html_url"] for i in part["items"]} for part in (green, red, approved))
        items = [(i["repository_url"].split("/repos/", 1)[1], i) for i in found["items"]]
        repos = sorted({repo for repo, _ in items})
        readable = {repo for repo, ok in zip(repos, pool.map(can_read, repos)) if ok}
        me = get("user")["login"] if readable else None
        jobs = {i["html_url"]: pool.submit(details, repo, i["number"]) for repo, i in items if repo in readable}

    prs = []
    for repo, item in items:
        url = item["html_url"]
        pull, reviews = jobs[url].result() if url in jobs else ({}, [])
        mine = [r for r in reviews if (r["user"] or {}).get("login") == me]
        state = "SUCCESS" if url in green else "FAILURE" if url in red else "UNFINISHED"
        author = item["user"]
        prs.append({
            "number": item["number"], "title": item["title"], "url": url, "isDraft": bool(item.get("draft")),
            "additions": pull.get("additions"), "deletions": pull.get("deletions"),
            "headRefOid": (pull.get("head") or {}).get("sha"),
            "reviewDecision": "APPROVED" if url in approved else None,
            "repository": {"nameWithOwner": repo},
            "author": author and {"__typename": author["type"], "login": author["login"].removesuffix("[bot]")},
            "rest": pull or None,
            "viewerLatestReview": mine and {"state": mine[-1]["state"], "commit": {"oid": mine[-1]["commit_id"]}},
            "commits": {"nodes": [{"commit": {"statusCheckRollup": {"state": state}}}]},
        })
    warnings = []
    hidden = [repo for repo in repos if repo not in readable]
    if hidden:
        warnings.append(f"No sizes, and no check for PRs you already reviewed, in {', '.join(hidden)}: "
                        "this session can search there but not read. Attach the repo to get them.")
    if found.get("incomplete_results"):
        warnings.append("PRs can be missing: GitHub's search timed out.")
    return found["total_count"], prs, warnings


def fetch(query):
    gh = shutil.which("gh")
    if not gh:
        raise Problem("gh is not installed")

    def api(*args):
        return subprocess.run([gh, "api", *args], capture_output=True, text=True)

    done = api("graphql", "-i", "-f", f"query={QUERY}", "-f", f"q={query}")
    try:
        total, prs, warnings = parse_response(done.stdout, done.stderr)
    except GraphqlBlocked:
        total, prs, warnings = fetch_rest(api, query)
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
    # The desktop app can start without the login shell's PATH, which is where Homebrew puts gh and npx.
    os.environ["PATH"] = os.environ.get("PATH", "") + ":/opt/homebrew/bin:/usr/local/bin"
    if command == "list":
        target = None
        if args and args[0] == "--page":
            if len(args) < 2:
                raise Problem("--page needs a file to write")
            target, args = args[1], args[2:]
        args = args or ["me", "teams"]
        searches = [resolve(a, saved) for a in args]
        results = [(title, *fetch(query)) for title, query in searches]
        found = {}
        for _, _, prs, _ in results:
            for i, pr in enumerate(prs):
                prs[i] = found.setdefault(pr["url"], pr)
        add_risk(list(found.values()))
        lists = ordered(results)
        if target:
            when = datetime.now(timezone.utc).isoformat(timespec="seconds")
            Path(target).write_text(html_page(lists, when, [query for _, query in searches], page_title(args, searches), args))
        print(render(lists))
    elif command == "add" and len(args) in (1, 2):
        if len(args) == 2:
            name, query = args[0], only_prs(args[1])
        else:
            if not VIEW_LINK.fullmatch(args[0]):
                raise Problem("Give a name and a search, or the link of a saved GitHub view.")
            name, query = fetch_view(args[0])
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
        raise Problem("Usage: pr_list.py list [--page <file>] [name|search|view link]... | add <name> <search> | add <view link> | remove <name> | searches")


if __name__ == "__main__":
    try:
        main(sys.argv[1:])
    except (Problem, OSError) as err:
        sys.exit(f"error: {err}")
