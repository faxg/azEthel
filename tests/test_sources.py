import shutil
import tempfile
import unittest
from pathlib import Path

from azethel.sources import CheckError, Source, resolve, run


@unittest.skipUnless(shutil.which("git"), "Git is required")
class SourceTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        path = Path(temp.name)
        self.git = lambda *args: run(["git", *args], cwd=path)
        self.git("init", "--quiet", "--initial-branch=main")
        (path / "Dockerfile").write_text("FROM scratch\n", encoding="utf-8")
        self.git("add", "Dockerfile")
        self.git("-c", "user.name=Test", "-c", "user.email=test@example.com",
                 "commit", "--quiet", "-m", "Build contract")
        self.commit = self.git("rev-parse", "HEAD")
        self.git("-c", "user.name=Test", "-c", "user.email=test@example.com",
                 "tag", "-am", "release", "release")
        self.source = Source("example", path.as_uri(), "refs/tags/release", self.commit, ("Dockerfile",))

    def test_resolves_annotated_tag_and_full_sha(self):
        self.assertEqual(resolve(self.source, None), self.commit)
        self.assertEqual(resolve(self.source, self.commit.upper()), self.commit)

    def test_rejects_missing_sha_and_ambiguous_ref(self):
        with self.assertRaisesRegex(CheckError, "Could not fetch"):
            resolve(self.source, "0" * 40)
        self.git("branch", "release")
        with self.assertRaisesRegex(CheckError, "ambiguous"):
            resolve(self.source, "release")
        self.assertEqual(resolve(self.source, "refs/heads/release"), self.commit)

    def test_rejects_changed_pin_and_incompatible_source_layout(self):
        wrong_commit = Source("example", self.source.url, self.source.default_ref, "0" * 40, ())
        with self.assertRaisesRegex(CheckError, "not expected"):
            resolve(wrong_commit, None)
        wrong_layout = Source("example", self.source.url, self.source.default_ref, self.commit, ("absent",))
        with self.assertRaisesRegex(CheckError, "lacks required file"):
            resolve(wrong_layout, None)

    def test_rejects_missing_build_contract_marker(self):
        source = Source("example", self.source.url, self.source.default_ref, self.commit,
                        ("Dockerfile",), (("Dockerfile", ("NOT PRESENT",)),))
        with self.assertRaisesRegex(CheckError, "lacks build contract"):
            resolve(source, None)
