ALTER TABLE clips ADD COLUMN has_poster INTEGER NOT NULL DEFAULT 0;
CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT NOT NULL);
INSERT INTO settings VALUES ('hosts', '{"left":"Wes","right":"Tiff"}');
