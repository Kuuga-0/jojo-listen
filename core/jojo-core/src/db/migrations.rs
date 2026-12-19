use rusqlite::{Connection, Result};

/// Ordered, embedded SQL migrations.
///
/// To add a schema change, drop a new `NNN_*.sql` file under
/// `core/jojo-core/migrations/` and append it here with the next version number.
/// Migrations are embedded at compile time (`include_str!`) rather than read
/// from a runtime directory, so they are always present in the shipped binary
/// and apply identically in dev, tests, and production. The SQL files are the
/// same bytes as the Tauri app's `src-tauri/migrations/` — desktop and native
/// nodes share one schema (ADR-0004 compatibility guarantee).
const MIGRATIONS: &[(i32, &str)] = &[
    (1, include_str!("../../migrations/001_initial.sql")),
    (2, include_str!("../../migrations/002_100ls_stealth.sql")),
    (3, include_str!("../../migrations/003_merge_metadata.sql")),
    (4, include_str!("../../migrations/004_clip_content_hash.sql")),
];

/// The highest applied schema version (tests and shells use it to sanity-check).
pub const LATEST_VERSION: i32 = 4;

/// Run all pending migrations on the database connection, in version order.
pub fn run_migrations(conn: &Connection) -> Result<()> {
    conn.execute(
        "CREATE TABLE IF NOT EXISTS schema_migrations (
            version INTEGER PRIMARY KEY,
            applied_at TEXT DEFAULT (datetime('now'))
        )",
        [],
    )?;

    let current_version: i32 = conn
        .query_row(
            "SELECT COALESCE(MAX(version), 0) FROM schema_migrations",
            [],
            |row| row.get(0),
        )
        .unwrap_or(0);

    log::info!("Current DB schema version: {}", current_version);

    for (version, sql) in MIGRATIONS {
        if *version > current_version {
            log::info!("Applying migration version {}...", version);
            conn.execute_batch(sql)?;
            // 001 inserts its own row; INSERT OR IGNORE keeps both that and
            // migrations that don't self-record consistent.
            conn.execute(
                "INSERT OR IGNORE INTO schema_migrations (version) VALUES (?1)",
                [version],
            )?;
            log::info!("Migration version {} applied successfully", version);
        }
    }

    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_run_migrations_creates_tables_and_records_versions() {
        let conn = Connection::open_in_memory().unwrap();
        run_migrations(&conn).unwrap();

        // Latest version recorded.
        let max_version: i32 = conn
            .query_row("SELECT MAX(version) FROM schema_migrations", [], |r| {
                r.get(0)
            })
            .unwrap();
        assert_eq!(max_version, LATEST_VERSION);

        // A table from 001 exists.
        let video_count: i32 = conn
            .query_row("SELECT COUNT(*) FROM videos", [], |r| r.get(0))
            .unwrap();
        assert_eq!(video_count, 0);

        // line_progress (added in 002) exists.
        let lp_count: i32 = conn
            .query_row("SELECT COUNT(*) FROM line_progress", [], |r| r.get(0))
            .unwrap();
        assert_eq!(lp_count, 0);

        // A column added in 002 is queryable.
        let step_default: i32 = conn
            .query_row(
                "SELECT COALESCE(MAX(current_step), 1) FROM videos",
                [],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!(step_default, 1);
    }

    #[test]
    fn test_run_migrations_is_idempotent() {
        let conn = Connection::open_in_memory().unwrap();
        run_migrations(&conn).unwrap();
        // A second run must be a no-op, not an error.
        run_migrations(&conn).unwrap();

        let max_version: i32 = conn
            .query_row("SELECT MAX(version) FROM schema_migrations", [], |r| {
                r.get(0)
            })
            .unwrap();
        assert_eq!(max_version, LATEST_VERSION);
    }

    #[test]
    fn test_migration_003_adds_merge_metadata_tables() {
        let conn = Connection::open_in_memory().unwrap();
        run_migrations(&conn).unwrap();

        let max_version: i32 = conn
            .query_row("SELECT MAX(version) FROM schema_migrations", [], |r| {
                r.get(0)
            })
            .unwrap();
        assert!(max_version >= 3);

        // The three field-level Merge metadata tables exist and start empty.
        for table in [
            "clip_counter_contributions",
            "clip_register_meta",
            "clip_set_members",
        ] {
            let count: i32 = conn
                .query_row(&format!("SELECT COUNT(*) FROM {table}"), [], |r| r.get(0))
                .unwrap();
            assert_eq!(count, 0, "{table} should exist and be empty");
        }
    }

    #[test]
    fn test_migration_004_adds_content_hash_column() {
        let conn = Connection::open_in_memory().unwrap();
        run_migrations(&conn).unwrap();

        let max_version: i32 = conn
            .query_row("SELECT MAX(version) FROM schema_migrations", [], |r| {
                r.get(0)
            })
            .unwrap();
        assert_eq!(max_version, LATEST_VERSION);

        // The cross-device identity column is queryable and null by default.
        let id = crate::db::insert_video(&conn, "/c.mp4", "c.mp4").unwrap();
        let hash: Option<String> = conn
            .query_row("SELECT content_hash FROM videos WHERE id = ?1", [id], |r| {
                r.get(0)
            })
            .unwrap();
        assert_eq!(hash, None);
    }
}
