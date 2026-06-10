//! Tray icon + native context menu for jojo-listen.
//!
//! Owns the OS-level menubar (macOS) / system tray (Windows) icon that acts as
//! the persistent control surface for the app. Left-click toggles the popover
//! window; right-click (macOS) or standard click (Windows) opens the native
//! context menu wired here.
//!
//! Events emitted to the frontend:
//! - `tray://toggle-popover` — left-click on the tray icon
//! - `tray://show-popover` — "Show popover" menu item
//! - `tray://surface-mini` — "Mini player" menu item
//! - `tray://surface-subtitle-bar` — "Subtitle bar" menu item
//! - `tray://open-settings` — "Settings…" menu item
//!
//! The `quit` menu item is the only one handled directly in Rust (it calls
//! `app.exit(0)`); everything else is dispatched to the frontend.

use tauri::{
    image::Image,
    menu::{MenuBuilder, MenuEvent},
    tray::{MouseButton, MouseButtonState, TrayIcon, TrayIconBuilder, TrayIconEvent},
    AppHandle, Emitter, Manager, Runtime,
};

use crate::window_anchor;

const TRAY_ICON_ID: &str = "main";
const MAIN_WINDOW_LABEL: &str = "main";

/// Toggle the popover window's visibility, anchoring it under the tray icon
/// when summoning. Used by both the tray left-click handler and the
/// `shortcut://toggle_popover` event path that the frontend forwards.
pub fn toggle_popover<R: Runtime>(app: &AppHandle<R>) -> tauri::Result<bool> {
    let window = match app.get_webview_window(MAIN_WINDOW_LABEL) {
        Some(w) => w,
        None => {
            log::warn!("toggle_popover: main window not found");
            return Ok(false);
        }
    };
    let visible = window.is_visible().unwrap_or(false);
    if visible {
        window_anchor::hide_popover(&window)?;
        let _ = app.emit("popover://visibility-changed", false);
        Ok(false)
    } else {
        window_anchor::show_popover(&window)?;
        let _ = app.emit("popover://visibility-changed", true);
        Ok(true)
    }
}

/// Build and register the system tray icon + menu.
///
/// Returns `Ok(())` on success. Errors propagate from menu construction
/// or icon loading.
pub fn build_tray<R: Runtime>(app: &AppHandle<R>) -> tauri::Result<()> {
    // Menu items per design.md "Surface 4". The dynamic
    // "Playing: <filename>" label is intentionally NOT implemented here;
    // it requires frontend-driven menu updates (a later phase concern).
    let menu = MenuBuilder::new(app)
        .text("show-popover", "Show popover")
        .text("surface-mini", "Mini player")
        .text("surface-subtitle-bar", "Subtitle bar")
        .separator()
        .text("open-settings", "Settings…")
        .text("quit", "Quit JoJo Listen")
        .build()?;

    // Tray icon. On macOS we use the template image so the system tints it for
    // light/dark menubar automatically. On Windows we use the same PNG as a
    // fallback ARGB image; a colored "playing" variant will be swapped in by
    // a later phase when playback state is wired through.
    let icon = load_tray_icon(app)?;

    let builder = TrayIconBuilder::with_id(TRAY_ICON_ID)
        .icon(icon)
        .tooltip("JoJo Listen")
        .menu(&menu)
        // Disable Tauri's built-in left-click-shows-menu so left-click can
        // toggle the popover; right-click still shows the menu natively.
        .show_menu_on_left_click(false)
        .on_menu_event(|app: &AppHandle<R>, event: MenuEvent| {
            let id = event.id().as_ref();
            log::info!("tray menu event: {}", id);
            if id == "quit" {
                app.exit(0);
                return;
            }
            // Forward everything else to the frontend.
            let event_name = format!("tray://{}", id);
            if let Err(err) = app.emit(&event_name, ()) {
                log::warn!("failed to emit {}: {}", event_name, err);
            }
        })
        .on_tray_icon_event(|tray: &TrayIcon<R>, event: TrayIconEvent| {
            if let TrayIconEvent::Click {
                button: MouseButton::Left,
                button_state: MouseButtonState::Down,
                ..
            } = event
            {
                let app = tray.app_handle();
                if let Err(err) = toggle_popover(app) {
                    log::warn!("toggle_popover from tray click failed: {}", err);
                }
                // Frontend listeners want a wakeup signal even when the
                // visibility-change is handled fully by Rust, so emit the
                // historic event too. This keeps Phase-7 wiring intact.
                if let Err(err) = app.emit("tray://toggle-popover", ()) {
                    log::warn!("failed to emit tray://toggle-popover: {}", err);
                }
            }
        });

    // macOS: template image for auto light/dark tint.
    #[cfg(target_os = "macos")]
    let builder = builder.icon_as_template(true);

    builder.build(app)?;
    log::info!("tray icon registered (id={})", TRAY_ICON_ID);
    Ok(())
}

/// Load the appropriate tray icon for the current platform from the bundled
/// assets in `src-tauri/icons/tray/`. Returns an owned `Image<'static>` so
/// the caller does not need to keep the source bytes alive.
fn load_tray_icon<R: Runtime>(app: &AppHandle<R>) -> tauri::Result<Image<'static>> {
    // On macOS we want the black-only template (16x16, system handles @2x via
    // higher-res variants). On other platforms we want the full-color idle
    // glyph. Both files ship under icons/tray/ relative to the resource dir.
    #[cfg(target_os = "macos")]
    let rel = "icons/tray/icon.png";
    #[cfg(not(target_os = "macos"))]
    let rel = "icons/tray/icon-idle.png";

    let mut candidates: Vec<std::path::PathBuf> = Vec::new();
    if let Ok(resource_dir) = app.path().resource_dir() {
        candidates.push(resource_dir.join(rel));
    }
    // Dev fallback: relative to current dir.
    candidates.push(std::path::PathBuf::from(rel));
    // Dev fallback: when running `cargo` from project root.
    candidates.push(std::path::PathBuf::from("src-tauri").join(rel));

    for p in &candidates {
        if p.exists() {
            return Image::from_path(p).map(|img| img.to_owned());
        }
    }

    // Last resort: use the existing app icon so the tray at least shows up.
    log::warn!(
        "tray icon asset not found at {}; falling back to default app icon",
        rel
    );
    let fallback = app
        .path()
        .resource_dir()?
        .join("icons")
        .join("32x32.png");
    Image::from_path(fallback).map(|img| img.to_owned())
}
