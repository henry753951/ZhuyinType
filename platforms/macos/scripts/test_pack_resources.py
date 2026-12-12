"""Offline checks for the resource release workflow. No GitHub calls or signing keys."""

import base64
import hashlib
import importlib.util
import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import call, patch

spec = importlib.util.spec_from_file_location("pack_resources", Path(__file__).with_name("pack-resources.py"))
assert spec and spec.loader
resources = importlib.util.module_from_spec(spec)
spec.loader.exec_module(resources)


class ResourceTests(unittest.TestCase):
    @staticmethod
    def catalog_bytes(revision: int) -> bytes:
        payload = json.dumps({"format": 1, "revision": revision}).encode()
        return json.dumps({"payload": base64.b64encode(payload).decode()}).encode()

    def setUp(self) -> None:
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.out = Path(folder.name)
        self.package = self.out / resources.PACKAGE
        self.catalog = self.out / resources.CATALOG
        self.package.write_bytes(b"model")
        self.catalog.write_bytes(self.catalog_bytes(12))
        self.tag = "mac-models-12"
        self.feed = resources.FEED
        self.assets = [
            {"name": path.name, "state": "uploaded", "digest": resources.sha256(path)}
            for path in (self.package, self.catalog)
        ]
        mock = patch.object(resources, "gh")
        self.gh = mock.start()
        self.addCleanup(mock.stop)

    def test_first_release_publishes_package_before_feed(self) -> None:
        self.gh.return_value = "[[]]"
        resources.publish(self.out, 12, "abc")
        actions = [item.args[1:3] for item in self.gh.call_args_list[1:]]
        self.assertEqual(
            actions,
            [
                ("create", self.tag),
                ("upload", self.tag),
                ("upload", self.tag),
                ("edit", self.tag),
                ("create", self.feed),
                ("upload", self.feed),
            ],
        )

    def test_rollback_on_later_page_is_rejected(self) -> None:
        self.gh.return_value = json.dumps([[{"tag_name": "v0.7.8"}], [{"tag_name": "mac-models-123"}]])
        with self.assertRaises(ValueError):
            resources.publish(self.out, 12, "abc")
        self.assertEqual(self.gh.call_count, 1)

    def test_retry_does_not_modify_published_files(self) -> None:
        known = {self.tag: {"draft": False, "assets": self.assets}, self.feed: {"assets": []}}
        with patch.object(resources, "releases", return_value=known):
            resources.publish(self.out, 12, "abc")
            self.gh.assert_called_once_with("release", "upload", self.feed, str(self.catalog))
            self.gh.reset_mock()
            known[self.feed]["assets"] = self.assets[1:]
            self.gh.side_effect = lambda *args: (Path(args[-1]) / resources.CATALOG).write_bytes(
                self.catalog.read_bytes()
            )
            resources.publish(self.out, 12, "abc")
            self.assertEqual([c.args[:2] for c in self.gh.call_args_list], [("release", "download")])
            self.gh.reset_mock(side_effect=True)
            known[self.feed]["assets"] = []
            self.package.write_bytes(b"different build")
            with self.assertRaises(ValueError):
                resources.publish(self.out, 12, "abc")
            self.gh.assert_not_called()

    def test_live_feed_blocks_rollback_even_without_release(self) -> None:
        self.gh.side_effect = lambda *args: (Path(args[-1]) / resources.CATALOG).write_bytes(self.catalog_bytes(14))
        with patch.object(resources, "releases", return_value={self.feed: {"assets": self.assets[1:]}}):
            with self.assertRaises(ValueError):
                resources.publish(self.out, 12, "abc")
        self.assertEqual([c.args[:2] for c in self.gh.call_args_list], [("release", "download")])

    def test_mislabeled_local_catalog_is_rejected_before_any_github_call(self) -> None:
        with self.assertRaises(ValueError):
            resources.publish(self.out, 13, "abc")
        self.gh.assert_not_called()

    def test_resume_draft_only_finishes_missing_upload(self) -> None:
        draft = {"draft": True, "assets": self.assets[:1], "target_commitish": "abc"}
        with patch.object(resources, "releases", return_value={self.tag: draft, self.feed: {"assets": []}}):
            with self.assertRaises(ValueError):
                resources.publish(self.out, 12, "other")
            self.gh.assert_not_called()
            resources.publish(self.out, 12, "abc")
            self.assertEqual(
                self.gh.call_args_list,
                [
                    call("release", "upload", self.tag, str(self.catalog)),
                    call("release", "edit", self.tag, "--draft=false", "--latest=false", "--prerelease"),
                    call("release", "upload", self.feed, str(self.catalog)),
                ],
            )

    def test_pack_order_hashes_and_hidden_files(self) -> None:
        root = self.out / "resources"
        for name in [
            "lexicon.bin",
            "channel.bin",
            "lm/a",
            "lm/.hidden/x",
            "lm_chat/b",
            "reranker/c",
            "v3/d",
            "Licenses/e",
        ]:
            path = root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(name.encode())
        with patch.object(resources.subprocess, "check_output", return_value="test-signature"):
            resources.pack(root, self.out, 12, Path("unused"), Path("unused"))
        payload = json.loads(base64.b64decode(json.loads(self.catalog.read_text())["payload"]))
        self.assertEqual(payload["revision"], 12)
        self.assertEqual(len(payload["files"]), 7)
        with self.package.open("rb") as stream:
            for entry in payload["files"]:
                content = stream.read(entry["size"])
                self.assertEqual(content, entry["path"].encode())
                self.assertEqual(hashlib.sha256(content).hexdigest(), entry["sha256"])
            self.assertEqual(stream.read(), b"")


if __name__ == "__main__":
    unittest.main()
