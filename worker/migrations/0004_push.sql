CREATE TABLE push_subscriptions (
  endpoint TEXT PRIMARY KEY,
  p256dh TEXT NOT NULL,          -- base64url
  auth TEXT NOT NULL,            -- base64url
  user_email TEXT,               -- from the Access JWT, null locally
  created_at TEXT NOT NULL
);
