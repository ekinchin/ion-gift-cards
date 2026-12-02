CREATE TABLE bot_sessions (
    key TEXT PRIMARY KEY,
    data JSONB NOT NULL,
    expires_at TIMESTAMPTZ NOT NULL
);
CREATE INDEX bot_sessions_expires_at_idx ON bot_sessions (expires_at);
