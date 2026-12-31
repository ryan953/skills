#!/usr/bin/env python3
import shutil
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


class Types(unittest.TestCase):
    def test_types_only_is_low(self):
        changed = files("a.tsx", "tests/b.spec.tsx")
        self.assertEqual(risk.assess("o/r", changed, 2, [], True), "Risk: low · tests, types or comments")
        self.assertEqual(risk.assess("o/r", changed, 2, [], False, "no npx"), "Risk: normal · JS/TS/CSS, tests (no npx)")

    def test_high_still_wins(self):
        self.assertIn("Risk: high", risk.assess("o/r", files("a.ts"), 1, [check("high", "High impact")], True))

    def test_only_compiles_when_it_can_change_the_answer(self):
        names = lambda changed: [f["filename"] for f in risk.to_compile(changed)]
        self.assertEqual(names(files("a.ts", "b.md")), ["a.ts"])
        self.assertEqual(names(files("a.ts", "b.py")), [])
        self.assertEqual(names(files("a.ts", "b.css")), [])
        self.assertEqual(names(files("a.ts", status="renamed")), [])


@unittest.skipUnless(shutil.which("npx"), "needs npx")
class Compile(unittest.TestCase):
    def same(self, before, after, path="a.tsx"):
        return risk.same_output([(path, before.encode(), after.encode())])

    def test_types_and_comments(self):
        for before, after in [
            ("type P = {r: React.MutableRefObject<boolean>};", "type P = {r: React.RefObject<boolean>};"),
            ("export const f = (a) => a;", "// why\nexport const f = (a: string): string => a;"),
            ("const a = b as any;\nuse(a);", "const a = b satisfies X;\nuse(a);"),
            ("const a = <A b={c} />;use(a)", "const a = <A b={c!} />;use(a)"),
            ("import {A} from './a';let x: A;use(x)", "import type {A} from './a';let x: A;use(x)"),
            ("", "export interface A {b: string}"),
        ]:
            self.assertTrue(self.same(before, after), after)

    def test_code(self):
        for before, after in [
            ("use({a: b})", "use({a: c})"),
            ("const a = <A>one</A>;use(a)", "const a = <A>two</A>;use(a)"),
            ("enum A {B = 1}use(A)", "enum A {B = 2}use(A)"),
            ("use('a // b')", "use('a // c')"),
            ("", "export const a = 1;"),
        ]:
            self.assertFalse(self.same(before, after), after)

    def test_broken_code_is_not_called_safe(self):
        with self.assertRaises(risk.Problem):
            self.same("let a", "let let let")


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
