#!/usr/bin/env python3
"""Tests for pr_list.py. No network. Run: python3 skills/pr-list/scripts/test_pr_list.py"""

import contextlib
import io
import json
import re
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import pr_list


def pr(number, **over):
    return {
        "number": number, "title": f"PR {number}", "url": f"https://github.com/o/r/pull/{number}",
        "isDraft": False, "additions": 1, "deletions": 1, "reviewDecision": None, "headRefOid": "head",
        "repository": {"nameWithOwner": "o/r"}, "author": {"__typename": "User", "login": "ann"},
        "viewerLatestReview": None,
        "commits": {"nodes": [{"commit": {"statusCheckRollup": {"state": "SUCCESS"}}}]}, **over,
    }


def response(nodes, errors=None, headers="HTTP/2.0 200 OK"):
    body = {"data": {"search": {"issueCount": len(nodes), "nodes": nodes}}, "errors": errors or []}
    return f"{headers}\r\n\r\n{json.dumps(body)}"


def render(results):
    return pr_list.render(pr_list.ordered(results))


class Parse(unittest.TestCase):
    def test_blocked_prs_become_a_warning_with_the_link_that_fixes_it(self):
        saml = {"message": "no", "extensions": {"saml_failure": True}}
        sso = "HTTP/2.0 200 OK\r\nX-Github-Sso: required; url=https://github.com/orgs/o/sso?x=1"
        _, prs, warnings = pr_list.parse_response(response([pr(1), None], [saml], sso), "")
        self.assertEqual([p["number"] for p in prs], [1])
        self.assertIn("1 PRs are hidden", warnings[0])
        self.assertIn("(https://github.com/orgs/o/sso?x=1)", warnings[0])

    def test_an_empty_list_with_the_sso_header_warns(self):
        sso = "HTTP/2.0 200 OK\r\nX-Github-Sso: partial-results; organizations=1"
        _, _, warnings = pr_list.parse_response(response([], headers=sso), "")
        self.assertIn("PRs can be missing", warnings[0])

    def test_gh_failure_shows_its_reason(self):
        with self.assertRaisesRegex(pr_list.Problem, "not logged in"):
            pr_list.parse_response("", "not logged in\nmore")

    def test_view_page(self):
        html = '<script>{"savedView":{"name":"Mine","query":"is:open label:x"}}</script>'
        self.assertEqual(pr_list.parse_view(html, "o/r"), ("Mine", "repo:o/r is:pr is:open label:x"))
        with self.assertRaises(pr_list.Problem):
            pr_list.parse_view("<html>", "o/r")


class Fetch(unittest.TestCase):
    def fetch(self, repo_status):
        search = mock.Mock(stdout=response([]), stderr="", returncode=0)
        repo = mock.Mock(stdout="", stderr="gh: SAML", returncode=repo_status)
        with mock.patch.object(pr_list.shutil, "which", return_value="gh"), \
                mock.patch.object(pr_list.subprocess, "run", side_effect=[search, repo]):
            return pr_list.fetch("repo:o/r is:pr")[2]

    def test_an_empty_list_from_a_blocked_repo_warns(self):
        self.assertEqual(self.fetch(1), ["PRs can be missing: gh cannot read o/r (gh: SAML)"])

    def test_an_empty_list_from_a_readable_repo_does_not(self):
        self.assertEqual(self.fetch(0), [])


class Rest(unittest.TestCase):
    """GraphQL is blocked, o/r is attached to the session and o/closed is not."""

    BLOCKED = json.dumps({"message": "GitHub GraphQL is not available from Claude Code sessions"})

    def gh(self, command, **_):
        args = command[2:]
        text = " ".join(args)
        self.calls.append(text)

        def item(number, repo="o/r", **over):
            return {
                "number": number, "title": f"PR {number}", "html_url": f"https://github.com/{repo}/pull/{number}",
                "repository_url": f"https://api.github.com/repos/{repo}", "draft": False,
                "user": {"login": "junior[bot]", "type": "Bot"}, **over,
            }

        everything = [item(1), item(2), item(3), item(4, "o/closed")]
        review = {"user": {"login": "me"}, "state": "APPROVED", "commit_id": "head"}
        if args[0] == "graphql":
            return mock.Mock(stdout=f"HTTP/1.1 403 Forbidden\r\n\r\n{self.BLOCKED}", stderr="gh: no", returncode=1)
        if "search/issues" in text:
            found = everything
            for word, numbers in (("status:success", (1, 4)), ("status:failure", (2,)), ("review:approved", (2,))):
                if word in text:
                    found = [i for i in everything if i["number"] in numbers]
            body = {"total_count": len(found), "incomplete_results": False, "items": found}
        elif "repos/o/closed" in text:
            return mock.Mock(stdout="", stderr="gh: no access", returncode=1)
        elif "/reviews" in text:
            body = [review] if "pulls/3/" in text else []
        elif "/pulls/" in text:
            body = {"additions": 5, "deletions": 2, "head": {"sha": "head"}}
        else:
            body = {"login": "me"}
        return mock.Mock(stdout=json.dumps(body), stderr="", returncode=0)

    def setUp(self):
        self.calls = []
        for patch in (mock.patch.object(pr_list.shutil, "which", return_value="gh"),
                      mock.patch.object(pr_list.subprocess, "run", side_effect=self.gh)):
            patch.start()
            self.addCleanup(patch.stop)

    def test_a_blocked_graphql_gives_the_same_list_from_rest(self):
        text = render([("A", *pr_list.fetch("a OR b"))])
        self.assertIn("1. [o/r#1](https://github.com/o/r/pull/1) PR 1 · +5 -2 · junior (bot) · CI green", text)
        self.assertIn("Already approved:\n\n3. [o/r#2]", text)
        self.assertIn("Reviewed by you:\n\n4. [o/r#3](https://github.com/o/r/pull/3) PR 3 · +5 -2 · junior (bot) · CI runs or none", text)

    def test_an_unreadable_repo_keeps_its_prs_and_says_what_is_missing(self):
        _, prs, warnings = pr_list.fetch("a OR b")
        text = render([("A", 4, prs, warnings)])
        self.assertIn("o/closed#4](https://github.com/o/closed/pull/4) PR 4 · junior (bot) · CI green", text)
        self.assertIn("in o/closed:", text)

    def test_filters_apply_to_the_whole_search(self):
        pr_list.fetch("a OR b")
        self.assertTrue(any("q=(a OR b) is:pr status:success" in c for c in self.calls))

    def test_another_graphql_error_does_not_fall_back(self):
        with self.assertRaisesRegex(pr_list.Problem, "Bad credentials"):
            pr_list.parse_response('HTTP/2.0 401\r\n\r\n{"message": "Bad credentials"}', "")


class Render(unittest.TestCase):
    def test_numbers_run_through_the_lists_and_repeats_are_dropped(self):
        text = render([("A", 2, [pr(1), pr(2)], []), ("B", 2, [pr(2), pr(3)], [])])
        self.assertIn("1. [o/r#1]", text)
        self.assertIn("3. [o/r#3]", text)
        self.assertEqual(text.count("pull/2)"), 1)
        self.assertIn("**B** (2, 1 already above)", text)

    def test_order_and_groups(self):
        failing = {"nodes": [{"commit": {"statusCheckRollup": {"state": "FAILURE"}}}]}
        seen = {"state": "COMMENTED", "commit": {"oid": "head"}}
        old = {"state": "APPROVED", "commit": {"oid": "older"}}
        text = render([("A", 6, [
            pr(1, viewerLatestReview=seen), pr(2, isDraft=True), pr(3, commits=failing), pr(4, additions=90),
            pr(5, viewerLatestReview=old), pr(6, reviewDecision="APPROVED"),
        ], [])])
        order = [text.index(f"o/r#{n}]") for n in (5, 4, 3, 2, 6, 1)]
        self.assertEqual(order, sorted(order))

    def test_a_title_cannot_add_markup(self):
        text = render([("A", 1, [pr(1, title="x](https://evil) @ann\n2. `y`")], [])])
        self.assertIn(r"x\](https://evil) \@ann 2. \`y\`", text)


class Page(unittest.TestCase):
    def data(self, results):
        html = pr_list.html_page(pr_list.ordered(results), "2026-01-02T03:04:05+00:00", ["is:pr"] * len(results))
        self.assertNotIn("__DATA__", html)
        return html, json.loads(html.split('<script type="application/json" id="data">')[1].split("</script>")[0])

    def test_numbers_match_the_chat(self):
        results = [("A", 2, [pr(1, additions=50), pr(2)], []), ("B", 2, [pr(2), pr(3)], [])]
        _, data = self.data(results)
        rows = [r for part in data["lists"] for r in part["rows"]]
        self.assertEqual([(r["n"], r["ref"]) for r in rows], [(1, "o/r#2"), (2, "o/r#1"), (3, "o/r#3")])
        for r in rows:
            self.assertIn(f"{r['n']}. [{r['ref']}]", render(results))

    def test_a_title_cannot_end_the_script(self):
        title = "</script><script>alert(1)</script>"
        html, data = self.data([("A", 1, [pr(1, title=title)], [])])
        self.assertNotIn("alert(1)</script>", html)
        self.assertEqual(data["lists"][0]["rows"][0]["title"], title)

    def test_guide_names_every_pr_skill(self):
        here = Path(__file__).parent
        skills = {folder.name for folder in here.parents[1].glob("pr-*")}
        self.assertEqual(set(re.findall(r"<code>/([\w-]+)", (here / "page.html").read_text())), skills)

    def test_one_list_of_my_own_names_the_page(self):
        for args, title in {("me", "teams"): "PR list", ("mine",): "PR list", ("Flaky",): "PR list: Flaky",
                            ("Flaky", "mine"): "PR list"}.items():
            searches = [pr_list.resolve(a, {"Flaky": "is:pr label:flaky"}) for a in args]
            self.assertEqual(pr_list.page_title(args, searches), title)
        page = pr_list.html_page([], "2026-01-02T03:04:05+00:00", [], "PR list: </title><b>", ["my list"])
        self.assertIn("<title>PR list: &lt;/title&gt;&lt;b&gt;</title>", page)
        self.assertIn("/pr-list 'my list' as a page", page)

    def test_list_takes_a_view_link(self):
        link = "https://github.com/o/r/issues/views/abc"
        body = io.BytesIO(b'"savedView":{"name":"Flaky","query":"is:open label:flaky"}')
        with mock.patch("urllib.request.urlopen", return_value=body):
            self.assertEqual(pr_list.resolve(link, {}), ("Flaky", "repo:o/r is:pr is:open label:flaky"))

    def test_searches_without_or(self):
        for query, parts in {
            pr_list.BUILT_IN["me"][1]: [f"user-review-requested:@me {pr_list.OPEN}", f"assignee:@me {pr_list.OPEN}"],
            pr_list.BUILT_IN["teams"][1]: [pr_list.BUILT_IN["teams"][1]],
            "(a:1 OR b:2) (c:3 OR d:4)": [], "a:1 OR b:2": [], "(a:1 OR b:2) c:3 OR d:4": [],
        }.items():
            self.assertEqual(pr_list.simple_searches(query), parts, query)

    def test_notes_are_plain_text(self):
        _, data = self.data([("A", 0, [], ["PRs are hidden. [Give gh access](https://github.com/x?token=1)"])])
        self.assertEqual(data["lists"][0]["notes"], ["PRs are hidden."])


class Risk(unittest.TestCase):
    def rated(self, *paths, change="MODIFIED", total=None, runs=(), **over):
        commit = {"statusCheckRollup": {"state": "SUCCESS"}, "checkSuites": {"nodes": [{"checkRuns": {"nodes": list(runs)}}]}}
        one = pr(1, baseRefOid="base", changedFiles=len(paths) if total is None else total,
                 files={"nodes": [{"path": p, "changeType": change} for p in paths]},
                 commits={"nodes": [{"commit": commit}]}, **over)
        pr_list.add_risk([one])
        return pr_list.risk_of(one)

    def test_low_and_normal(self):
        self.assertEqual(self.rated("a.md", "tests/a.py"), "low risk: docs, tests")
        self.assertEqual(self.rated("a.py"), "")
        self.assertEqual(self.rated("a.md", total=200), "")
        self.assertEqual(self.rated("tests/a.py", change="DELETED"), "")
        self.assertEqual(self.rated("tests/a.py", change="RENAMED"), "")

    def test_high_names_the_rule(self):
        run = {"databaseId": 1, "status": "COMPLETED", "conclusion": "FAILURE", "title": "High impact",
               "summary": "<summary>x (rule ID <code>billing</code>)</summary><!-- heimdall-impact:high -->"}
        self.assertEqual(self.rated("tests/a.py", runs=[run]), "high risk: Heimdall: High impact (billing)")

    def test_heimdall_alone_does_not_fail_ci(self):
        heimdall = {"app": {"slug": "sentry-heimdall"}, "status": "completed", "conclusion": "failure"}
        def run(status, conclusion=None):
            return {"app": {"slug": "github-actions"}, "status": status, "conclusion": conclusion}
        good, bad = run("completed", "success"), run("completed", "failure")
        for runs, statuses, ci in [([heimdall, good], [], "CI green"), ([heimdall, bad], [], "CI fails"),
                                   ([heimdall, run("in_progress")], [], "CI runs"), ([heimdall], [{"state": "error"}], "CI fails"),
                                   ([heimdall, *[good] * 99, bad], [], "CI fails")]:
            def api(path):
                page = int(path.rsplit("=", 1)[1])
                return {"statuses": statuses} if "/status?" in path else {"total_count": len(runs), "check_runs": runs[(page - 1) * 100:page * 100]}
            one = pr(1, rest={"head": {"sha": "h"}, "changed_files": 1}, commits={"nodes": [{"commit": {"statusCheckRollup": {"state": "FAILURE"}}}]})
            with mock.patch.object(pr_list.risk, "read", return_value=(one["rest"], [], [])), \
                 mock.patch.object(pr_list.risk, "check_types", return_value=(False, None)), \
                 mock.patch.object(pr_list.risk, "rate", return_value=("high", "", "Heimdall: High impact")), \
                 mock.patch.object(pr_list.risk, "api", side_effect=api):
                pr_list.add_risk([one])
            self.assertEqual((pr_list.ci_of(one), pr_list.risk_of(one)), (ci, "high risk: Heimdall: High impact"))

    def test_a_types_only_pr_is_low(self):
        with mock.patch.object(pr_list.risk, "check_types", return_value=(True, None)):
            self.assertEqual(self.rated("a.tsx"), "low risk: types or comments only")

    def test_files_that_cannot_be_read_show_nothing(self):
        one = pr(1)
        with mock.patch.object(pr_list.risk, "read", side_effect=pr_list.risk.Problem("no")):
            pr_list.add_risk([one])
            self.assertEqual(pr_list.risk_of(one), "")
            pr_list.add_risk([{**one, "rest": {"head": {}}}])

    def test_order_and_line(self):
        low = pr(2, additions=90, risk=("low", "docs only"))
        high = pr(3, risk=("high", "Heimdall: High impact"))
        out = render([("A", 3, [high, pr(1), low], [])])
        self.assertLess(out.index("o/r#2"), out.index("o/r#1"))
        self.assertLess(out.index("o/r#1"), out.index("o/r#3"))
        self.assertIn("CI green · **low risk: docs only**", out)


class Searches(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        patch = mock.patch.object(pr_list, "CONFIG", Path(tmp.name) / "new" / "searches.json")
        patch.start()
        self.addCleanup(patch.stop)

    def run_main(self, *args):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            pr_list.main(list(args))
        return out.getvalue()

    def test_add_use_and_remove(self):
        self.run_main("add", "Docs", "repo:o/r label:docs")
        self.assertEqual(pr_list.resolve("docs", pr_list.load()), ("Docs", "is:pr repo:o/r label:docs"))
        self.run_main("remove", "Docs")
        self.assertEqual(self.run_main("searches").strip(), "No saved searches.")

    def test_a_mistyped_name_is_not_used_as_a_search(self):
        with self.assertRaisesRegex(pr_list.Problem, "No saved search"):
            pr_list.resolve("dcos", {"Docs": "is:pr"})

    def test_built_in_names_are_kept(self):
        with self.assertRaisesRegex(pr_list.Problem, "built-in"):
            self.run_main("add", "me", "is:open")


if __name__ == "__main__":
    unittest.main()
