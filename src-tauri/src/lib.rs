mod db;
mod llm;
mod shortcuts;
mod tray;
mod window_anchor;

use db::commands::DbState;
use tauri::{Emitter, Listener, Manager, WindowEvent};

#[tauri::command]
fn convert_file_src(path: String) -> String {
    format!("asset://localhost/{}", path.trim_start_matches('/'))
}

/// Frontend-callable command to toggle popover visibility.
/// Mirrors the tray-icon left-click behaviour so the renderer can summon
/// the popover from a UI control too (e.g. onboarding affordance).
#[tauri::command]
fn toggle_popover(app: tauri::AppHandle) -> Result<bool, String> {
    tray::toggle_popover(&app).map_err(|e| e.to_string())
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

            // Register the system tray icon + native context menu before
            // anything that emits tray events, so listeners on the
            // frontend find a live tray to bind against.
            if let Err(err) = tray::build_tray(app.handle()) {
                log::error!("failed to build tray icon: {}", err);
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
            toggle_popover,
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
            shortcuts::get_global_shortcuts_enabled,
            shortcuts::set_global_shortcuts_enabled,
        ])
        .run(tauri::generate_context!())
        .expect("error while running tauri application");
}
