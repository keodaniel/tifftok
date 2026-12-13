ALTER TABLE episodes ADD COLUMN reprocess TEXT;                        -- render | clips | full, until the worker has reset its files
ALTER TABLE episodes ADD COLUMN generation INTEGER NOT NULL DEFAULT 0; -- +1 per reprocess; names the R2 prefix for clip videos
