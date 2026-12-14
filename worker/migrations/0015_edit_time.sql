-- Task 19: time the user spends editing, and how long it took before.
ALTER TABLE episodes ADD COLUMN edit_seconds TEXT;      -- JSON {screen: seconds}
ALTER TABLE episodes ADD COLUMN capcut_minutes INTEGER; -- answer to "how long would this have taken you before?"
