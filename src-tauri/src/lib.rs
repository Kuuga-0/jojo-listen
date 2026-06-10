mod db;
mod llm;
mod shortcuts;
mod tray;

use db::commands::DbState;
use tauri::Manager;

#[tauri::command]
fn convert_file_src(path: String) -> String {
    format!("asset://localhost/{}", path.trim_start_matches('/'))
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
