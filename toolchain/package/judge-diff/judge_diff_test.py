"""一時的な git repository で judge-diff を実行したときの出力の確認

usage: python3 judge_diff_test.py [judge_diff.py の path]
"""

import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(sys.argv.pop(1) if len(sys.argv) > 1 else Path(__file__).with_name("judge_diff.py")).resolve()
GIT_ENV = {
    "GIT_CONFIG_GLOBAL": os.devnull,
    "GIT_CONFIG_NOSYSTEM": "1",
    "GIT_AUTHOR_NAME": "t",
    "GIT_AUTHOR_EMAIL": "t@example.invalid",
    "GIT_COMMITTER_NAME": "t",
    "GIT_COMMITTER_EMAIL": "t@example.invalid",
}


class JudgeDiffTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.repo = Path(self.tmp.name)
        self.env = {**os.environ, **GIT_ENV}
        self.git("init", "-q", "-b", "main")

    def tearDown(self):
        self.tmp.cleanup()

    def git(self, *args):
        return subprocess.run(["git", *args], cwd=self.repo, env=self.env, check=True, capture_output=True, text=True).stdout.strip()

    def write(self, path, text):
        target = self.repo / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(text)

    def commit(self, files):
        for path, text in files.items():
            self.write(path, text)
        self.git("add", "-A")
        self.git("commit", "-q", "-m", "base")
        return self.git("rev-parse", "HEAD")

    def judge(self, base):
        p = subprocess.run([sys.executable, str(SCRIPT), base], cwd=self.repo, env=self.env, capture_output=True, text=True)
        self.assertEqual(p.returncode, 0, p.stderr)
        return p.stdout

    def test_reports_nothing_in_one_line_when_no_judge_changed(self):
        base = self.commit({"src/app.py": "x = 1\n"})
        self.write("src/app.py", "x = 2\n")
        short = self.git("rev-parse", "--short", base)
        self.assertEqual(self.judge(base), f"judge-diff: 候補なし（比較元 {short}）\n")

    def test_a_file_that_is_not_utf8_is_still_judged(self):
        test = self.repo / "tests/AppTests.cs"
        test.parent.mkdir()
        test.write_bytes("// 今の動作\nAssert.Equal(3, Add(1, 2));\n".encode("cp932"))
        base = self.commit({"src/app.cs": "int x = 1;\n"})
        test.write_bytes("// 直した動作\nAssert.Equal(4, Add(1, 2));\n".encode("cp932"))
        out = self.judge(base)
        self.assertIn("tests/AppTests.cs", out)
        self.assertIn("Assert.Equal(3, Add(1, 2));", out)

    def test_formatter_split_of_an_assertion_is_not_a_change(self):
        base = self.commit({"src/app.test.ts": "test('a', () => {\n  expect(compute(1, 2)).toBe(3);\n});\n"})
        self.write("src/app.test.ts", "test('a', () => {\n  expect(compute(1, 2))\n    .toBe(3);\n});\n")
        self.assertIn("候補なし", self.judge(base))

    def test_formatter_join_is_ignored_but_a_removed_assertion_still_reported(self):
        base = self.commit({
            "tests/test_app.py": "def test_a():\n    assert compute(\n        1, 2\n    ) == 3\n    assert other() == 4\n",
        })
        self.write("tests/test_app.py", "def test_a():\n    assert compute(1, 2) == 3\n")
        out = self.judge(base)
        self.assertIn("消えた assertion: assert other() == 4", out)
        self.assertNotIn("compute", out)

    def test_assertion_module_calls_are_counted(self):
        base = self.commit({
            "test/sum.test.mjs": 'test("a", () => {\n  assert.equal(sum(1, 2), 3);\n  assert.match(name(), /x/);\n});\n',
            "sum_test.go": "func TestSum(t *testing.T) {\n\tassert.Equal(t, 3, Sum(1, 2))\n}\n",
        })
        self.write("test/sum.test.mjs", 'test("a", () => {\n  assert.match(name(), /y/);\n});\n')
        self.write("sum_test.go", "func TestSum(t *testing.T) {}\n")
        out = self.judge(base)
        self.assertIn("test/sum.test.mjs（変更、+1 -2、assertion +1 -2）", out)
        self.assertIn("消えた assertion: assert.equal(sum(1, 2), 3);", out)
        self.assertIn("消えた assertion: assert.Equal(t, 3, Sum(1, 2))", out)

    def test_commented_out_assertion_is_still_removed(self):
        base = self.commit({"src/app.test.ts": "test('a', () => {\n  expect(compute()).toBe(3);\n});\n"})
        self.write("src/app.test.ts", "test('a', () => {\n  // expect(compute()).toBe(3);\n});\n")
        self.assertIn("消えた assertion: expect(compute()).toBe(3);", self.judge(base))

    def test_prose_documents_are_not_candidates(self):
        files = {
            "tests/README.md": "expect(x).toBe(1)\n",
            "fixtures/docs/guide.txt": "assert x\n",
            "src/README": "assert(x)\n",
            "CHANGELOG.md": "- assert x\n",
        }
        base = self.commit(files)
        for path in files:
            self.write(path, "rewritten\n")
        self.assertIn("候補なし", self.judge(base))

    def test_prose_declared_judge_at_base_is_a_candidate(self):
        base = self.commit({".gitattributes": "tests/README.md judge\n", "tests/README.md": "expect(x).toBe(1)\n"})
        self.write("tests/README.md", "rewritten\n")
        self.git("rm", "-q", "--cached", ".gitattributes")
        (self.repo / ".gitattributes").unlink()
        out = self.judge(base)
        self.assertIn("- [宣言した判定器] tests/README.md", out)
        self.assertIn("消えた assertion: expect(x).toBe(1)", out)

    def test_test_file_under_docs_tree_is_still_a_candidate(self):
        base = self.commit({"docs/examples/app_test.go": "func TestA(t *testing.T) { assert(t, 1) }\n"})
        self.write("docs/examples/app_test.go", "func TestA(t *testing.T) {}\n")
        self.assertIn("- [テスト] docs/examples/app_test.go", self.judge(base))


if __name__ == "__main__":
    unittest.main()
