"""The local performance cache is restricted to catalog posts and scalar metrics."""
import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'assets'))
import queue_catalog as catalog


class MetricsTest(unittest.TestCase):
    def setUp(self):
        sandbox = TemporaryDirectory()
        self.addCleanup(sandbox.cleanup)
        self.root = Path(sandbox.name).resolve()
        self.ready = self.root / '04 Ready to Post'
        self.ready.mkdir()
        self.file = self.root / '03 Projects/Performance/reaction-studio.json'
        row = dict.fromkeys(catalog.FIELDS, '')
        row.update(video_number='001', status='published', source_id='source',
                   youtube_url='https://youtube.com/shorts/one',
                   instagram_url='https://www.instagram.com/reel/two/')
        catalog.write_table(self.root / 'videos.csv', {'001': row})

    def cache(self, *posts):
        catalog.run(dict(readyPath=str(self.ready), action='metrics', posts=list(posts)))

    def test_private_and_no_queue_replay(self):
        journal = self.ready / catalog.PENDING
        journal.write_text('pending')
        table = (self.root / 'videos.csv').read_bytes()
        self.cache(dict(platform='instagram', url='https://www.instagram.com/p/two/?igsh=user',
                        id='native', views=0, fetched=100, title='private', comments=None),
                   dict(platform='youtube', id='unlisted', views=42, fetched=100),
                   dict(platform='x', id='one', views=9, fetched=100))
        self.assertEqual(json.loads(self.file.read_text()),
                         [dict(platform='instagram', id='two', views=0, fetched=100)])
        self.assertEqual(journal.read_text(), 'pending')
        self.assertEqual((self.root / 'videos.csv').read_bytes(), table)

    def test_preserve_windows_and_ignore_stale_data(self):
        for day in (1.2, 1.8, 1.5, 7, 28):
            self.cache(dict(platform='youtube', id='one', views=round(day*100), published=1234,
                            fetched=1234 + day * 86400, watch_sec=15, duration_sec=25))
        records = json.loads(self.file.read_text())
        self.assertEqual([p['views'] for p in records], [180, 700, 2800])
        self.assertEqual(records[0]['duration_sec'], 25)
