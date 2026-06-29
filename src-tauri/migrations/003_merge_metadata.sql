-- 003: field-level Merge metadata (ADR-0003)
--
-- Stores the CRDT bookkeeping that lets one Clip's state reconcile when both the
-- desktop and the Companion changed it, with per-field rules (counters add,
-- single-value fields take the later write, sets union with tombstones). The
-- existing materialized columns stay the UI read-model — videos.pass_count /
-- current_step, watch_progress.position_seconds, line_progress.needs_work, and
-- the ab_loops rows — while these tables carry the metadata that makes Merge
-- deterministic regardless of sync order. Values live in the materialized
-- columns; only the merge bookkeeping lives here.

-- Counting fields (Pass count; later, per-line Drill counts): each device's own
-- positive/negative contributions. The value is their sum; merge keeps each
-- device's larger tally, so two devices' increments add instead of overwriting.
CREATE TABLE IF NOT EXISTS clip_counter_contributions (
    video_id   INTEGER NOT NULL,
    field      TEXT NOT NULL,            -- 'pass'
    device_id  TEXT NOT NULL,
    increments INTEGER NOT NULL DEFAULT 0,
    decrements INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (video_id, field, device_id),
    FOREIGN KEY (video_id) REFERENCES videos(id) ON DELETE CASCADE
);

-- Single-value fields (current Step, playback position): the write stamp and
-- origin device, so a merge keeps the later write (the value itself stays in the
-- materialized column).
CREATE TABLE IF NOT EXISTS clip_register_meta (
    video_id  INTEGER NOT NULL,
    field     TEXT NOT NULL,             -- 'current_step' | 'position'
    stamp     INTEGER NOT NULL,
    device_id TEXT NOT NULL,
    PRIMARY KEY (video_id, field),
    FOREIGN KEY (video_id) REFERENCES videos(id) ON DELETE CASCADE
);

-- Set fields (Needs-work lines, A-B loops): per-element add and remove stamps
-- (OR-set tombstones), so an unmark on one device survives a merge with a stale
-- replica that still shows the element present.
CREATE TABLE IF NOT EXISTS clip_set_members (
    video_id      INTEGER NOT NULL,
    set_name      TEXT NOT NULL,         -- 'needs_work' | 'ab_loops'
    element       INTEGER NOT NULL,      -- cue_index or loop id
    added_stamp   INTEGER,
    removed_stamp INTEGER,
    PRIMARY KEY (video_id, set_name, element),
    FOREIGN KEY (video_id) REFERENCES videos(id) ON DELETE CASCADE
);
