ALTER TABLE episodes ADD COLUMN setup_json TEXT;
ALTER TABLE episodes ADD COLUMN setup_status TEXT NOT NULL DEFAULT 'none';  -- none | proposed | needs_tiff | confirmed
ALTER TABLE episodes ADD COLUMN setup_source TEXT;                          -- auto | previous | tiff
ALTER TABLE episodes ADD COLUMN setup_preview_pending INTEGER NOT NULL DEFAULT 0;
