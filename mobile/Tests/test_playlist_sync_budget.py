import unittest

from Tools.check_playlist_sync import CATALOGS, DB, SIDECARS, check


class PlaylistBudgetTests(unittest.TestCase):
    report = dict(written=2, writtenPaths=sorted(CATALOGS), bytes=4096,
                  reused=120, removed=0, removedPaths=[])

    def test_catalogs_and_sidecar_cleanup(self):
        check(self.report, 4096)
        check(dict(self.report, written=1, writtenPaths=[DB],
                   removed=2, removedPaths=sorted(SIDECARS)))

    def test_rejects_regressions_and_invalid_reports(self):
        for changes in [
            dict(writtenPaths=[DB, "Contents/song.mp3"]),
            dict(removed=1, removedPaths=["PIONEER/USBANLZ/song.DAT"]),
            dict(writtenPaths=[DB, DB]), dict(removed=1),
            dict(bytes=True), dict(bytes=4097), dict(writtenPaths=None),
            dict(written=0, writtenPaths=[], bytes=0),
        ]:
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                check(dict(self.report, **changes), 4096)
