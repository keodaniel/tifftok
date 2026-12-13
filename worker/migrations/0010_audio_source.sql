ALTER TABLE episodes ADD COLUMN source_kind TEXT NOT NULL DEFAULT 'video';  -- video | audio
ALTER TABLE episodes ADD COLUMN asset_json TEXT;   -- phone: {"local_id","duration","width","height","fps"}
