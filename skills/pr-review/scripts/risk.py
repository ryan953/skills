#!/usr/bin/env python3
"""Print one line on how risky a GitHub PR is to merge, from its file types and Heimdall.

    risk.py <PR link | owner/name#N>

Reads over REST only, because Claude's cloud sessions refuse GraphQL.
"""

import json
import re
import subprocess
import sys

TARGET = re.compile(r"^(?:https://github\.com/)?([\w.-]+/[\w.-]+)(?:/pull/|#)(\d+)(?:[/?#].*)?$")

# The first match wins. Files that change how something runs come first, so that a
# workflow in a docs folder or a dependency list that ends in .txt is not "docs".
KINDS = [
    ("CI", r"(^|/)\.github/|(^|/)Dockerfile[^/]*$"),
    ("migrations", r"(^|/)migrations/"),
    ("dependencies", r"(^|/)(package\.json|[^/]*\.lock|[^/]*-lock\.(json|yaml)|pyproject\.toml|requirements[^/]*\.txt)$"),
    # Agents follow these, so they are closer to code than to docs.
    ("agent instructions", r"(^|/)(AGENTS|CLAUDE|SKILL)\.md$|(^|/)\.(claude|agents|cursor)/|(^|/)skills/.*\.md$"),
    ("tests", r"(^|/)(tests?|__tests__|__snapshots__)/|(^|/)test_[^/]*\.py$|_test\.(py|go)$|\.(test|spec)\.\w+$|(^|/)conftest\.py$"),
    ("docs", r"\.(md|mdx|rst)$|(^|/)LICENSE$"),
    ("type declarations", r"\.d\.ts$"),
    ("JS/TS/CSS", r"\.([cm]?[jt]sx?|css|scss|less)$"),
]
LOW = {"docs", "tests", "type declarations"}


class Problem(Exception):
    pass


def kind_of(path):
    return next((kind for kind, pattern in KINDS if re.search(pattern, path)), "other code")


def file_risk(files, total):
    """-> (level, label). File types can show that a PR is low risk, never that it is high."""
    # A rename counts as both paths: a file that moves into tests/ also leaves the product.
    paths = [p for f in files for p in (f["filename"], f.get("previous_filename")) if p]
    kinds = sorted({kind_of(p) for p in paths})
    if len(files) < total:
        return "normal", f"only {len(files)} of {total} files could be read"
    label = f"{kinds[0]} only" if len(kinds) == 1 else ", ".join(kinds) or "no files"
    if any(f["status"] == "removed" and kind_of(f["filename"]) == "tests" for f in files):
        return "normal", f"{label}, removes test files"
    return ("low" if kinds and set(kinds) <= LOW else "normal"), label


def heimdall(checks):
    """-> (level or None, label or None) from the "Heimdall PR risk" check on the head commit."""
    # Any workflow can name a check "Heimdall PR risk", so the app decides.
    runs = [c for c in checks if (c.get("app") or {}).get("slug") == "sentry-heimdall"]
    if not runs:
        return None, None
    run = max(runs, key=lambda c: c["id"])
    if run["status"] != "completed":
        return None, "Heimdall still runs"
    output = run.get("output") or {}
    summary = output.get("summary") or ""
    impact = re.search(r"<!-- heimdall-impact:(\w+) -->", summary)
    if not impact:
        return None, f"Heimdall gave no impact ({run['conclusion']})"
    rules = [f"maybe {rule}" if "could not be ruled out" in rest else rule
             for rule, rest in re.findall(r"rule ID <code>([\w-]+)</code>\)(.*?)</summary>", summary, re.S)]
    label = f"Heimdall: {output.get('title') or impact[1]}" + (f" ({', '.join(rules)})" if rules else "")
    return impact[1], label


def assess(repo, files, total, checks):
    level, label = file_risk(files, total)
    impact, said = heimdall(checks)
    # Heimdall's "low" means that none of its rules apply. New logic stays "normal".
    if impact not in (None, "low"):
        level = impact
    if not said and repo.startswith("getsentry/"):
        said = "no Heimdall result"
    return " · ".join(filter(None, [f"Risk: {level}", label, said]))


def api(path):
    run = subprocess.run(["gh", "api", path], capture_output=True, text=True)
    if run.returncode:
        raise Problem(f"could not read {path}: {(run.stderr or run.stdout).strip().splitlines()[0]}")
    return json.loads(run.stdout)


def main(argv):
    match = TARGET.match(argv[0]) if len(argv) == 1 else None
    if not match:
        raise Problem("usage: risk.py <PR link | owner/name#N>")
    repo, number = match.groups()
    pr = api(f"repos/{repo}/pulls/{number}")
    files, page = [], 1
    while batch := api(f"repos/{repo}/pulls/{number}/files?per_page=100&page={page}"):
        files += batch
        page += 1
        if len(batch) < 100:
            break
    checks = api(f"repos/{repo}/commits/{pr['head']['sha']}/check-runs?check_name=Heimdall%20PR%20risk")["check_runs"]
    print(assess(repo, files, pr["changed_files"], checks))


if __name__ == "__main__":
    try:
        main(sys.argv[1:])
    except Problem as problem:
        sys.exit(f"error: {problem}")
