ALTER TABLE episodes ADD COLUMN edit_status TEXT NOT NULL DEFAULT 'none';   -- none | queued | processing | ready | failed
ALTER TABLE episodes ADD COLUMN edit_stage TEXT;
ALTER TABLE episodes ADD COLUMN edit_error TEXT;
ALTER TABLE episodes ADD COLUMN edit_claimed_at TEXT;
ALTER TABLE episodes ADD COLUMN edit_profile TEXT NOT NULL DEFAULT 'balanced';  -- light | balanced | tight
ALTER TABLE episodes ADD COLUMN edit_meta TEXT;                              -- JSON: title, alternatives, summary, chapters, tags
ALTER TABLE episodes ADD COLUMN edit_cuts TEXT;                              -- JSON: edit.json without keep
ALTER TABLE episodes ADD COLUMN edit_restored TEXT;                          -- JSON list of cut ids Tiff restored
ALTER TABLE episodes ADD COLUMN edit_generation INTEGER NOT NULL DEFAULT 0;  -- +1 per start; names the R2 prefix
ALTER TABLE episodes ADD COLUMN edit_updated_at TEXT;
ALTER TABLE episodes ADD COLUMN edit_upload_id TEXT;                         -- R2 multipart in progress
ALTER TABLE episodes ADD COLUMN edit_meta_edited INTEGER NOT NULL DEFAULT 0; -- 1 once Tiff saved her own meta
