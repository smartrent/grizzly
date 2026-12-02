#!/usr/bin/env python3
import copy
import pathlib
import subprocess
import tempfile
import unittest

from parity_source_manifest import snapshot, verify


class SourceManifestTest(unittest.TestCase):
    def test_git_aware_snapshot_and_dirty_source_detection(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            def git(*args):
                subprocess.run(["git", "-C", directory, *args], check=True,
                               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            git("init")
            (root / ".gitignore").write_text("generated\n")
            (root / "source").write_text("before")
            git("add", ".")
            git("-c", "user.name=Test", "-c", "user.email=test@example.invalid",
                "commit", "-m", "test fixture")
            (root / "untracked").write_text("also an input")
            (root / "generated").write_text("not an input")
            before = snapshot([directory])
            self.assertIn("untracked", before["worktrees"][0]["files"])
            self.assertNotIn("generated", before["worktrees"][0]["files"])
            self.assertTrue(verify(before, snapshot([directory])))
            (root / "source").write_text("after")
            self.assertFalse(verify(before, snapshot([directory])))
            (root / "source").unlink()
            self.assertFalse(verify(before, snapshot([directory])))

    def test_revision_and_branch_movement_are_not_hidden_by_equal_files(self):
        before = {"worktrees": [{"root": "repo", "revision": "one", "branch": "main", "files": {}, "status": ""}]}
        for key in ("revision", "branch"):
            after = copy.deepcopy(before)
            after["worktrees"][0][key] = "changed"
            self.assertFalse(verify(before, after))
        after = copy.deepcopy(before)
        after["worktrees"][0]["status"] = "index-only change"
        self.assertTrue(verify(before, after))


if __name__ == "__main__":
    unittest.main()
