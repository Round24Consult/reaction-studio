"""Run with python3 -B -m unittest discover -s test -p test_queue_catalog.py."""
import csv
import hashlib
import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "assets"))
import queue_catalog as catalog


def sha(text):
    return hashlib.sha256(text.encode()).hexdigest()


class CatalogTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.base = Path(tmp.name).resolve()
        self.ready = self.base / "04 Ready to Post"
        self.ready.mkdir()
        self.folder = self.ready / "006 - Test & Demo"
        self.folder.mkdir()
        self.table = self.base / "videos.csv"
        self.meta_path = self.folder / "metadata.json"
        self.viewer = self.ready / "Watch.html"
        self.viewer.write_text('<main><article><b>006</b> final</div></article>'
                               '<article><b>007</b> final</div></article></main>')
        self.meta = dict.fromkeys(catalog.FIELDS, "")
        self.meta.update(video_number=6, title="@Design, now", description='One "clip"\nÉxample',
                         status="final", topic="Demo", url="https://example.org/",
                         source_id=sha("source"), tiktok_status="manual", visual_ids="unchanged",
                         video_sha256=sha("mp4"), captions_sha256=sha("srt"),
                         video_file=f"{self.folder.name}/video.mp4",
                         captions_file=f"{self.folder.name}/captions.srt")
        for key in ("title", "description"):
            (self.folder / (key + ".txt")).write_text(self.meta[key] + "\n")
        (self.folder / "video.mp4").write_text("mp4")
        (self.folder / "captions.srt").write_text("srt")
        self.meta_path.write_bytes(catalog.encode(self.meta))
        self.rows = {
            "001": catalog.csv_row(dict(video_number=1, status="published", source_id="history",
                                        title="Old", video_sha256=sha("previous"), other_sha256=sha("v1"))),
            "006": catalog.csv_row(self.meta),
            "007": catalog.csv_row(dict(video_number=7, status="in progress", source_id="reserved")),
        }
        catalog.write_table(self.table, self.rows)
        self.video, = self.call("scan")
        self.archive = self.base / "05 Archive" / "Published" / self.folder.name

    def call(self, action, **kw):
        return catalog.run(dict(action=action, readyPath=str(self.ready), **kw))

    def record(self, links=None, complete=False, archive=False):
        return self.call("record", video=self.video, links=links or {}, complete=complete, archive=archive)

    def verify(self):
        return self.call("verify", video=self.video)

    def test_platform_captions_frozen_across_schedule_and_archive(self):
        captions = {key: f"Try {key} 🛠 #Demo" for key in [*catalog.SITES, "tiktok"]}
        self.meta_path.write_bytes(catalog.encode({**self.meta, "platform_copy": captions}))
        with self.assertRaisesRegex(ValueError, "platform captions changed"):
            self.verify()
        self.video, = self.call("scan")
        self.assertEqual(self.verify()["platformCopy"], captions)
        edited = {**captions, "instagram": "New #Copy"}
        self.meta_path.write_bytes(catalog.encode({**self.meta, "platform_copy": edited}))
        with self.assertRaisesRegex(ValueError, "platform captions changed"):
            self.verify()
        self.meta_path.write_bytes(catalog.encode({**self.meta, "platform_copy": captions}))
        self.record(complete=True, archive=True)
        self.assertEqual(json.loads((self.archive / "metadata.json").read_text())["platform_copy"], captions)
        self.assertEqual(catalog.read_table(self.table)["006"]["description"], self.meta["description"])

    def test_no_incomplete_platform_caption_sets(self):
        for captions in (None, {}, {"x": "A title"}, {k: " " for k in [*catalog.SITES, "tiktok"]}):
            self.meta_path.write_bytes(catalog.encode({**self.meta, "platform_copy": captions}))
            with self.subTest(captions=captions), self.assertRaisesRegex(ValueError, "complete set"):
                self.call("scan")

    def test_replay_refuses_a_changed_caption_map(self):
        with patch.object(catalog, "finish", side_effect=OSError("interrupted")):
            with self.assertRaises(OSError):
                self.record(complete=True, archive=True)
        captions = {key: f"A {key} post" for key in [*catalog.SITES, "tiktok"]}
        self.meta_path.write_bytes(catalog.encode({**self.meta, "platform_copy": captions}))
        with self.assertRaisesRegex(ValueError, "platform captions changed"):
            self.call("scan")
        self.assertTrue(self.folder.exists())
        self.assertEqual(catalog.read_table(self.table), self.rows)

    def test_partial_and_complete_update_both_stores_preserve_history_and_tiktok(self):
        links = {"youtube": "https://youtu.be/example"}
        self.record(links)
        self.assertEqual(self.verify()["links"], links)
        self.assertFalse(self.verify()["published"])
        self.record({"x": "https://x.com/i/web/status/321"}, complete=True)
        self.assertTrue(self.verify()["published"])
        self.assertIn("<b>006</b> published", self.viewer.read_text())
        self.assertTrue(self.table.read_bytes().startswith(b"\xef\xbb\xbf"))
        with self.table.open(encoding="utf-8-sig", newline="") as f:
            history, new, reserved = csv.DictReader(f)
        self.assertEqual((history, reserved), (self.rows["001"], self.rows["007"]))
        self.assertEqual(new, catalog.csv_row(json.loads(self.meta_path.read_text())))
        self.assertEqual(new["title"], "'@Design, now")
        self.assertEqual(new["description"], self.meta["description"])
        self.assertEqual(new["tiktok_status"], "manual")
        self.assertEqual(new["youtube_url"], links["youtube"])
        self.assertEqual(new["visual_ids"], "unchanged")
        self.assertEqual(self.verify()["title"], "@Design, now")

    def test_no_public_url_required_for_confirmed_upload(self):
        self.record(complete=True)
        self.assertTrue(self.call("scan")[0]["published"])
        self.assertFalse(self.archive.exists())

    def test_recovery_after_archive_move_and_before_csv_write(self):
        with patch.object(catalog, "write_table", side_effect=OSError("interrupted")):
            with self.assertRaises(OSError):
                self.record(complete=True, archive=True)
        self.assertTrue(self.archive.exists())
        self.assertEqual(self.call("scan"), [])
        self.record(complete=True, archive=True)
        row = catalog.read_table(self.table)["006"]
        self.assertEqual(row["status"], "published")
        self.assertEqual(row["video_file"], "")
        self.assertEqual(row["captions_file"], "")
        self.assertEqual(row, catalog.csv_row(json.loads((self.archive / "metadata.json").read_text())))
        self.assertEqual((self.archive / "video.mp4").read_text(), "mp4")
        self.assertEqual((self.archive / "captions.srt").read_text(), "srt")
        self.assertNotIn("<b>006</b>", self.viewer.read_text())
        self.assertIn("<b>007</b>", self.viewer.read_text())
        self.assertFalse((self.ready / catalog.PENDING).exists())

    def assert_replay_checks_files(self, folder):
        journal = self.ready / catalog.PENDING
        table_before, viewer_before = self.table.read_bytes(), self.viewer.read_bytes()
        for name in ("video.mp4", "captions.srt"):
            path = folder / name
            content = path.read_bytes()
            path.write_bytes(b"changed")
            with self.subTest(name=name), self.assertRaisesRegex(ValueError, "SHA-256"):
                self.call("scan")
            self.assertTrue(journal.is_file())
            self.assertTrue(path.is_file())
            self.assertEqual(self.table.read_bytes(), table_before)
            self.assertEqual(self.viewer.read_bytes(), viewer_before)
            path.write_bytes(content)
        self.assertEqual(self.call("scan"), [])
        self.assertFalse(journal.exists())

    def test_replay_before_move_checks_files_before_renaming(self):
        with patch.object(Path, "rename", side_effect=OSError("interrupted")):
            with self.assertRaises(OSError):
                self.record(complete=True, archive=True)
        self.assert_replay_checks_files(self.folder)

    def test_replay_after_move_checks_files_before_clearing_csv_paths(self):
        with patch.object(catalog, "write_table", side_effect=OSError("interrupted")):
            with self.assertRaises(OSError):
                self.record(complete=True, archive=True)
        self.assert_replay_checks_files(self.archive)

    def test_replay_rejects_changed_captions_even_with_new_metadata_hash(self):
        with patch.object(catalog, "finish", side_effect=OSError("interrupted")):
            with self.assertRaises(OSError):
                self.record(complete=True, archive=True)
        (self.folder / "captions.srt").write_text("replacement")
        self.meta_path.write_bytes(catalog.encode({**self.meta, "captions_sha256": sha("replacement")}))
        with self.assertRaisesRegex(ValueError, "captions changed"):
            self.call("scan")
        self.assertTrue(self.folder.exists())
        self.assertEqual(catalog.read_table(self.table), self.rows)

    def test_archived_retry_leaves_other_publications_untouched(self):
        links = {"youtube": "https://youtu.be/new"}
        self.record(links, complete=True, archive=True)
        rows = catalog.read_table(self.table)
        rows["001"]["youtube_url"] = "https://youtu.be/old"
        catalog.write_table(self.table, rows)
        # A duplicate acknowledgement is read-only, including the viewer and CSV.
        with patch.object(catalog, "replace", side_effect=AssertionError("unexpected write")):
            self.record(links, complete=True, archive=True)
            with self.assertRaisesRegex(ValueError, "additional links"):
                self.record({"x": "https://x.com/i/web/status/9"}, complete=True, archive=True)
        self.assertEqual(catalog.read_table(self.table), rows)

    def test_no_archive_collision_or_premature_move(self):
        with self.assertRaises(ValueError):
            self.record(archive=True)
        self.archive.mkdir(parents=True)
        with self.assertRaisesRegex(ValueError, "archive"):
            self.record(complete=True, archive=True)
        self.assertTrue(self.folder.exists())
        self.assertFalse(self.verify()["published"])

    def test_no_invalid_manual_or_conflicting_links(self):
        self.record({"instagram": "https://www.instagram.com/reel/abc/"})
        for bad in ({"instagram": "https://www.instagram.com/reel/xyz/"},
                    {"x": "https://x.com@evil.example/xyz"},
                    {"youtube": "file:///path"},
                    {"tiktok": "https://tiktok.com/example"}):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                self.record(bad)

    def test_refuse_duplicate_history_and_mismatches(self):
        for field, bad in (("video_sha256", sha("mp4")), ("other_sha256", sha("mp4")),
                           ("source_id", self.video["sourceId"]), ("video_number", "006")):
            rows = {n: dict(r) for n, r in self.rows.items()}
            rows["001"][field] = bad
            catalog.write_table(self.table, rows)
            with self.subTest(field=field), self.assertRaises(ValueError):
                self.verify()
        catalog.write_table(self.table, self.rows)
        self.meta["title"] = "Other"
        self.meta_path.write_bytes(catalog.encode(self.meta))
        with self.assertRaisesRegex(ValueError, "metadata"):
            self.verify()

    def test_verify_snapshot_and_sidecars(self):
        for field in ("sourceId", "path", "title", "description", "captionsSha256", "sha256"):
            with self.subTest(field=field), self.assertRaisesRegex(ValueError, "changed"):
                self.call("verify", video={**self.video, field: "different"})
        for name in ("captions.srt", "title.txt", "description.txt", "video.mp4"):
            file = self.folder / name
            old = file.read_bytes()
            file.write_text("changed")
            with self.subTest(name=name), self.assertRaises(ValueError):
                self.verify()
            file.write_bytes(old)

    def test_no_symlinks_and_no_replacement_of_broken_catalog(self):
        video = self.folder / "video.mp4"
        video.rename(self.base / "other.mp4")
        video.symlink_to(self.base / "other.mp4")
        with self.assertRaisesRegex(ValueError, "Unsafe"):
            self.record(complete=True)
        self.table.write_text("wrong,columns\n")
        with self.assertRaisesRegex(ValueError, "columns"):
            self.record(complete=True)
        self.assertEqual(self.table.read_text(), "wrong,columns\n")


if __name__ == "__main__":
    unittest.main()
