-- Show memory: names glossary per show, and a posted list that outlives its clips.
ALTER TABLE shows ADD COLUMN glossary_json TEXT NOT NULL DEFAULT '{}';
ALTER TABLE clips ADD COLUMN posted_at TEXT;
CREATE TABLE posted (
  id TEXT PRIMARY KEY,
  show_id TEXT NOT NULL,
  episode_id TEXT NOT NULL,
  clip_id TEXT UNIQUE,
  title TEXT NOT NULL DEFAULT '',
  hook TEXT NOT NULL DEFAULT '',
  caption TEXT NOT NULL DEFAULT '',
  start_s REAL NOT NULL,
  end_s REAL NOT NULL,
  posted_at TEXT NOT NULL,
  created_at TEXT NOT NULL
);
CREATE INDEX idx_posted_show ON posted (show_id, posted_at);
