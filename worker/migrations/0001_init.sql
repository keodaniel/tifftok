CREATE TABLE episodes (
  id TEXT PRIMARY KEY,
  title TEXT NOT NULL,
  file_name TEXT NOT NULL,
  size_bytes INTEGER NOT NULL,
  upload_id TEXT,
  status TEXT NOT NULL,
  stage TEXT,
  error TEXT,
  swap_speakers INTEGER NOT NULL DEFAULT 0,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL,
  claimed_at TEXT
);
CREATE TABLE upload_parts (
  episode_id TEXT NOT NULL, n INTEGER NOT NULL, etag TEXT NOT NULL,
  PRIMARY KEY (episode_id, n)
);
CREATE TABLE clips (
  id TEXT PRIMARY KEY,
  episode_id TEXT NOT NULL,
  key TEXT NOT NULL,
  start_s REAL NOT NULL, end_s REAL NOT NULL,
  title TEXT NOT NULL DEFAULT '', hook TEXT NOT NULL DEFAULT '', caption TEXT NOT NULL DEFAULT '',
  video_key TEXT NOT NULL,
  decision TEXT,
  created_at TEXT NOT NULL
);
