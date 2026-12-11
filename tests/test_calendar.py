import pathlib
import re
import sqlite3
import unittest


class CalendarTest(unittest.TestCase):
    def setUp(self):
        source = (pathlib.Path(__file__).parents[1] / "entry/src/main/ets/common/Db.ets").read_text("utf-8")
        self.query = re.search(r"const OCCURRENCES = `([^`]+)`;", source).group(1)
        self.db = sqlite3.connect(":memory:")
        self.db.execute(re.search(r"`(CREATE TABLE IF NOT EXISTS events [^`]+)`", source).group(1))
        self.db.row_factory = sqlite3.Row

    def dates(self, start, end, **kwargs):
        fields = ", ".join(kwargs)
        self.db.execute(f"INSERT INTO events ({fields}) VALUES ({','.join('?' for _ in kwargs)})", list(kwargs.values()))
        return [(r["date"], r["done"]) for r in self.db.execute(self.query, (start, end))]

    def test_weekly_boundaries(self):
        self.assertEqual(self.dates("2026-12-01", "2027-01-04", date="2026-12-07", repeat="weekly",
                                    repeat_until="2026-12-21", done_dates="2026-12-14"),
                         [("2026-12-07", 0), ("2026-12-14", 1), ("2026-12-21", 0)])

    def test_monthly_skips_missing_day(self):
        self.assertEqual(self.dates("2025-02-01", "2025-04-01", date="2025-01-31", repeat="monthly"),
                         [("2025-03-31", 0)])

    def test_yearly_leap(self):
        self.assertEqual(self.dates("2028-02-01", "2028-03-01", date="2024-02-29", repeat="yearly"),
                         [("2028-02-29", 0)])

    def test_daily_skip(self):
        self.assertEqual(self.dates("2026-12-11", "2026-12-13", date="2026-01-01", repeat="daily",
                                    repeat_skip="2026-12-12"), [("2026-12-11", 0), ("2026-12-13", 0)])

    def test_one_off_and_tombstone(self):
        self.db.execute("INSERT INTO events (date,deleted) VALUES ('2026-12-11',1)")
        self.assertEqual(self.dates("2026-12-11", "2026-12-13", date="2026-12-12", done=1), [("2026-12-12", 1)])


if __name__ == "__main__":
    unittest.main()
