-- Shows: one record per podcast (hosts, look, AI editor, clip defaults).
-- brand/ai/clips are stored as '{}' and merged over defaults by the API on read.
CREATE TABLE shows (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  hosts_json TEXT NOT NULL,
  brand_json TEXT NOT NULL DEFAULT '{}',
  ai_json TEXT NOT NULL DEFAULT '{}',
  clips_json TEXT NOT NULL DEFAULT '{}',
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL
);

-- The default show takes its host names from the old settings row, if there is one.
INSERT INTO shows (id, name, hosts_json, created_at, updated_at)
SELECT 'default', 'My podcast',
  json_array(
    json_object('name', COALESCE((SELECT json_extract(value, '$.left') FROM settings WHERE key='hosts' AND json_valid(value)), 'Host 1'), 'seat', 'left'),
    json_object('name', COALESCE((SELECT json_extract(value, '$.right') FROM settings WHERE key='hosts' AND json_valid(value)), 'Host 2'), 'seat', 'right')
  ),
  strftime('%Y-%m-%dT%H:%M:%fZ','now'), strftime('%Y-%m-%dT%H:%M:%fZ','now');

ALTER TABLE episodes ADD COLUMN show_id TEXT NOT NULL DEFAULT 'default';

INSERT INTO settings (key, value) VALUES ('default_show', 'default') ON CONFLICT DO NOTHING;

-- Neutral status names.
UPDATE episodes SET setup_status='needs_review' WHERE setup_status='needs_tiff';
UPDATE episodes SET setup_source='user' WHERE setup_source='tiff';
