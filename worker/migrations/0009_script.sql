ALTER TABLE episodes ADD COLUMN script_json TEXT;                                  -- script.json incl. decisions (task 11)
ALTER TABLE episodes ADD COLUMN script_status TEXT NOT NULL DEFAULT 'none';        -- none | writing | proposed | approved
ALTER TABLE episodes ADD COLUMN script_feedback TEXT;                              -- pending feedback for the next revision
ALTER TABLE episodes ADD COLUMN want_full INTEGER NOT NULL DEFAULT 0;              -- make the full episode after approval
