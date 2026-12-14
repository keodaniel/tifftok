-- Task 18: cut review queue. Cut ids Tiff heard and kept, and one feedback row per decision change.
ALTER TABLE episodes ADD COLUMN edit_reviewed TEXT;

CREATE TABLE cut_feedback (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  show_id TEXT NOT NULL,
  episode_id TEXT NOT NULL,
  cut_id TEXT NOT NULL,
  kind TEXT NOT NULL,
  tier TEXT NOT NULL,
  action TEXT NOT NULL,
  created_at TEXT NOT NULL
);
CREATE INDEX idx_cut_feedback_show_kind ON cut_feedback (show_id, kind);
