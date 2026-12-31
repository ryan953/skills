#!/usr/bin/env python3
"""Print one line on how risky a GitHub PR is to merge, from its file types and Heimdall.

    risk.py <PR link | owner/name#N>

Reads over REST only, because Claude's cloud sessions refuse GraphQL.
"""

import json
import re
import shutil
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from threading import Lock
from urllib.parse import quote

TARGET = re.compile(r"^(?:https://github\.com/)?([\w.-]+/[\w.-]+)(?:/pull/|#)(\d+)(?:[/?#].*)?$")

SCRIPT = "JS/TS/CSS"
TYPES = "types or comments"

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
    (SCRIPT, r"\.([cm]?[jt]sx?|css|scss|less)$"),
]
LOW = {"docs", "tests", "type declarations", TYPES}
ESBUILD = "esbuild@0.28.2"
MOST = 100  # Each file to compile costs two requests.
INSTALL = Lock()
installed = []


class Problem(Exception):
    pass


def kind_of(path):
    return next((kind for kind, pattern in KINDS if re.search(pattern, path)), "other code")


def to_compile(files):
    """The TypeScript files that decide if a PR is low risk, or [] when they cannot make it low."""
    scripts = [f for f in files if kind_of(f["filename"]) == SCRIPT]
    others = {kind_of(f["filename"]) for f in files} - {SCRIPT}
    if not others <= LOW or not all(re.search(r"\.[cm]?tsx?$", f["filename"]) and f["status"] != "renamed" for f in scripts):
        return []
    return scripts


def install(folder):
    # Two first runs at the same time would install into one npx cache folder.
    with INSTALL:
        if not installed:
            subprocess.run(["npx", "--yes", ESBUILD, "--version"], cwd=folder, capture_output=True, timeout=120)
            installed.append(ESBUILD)


def same_output(pairs):
    """[(path, before, after)] -> True if every file compiles to the same JavaScript.

    The compiler drops types and comments, so what is left is what runs. Reading the
    diff instead cannot tell a type from code: `a: b` is both.
    """
    with tempfile.TemporaryDirectory() as folder:
        # Numbers for names, so that no path from the PR reaches the disk or the command.
        names = [f"{i}{Path(path).suffix}" for i, (path, _, _) in enumerate(pairs)]
        for side, at in (("before", 1), ("after", 2)):
            (Path(folder) / side).mkdir()
            for name, pair in zip(names, pairs):
                (Path(folder) / side / name).write_bytes(pair[at])
        install(folder)
        run = subprocess.run(
            ["npx", "--yes", ESBUILD, *(f"{side}/{n}" for side in ("before", "after") for n in names),
             "--outdir=out", "--outbase=.", "--jsx=preserve", "--minify-whitespace",
             "--legal-comments=none", "--log-level=error"],
            cwd=folder, capture_output=True, text=True, timeout=120)
        if run.returncode:
            raise Problem("esbuild failed")

        def output(side):
            return [f.read_bytes() for f in sorted((Path(folder) / "out" / side).iterdir())]
        return output("before") == output("after")


def file_risk(files, total, types_only=False, note=None):
    """-> (level, label). File types can show that a PR is low risk, never that it is high."""
    # A rename counts as both paths: a file that moves into tests/ also leaves the product.
    paths = [p for f in files for p in (f["filename"], f.get("previous_filename")) if p]
    kinds = sorted({TYPES if types_only and kind_of(p) == SCRIPT else kind_of(p) for p in paths})
    if len(files) < total:
        return "normal", f"only {len(files)} of {total} files could be read"
    label = f"{kinds[0]} only" if len(kinds) == 1 else ", ".join(kinds) or "no files"
    if note:
        label += f" ({note})"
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


def rate(repo, files, total, checks, types_only=False, note=None):
    """-> (level, what changed, what Heimdall said or None)"""
    level, label = file_risk(files, total, types_only, note)
    impact, said = heimdall(checks)
    # Heimdall's "low" means that none of its rules apply. New logic stays "normal".
    if impact not in (None, "low"):
        level = impact
    if not said and repo.startswith("getsentry/"):
        said = "no Heimdall result"
    return level, label, said


def assess(*args):
    level, *reasons = rate(*args)
    return " · ".join(filter(None, [f"Risk: {level}", *reasons]))


def fetch(path, *args):
    run = subprocess.run(["gh", "api", path, *args], capture_output=True)
    if run.returncode:
        error = (run.stderr or run.stdout).decode(errors="replace").strip().splitlines()
        raise Problem(f"could not read {path}: {error[0] if error else 'no reason given'}")
    return run.stdout


def api(path):
    return json.loads(fetch(path))


def check_types(repo, pr, files, most=MOST):
    """-> (types_only, note). The note says why TypeScript files could not be checked."""
    scripts = to_compile(files)
    if not scripts:
        return False, None
    if len(scripts) > most:
        return False, "too many files to check for type-only changes"
    if not shutil.which("npx"):
        return False, "not checked for type-only changes: no npx"
    head = pr["head"]["sha"]

    def text(file, ref, missing):
        if file["status"] == missing:
            return b""
        return fetch(f"repos/{repo}/contents/{quote(file['filename'])}?ref={ref}", "-H", "Accept: application/vnd.github.raw")

    try:
        # The base branch moves on after a PR starts, so compare with the point where it started.
        base = api(f"repos/{repo}/compare/{pr['base']['sha']}...{head}?per_page=1")["merge_base_commit"]["sha"]
        with ThreadPoolExecutor(4) as pool:
            pairs = list(pool.map(lambda f: (f["filename"], text(f, base, "added"), text(f, head, "removed")), scripts))
        return same_output(pairs), None
    except (Problem, subprocess.TimeoutExpired) as problem:
        return False, f"not checked for type-only changes: {str(problem).splitlines()[0][:120]}"


def read(repo, number, pr=None):
    """-> (the PR, its files, its Heimdall checks)"""
    pr = pr or api(f"repos/{repo}/pulls/{number}")
    files, page = [], 1
    while batch := api(f"repos/{repo}/pulls/{number}/files?per_page=100&page={page}"):
        files += batch
        page += 1
        if len(batch) < 100:
            break
    checks = api(f"repos/{repo}/commits/{pr['head']['sha']}/check-runs?check_name=Heimdall%20PR%20risk")["check_runs"]
    return pr, files, checks


def main(argv):
    match = TARGET.match(argv[0]) if len(argv) == 1 else None
    if not match:
        raise Problem("usage: risk.py <PR link | owner/name#N>")
    repo, number = match.groups()
    pr, files, checks = read(repo, number)
    print(assess(repo, files, pr["changed_files"], checks, *check_types(repo, pr, files)))


if __name__ == "__main__":
    try:
        main(sys.argv[1:])
    except Problem as problem:
        sys.exit(f"error: {problem}")
