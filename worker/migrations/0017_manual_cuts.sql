-- Manual cuts made in the phone's transcript editor: JSON array of {id, start, end}.
ALTER TABLE episodes ADD COLUMN edit_added TEXT NOT NULL DEFAULT '[]';
