#!/usr/bin/env python3
"""Tests for pr_list.py. No network. Run: python3 skills/pr-list/scripts/test_pr_list.py"""

import contextlib
import io
import json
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


class Render(unittest.TestCase):
    def test_numbers_run_through_the_lists_and_repeats_are_dropped(self):
        text = pr_list.render([("A", 2, [pr(1), pr(2)], []), ("B", 2, [pr(2), pr(3)], [])])
        self.assertIn("1. [o/r#1]", text)
        self.assertIn("3. [o/r#3]", text)
        self.assertEqual(text.count("pull/2)"), 1)
        self.assertIn("**B** (2, 1 already above)", text)

    def test_order_and_groups(self):
        failing = {"nodes": [{"commit": {"statusCheckRollup": {"state": "FAILURE"}}}]}
        seen = {"state": "COMMENTED", "commit": {"oid": "head"}}
        old = {"state": "APPROVED", "commit": {"oid": "older"}}
        text = pr_list.render([("A", 6, [
            pr(1, viewerLatestReview=seen), pr(2, isDraft=True), pr(3, commits=failing), pr(4, additions=90),
            pr(5, viewerLatestReview=old), pr(6, reviewDecision="APPROVED"),
        ], [])])
        order = [text.index(f"o/r#{n}]") for n in (5, 4, 3, 2, 6, 1)]
        self.assertEqual(order, sorted(order))

    def test_a_title_cannot_add_markup(self):
        text = pr_list.render([("A", 1, [pr(1, title="x](https://evil) @ann\n2. `y`")], [])])
        self.assertIn(r"x\](https://evil) \@ann 2. \`y\`", text)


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
