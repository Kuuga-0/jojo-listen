//! OS-level global keyboard shortcuts for jojo-listen.
//!
//! Each in-window shortcut from `useKeyboardShortcuts.ts` has a global twin
//! registered here. The accelerator prefix is platform-specific:
//!
//! - macOS: `Control+Command+<key>`
//! - Windows / Linux: `Control+Alt+<key>`
//!
//! On trigger (key Pressed), the shortcut fires a Tauri event named
//! `shortcut://<action_id>` with no payload; the frontend subscribes and
//! reuses the same dispatch callbacks as the in-window keyboard hook.
//!
//! Master switch: `register_all` / `unregister_all` are gated by the
//! `global_shortcuts_enabled` setting (default true). Toggling the setting
//! from the frontend via `set_global_shortcuts_enabled` re-(un)registers
//! without an app restart.

use tauri::{AppHandle, Emitter, Manager, Runtime};
use tauri_plugin_global_shortcut::{GlobalShortcutExt, ShortcutState};

/// Action id → (mac accelerator, windows/linux accelerator).
///
/// Action ids match the existing `useKeyboardShortcuts` callbacks so frontend
/// subscribers can re-use a single dispatch map.
const SHORTCUTS: &[(&str, &str, &str)] = &[
    // Playback
    ("play_pause", "Control+Command+KeyP", "Control+Alt+KeyP"),
    ("seek_backward", "Control+Command+BracketLeft", "Control+Alt+BracketLeft"),
    ("seek_forward", "Control+Command+BracketRight", "Control+Alt+BracketRight"),
    ("prev_subtitle", "Control+Command+Semicolon", "Control+Alt+Semicolon"),
    ("next_subtitle", "Control+Command+Quote", "Control+Alt+Quote"),
    // A-B loop
    ("set_a_point", "Control+Command+KeyA", "Control+Alt+KeyA"),
    ("set_b_point", "Control+Command+KeyB", "Control+Alt+KeyB"),
    ("toggle_ab_loop", "Control+Command+KeyL", "Control+Alt+KeyL"),
    ("clear_ab_loop", "Control+Command+KeyK", "Control+Alt+KeyK"),
    // Speed
    ("decrease_speed", "Control+Command+Minus", "Control+Alt+Minus"),
    ("increase_speed", "Control+Command+Equal", "Control+Alt+Equal"),
    // Mode + overlay
    ("cycle_mode", "Control+Command+KeyS", "Control+Alt+KeyS"),
    ("toggle_click_through", "Control+Command+KeyT", "Control+Alt+KeyT"),
    // Covert / stealth
    ("panic_hide", "Control+Command+KeyH", "Control+Alt+KeyH"),
    ("toggle_audio_only", "Control+Command+KeyO", "Control+Alt+KeyO"),
    // App-level
    ("open_settings", "Control+Command+Comma", "Control+Alt+Comma"),
    ("escape", "Control+Command+Escape", "Control+Alt+Escape"),
    ("toggle_popover", "Control+Command+KeyJ", "Control+Alt+KeyJ"),
];

fn accelerator_for(entry: &'static (&'static str, &'static str, &'static str)) -> &'static str {
    #[cfg(target_os = "macos")]
    {
        entry.1
    }
    #[cfg(not(target_os = "macos"))]
    {
        entry.2
    }
}

/// Register all global shortcuts. Idempotent: callers should ensure the
/// previous registration is cleared (or `unregister_all` was called) before
/// invoking this again, otherwise the underlying global-hotkey library may
/// return a duplicate-registration error.
pub fn register_all<R: Runtime>(app: &AppHandle<R>) -> tauri::Result<()> {
    let gs = app.global_shortcut();

    for entry in SHORTCUTS {
        let action_id = entry.0;
        let accel = accelerator_for(entry);
        let action_owned = action_id.to_string();

        let result = gs.on_shortcut(accel, move |app, _shortcut, event| {
            // Only fire on key-down to avoid double-firing on key-up.
            if event.state != ShortcutState::Pressed {
                return;
            }
            let event_name = format!("shortcut://{}", action_owned);
            if let Err(err) = app.emit(&event_name, ()) {
                log::warn!("failed to emit {}: {}", event_name, err);
            }
        });

        match result {
            Ok(()) => log::info!("registered global shortcut: {} -> {}", accel, action_id),
            Err(err) => log::warn!(
                "failed to register global shortcut {} ({}): {}",
                accel,
                action_id,
                err
            ),
        }
    }

    Ok(())
}

/// Unregister every global shortcut owned by this app.
pub fn unregister_all<R: Runtime>(app: &AppHandle<R>) -> tauri::Result<()> {
    let gs = app.global_shortcut();
    if let Err(err) = gs.unregister_all() {
        log::warn!("unregister_all returned an error: {}", err);
    }
    Ok(())
}

// ============== Settings-backed master switch commands ==============

const SETTING_KEY: &str = "global_shortcuts_enabled";

/// Read the master switch from the settings table. Defaults to `true` when
/// the key is absent or the stored value cannot be parsed.
pub fn read_enabled<R: Runtime>(app: &AppHandle<R>) -> bool {
    use crate::db::commands::DbState;
    let state = app.state::<DbState>();
    let conn = match state.0.lock() {
        Ok(c) => c,
        Err(_) => return true,
    };
    match crate::db::get_setting(&conn, SETTING_KEY) {
        Ok(Some(v)) => matches!(v.as_str(), "true" | "1"),
        _ => true,
    }
}

/// Persist the master switch value.
fn write_enabled<R: Runtime>(app: &AppHandle<R>, enabled: bool) -> Result<(), String> {
    use crate::db::commands::DbState;
    let state = app.state::<DbState>();
    let conn = state.0.lock().map_err(|e| e.to_string())?;
    let v = if enabled { "true" } else { "false" };
    crate::db::set_setting(&conn, SETTING_KEY, v).map_err(|e| e.to_string())
}

/// Tauri command: read the current master switch state.
#[tauri::command]
pub fn get_global_shortcuts_enabled(app: AppHandle) -> bool {
    read_enabled(&app)
}

/// Tauri command: flip the master switch and re-register / unregister
/// accordingly. No app restart required.
#[tauri::command]
pub fn set_global_shortcuts_enabled(app: AppHandle, enabled: bool) -> Result<(), String> {
    write_enabled(&app, enabled)?;
    if enabled {
        register_all(&app).map_err(|e| e.to_string())?;
    } else {
        unregister_all(&app).map_err(|e| e.to_string())?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Sanity check on the shortcut table itself. The original 16 in-window /
    /// global twins plus the two covert bindings (panic-hide, audio-only).
    #[test]
    fn test_shortcut_table_has_18_entries() {
        assert_eq!(SHORTCUTS.len(), 18);
    }

    /// Each action id is unique and matches the frontend's dispatch map in
    /// `useGlobalShortcutEvents.ts`. Catching a typo here saves a "nothing
    /// happens when I press the key" debugging session.
    #[test]
    fn test_shortcut_action_ids_are_unique() {
        let mut seen = std::collections::HashSet::new();
        for entry in SHORTCUTS {
            assert!(
                seen.insert(entry.0),
                "duplicate action id in SHORTCUTS table: {}",
                entry.0
            );
        }
    }

    /// macOS accelerators use Control+Command+ ; non-mac uses Control+Alt+.
    /// Catches drift if a row gets added without the dual prefix shape.
    #[test]
    fn test_shortcut_accelerator_prefixes() {
        for entry in SHORTCUTS {
            assert!(
                entry.1.starts_with("Control+Command+"),
                "macOS accelerator for {} missing Control+Command+ prefix: {}",
                entry.0,
                entry.1
            );
            assert!(
                entry.2.starts_with("Control+Alt+"),
                "windows/linux accelerator for {} missing Control+Alt+ prefix: {}",
                entry.0,
                entry.2
            );
        }
    }

    /// The platform selector hands back the correct half of each tuple.
    #[test]
    fn test_accelerator_for_returns_platform_specific_value() {
        let entry: (&'static str, &'static str, &'static str) =
            ("play_pause", "Control+Command+KeyP", "Control+Alt+KeyP");
        // Borrow the local as 'static is OK because the test is single-tick.
        let leaked: &'static (&'static str, &'static str, &'static str) =
            Box::leak(Box::new(entry));
        let chosen = accelerator_for(leaked);
        #[cfg(target_os = "macos")]
        assert_eq!(chosen, "Control+Command+KeyP");
        #[cfg(not(target_os = "macos"))]
        assert_eq!(chosen, "Control+Alt+KeyP");
    }

    /// AC10 covers "toggle the master switch off → all `⌃⌘*` bindings
    /// inactive without restart; toggling on re-registers them."
    ///
    /// Exercising `register_all` / `unregister_all` requires a running
    /// `tauri_plugin_global_shortcut` plugin instance, which itself needs
    /// a full `tauri::App` setup. We do not spin up a windowed app inside
    /// `cargo test --lib` because the global-hotkey crate requires a main
    /// thread message pump on macOS.
    ///
    /// Manual verification step: PRD AC10 verification log entry (Phase 15
    /// of implement.md).
    #[test]
    #[ignore = "requires a running Tauri runtime + global-hotkey main thread"]
    fn test_master_switch_round_trip() {
        // intentionally empty, see doc comment for rationale
    }
}
