DELETE FROM settings WHERE key NOT IN ('school_id','ai_model','ai_tools_enabled','mail_watch_sender','mail_watch_enabled');
CREATE TABLE IF NOT EXISTS sync_tombstones (uid TEXT PRIMARY KEY, deleted_at TEXT NOT NULL);
INSERT OR REPLACE INTO sync_tombstones SELECT uid,updated_at FROM events WHERE deleted<>0 AND uid<>'';
DELETE FROM events WHERE deleted<>0;
UPDATE events SET reminder_id=0;
ALTER TABLE events ADD COLUMN remind_at TEXT;
ALTER TABLE events ADD COLUMN notified INTEGER NOT NULL DEFAULT 0;
ALTER TABLE events ADD COLUMN notified_dates TEXT NOT NULL DEFAULT '';
ALTER TABLE events ADD COLUMN snooze_until TEXT NOT NULL DEFAULT '';
ALTER TABLE memos ADD COLUMN title TEXT NOT NULL DEFAULT '';
ALTER TABLE memos ADD COLUMN html TEXT NOT NULL DEFAULT '';
ALTER TABLE memos ADD COLUMN updated_at TEXT NOT NULL DEFAULT '';
UPDATE memos SET title=substr(body,1,40), updated_at=created_at, html=CASE
  WHEN ltrim(body) LIKE '<html%' OR ltrim(body) LIKE '<!doctype%' OR ltrim(body) LIKE '<p>%'
    OR ltrim(body) LIKE '<p %' OR ltrim(body) LIKE '<div%' OR ltrim(body) LIKE '<span%'
    OR ltrim(body) GLOB '<h[1-6]*' OR ltrim(body) LIKE '<ul%' OR ltrim(body) LIKE '<ol%' THEN body
  ELSE '<p>'||replace(replace(replace(replace(body,'&','&amp;'),'<','&lt;'),'>','&gt;'),char(10),'<br>')||'</p>' END;
ALTER TABLE memories ADD COLUMN source TEXT NOT NULL DEFAULT '';
ALTER TABLE memories ADD COLUMN tags TEXT NOT NULL DEFAULT '';
ALTER TABLE memories ADD COLUMN hits INTEGER NOT NULL DEFAULT 0;
ALTER TABLE memories ADD COLUMN last_used_at TEXT;
UPDATE memories SET tags=folder, source='harmony';
ALTER TABLE chat_sessions ADD COLUMN model TEXT NOT NULL DEFAULT '';
ALTER TABLE chat_sessions ADD COLUMN scene TEXT NOT NULL DEFAULT '';
ALTER TABLE chat_sessions ADD COLUMN payload TEXT NOT NULL DEFAULT '[]';
UPDATE chat_sessions SET payload=(SELECT json_group_array(json_object('role',role,'text',text))
  FROM (SELECT role,text FROM chat_messages WHERE session_id=chat_sessions.id ORDER BY id));
ALTER TABLE papers ADD COLUMN source TEXT NOT NULL DEFAULT '';
ALTER TABLE papers ADD COLUMN source_id TEXT NOT NULL DEFAULT '';
ALTER TABLE papers ADD COLUMN doi TEXT NOT NULL DEFAULT '';
ALTER TABLE papers ADD COLUMN venue TEXT NOT NULL DEFAULT '';
ALTER TABLE papers ADD COLUMN abstract TEXT NOT NULL DEFAULT '';
ALTER TABLE papers ADD COLUMN pdf_url TEXT NOT NULL DEFAULT '';
ALTER TABLE papers ADD COLUMN folder TEXT NOT NULL DEFAULT '';
ALTER TABLE papers ADD COLUMN added_at TEXT NOT NULL DEFAULT '';
ALTER TABLE papers ADD COLUMN summary_zh TEXT NOT NULL DEFAULT '';
UPDATE papers SET source='harmony',source_id=CAST(id AS TEXT),abstract=summary,pdf_url=url,file_path='',added_at=created_at;
CREATE UNIQUE INDEX IF NOT EXISTS idx_papers_source_id ON papers(source,source_id);
