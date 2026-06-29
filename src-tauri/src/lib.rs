mod db;
mod discovery;
mod llm;
pub mod merge;
pub mod mirror;
mod shortcuts;
pub mod sync;
mod tray;
mod window_anchor;

use db::commands::DbState;
use tauri::{Emitter, Listener, Manager, WindowEvent};

const ONBOARDING_KEY: &str = "onboarding_shown";

#[tauri::command]
fn convert_file_src(path: String) -> String {
    format!("asset://localhost/{}", path.trim_start_matches('/'))
}

/// Read a UTF-8 text file (e.g. a subtitle) from an absolute path and return
/// its contents. Used instead of `fetch('asset://…')`, which WebKit's Fetch
/// API rejects as a cross-scheme request from the http dev origin.
#[tauri::command]
fn read_text_file(path: String) -> Result<String, String> {
    std::fs::read_to_string(&path).map_err(|e| e.to_string())
}

/// Frontend-callable command to toggle popover visibility.
/// Mirrors the tray-icon left-click behaviour so the renderer can summon
/// the popover from a UI control too (e.g. onboarding affordance).
#[tauri::command]
fn toggle_popover(app: tauri::AppHandle) -> Result<bool, String> {
    tray::toggle_popover(&app).map_err(|e| e.to_string())
}

/// Show or hide the main window. Used by the covert features: the boss-key
/// (panic) hides it instantly, and audio-only mode hides it while playback
/// continues. Restoring brings the window back exactly where it was.
#[tauri::command]
fn set_main_window_visible(app: tauri::AppHandle, visible: bool) -> Result<(), String> {
    if let Some(window) = app.get_webview_window("main") {
        if visible {
            window.show().map_err(|e| e.to_string())?;
            let _ = window.set_focus();
        } else {
            window.hide().map_err(|e| e.to_string())?;
        }
    }
    Ok(())
}

/// Returns `true` when the onboarding banner has not yet been shown to the user.
/// Backed by the `onboarding_shown` row in the SQLite `settings` table.
#[tauri::command]
fn is_first_launch(state: tauri::State<'_, DbState>) -> Result<bool, String> {
    let conn = state.0.lock().map_err(|e| e.to_string())?;
    match db::get_setting(&conn, ONBOARDING_KEY).map_err(|e| e.to_string())? {
        Some(v) => Ok(v != "true"),
        None => Ok(true),
    }
}

/// Persist `onboarding_shown = "true"` so the popover never re-shows the
/// first-launch banner.
#[tauri::command]
fn mark_onboarding_shown(state: tauri::State<'_, DbState>) -> Result<(), String> {
    let conn = state.0.lock().map_err(|e| e.to_string())?;
    db::set_setting(&conn, ONBOARDING_KEY, "true").map_err(|e| e.to_string())
}

/// Read first-launch state directly (Rust-internal helper). Avoids relocking
/// the mutex while a frontend command holds it.
fn read_first_launch(app: &tauri::AppHandle) -> bool {
    let state = app.state::<DbState>();
    let conn = match state.0.lock() {
        Ok(c) => c,
        Err(_) => return false,
    };
    match db::get_setting(&conn, ONBOARDING_KEY) {
        Ok(Some(v)) => v != "true",
        Ok(None) => true,
        Err(_) => false,
    }
}

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    env_logger::init();
    tauri::Builder::default()
        .plugin(tauri_plugin_opener::init())
        .plugin(tauri_plugin_fs::init())
        .plugin(tauri_plugin_dialog::init())
        .plugin(tauri_plugin_sql::Builder::default().build())
        .plugin(tauri_plugin_keychain::init())
        .plugin(tauri_plugin_global_shortcut::Builder::new().build())
        .plugin(tauri_plugin_window_state::Builder::default().build())
        .setup(|app| {
            log::info!("jojo-listen starting...");

            let app_data_dir = app.path().app_data_dir().expect("Failed to get app data dir");
            std::fs::create_dir_all(&app_data_dir).expect("Failed to create app data dir");
            let db_path = app_data_dir.join("jojo-listen.db");
            log::info!("Database path: {:?}", db_path);

            let conn = db::init(&db_path).expect("Failed to initialize database");
            log::info!("Database initialized successfully");

            app.manage(DbState(std::sync::Mutex::new(conn)));

            // macOS: drop to Accessory policy so the Dock icon disappears
            // and the app does not show in Cmd+Tab. The bundled `Info.plist`
            // sets `LSUIElement=true` for production builds, but this runtime
            // call ensures `tauri dev` matches production behaviour.
            #[cfg(target_os = "macos")]
            {
                app.set_activation_policy(tauri::ActivationPolicy::Accessory);
            }

            // Covert use: exclude every JoJo surface from screen capture,
            // recording, and screen-share so a passerby's screenshare never
            // shows the subtitles. On by default (macOS NSWindowSharingNone /
            // Windows SetWindowDisplayAffinity, via Tauri's content-protected).
            //
            // Debug escape hatch: set `JOJO_ALLOW_CAPTURE=1` to leave the
            // window capturable so you can screenshot it (e.g. to report a
            // bug). Restart without the var to restore protection.
            let allow_capture = std::env::var("JOJO_ALLOW_CAPTURE")
                .map(|v| v == "1" || v.eq_ignore_ascii_case("true"))
                .unwrap_or(false);
            if let Some(window) = app.get_webview_window("main") {
                if let Err(err) = window.set_content_protected(!allow_capture) {
                    log::warn!("failed to set content protection: {}", err);
                }
            }
            if allow_capture {
                log::warn!(
                    "JOJO_ALLOW_CAPTURE set — content protection OFF, window is screenshottable"
                );
            }

            // Register the system tray icon + native context menu before
            // anything that emits tray events, so listeners on the
            // frontend find a live tray to bind against.
            if let Err(err) = tray::build_tray(app.handle()) {
                log::error!("failed to build tray icon: {}", err);
            }

            // Start LAN peer sync (ADR-0003): advertise over mDNS and browse for
            // a Companion on the same WiFi, reconciling Clip state device-to-
            // device. Non-fatal — JoJo runs fine offline; sync resumes whenever
            // both devices are awake on the same network.
            if let Err(err) = discovery::run_sync_service() {
                log::warn!("sync service not started: {}", err);
            }

            // Register global shortcuts if the master switch is enabled
            // (default true). The frontend can flip it without restart via
            // `set_global_shortcuts_enabled`.
            if shortcuts::read_enabled(app.handle()) {
                if let Err(err) = shortcuts::register_all(app.handle()) {
                    log::error!("failed to register global shortcuts: {}", err);
                }
            } else {
                log::info!("global shortcuts disabled by user setting; skipping registration");
            }

            // The popover auto-hides when it loses focus. This mirrors the
            // outside-click dismissal pattern of native menubar utilities.
            // Caveat: a brief focus loss can happen mid-drag; if that proves
            // jittery in manual testing we'll move to `tauri-nspanel`.
            if let Some(window) = app.get_webview_window("main") {
                let handle = app.handle().clone();
                window.on_window_event(move |event| {
                    if let WindowEvent::Focused(false) = event {
                        // Debug builds: keep the popover open when it loses
                        // focus. Otherwise devtools, native file dialogs, etc.
                        // steal focus and make the popover (and any sheet
                        // attached to it) vanish mid-test. Release builds keep
                        // the menubar-popover auto-dismiss behaviour.
                        if cfg!(debug_assertions) {
                            return;
                        }
                        if let Some(w) = handle.get_webview_window("main") {
                            if w.is_visible().unwrap_or(false) {
                                if let Err(err) = window_anchor::hide_popover(&w) {
                                    log::warn!("focus-loss hide failed: {}", err);
                                }
                                let _ = handle.emit("popover://visibility-changed", false);
                            }
                        }
                    }
                });
            }

            // Frontend forwards the `shortcut://toggle_popover` event by
            // listening to it; route the same event on the Rust side so
            // toggling works even when the window is hidden and the renderer
            // hasn't subscribed yet (e.g. immediately after launch).
            let handle = app.handle().clone();
            app.listen("shortcut://toggle_popover", move |_event| {
                if let Err(err) = tray::toggle_popover(&handle) {
                    log::warn!("global-shortcut toggle_popover failed: {}", err);
                }
            });

            // First-launch onboarding: if this is a fresh install (the
            // onboarding_shown flag is absent in the settings table), open
            // the popover automatically so the user discovers the menubar
            // icon. The popover frontend renders the onboarding banner on
            // mount when `is_first_launch` returns true.
            if read_first_launch(app.handle()) {
                if let Err(err) = tray::toggle_popover(app.handle()) {
                    log::warn!("first-launch toggle_popover failed: {}", err);
                }
            }

            #[cfg(debug_assertions)]
            {
                if let Some(window) = app.get_webview_window("main") {
                    window.open_devtools();
                }
            }
            Ok(())
        })
        .invoke_handler(tauri::generate_handler![
            convert_file_src,
            read_text_file,
            toggle_popover,
            set_main_window_visible,
            is_first_launch,
            mark_onboarding_shown,
            llm::analyze_sentence,
            db::commands::save_progress,
            db::commands::get_progress,
            db::commands::increment_watch_count,
            db::commands::list_videos,
            db::commands::save_ab_loop,
            db::commands::delete_ab_loop,
            db::commands::get_ab_loops,
            db::commands::get_video_by_path,
            db::commands::insert_video,
            db::commands::update_video_duration,
            db::commands::get_setting,
            db::commands::set_setting,
            db::commands::set_clip_step,
            db::commands::increment_pass,
            db::commands::set_pass_count,
            db::commands::set_pass_target,
            db::commands::increment_drill,
            db::commands::set_needs_work,
            db::commands::get_line_progress,
            db::commands::insert_subtitle,
            db::commands::get_subtitles,
            db::commands::get_llm_cache,
            db::commands::set_llm_cache,
            shortcuts::get_global_shortcuts_enabled,
            shortcuts::set_global_shortcuts_enabled,
        ])
        .run(tauri::generate_context!())
        .expect("error while running tauri application");
}
