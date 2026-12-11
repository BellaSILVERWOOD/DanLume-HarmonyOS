import json
import pathlib
import re
import sqlite3
import unittest

ROOT = pathlib.Path(__file__).parents[1]


class BackupTest(unittest.TestCase):
    def test_portable_database(self):
        db = sqlite3.connect(":memory:")
        src = (ROOT / "entry/src/main/ets/common/Db.ets").read_text("utf-8")
        for sql in re.findall(r"`(CREATE (?:TABLE|INDEX) IF NOT EXISTS [^`]+)`", src):
            db.execute(sql)
        db.executemany("INSERT INTO settings VALUES (?,?)", [
            ("school_id", "fudan"), ("ai_profiles", "private"), ("mail_auth", "private"),
            ("server_token", "private"), ("new_service_key", "private")])
        db.execute("INSERT INTO events(uid,date,repeat,done_dates) VALUES('live','2026-12-11','daily','2026-12-12')")
        db.execute("INSERT INTO events(uid,deleted,updated_at) VALUES('gone',1,'2026-12-11')")
        db.execute("INSERT INTO memos(body) VALUES('1 < 2')")
        db.execute("INSERT INTO chat_sessions(title) VALUES('数学')")
        db.execute("INSERT INTO chat_messages(session_id,role,text) VALUES(1,'user','你好')")
        db.execute("INSERT INTO papers(title,url,summary,file_path,project) VALUES('Paper','https://example.org','Abstract','/old/paper.pdf','Course')")
        db.executescript((ROOT / "entry/src/main/resources/rawfile/backup-portable.sql").read_text("utf-8"))
        self.assertEqual(list(db.execute("SELECT key FROM settings")), [("school_id",)])
        self.assertEqual(list(db.execute("SELECT uid,repeat,done_dates FROM events")), [("live","daily","2026-12-12")])
        self.assertEqual(list(db.execute("SELECT uid FROM sync_tombstones")), [("gone",)])
        self.assertEqual(db.execute("SELECT html FROM memos").fetchone()[0], "<p>1 &lt; 2</p>")
        self.assertEqual(json.loads(db.execute("SELECT payload FROM chat_sessions").fetchone()[0]),
                         [{"role":"user", "text":"你好"}])
        self.assertEqual(db.execute("SELECT abstract,project,pdf_url,file_path FROM papers").fetchone(),
                         ("Abstract","Course","https://example.org",""))
        desktop = (ROOT.parent / "DanLume-v2/src-tauri/src/store.rs").read_text("utf-8")
        if desktop:
            db.executescript(re.search(r'const SCHEMA: &str = r#"([\s\S]*?)"#;', desktop).group(1))
        self.assertEqual(db.execute("PRAGMA integrity_check").fetchone()[0], "ok")


if __name__ == "__main__":
    unittest.main()
