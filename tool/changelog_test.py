#!/usr/bin/env python3
"""Tests du journal à fragments."""

import datetime as dt
import importlib.util
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SPEC = importlib.util.spec_from_file_location(
    "changelog", Path(__file__).with_name("changelog.py")
)
changelog = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(changelog)


def write(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")


PREAMBLE = """# Journal des versions

Avant une release, rassemblez les fragments.

## 2026.11.9

- Activity counts an episode on the day it was marked played.

"""


class ChangelogTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.changelog = self.root / "CHANGELOG.md"
        self.fragments = self.root / "changelog.d"
        write(self.changelog, PREAMBLE)
        self.fragments.mkdir()

    def tearDown(self):
        self.tmp.cleanup()

    def add(self, name, text):
        write(self.fragments / name, text)

    def collected(self, today, released):
        return changelog.collect(
            self.changelog,
            self.fragments,
            today,
            released,
            self.root,
        )

    def test_same_month_bumps_the_patch_when_the_last_release_is_tagged(self):
        self.add("export.md", "Exporting the database writes the file in pieces.")
        version = self.collected(dt.date(2026, 11, 19), lambda _version: True)
        self.assertEqual(version, "2026.11.10")
        text = self.changelog.read_text(encoding="utf-8")
        self.assertIn("## 2026.11.10\n\n- Exporting the database writes the file in pieces.\n\n## 2026.11.9", text)
        self.assertEqual(list(self.fragments.iterdir()), [])

    def test_a_new_month_starts_at_zero(self):
        self.add("windows.md", "The GitHub release includes a Windows installer.")
        version = self.collected(dt.date(2026, 12, 1), lambda _version: True)
        self.assertEqual(version, "2026.12.0")

    def test_an_unreleased_heading_receives_the_new_fragments(self):
        self.add("first.md", "First change.")
        self.collected(dt.date(2026, 11, 19), lambda _version: True)
        self.add("second.md", "Second change.")
        version = self.collected(dt.date(2026, 11, 20), lambda version: version != "2026.11.10")
        self.assertEqual(version, "2026.11.10")
        text = self.changelog.read_text(encoding="utf-8")
        self.assertIn("- First change.\n\n- Second change.", text)
        self.assertEqual(text.count("## 2026.11.10"), 1)

    def test_a_blank_line_stays_one_bullet(self):
        self.add("listen.md", "Listening language follows the phone.\n\nIt updates when the phone language changes.")
        self.collected(dt.date(2026, 11, 19), lambda _version: True)
        notes = changelog.notes_for("2026.11.10", self.changelog)
        self.assertEqual(
            notes,
            ["Listening language follows the phone. It updates when the phone language changes."],
        )

    def test_fragments_are_ordered_by_filename(self):
        self.add("b.md", "Second.")
        self.add("a.md", "First.")
        self.collected(dt.date(2026, 11, 19), lambda _version: True)
        notes = changelog.notes_for("2026.11.10", self.changelog)
        self.assertEqual(notes, ["First.", "Second."])

    def test_an_empty_fragment_is_refused(self):
        self.add("empty.md", " \n")
        with self.assertRaises(SystemExit):
            self.collected(dt.date(2026, 11, 19), lambda _version: True)

    def test_a_capitalized_filename_is_refused(self):
        self.add("Export.md", "Export.")
        with self.assertRaises(SystemExit):
            changelog.fragment_paths(self.fragments)

    def test_notes_missing_from_a_published_release_open_the_next_version(self):
        write(
            self.changelog,
            "# Journal\n\n## 2026.11.10\n\n- Kept.\n- Fresh.\n\n## 2026.11.9\n\n- Older.\n",
        )
        version = changelog.carry_unpublished(
            self.changelog,
            "- Kept.\n",
            dt.date(2026, 11, 20),
        )
        self.assertEqual(version, "2026.11.11")
        releases = changelog.load(self.changelog)
        self.assertEqual(releases[0], ("2026.11.11", ["Fresh."]))
        self.assertEqual(releases[1], ("2026.11.10", ["Kept."]))

    def test_an_unchanged_published_release_stays_put(self):
        write(self.changelog, "# Journal\n\n## 2026.11.10\n\n- Kept.\n")
        version = changelog.carry_unpublished(
            self.changelog,
            "- Kept.\n",
            dt.date(2026, 11, 20),
        )
        self.assertIsNone(version)
        self.assertEqual(changelog.load(self.changelog)[0][0], "2026.11.10")

    def test_check_release_names_the_fragments_still_there(self):
        self.add("export.md", "Export.")
        changelog.check_release(self.fragments)

    def test_the_repository_changelog_still_parses(self):
        releases = changelog.load()
        self.assertGreaterEqual(len(releases), 1)
        self.assertRegex(releases[0][0], changelog.VERSION_RE)
        self.assertGreaterEqual(len(releases[0][1]), 1)


class PullRequestTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        subprocess.run(["git", "init", "-q", "-b", "develop"], cwd=self.root, check=True)
        write(self.root / "README.md", "podavio\n")
        self.commit("base")
        subprocess.run(["git", "checkout", "-q", "-b", "feature"], cwd=self.root, check=True)

    def tearDown(self):
        self.tmp.cleanup()

    def commit(self, message):
        subprocess.run(["git", "add", "-A"], cwd=self.root, check=True)
        subprocess.run(
            [
                "git",
                "-c",
                "user.email=test@example.com",
                "-c",
                "user.name=Test",
                "commit",
                "-q",
                "-m",
                message,
            ],
            cwd=self.root,
            check=True,
        )

    def test_a_fragment_is_accepted(self):
        write(self.root / "changelog.d" / "export.md", "Export writes the file in pieces.\n")
        self.commit("Export the database")
        changelog.check_pr("develop", root=self.root)

    def test_a_title_skip_is_accepted_without_a_fragment(self):
        write(self.root / "tool" / "ci" / "note.sh", "echo ok\n")
        self.commit("Fix the linux package fetch")
        changelog.check_pr("develop", title="Fix apt [skip changelog]", root=self.root)

    def test_a_label_skip_is_accepted(self):
        write(self.root / "README.md", "docs\n")
        self.commit("Clarify the readme")
        changelog.check_pr("develop", labels=["skip-changelog"], root=self.root)

    def test_a_missing_fragment_is_refused(self):
        write(self.root / "lib" / "main.dart", "void main() {}\n")
        self.commit("Add a button")
        with self.assertRaises(SystemExit):
            changelog.check_pr("develop", root=self.root)


class BetaVersionTest(unittest.TestCase):
    def test_a_beta_sits_between_the_installed_release_and_the_next_stable(self):
        installed = 2026 * 10000 + 11 * 100 + 21
        beta = changelog.android_version_code("2026.12.0", 1)
        stable = changelog.android_version_code("2026.12.0")
        self.assertEqual(stable, 2026 * 1_000_000 + 12 * 10_000)
        self.assertGreater(beta, installed)
        self.assertLess(beta, stable)

    def test_the_next_patch_still_replaces_its_betas(self):
        previous = changelog.android_version_code("2026.12.0")
        beta = changelog.android_version_code("2026.12.1", 1)
        stable = changelog.android_version_code("2026.12.1")
        self.assertGreater(beta, previous)
        self.assertLess(beta, stable)
        self.assertEqual(
            changelog.windows_product_version("2026.12.1", 1),
            "26.12.1",
        )
        self.assertEqual(changelog.windows_product_version("2026.12.0"), "26.12.0")
        self.assertEqual(changelog.windows_product_version("2026.12.1"), "26.12.10")

    def test_a_december_beta_stays_before_the_december_release_on_windows(self):
        windows = changelog.windows_product_version("2026.12.0", 1, "2026.11.21")
        self.assertEqual(windows, "26.11.211")
        installed = tuple(int(part) for part in "26.11.21".split("."))
        beta = tuple(int(part) for part in windows.split("."))
        self.assertLess(installed, beta)
        self.assertLess(beta, (26, 12, 0))

    def test_beta_tags_follow_the_ones_already_published(self):
        releases = [("2026.11.21", ["Shipped."])]
        today = dt.date(2026, 12, 14)
        self.assertEqual(
            changelog.beta_tag(releases, today, [], True),
            "2026.12.0-beta.1",
        )
        self.assertEqual(
            changelog.beta_tag(
                releases,
                today,
                ["2026.12.0-beta.1 android-arm64", "2026.11.21"],
                True,
            ),
            "2026.12.0-beta.2",
        )
        self.assertEqual(
            changelog.beta_tag(
                releases,
                today,
                ["podavio-2026.12.0-beta.1-android-arm64", "android"],
                True,
            ),
            "2026.12.0-beta.2",
        )
        open_release = [("2026.12.0", ["In progress."]), ("2026.11.21", ["Shipped."])]
        self.assertEqual(
            changelog.beta_tag(open_release, today, [], False),
            "2026.12.0-beta.1",
        )
        with self.assertRaises(SystemExit):
            changelog.beta_tag(
                releases,
                today,
                [f"2026.12.0-beta.{number} android-arm64" for number in range(1, 100)],
                True,
            )

    def test_an_android_beta_ten_does_not_need_a_windows_number(self):
        android, windows = changelog.release_build_ids("2026.12.5-beta.10")
        self.assertEqual(android, changelog.android_version_code("2026.12.5", 10))
        self.assertIsNone(windows)
        result = subprocess.run(
            [
                sys.executable,
                str(Path(changelog.__file__)),
                "build-ids",
                "2026.12.5-beta.10",
            ],
            cwd=changelog.ROOT,
            capture_output=True,
            text=True,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.splitlines(), [str(android)])

    def test_a_windows_beta_ten_is_still_refused_when_the_patch_is_not_zero(self):
        message = (
            "Windows n'a de place que pour neuf bêtas de 2026.12.5. "
            "Publiez la version stable avant une nouvelle bêta Windows."
        )
        with self.assertRaises(SystemExit) as raised:
            changelog.release_build_ids("2026.12.5-beta.10", windows=True)
        self.assertEqual(str(raised.exception), message)
        result = subprocess.run(
            [
                sys.executable,
                str(Path(changelog.__file__)),
                "build-ids",
                "--windows",
                "2026.12.5-beta.10",
            ],
            cwd=changelog.ROOT,
            capture_output=True,
            text=True,
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(result.stderr.strip(), message)

    def test_a_stable_release_still_gets_its_windows_number(self):
        android, windows = changelog.release_build_ids("2026.12.5", windows=True)
        self.assertEqual(android, changelog.android_version_code("2026.12.5"))
        self.assertEqual(windows, changelog.windows_product_version("2026.12.5"))
        result = subprocess.run(
            [
                sys.executable,
                str(Path(changelog.__file__)),
                "build-ids",
                "--windows",
                "2026.12.5",
            ],
            cwd=changelog.ROOT,
            capture_output=True,
            text=True,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.splitlines(), [str(android), windows])

    def test_a_debug_build_uses_the_same_base_as_the_beta(self):
        releases = [("2026.11.21", ["Shipped."])]
        today = dt.date(2026, 12, 15)
        name, code = changelog.debug_version(releases, today, True)
        self.assertEqual(name, "2026.12.0-debug")
        self.assertEqual(code, changelog.android_version_code("2026.12.0"))
        open_name, open_code = changelog.debug_version(
            [("2026.12.0", ["In progress."])],
            today,
            False,
        )
        self.assertEqual(open_name, "2026.12.0-debug")
        self.assertEqual(open_code, code)


if __name__ == "__main__":
    unittest.main()
