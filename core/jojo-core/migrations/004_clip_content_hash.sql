-- 004: cross-device Clip identity (ADR-0003 sync)
--
-- A Clip's row id and file path differ on every device, so peer-to-peer sync
-- cannot pair "the same Clip" by either. This column stores a content hash of
-- the video file — the stable identity both devices agree on (the Mirror copies
-- the file as an opaque blob and stamps the same hash on both sides). The sync
-- session enumerates Clips by this hash and merges the ones two devices share.
--
-- Nullable: pre-sync Clips (and any not yet hashed) simply don't participate in
-- sync until the hash is computed. Indexed for the by-hash lookup the session
-- loop does per received Clip.
ALTER TABLE videos ADD COLUMN content_hash TEXT;

CREATE INDEX IF NOT EXISTS idx_videos_content_hash ON videos(content_hash);
