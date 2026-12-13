CREATE TABLE apns_devices (
  token TEXT PRIMARY KEY,        -- hex APNs device token
  created_at TEXT NOT NULL,
  last_ok_at TEXT
);
