-- 002: 100LS learning state + covert (stealth) support
--
-- Adds the 100LS pedagogical scaffolding (per-Clip Step + Pass counter, per-line
-- Drill count + Needs-work marks) and subtitle-track role/provenance so a Clip
-- can carry a Native and a Target track (the Native one possibly LLM-generated).
-- Covert/stealth settings (overlay opacity, content protection, native/target
-- language) live in the existing key-value `settings` table, so they need no
-- schema change here.

-- 100LS per-Clip learning state, stored on the videos (Clip) row.
ALTER TABLE videos ADD COLUMN current_step INTEGER NOT NULL DEFAULT 1; -- 1..5, advisory
ALTER TABLE videos ADD COLUMN pass_count INTEGER NOT NULL DEFAULT 0;   -- Step-5 whole-clip passes
ALTER TABLE videos ADD COLUMN pass_target INTEGER NOT NULL DEFAULT 100; -- the "100" in 100LS

-- Subtitle track role + provenance for dual-track (Native / Target) support.
-- role: 'native' | 'target' (NULL = legacy/untagged, treated as target).
-- is_generated: 1 when the track was produced by the LLM rather than imported.
ALTER TABLE subtitles ADD COLUMN role TEXT;
ALTER TABLE subtitles ADD COLUMN is_generated INTEGER NOT NULL DEFAULT 0;

-- Per-line state for Step-4 drilling and the Needs-work (待加强) list.
-- cue_index is the 0-based position of the cue within its Target track, which is
-- deterministic for a given subtitle file.
CREATE TABLE IF NOT EXISTS line_progress (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    video_id INTEGER NOT NULL,
    cue_index INTEGER NOT NULL,
    drill_count INTEGER NOT NULL DEFAULT 0,
    needs_work INTEGER NOT NULL DEFAULT 0,
    updated_at TEXT NOT NULL DEFAULT (datetime('now')),
    UNIQUE (video_id, cue_index),
    FOREIGN KEY (video_id) REFERENCES videos(id) ON DELETE CASCADE
);

CREATE INDEX IF NOT EXISTS idx_line_progress_video ON line_progress(video_id);
