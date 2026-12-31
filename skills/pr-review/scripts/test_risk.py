#!/usr/bin/env python3
import sys
import unittest
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).parent))
import risk


def files(*paths, status="modified"):
    return [{"filename": p, "status": status} for p in paths]


def check(impact="low", title="Low impact", rules="", app="sentry-heimdall", **over):
    summary = f"{rules}\n<!-- heimdall-impact:{impact} -->" if impact else "an error"
    return {"id": 1, "app": {"slug": app}, "status": "completed", "conclusion": "success",
            "output": {"title": title, "summary": summary}, **over}


def assess(changed, checks=(), repo="getsentry/sentry", total=None):
    return risk.assess(repo, changed, len(changed) if total is None else total, list(checks))


class Kinds(unittest.TestCase):
    def test_kinds(self):
        for path, kind in {
            "docs/setup.md": "docs", "README.md": "docs",
            "tests/sentry/test_api.py": "tests", "static/app/a.spec.tsx": "tests", "src/conftest.py": "tests",
            "static/app/a.tsx": "JS/TS/CSS", "static/app/types.d.ts": "type declarations",
            "src/sentry/api.py": "other code", "src/latest/thing.py": "other code",
            "src/sentry/migrations/0001_a.py": "migrations",
            ".github/workflows/test.yml": "CI", ".github/workflows/README.md": "CI",
            "requirements-dev.txt": "dependencies", "pnpm-lock.yaml": "dependencies", "uv.lock": "dependencies",
            "AGENTS.md": "agent instructions", "skills/a/SKILL.md": "agent instructions",
        }.items():
            self.assertEqual(risk.kind_of(path), kind, path)


class Files(unittest.TestCase):
    def level(self, *args, **kwargs):
        return assess(*args, repo="o/r", **kwargs)

    def test_only_docs_and_tests_are_low(self):
        self.assertEqual(self.level(files("a.md")), "Risk: low · docs only")
        self.assertEqual(self.level(files("a.md", "tests/a.py")), "Risk: low · docs, tests")
        self.assertEqual(self.level(files("a.tsx")), "Risk: normal · JS/TS/CSS only")
        self.assertEqual(self.level(files("a.md", "a.py")), "Risk: normal · docs, other code")

    def test_removed_tests_are_not_low(self):
        self.assertEqual(self.level(files("tests/a.py", status="removed")), "Risk: normal · tests only, removes test files")

    def test_a_move_out_of_the_product_is_not_low(self):
        moved = [{"filename": "tests/a.py", "previous_filename": "src/a.py", "status": "renamed"}]
        self.assertEqual(self.level(moved), "Risk: normal · other code, tests")

    def test_missing_files_are_not_low(self):
        self.assertEqual(self.level(files("a.md"), total=2), "Risk: normal · only 1 of 2 files could be read")
        self.assertEqual(self.level([]), "Risk: normal · no files")


class Heimdall(unittest.TestCase):
    HIGH = ('<summary>Charges (rule ID <code>billing-and-entitlements</code>)</summary>x'
            '<summary>Order (rule ID <code>deploy-order-dependency</code>) · <i>could not be ruled out</i></summary>')

    def test_high_wins_over_file_types(self):
        high = check("high", "High impact, needs a human approval", self.HIGH)
        self.assertEqual(assess(files("tests/a.py"), [high]),
                         "Risk: high · tests only · Heimdall: High impact, needs a human approval "
                         "(billing-and-entitlements, maybe deploy-order-dependency)")

    def test_low_does_not_make_new_logic_low(self):
        self.assertEqual(assess(files("a.py"), [check()]), "Risk: normal · other code only · Heimdall: Low impact")

    def test_no_result_is_said(self):
        self.assertIn("no Heimdall result", assess(files("a.md")))
        self.assertIn("Heimdall still runs", assess(files("a.md"), [check(status="in_progress")]))
        self.assertIn("Heimdall gave no impact", assess(files("a.md"), [check(impact=None)]))

    def test_another_app_cannot_pose_as_heimdall(self):
        self.assertIn("no Heimdall result", assess(files("a.md"), [check(app="github-actions")]))

    def test_newest_run_counts(self):
        self.assertIn("Risk: high", assess(files("a.md"), [check("high", "High impact", id=2), check(id=1)]))


if __name__ == "__main__":
    unittest.main()
